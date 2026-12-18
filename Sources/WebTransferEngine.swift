import Foundation

enum WebTransferError: Error, Equatable, Sendable {
    case htmlPage, cannotResume, invalidResponse, http(Int), incomplete, invalidRedirect, unavailableFile
}

struct WebCheckpoint: Codable, Sendable {
    var validator: String?
    var effectiveURL: URL
    var expected: Int64?
    var finishedName: String?
    var suggestedName: String?
}

struct WebFinished: Sendable {
    let filename: String
    let count: Int64
}

// One delegate per request. URLSession's serial delegate queue owns all mutable
// state. Only tiny progress snapshots cross to the UI, never the payload.
private final class SegmentWriter: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    let partial: URL
    let metadata: URL
    let offset: Int64
    let old: WebCheckpoint?
    let url: URL
    let updates: AsyncStream<(Int64, Int64?)>.Continuation
    let completion: CheckedContinuation<WebFinished?, Error>
    private var checkpoint: WebCheckpoint?
    private var segmentLimit: Int64?
    private var file: FileHandle?
    private var written: Int64
    private var redirects = 0
    private var failure: Error?
    private var lastUpdate = ContinuousClock.now

    init(partial: URL, metadata: URL, offset: Int64, old: WebCheckpoint?, url: URL,
         updates: AsyncStream<(Int64, Int64?)>.Continuation,
         completion: CheckedContinuation<WebFinished?, Error>) {
        self.partial = partial
        self.metadata = metadata
        self.offset = offset
        self.old = old
        self.url = url
        self.written = offset
        self.updates = updates
        self.completion = completion
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        // Dropbox can append a trailing # to a CDN redirect. Fragments are browser-only.
        var target = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: true) }
        target?.fragment = nil
        guard redirects < 10, let url = target?.url, SafariHandoff.accepts(url),
              !(response.url?.scheme == "https" && url.scheme != "https") else {
            failure = WebTransferError.invalidRedirect
            completionHandler(nil)
            return
        }
        redirects += 1
        var next = request
        next.url = url
        next.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if offset > 0 {
            next.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range")
            next.setValue(url == old?.effectiveURL ? old?.validator : nil, forHTTPHeaderField: "If-Range")
        }
        completionHandler(next)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        do {
            if let failure { throw failure }
            guard file == nil else { throw WebTransferError.invalidResponse }
            try prepare(response)
            completionHandler(.allow)
        } catch {
            failure = error
            completionHandler(.cancel)
        }
    }

    private func prepare(_ rawResponse: URLResponse) throws {
        let files = FileManager.default
        guard let response = rawResponse as? HTTPURLResponse,
              let effectiveURL = response.url, SafariHandoff.accepts(effectiveURL) else {
            throw WebTransferError.invalidResponse
        }
        let status = response.statusCode
        if status == 416 && offset > 0 { throw WebTransferError.cannotResume }
        if !(200...299).contains(status) { throw WebTransferError.http(status) }
        if let enc = response.value(forHTTPHeaderField: "Content-Encoding"), enc.lowercased() != "identity" {
            throw offset > 0 ? WebTransferError.cannotResume : WebTransferError.invalidResponse
        }
        let etag = response.value(forHTTPHeaderField: "ETag")
        // Dates and weak validators are not proof of byte-for-byte identity.
        let validator = offset > 0 ? old?.validator : WebTransferEngine.strongETag(etag)
        let total: Int64?
        let segmentLimit: Int64?
        if offset > 0 {
            guard status == 206, effectiveURL == old?.effectiveURL,
                  WebTransferEngine.strongETag(etag) == validator,
                  let line = response.value(forHTTPHeaderField: "Content-Range"),
                  let range = WebTransferEngine.contentRange(line), range.start == offset,
                  old?.expected == nil || old?.expected == range.total,
                  response.expectedContentLength < 0 || response.expectedContentLength == range.end - range.start + 1 else {
                throw WebTransferError.cannotResume
            }
            total = range.total
            segmentLimit = range.end + 1
        } else {
            guard status == 200 else { throw WebTransferError.invalidResponse }
            if ["text/html", "application/xhtml+xml"].contains(response.mimeType?.lowercased() ?? "") { throw WebTransferError.htmlPage }
            total = response.expectedContentLength >= 0 ? response.expectedContentLength : nil
            segmentLimit = total
        }
        let originalName = WebTransferEngine.filename((offset > 0 ? old?.suggestedName : nil)
            ?? response.suggestedFilename ?? url.lastPathComponent)
        let checkpoint = WebCheckpoint(validator: validator, effectiveURL: effectiveURL, expected: total,
                                       suggestedName: originalName)
        try JSONEncoder().encode(checkpoint).write(to: metadata, options: .atomic)
        if !files.fileExists(atPath: partial.path) {
            guard files.createFile(atPath: partial.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
                throw WebTransferError.unavailableFile
            }
        }
        let output = try FileHandle(forWritingTo: partial)
        file = output
        try output.seek(toOffset: UInt64(offset))
        self.checkpoint = checkpoint
        self.segmentLimit = segmentLimit
        updates.yield((written, total))
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard failure == nil else { return }
        do {
            guard let file else { throw WebTransferError.invalidResponse }
            if let limit = segmentLimit, Int64(data.count) > limit - written {
                throw WebTransferError.invalidResponse
            }
            try file.write(contentsOf: data)
            written += Int64(data.count)
            if lastUpdate.duration(to: .now) >= .milliseconds(200) {
                updates.yield((written, checkpoint?.expected))
                lastUpdate = .now
            }
        } catch {
            failure = error
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        defer { session.finishTasksAndInvalidate() }
        let result = Result<WebFinished?, Error> {
            defer { try? file?.close() }
            try file?.synchronize()
            if let error = failure ?? error { throw error }
            guard var record = checkpoint, let name = record.suggestedName else {
                throw WebTransferError.invalidResponse
            }
            if let segmentLimit, written != segmentLimit { throw WebTransferError.incomplete }
            if let total = record.expected, written < total { return nil }
            record.expected = written
            record.finishedName = name
            try JSONEncoder().encode(record).write(to: metadata, options: .atomic)
            updates.yield((written, record.expected))
            return WebFinished(filename: name, count: written)
        }
        updates.finish()
        completion.resume(with: result)
    }
}

// Cancellation may race URLSession task creation. Wait for didCompleteWithError
// before returning so a resumed job never opens a file that is still being written.
private final class RequestControl: @unchecked Sendable {
    private let lock = NSLock()
    private var task: URLSessionDataTask?
    private var cancelled = false
    func start(_ request: URLSessionDataTask) {
        lock.lock()
        task = request
        let stopped = cancelled
        lock.unlock()
        if stopped { request.cancel() } else { request.resume() }
    }
    func cancel() {
        lock.lock()
        cancelled = true
        let request = task
        lock.unlock()
        request?.cancel()
    }
}

enum WebTransferEngine {
    static func download(_ url: URL, partial: URL, metadata: URL,
                         progress: @Sendable (Int64, Int64?) async -> Void) async throws -> WebFinished {
        while true {
            try Task.checkCancellation()
            if let finished = try await downloadSegment(url, partial: partial, metadata: metadata, progress: progress) {
                return finished
            }
        }
    }

    private static func downloadSegment(_ url: URL, partial: URL, metadata: URL,
                                        progress: @Sendable (Int64, Int64?) async -> Void) async throws -> WebFinished? {
        let files = FileManager.default
        let offset = try size(of: partial)
        let old = try? JSONDecoder().decode(WebCheckpoint.self, from: Data(contentsOf: metadata))
        if var checkpoint = old, checkpoint.expected == offset,
           files.fileExists(atPath: partial.path) {
            let name = filename(checkpoint.finishedName ?? checkpoint.suggestedName ?? url.lastPathComponent)
            if checkpoint.finishedName == nil {
                let file = try FileHandle(forWritingTo: partial)
                defer { try? file.close() }
                try file.synchronize()
                checkpoint.finishedName = name
                try JSONEncoder().encode(checkpoint).write(to: metadata, options: .atomic)
            }
            return WebFinished(filename: name, count: offset)
        }
        if offset > 0, strongETag(old?.validator) == nil { throw WebTransferError.cannotResume }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 45)
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if offset > 0 {
            request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range")
            request.setValue(url == old?.effectiveURL ? old?.validator : nil, forHTTPHeaderField: "If-Range")
        }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpShouldSetCookies = false
        cfg.httpCookieStorage = nil
        cfg.urlCredentialStorage = nil
        cfg.urlCache = nil
        cfg.timeoutIntervalForResource = 24 * 3600
        let prepared = request
        let control = RequestControl()
        let (stream, updates) = AsyncStream<(Int64, Int64?)>.makeStream(bufferingPolicy: .bufferingNewest(1))
        return try await withTaskCancellationHandler {
            async let result = runRequest(prepared, cfg: cfg, partial: partial, metadata: metadata,
                                          offset: offset, old: old, url: url, updates: updates, control: control)
            for await (written, total) in stream { await progress(written, total) }
            do {
                let finished = try await result
                try Task.checkCancellation()
                return finished
            } catch {
                try Task.checkCancellation()
                throw error
            }
        } onCancel: { control.cancel() }
    }

    private static func runRequest(_ request: URLRequest, cfg: URLSessionConfiguration, partial: URL,
                                   metadata: URL, offset: Int64, old: WebCheckpoint?, url: URL,
                                   updates: AsyncStream<(Int64, Int64?)>.Continuation,
                                   control: RequestControl) async throws -> WebFinished? {
        try await withCheckedThrowingContinuation { completion in
            let delegate = SegmentWriter(partial: partial, metadata: metadata, offset: offset,
                                         old: old, url: url, updates: updates, completion: completion)
            let session = URLSession(configuration: cfg, delegate: delegate, delegateQueue: nil)
            control.start(session.dataTask(with: request))
        }
    }

    fileprivate static func strongETag(_ value: String?) -> String? {
        guard let value, value.utf8.count >= 2, value.hasPrefix("\""), value.hasSuffix("\""),
              value.utf8.dropFirst().dropLast().allSatisfy({ $0 == 0x21 || (0x23...0x7e).contains($0) || $0 >= 0x80 }) else { return nil }
        return value
    }

    static func size(of url: URL) throws -> Int64 {
        do {
            let info = try FileManager.default.attributesOfItem(atPath: url.path)
            guard info[.type] as? FileAttributeType == .typeRegular,
                  let length = info[.size] as? NSNumber else { throw WebTransferError.unavailableFile }
            return length.int64Value
        } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == CocoaError.fileReadNoSuchFile.rawValue {
            return 0
        } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == CocoaError.fileNoSuchFile.rawValue {
            return 0
        }
    }

    static func contentRange(_ raw: String) -> (start: Int64, end: Int64, total: Int64)? {
        guard raw.hasPrefix("bytes ") else { return nil }
        let pair = raw.dropFirst(6).split(separator: "/", omittingEmptySubsequences: false)
        guard pair.count == 2, let total = Int64(pair[1]) else { return nil }
        let bounds = pair[0].split(separator: "-", omittingEmptySubsequences: false)
        guard bounds.count == 2, let start = Int64(bounds[0]), let end = Int64(bounds[1]),
              start >= 0, end >= start, end < total else { return nil }
        return (start, end, total)
    }

    static func filename(_ raw: String) -> String {
        let safe = raw.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
        let clean = String(String.UnicodeScalarView(safe)).replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_").replacingOccurrences(of: "\\", with: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, !clean.hasPrefix(".") else { return "Safari download" }
        guard clean.utf8.count > 190 else { return clean }
        let ext = (clean as NSString).pathExtension
        let suffix = (1...16).contains(ext.utf8.count) ? "." + ext : ""
        let stem = clean.dropLast(suffix.count)
        var name = ""
        var remaining = 190 - suffix.utf8.count
        for character in stem {
            let length = character.utf8.count
            guard length <= remaining else { break }
            name.append(character)
            remaining -= length
        }
        return (name.isEmpty ? "Safari download" : name) + suffix
    }
}
