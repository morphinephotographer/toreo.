import Foundation

enum RecoveryChecks {
    static func checkResponses(_ base: String, root: URL) async throws {
        let errors: [String: WebTransferError] = [
            "not-found": .http(404), "unrequested-range": .invalidResponse,
            "no-content": .invalidResponse, "xhtml": .htmlPage
        ]
        for route in errors.keys.sorted() {
            let part = root.appending(path: route + ".part")
            let meta = root.appending(path: route + ".meta")
            do {
                _ = try await WebTransferEngine.download(URL(string: base + "/" + route)!, partial: part, metadata: meta) { _,_ in }
                fatalError("Unexpected success: \(route)")
            } catch let error as WebTransferError {
                precondition(error == errors[route])
            }
            precondition(!FileManager.default.fileExists(atPath: part.path) && !FileManager.default.fileExists(atPath: meta.path))
            print("PASS \(route) rejected without creating a partial or checkpoint")
        }
        for route in ["empty", "no-size"] {
            let part = root.appending(path: route + ".part")
            let meta = root.appending(path: route + ".meta")
            let result = try await WebTransferEngine.download(URL(string: base + "/" + route)!, partial: part, metadata: meta) { _,_ in }
            let bytes = try Data(contentsOf: part)
            precondition(bytes == (route == "empty" ? Data() : Data("fixture".utf8)))
            let record = try JSONDecoder().decode(WebCheckpoint.self, from: Data(contentsOf: meta))
            precondition(record.expected == result.count && result.count == bytes.count)
            print("PASS \(route) saved with accurate length and completed checkpoint")
        }
    }

    @MainActor static func checkGateway(_ base: String, root: URL) async throws {
        let dir = root.appending(path: "gateway")
        let queue = WebDownloads(directory: dir, resolveInbox: { throw CocoaError(.fileNoSuchFile) })
        let dest = root.appending(path: "gateway-output")
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
        queue.start { dest.path }
        for path in ["retry-502", "retry-504", "denied-403"] {
            precondition(queue.enqueueDirect(URL(string: base + "/" + path)!, folder: dest.path))
        }
        for _ in 0..<200 where queue.jobs.contains(where: { ![.done, .failed].contains($0.state) }) {
            try await Task.sleep(for: .milliseconds(50))
        }
        for job in queue.jobs {
            if job.url.lastPathComponent == "denied-403" {
                precondition(job.state == .failed && job.failures == 0 && job.file == nil && job.failure == "HTTP 403")
                print("PASS access denial stops without retry or output")
            } else {
                precondition(job.state == .done && job.failures == 1)
                let data = try Data(contentsOf: job.file!)
                precondition(data.count == 4194304 && data.prefix(256) == Data(0...255))
                print("PASS \(job.url.lastPathComponent) automatically retries and saves the file")
            }
        }
        precondition(Set(queue.jobs.compactMap(\.file)).count == 2)
        await queue.stop()?.value
        print("PASS concurrent gateway retries retain both identically named downloads")
    }

    @MainActor static func run(_ root: URL) async throws {
        precondition((try? SafariHandoff.inbox()) == nil)
        print("PASS standalone build skips the Safari App Group")
        let fm = FileManager.default
        let state = root.appending(path: "queue-recovery")
        try fm.createDirectory(at: state, withIntermediateDirectories: true)
        let index = state.appending(path: "jobs.json")
        let offline = URL(string: "http://127.0.0.1:1/example")!
        func makeQueue() -> WebDownloads {
            WebDownloads(directory: state, resolveInbox: { throw CocoaError(.fileNoSuchFile) })
        }
        let item = WebDownloads.Job(id: UUID(), url: offline, folder: root, name: "saved", state: .paused)
        var bad = item
        bad.written = -1
        for list in [[item, item], [bad]] {
            let bytes = try JSONEncoder().encode(list)
            try bytes.write(to: index)
            let session = makeQueue()
            session.start { root.path }
            precondition(session.error != nil && session.jobs.isEmpty)
            await session.stop()?.value
            let unchanged = try Data(contentsOf: index)
            precondition(unchanged == bytes)
        }
        print("PASS duplicate IDs and invalid byte counts leave queue intact")

        var batch = (0..<250).map { n in
            WebDownloads.Job(id: UUID(), url: offline, folder: root, name: "job-\(n)", state: n.isMultiple(of: 3) ? .waiting : .queued)
        }
        batch[0].state = .done
        batch[1].state = .failed
        try JSONEncoder().encode(batch).write(to: index)
        let session = makeQueue()
        session.start { root.path }
        // A directory cannot be replaced with the queue JSON.
        try fm.removeItem(at: index)
        try fm.createDirectory(at: index, withIntermediateDirectories: false)
        session.setAllPaused(true)
        precondition(session.error != nil && session.jobs.dropFirst(2).allSatisfy { $0.state == .queued })
        try fm.removeItem(at: index)
        print("PASS failed batch write rolls back the in-memory pause")
        session.setAllPaused(true)
        let saved = try JSONDecoder().decode([WebDownloads.Job].self, from: Data(contentsOf: index))
        precondition(saved.map(\.id) == batch.map(\.id))
        precondition(saved[0].state == .done && saved[1].state == .failed && saved.dropFirst(2).allSatisfy { $0.state == .paused })
        await session.stop()?.value
        let restored = makeQueue()
        restored.start { root.path }
        precondition(restored.jobs.map(\.state) == saved.map(\.state))
        await restored.stop()?.value
        print("PASS 250 mixed jobs retain order and state after batch pause and relaunch")

        let bytes = Data("complete".utf8)
        let output = root.appending(path: "published.bin")
        try bytes.write(to: output)
        var publishing = item
        publishing.file = output
        publishing.total = Int64(bytes.count)
        publishing.state = .running
        publishing.failure = "old error"
        try JSONEncoder().encode([publishing]).write(to: index)
        let recovered = makeQueue()
        recovered.start { root.path }
        for _ in 0..<100 where recovered.jobs.first?.state != .done { try await Task.sleep(for: .milliseconds(10)) }
        precondition(recovered.jobs.first?.state == .done && recovered.jobs.first?.written == Int64(bytes.count) && recovered.jobs.first?.failure == nil)
        await recovered.stop()?.value
        print("PASS crash after final move restores size and clears stale error offline")

        let part = state.appending(path: "cached.part")
        let meta = state.appending(path: "cached.checkpoint")
        try bytes.write(to: part)
        let checkpoint = WebCheckpoint(effectiveURL: offline, expected: Int64(bytes.count), finishedName: "../bad/name.zip")
        try JSONEncoder().encode(checkpoint).write(to: meta)
        let result = try await WebTransferEngine.download(offline, partial: part, metadata: meta) { _,_ in }
        precondition(result.filename == "Safari download")
        print("PASS offline recovery applies the same safe filename rules")
        for ext in ["raf", "zip", "mov", "tiff"] {
            let raw = String(repeating: "📷Знімок", count: 300) + "." + ext
            let shortened = WebTransferEngine.filename(raw)
            precondition(shortened.utf8.count <= 190 && shortened.hasSuffix("." + ext))
            precondition(WebTransferEngine.filename(shortened) == shortened)
        }
        print("PASS long Unicode filenames retain the extension and fit the byte budget")
    }
}
