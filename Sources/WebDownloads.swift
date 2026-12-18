import AppKit
import Observation
import Darwin

// Only translate known single-file sharing routes. Keep opaque links byte-for-byte.
enum FileShare {
    static func isFolder(_ url: URL) -> Bool {
        guard url.scheme == "https", url.port == nil else { return false }
        switch url.host?.lowercased() {
        case "drive.google.com":
            return url.path.range(of: #"^/drive/(?:u/[0-9]+/)?folders/"#, options: .regularExpression) != nil
        case "dropbox.com", "www.dropbox.com":
            return url.path.hasPrefix("/scl/fo/") || url.path.hasPrefix("/sh/")
        default: return false
        }
    }

    static func target(_ url: URL) -> URL {
        guard SafariHandoff.accepts(url), url.scheme == "https", url.port == nil,
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        let path = parts.percentEncodedPath
        switch parts.host?.lowercased() {
        case "dropbox.com", "www.dropbox.com":
            guard path.range(of: #"^/(s|scl/fi)/[^/]+/[^/]+$"#, options: .regularExpression) != nil else { return url }
            // Avoid round-tripping the access key through a decoded query dictionary.
            var query = (parts.percentEncodedQuery ?? "").split(separator: "&").filter { pair in
                let key = pair.prefix { $0 != "=" }.removingPercentEncoding
                return key != "dl" && key != "raw"
            }
            query.append("dl=1")
            parts.percentEncodedQuery = query.joined(separator: "&")
        case "drive.google.com":
            let items = parts.queryItems ?? []
            let ids = items.filter { $0.name == "id" }
            let keys = items.filter { $0.name == "resourcekey" }
            let id: String
            if path == "/open", ids.count == 1, let value = ids.first?.value {
                id = value
            } else if ids.isEmpty, path.range(of: #"^/file/d/[A-Za-z0-9_-]+(?:/view|/preview)?/?$"#, options: .regularExpression) != nil {
                id = String(path.split(separator: "/")[2])
            } else { return url }
            func token(_ value: String?) -> Bool {
                value?.range(of: #"^[A-Za-z0-9_-]{1,256}$"#, options: .regularExpression) != nil
            }
            guard token(id), keys.count <= 1, keys.allSatisfy({ token($0.value) }) else { return url }
            parts.path = "/uc"
            parts.queryItems = [URLQueryItem(name: "export", value: "download"), URLQueryItem(name: "id", value: id)] + keys
        default: return url
        }
        guard let target = parts.url, target.absoluteString.utf8.count <= 8192 else { return url }
        return target
    }
}

private final class WebQueueLock {
    private let descriptor: Int32

    init(_ path: String) throws {
        let fd = Darwin.open(path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            let code = POSIXErrorCode(rawValue: errno) ?? .EIO
            Darwin.close(fd)
            throw POSIXError(code)
        }
        descriptor = fd
    }

    deinit { Darwin.close(descriptor) }
}

@MainActor @Observable
final class WebDownloads {
    struct Job: Identifiable, Codable, Sendable {
        enum State: String, Codable, Sendable { case queued, running, waiting, paused, failed, done }
        let id: UUID
        let url: URL
        var sourceURL: URL?
        var browserURL: URL { sourceURL ?? url }
        var folder: URL
        var name: String
        var state: State = .queued
        var written: Int64 = 0
        var total: Int64?
        var file: URL?
        var diagnosticCode: String?
        var failure: String?
        var failures = 0
        var restartRequired = false
        var retryAfter: Date?
    }

    var jobs: [Job] = []
    @ObservationIgnored var onActivity: (() -> Void)?
    private struct Meter {
        var sample: (bytes: Int64, time: Double)?
        var speed: Int64 = 0
        var lastProgress = 0.0
    }
    private var meters: [UUID: Meter] = [:]
    private let maxConcurrent = 3

    func rateFor(_ id: UUID) -> Int64 {
        guard let meter = meters[id], ProcessInfo.processInfo.systemUptime - meter.lastProgress < 3 else { return 0 }
        return meter.speed
    }

    private var storageError: String?
    var error: String? { storageError.map { tr($0) } }
    @ObservationIgnored private var runners: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var poller: Task<Void, Never>?
    @ObservationIgnored private var stopping = false
    @ObservationIgnored private var queueLock: WebQueueLock?
    private var writable: Bool { queueLock != nil && poller != nil && !stopping }
    @ObservationIgnored private let directory: URL
    @ObservationIgnored private let resolveInbox: @MainActor () throws -> URL
    init(directory: URL = URL.applicationSupportDirectory.appending(path: "Rill/WebDownloads", directoryHint: .isDirectory),
         resolveInbox: @escaping @MainActor () throws -> URL = SafariHandoff.inbox) {
        self.directory = directory
        self.resolveInbox = resolveInbox
    }
    private var indexFile: URL { directory.appending(path: "jobs.json") }

    func start(folder: @escaping @MainActor () -> String) {
        guard poller == nil, !stopping else { return }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            queueLock = try WebQueueLock(directory.appending(path: "queue.lock").path)
            do {
                let loaded = try JSONDecoder().decode([Job].self, from: Data(contentsOf: indexFile))
                // A repeated id would make two rows share the same partial and writer.
                guard Set(loaded.map(\.id)).count == loaded.count,
                      loaded.allSatisfy({ SafariHandoff.accepts($0.url) && $0.folder.isFileURL &&
                          $0.file?.isFileURL != false && $0.written >= 0 && ($0.total ?? 0) >= 0 &&
                          $0.failures >= 0 && ($0.sourceURL.map(SafariHandoff.accepts) ?? true) })
                else { throw CocoaError(.fileReadCorruptFile) }
                jobs = loaded
                for i in jobs.indices where [.running, .waiting].contains(jobs[i].state) {
                    jobs[i].state = .queued
                }
            } catch let e as NSError where e.domain == NSCocoaErrorDomain &&
                [CocoaError.fileNoSuchFile.rawValue, CocoaError.fileReadNoSuchFile.rawValue].contains(e.code) {
                jobs = []
            }
        } catch {
            queueLock = nil
            storageError = "Не удалось открыть очередь Safari."
            return
        }
        poller = Task { [weak self] in
            while !Task.isCancelled {
                self?.drain(folder: folder())
                self?.pump()
                do { try await Task.sleep(for: .milliseconds(650)) } catch { break }
            }
        }
    }

    func stop() -> Task<Void, Never>? {
        guard writable else { return nil }
        stopping = true
        poller?.cancel()
        let closing = Array(runners.values)
        for task in closing { task.cancel() }
        persist()
        return Task {
            for task in closing { await task.value }
            self.poller = nil
            self.queueLock = nil
        }
    }

    static func directLink(_ input: String) -> URL? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.utf8.count <= 8192, !text.contains(where: { $0.isWhitespace }),
              let colon = text.firstIndex(of: ":"),
              !text[text.index(after: colon)...].lowercased().contains("https://"),
              !text[text.index(after: colon)...].lowercased().contains("http://"),
              let url = URL(string: String(text.prefix { $0 != "#" })),
              SafariHandoff.accepts(url) else { return nil }
        return url
    }

    func enqueueDirect(_ source: URL, folder: String) -> Bool {
        guard SafariHandoff.accepts(source), !FileShare.isFolder(source), writable else { return false }
        let url = FileShare.target(source)
        if jobs.contains(where: { $0.url == url && [.running, .queued, .waiting].contains($0.state) }) {
            return true
        }
        let dest = folder.isEmpty ? URL.downloadsDirectory : URL(fileURLWithPath: folder, isDirectory: true)
        let name = Self.initialName(url)
        jobs.insert(Job(id: UUID(), url: url, sourceURL: source == url ? nil : source, folder: dest, name: name), at: 0)
        guard persist() else { jobs.removeFirst(); return false }
        pump()
        return true
    }

    private static func initialName(_ url: URL) -> String {
        if url.host?.lowercased() == "drive.google.com", url.path == "/uc" { return "Google Drive" }
        return WebTransferEngine.filename(url.lastPathComponent)
    }

    private func drain(folder: String) {
        guard !stopping, let inbox = try? resolveInbox(),
              let entries = try? FileManager.default.contentsOfDirectory(at: inbox, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { return }
        for entry in entries where ["json", "working"].contains(entry.pathExtension) {
            guard let values = try? entry.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
                  values.isRegularFile == true, values.isSymbolicLink != true, (values.fileSize ?? Int.max) < 20_000,
                  let data = try? Data(contentsOf: entry),
                  let request = try? JSONDecoder().decode(SafariHandoff.self, from: data),
                  request.id.uuidString == entry.deletingPathExtension().lastPathComponent,
                  SafariHandoff.accepts(request.url) else { continue }
            let url = FileShare.target(request.url)
            let claimed = entry.deletingPathExtension().appendingPathExtension("working")
            if entry != claimed {
                do { try FileManager.default.moveItem(at: entry, to: claimed) }
                catch { continue }
            }
            if !jobs.contains(where: { $0.id == request.id || ($0.url == url && [.queued, .running, .waiting].contains($0.state)) }) {
                let folder = folder.isEmpty ? URL.downloadsDirectory : URL(fileURLWithPath: folder, isDirectory: true)
                jobs.insert(Job(id: request.id, url: url, sourceURL: url == request.url ? nil : request.url,
                                folder: folder, name: Self.initialName(url)), at: 0)
                guard persist() else { jobs.removeAll { $0.id == request.id }; break }
            }
            try? FileManager.default.removeItem(at: claimed)
        }
    }

    func canClear(_ job: Job) -> Bool {
        guard writable, runners[job.id] == nil,
              job.state == .done || (job.state == .failed && job.written == 0) else { return false }
        return (try? WebTransferEngine.size(of: partial(job.id))) == 0 && !hasCompleteStagedFile(job.id)
    }

    func clearHistory(_ ids: Set<UUID>) {
        let old = jobs
        let retained = old.filter { !ids.contains($0.id) || !canClear($0) }
        guard retained.count != old.count else { return }
        jobs = retained
        if !persist() { jobs = old }
    }

    @discardableResult private func persist() -> Bool {
        guard queueLock != nil else { return false }
        do {
            try JSONEncoder().encode(jobs).write(to: indexFile, options: .atomic)
            storageError = nil
            return true
        } catch {
            storageError = "Не удалось сохранить очередь Safari."
            return false
        }
    }

    func pause(_ job: Job) {
        guard writable, let i = jobs.firstIndex(where: { $0.id == job.id }), [.running, .queued, .waiting].contains(jobs[i].state) else { return }
        jobs[i].state = .paused
        if runners[job.id] != nil { runners[job.id]?.cancel(); meters[job.id] = nil; onActivity?() }
        persist()
    }

    func setAllPaused(_ paused: Bool) {
        guard writable else { return }
        let previous = jobs
        var changed = false
        for i in jobs.indices {
            if paused {
                guard [.running, .queued, .waiting].contains(jobs[i].state) else { continue }
                jobs[i].state = .paused
            } else {
                guard jobs[i].state == .paused else { continue }
                jobs[i].state = .queued
                jobs[i].failures = 0
                jobs[i].retryAfter = nil
            }
            changed = true
        }
        guard changed else { return }
        // Commit the batch before cancelling any writer, so a failed save can roll back.
        guard persist() else { jobs = previous; return }
        if paused {
            for (id, runner) in runners {
                runner.cancel()
                meters[id] = nil
            }
            onActivity?()
        } else {
            pump()
        }
    }

    func resume(_ job: Job, startOver: Bool = false, destination: URL? = nil) {
        guard writable, let i = jobs.firstIndex(where: { $0.id == job.id }), jobs[i].state != .done else { return }
        if runners[job.id] != nil {
            guard !startOver, jobs[i].state == .paused else { return }
            jobs[i].state = .queued
            persist()
            return
        }
        let complete = hasCompleteStagedFile(job.id)
        // Build 14 could leave this flag set after the last byte was written.
        // A complete staged file needs local saving, not another HTTP request.
        guard !jobs[i].restartRequired || startOver || complete else { return }
        if startOver {
            guard !complete else { return }
            do {
                _ = try archiveStagedFile(jobs[i])
                jobs[i].written = 0
                jobs[i].total = nil
                jobs[i].file = nil
            } catch {
                jobs[i].failure = "Не удалось сохранить копию полученных данных."
                persist()
                return
            }
        }
        if let destination { jobs[i].folder = destination; jobs[i].file = nil }
        jobs[i].diagnosticCode = nil
        jobs[i].failure = nil
        jobs[i].failures = 0
        jobs[i].retryAfter = nil
        jobs[i].restartRequired = false
        jobs[i].state = .queued
        persist()
        pump()
    }

    func hasCompleteStagedFile(_ id: UUID) -> Bool {
        guard FileManager.default.fileExists(atPath: partial(id).path),
              let data = try? Data(contentsOf: metadata(id)),
              let checkpoint = try? JSONDecoder().decode(WebCheckpoint.self, from: data),
              let expected = checkpoint.expected,
              let actual = try? WebTransferEngine.size(of: partial(id)) else { return false }
        return actual == expected
    }

    @discardableResult
    func forget(_ job: Job) -> URL? {
        guard writable, !hasCompleteStagedFile(job.id), runners[job.id] == nil,
              let index = jobs.firstIndex(where: { $0.id == job.id }),
              [.paused, .failed, .done].contains(jobs[index].state) else { return nil }
        do {
            // Missing or broken metadata is never a reason to delete bytes.
            let recovered = try archiveStagedFile(jobs[index])
            let removed = jobs.remove(at: index)
            if !persist() { jobs.insert(removed, at: index) }
            return recovered
        } catch {
            storageError = "Не удалось сохранить копию полученных данных."
            return nil
        }
    }

    private func archiveStagedFile(_ job: Job) throws -> URL? {
        let files = FileManager.default
        let staging = partial(job.id)
        let checkpoint = metadata(job.id)
        let stagingExists: Bool
        do {
            _ = try files.attributesOfItem(atPath: staging.path)
            stagingExists = true
        } catch let e as NSError where e.domain == NSCocoaErrorDomain &&
            [CocoaError.fileNoSuchFile.rawValue, CocoaError.fileReadNoSuchFile.rawValue].contains(e.code) {
            stagingExists = false
        }

        var recovery: URL?
        if stagingExists {
            // Keep this on the same volume as the queue: a rename preserves
            // the only copy and does not require extra free space for it.
            let folder = directory.appending(path: "Recovery", directoryHint: .isDirectory)
                .appending(path: UUID().uuidString, directoryHint: .isDirectory)
            try files.createDirectory(at: folder, withIntermediateDirectories: true,
                                      attributes: [.posixPermissions: 0o700])
            let target = folder.appending(path: WebTransferEngine.filename(job.name) + ".partial")
            try files.moveItem(at: staging, to: target)
            recovery = target
        }
        do {
            if let recovery {
                let target = recovery.deletingLastPathComponent().appending(path: "download.checkpoint")
                try files.moveItem(at: checkpoint, to: target)
            } else {
                try files.removeItem(at: checkpoint)
            }
        } catch let e as NSError where e.domain == NSCocoaErrorDomain &&
            [CocoaError.fileNoSuchFile.rawValue, CocoaError.fileReadNoSuchFile.rawValue].contains(e.code) {}
        return recovery
    }

    private func partial(_ id: UUID) -> URL { directory.appending(path: id.uuidString + ".part") }
    private func metadata(_ id: UUID) -> URL { directory.appending(path: id.uuidString + ".checkpoint") }

    func prioritize(_ job: Job) {
        guard writable, let i = jobs.firstIndex(where: { $0.id == job.id && $0.state == .queued }) else { return }
        let previous = jobs
        let next = jobs.remove(at: i)
        jobs.append(next)
        if !persist() { jobs = previous }
        pump()
    }

    private func pump() {
        guard writable else { return }
        let now = Date()
        for i in jobs.indices.reversed() {
            if runners.count >= maxConcurrent { break }
            let job = jobs[i]
            guard runners[job.id] == nil, job.state == .queued ||
                (job.state == .waiting && (job.retryAfter ?? now) <= now) else { continue }
            launch(i)
        }
    }

    private func releaseSlot(_ id: UUID) {
        runners[id] = nil
        meters[id] = nil
        onActivity?()
        pump()
    }

    private func launch(_ i: Int) {
        let job = jobs[i]
        if let final = job.file, !FileManager.default.fileExists(atPath: partial(job.id).path),
           let total = job.total, (try? WebTransferEngine.size(of: final)) == total, FileManager.default.fileExists(atPath: final.path) {
            jobs[i].written = total
            jobs[i].failure = nil
            jobs[i].diagnosticCode = nil
            jobs[i].restartRequired = false
            jobs[i].state = .done
            persist()
            return
        }
        jobs[i].state = .running
        guard persist() else { jobs[i].state = .queued; return }
        onActivity?()
        let target = partial(job.id)
        let meta = metadata(job.id)
        runners[job.id] = Task.detached(priority: .utility) { [weak self] in
            do {
                let result = try await WebTransferEngine.download(job.url, partial: target, metadata: meta) { [weak self] written, total in
                    await self?.update(job.id, written: written, total: total)
                }
                try Task.checkCancellation()
                await self?.finished(job.id, result)
            } catch {
                await self?.failed(job.id, error, cancelled: Task.isCancelled)
            }
        }
    }

    private func update(_ id: UUID, written: Int64, total: Int64?) {
        guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
        guard jobs[i].state == .running else { return }
        var meter = meters[id] ?? Meter()
        let now = ProcessInfo.processInfo.systemUptime
        if let previous = meter.sample, written >= previous.bytes {
            let dt = now - previous.time
            if dt >= 0.4 {
                let measured = Double(written - previous.bytes) / dt
                meter.speed = Int64(min(1e13, meter.speed > 0 ? 0.55 * Double(meter.speed) + 0.45 * measured : measured))
                meter.sample = (written, now)
                meter.lastProgress = now
            }
        } else { meter.sample = (written, now); meter.speed = 0 }
        meters[id] = meter
        jobs[i].written = written
        jobs[i].total = total
        onActivity?()
    }

    private func finished(_ id: UUID, _ result: WebFinished) {
        defer { releaseSlot(id) }
        guard let i = jobs.firstIndex(where: { $0.id == id }), jobs[i].state == .running, !stopping else { return }
        do {
            let folder = jobs[i].folder
            let base = result.filename as NSString
            let stem = base.deletingPathExtension
            let suffix = base.pathExtension
            var target = folder.appending(path: result.filename)
            var n = 2
            while FileManager.default.fileExists(atPath: target.path) {
                let name = stem + " (\(n))" + (suffix.isEmpty ? "" : "." + suffix)
                target = folder.appending(path: name)
                n += 1
            }
            jobs[i].file = target
            jobs[i].name = target.lastPathComponent
            jobs[i].written = result.count
            jobs[i].total = result.count
            guard persist() else { throw CocoaError(.fileWriteUnknown) }
            try FileManager.default.moveItem(at: partial(id), to: target)
            jobs[i].state = .done
            jobs[i].diagnosticCode = nil
            jobs[i].failure = nil
            persist()
            try? FileManager.default.removeItem(at: metadata(id))
        } catch {
            jobs[i].state = .failed
            jobs[i].failure = "Не удалось сохранить файл в выбранную папку."
            persist()
        }
    }

    static func describe(_ error: Error) -> (String, String?) {
        if let web = error as? WebTransferError {
            switch web {
            case .invalidRedirect: return ("Слишком много перенаправлений или недопустимый адрес. Открой ссылку в Safari.", nil)
            case .htmlPage: return ("Вместо файла получена страница. Открой ссылку в Safari.", nil)
            case .unavailableFile: return ("Не удалось записать файл на диск.", nil)
            case .incomplete: return ("Загрузка прервалась до конца файла.", nil)
            case .http(let code): return ("HTTP \(code)", nil)
            case .cannotResume: return ("Сервер не позволяет продолжить с сохранённого места.", nil)
            default: return ("Некорректный ответ сервера.", nil)
            }
        }
        let e = error as NSError
        let code = "\(e.domain) \(e.code)"
        switch (error as? URLError)?.code {
        case .notConnectedToInternet: return ("Нет подключения к интернету.", code)
        case .timedOut: return ("Сервер не ответил вовремя.", code)
        case .cannotFindHost, .dnsLookupFailed: return ("Не удалось найти сервер.", code)
        case .networkConnectionLost: return ("Соединение прервано.", code)
        case .cannotConnectToHost: return ("Не удалось подключиться к серверу.", code)
        default: return ("Ошибка загрузки", code)
        }
    }

    private func failed(_ id: UUID, _ error: Error, cancelled: Bool) {
        defer { releaseSlot(id) }
        guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
        jobs[i].written = (try? WebTransferEngine.size(of: partial(id))) ?? jobs[i].written
        if stopping || cancelled || jobs[i].state == .paused {
            if jobs[i].state != .paused { jobs[i].state = .queued }
        } else {
            let transport = (error as? URLError)?.code
            let temporary = transport.map { [.notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotConnectToHost, .dnsLookupFailed, .cannotFindHost].contains($0) } == true || (error as? WebTransferError) == .incomplete
            let gatewayFailure: Bool
            switch error as? WebTransferError {
            case .http(502), .http(504): gatewayFailure = true
            default: gatewayFailure = false
            }
            if (temporary && jobs[i].failures < 10) || (gatewayFailure && jobs[i].failures < 3) {
                jobs[i].failures += 1
                jobs[i].state = .waiting
                jobs[i].retryAfter = Date().addingTimeInterval(min(45, pow(2, Double(jobs[i].failures - 1))))
            } else {
                jobs[i].state = .failed
                jobs[i].restartRequired = (error as? WebTransferError) == .cannotResume
                if jobs[i].restartRequired {
                    jobs[i].failure = "Сервер не позволяет продолжить с сохранённого места."
                } else if case let .http(code)? = error as? WebTransferError {
                    jobs[i].failure = "HTTP \(code)"
                } else {
                    let detail = Self.describe(error)
                    jobs[i].failure = detail.0
                    jobs[i].diagnosticCode = detail.1
                }
            }
        }
        persist()
    }
}
