import Foundation
import CryptoKit

@main enum WebTransferChecks {
    @MainActor static func main() async throws {
        precondition(WebDownloads.describe(URLError(.timedOut)).1?.contains("-1001") == true)
        precondition(WebDownloads.describe(WebTransferError.htmlPage).0.contains("Safari"))
        let base = ProcessInfo.processInfo.arguments[1]
        let temp = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: temp) }
        try await RecoveryChecks.run(temp)
        try await RecoveryChecks.checkGateway(base, root: temp)
        try await RecoveryChecks.checkResponses(base, root: temp)
        let expected = Data((0..<(256 * 16384)).map { UInt8(truncatingIfNeeded: $0) })
        func run(_ route: String) async throws {
            let address = URL(string: base + "/" + route)!
            let partial = temp.appending(path: route + ".part")
            let meta = temp.appending(path: route + ".meta")
            if route == "login" {
                do {
                    _ = try await WebTransferEngine.download(address, partial: partial, metadata: meta) { _,_ in }
                    fatalError("HTML login response should not be saved as a file")
                } catch WebTransferError.htmlPage { }
                precondition(!FileManager.default.fileExists(atPath: partial.path))
                print("PASS reject HTML login")
                return
            }
            do {
                _ = try await WebTransferEngine.download(address, partial: partial, metadata: meta) { _,_ in }
                fatalError("First request must be interrupted")
            } catch {
                let count = try WebTransferEngine.size(of: partial)
                precondition(count > 0 && count < expected.count)
            }
            let preserved = try Data(contentsOf: partial)
            if ["demo.zip", "capped.zip", "redirect"].contains(route) {
                let result = try await WebTransferEngine.download(address, partial: partial, metadata: meta) {_,_ in}
                let actual = try Data(contentsOf: partial)
                precondition(result.filename == "demo.zip" && result.count == expected.count)
                precondition(SHA256.hash(data: actual) == SHA256.hash(data: expected))
                let replay = try await WebTransferEngine.download(address, partial: partial, metadata: meta) {_,_ in}
                precondition(replay.count == result.count)
                print("PASS \(route) resumes at \(preserved.count) bytes, SHA256 matches; completed checkpoint reusable")
            } else {
                do {
                    _ = try await WebTransferEngine.download(address, partial: partial, metadata: meta) { _,_ in }
                    fatalError("Incompatible response must not overwrite the partial")
                } catch WebTransferError.cannotResume { }
                let after = try Data(contentsOf: partial)
                precondition(after == preserved)
                print("PASS rejected \(route), partial unchanged")
            }
        }
        try await run("redirect")
        let loopFile = temp.appending(path: "loop.part")
        do {
            _ = try await WebTransferEngine.download(URL(string: base + "/loop")!, partial: loopFile,
                metadata: temp.appending(path: "loop.json")) { _, _ in }
            fatalError("Redirect loop accepted")
        } catch WebTransferError.invalidRedirect {}
        precondition(!FileManager.default.fileExists(atPath: loopFile.path))
        print("PASS redirect loop stops without creating a partial")
        let pausedURL = URL(string: base + "/pause.zip")!
        let bytesFile = temp.appending(path: "pause.part")
        let infoFile = temp.appending(path: "pause.json")
        let slow = Task {
            try await WebTransferEngine.download(pausedURL, partial: bytesFile, metadata: infoFile) { _,_ in }
        }
        for _ in 0..<100 {
            if try WebTransferEngine.size(of: bytesFile) >= 524288 { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        slow.cancel()
        do { _ = try await slow.value; fatalError("Cancellation was ignored") } catch is CancellationError {}
        let saved = try WebTransferEngine.size(of: bytesFile)
        precondition(saved >= 524288 && saved < Int64(expected.count))
        _ = try await WebTransferEngine.download(pausedURL, partial: bytesFile, metadata: infoFile) { _,_ in }
        let resumed = try Data(contentsOf: bytesFile)
        precondition(resumed == expected)
        print("PASS cancellation closes the writer before immediate resume at \(saved) bytes")
        for route in ["demo.zip","capped.zip","bad-range.zip","changed.zip","no-range.zip","weak.zip","omit-tag.zip","changed-no-tag.zip","login"] { try await run(route) }
        precondition(SafariHandoff(id: UUID().uuidString, rawURL:"file:///tmp/test") == nil)
        precondition(SafariHandoff(id: UUID().uuidString, rawURL:"https://user:pass@example.org/x") == nil)
        precondition(WebTransferEngine.filename("../bad/file") == "Safari download")
        print("PASS validates URL and filename")
        let inbox = temp.appending(path: "inbox")
        let dest = temp.appending(path: "dest")
        let state = temp.appending(path: "state")
        for directory in [inbox, dest] { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        let existing = dest.appending(path: "demo.zip")
        try Data("keep me".utf8).write(to: existing)
        let queue = WebDownloads(directory: state, resolveInbox: { inbox })
        let job = SafariHandoff(id: UUID().uuidString, rawURL: base + "/queued.zip")!
        // Simulate a process stopping after claiming the handoff, before committing the queue entry.
        let claimed = inbox.appending(path: job.id.uuidString + ".working")
        try JSONEncoder().encode(job).write(to: claimed)
        queue.start { dest.path }
        for _ in 0..<100 {
            if queue.jobs.first?.state == .done { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        precondition(queue.jobs.count == 1 && queue.jobs[0].state == .done)
        precondition(queue.jobs[0].file?.lastPathComponent == "demo (2).zip")
        let original = try Data(contentsOf: existing)
        precondition(original == Data("keep me".utf8))
        await queue.stop()?.value
        let newQueue = WebDownloads(directory: state, resolveInbox: { inbox })
        let duplicate = inbox.appending(path: job.id.uuidString + ".json")
        try JSONEncoder().encode(job).write(to: duplicate)
        newQueue.start { dest.path }
        for _ in 0..<50 {
            if !FileManager.default.fileExists(atPath: duplicate.path) { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        precondition(!FileManager.default.fileExists(atPath: duplicate.path))
        precondition(newQueue.jobs.count == 1 && newQueue.jobs[0].state == .done)
        let savedFile = newQueue.jobs[0].file!
        let doneID = newQueue.jobs[0].id
        let paused = WebDownloads.Job(id: UUID(), url: job.url, folder: dest, name: "pause", state: .paused)
        let failed = WebDownloads.Job(id: UUID(), url: job.url, folder: dest, name: "failed", state: .failed)
        let partialJob = WebDownloads.Job(id: UUID(), url: job.url, folder: dest, name: "part", state: .failed)
        let partFile = state.appending(path: partialJob.id.uuidString + ".part")
        try Data([1,2]).write(to: partFile)
        newQueue.jobs += [paused, failed, partialJob]
        newQueue.clearHistory([doneID, paused.id, failed.id, partialJob.id])
        precondition(newQueue.jobs.map(\.id) == [paused.id, partialJob.id])
        precondition(FileManager.default.fileExists(atPath: savedFile.path))
        let remaining = try Data(contentsOf: partFile)
        precondition(remaining == Data([1,2]))
        print("PASS history cleanup preserves files, paused jobs and partial bytes")
        await newQueue.stop()?.value
        print("PASS queue restart, duplicate handoff and existing-file protection")
        let queueIndex = state.appending(path: "jobs.json")
        let validSnapshot = try Data(contentsOf: queueIndex)
        let dormant = WebDownloads(directory: state, resolveInbox: { inbox })
        dormant.setAllPaused(false)
        let dormantSnapshot = try Data(contentsOf: queueIndex)
        precondition(dormantSnapshot == validSnapshot)
        let malformed = Data("malformed queue, do not discard".utf8)
        try malformed.write(to: queueIndex)
        let failedLoad = WebDownloads(directory: state, resolveInbox: { inbox })
        failedLoad.start { dest.path }
        precondition(failedLoad.error != nil)
        failedLoad.setAllPaused(false)
        let unchanged = try Data(contentsOf: queueIndex)
        precondition(unchanged == malformed)
        try validSnapshot.write(to: queueIndex)
        let owner = WebDownloads(directory: state, resolveInbox: { inbox })
        owner.start { dest.path }
        let contender = WebDownloads(directory: state, resolveInbox: { inbox })
        contender.start { dest.path }
        precondition(contender.error != nil)
        contender.setAllPaused(false)
        await contender.stop()?.value
        let lockedSnapshot = try Data(contentsOf: queueIndex)
        precondition(lockedSnapshot == validSnapshot)
        await owner.stop()?.value
        contender.start { dest.path }
        precondition(contender.jobs.map(\.id) == [paused.id, partialJob.id])
        await contender.stop()?.value
        print("PASS unstarted/corrupt queue stays intact; second writer cannot take the storage lock")

        let offline = URL(string: "http://127.0.0.1:1/offline.zip")!
        let recoveredPart = temp.appending(path: "already-complete.part")
        let recoveredMeta = temp.appending(path: "already-complete.checkpoint")
        try expected.write(to: recoveredPart)
        let checkpoint = WebCheckpoint(validator: "\"strong\"", effectiveURL: offline, expected: Int64(expected.count),
                                       suggestedName: "original.zip")
        try JSONEncoder().encode(checkpoint).write(to: recoveredMeta)
        let recovered = try await WebTransferEngine.download(offline, partial: recoveredPart, metadata: recoveredMeta) { _,_ in }
        precondition(recovered.filename == "original.zip" && recovered.count == expected.count)
        print("PASS exact-size staged file recovers after interruption before final checkpoint, offline")

        let needsSave = WebDownloads(directory: state, resolveInbox: { inbox })
        let newJob = SafariHandoff(id: UUID().uuidString, rawURL: base + "/needs-save.zip")!
        let entry = inbox.appending(path: newJob.id.uuidString + ".json")
        try JSONEncoder().encode(newJob).write(to: entry)
        needsSave.start { temp.appending(path: "unavailable-folder").path }
        for _ in 0..<100 {
            if needsSave.jobs.first?.state == .failed { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        guard let failed = needsSave.jobs.first, failed.id == newJob.id, failed.state == .failed else {
            fatalError("Moving into a missing folder must keep a recoverable failed job")
        }
        needsSave.forget(failed)
        needsSave.resume(failed, startOver: true)
        precondition(needsSave.hasCompleteStagedFile(failed.id) && needsSave.jobs.first?.state == .failed)
        needsSave.resume(failed, destination: dest)
        for _ in 0..<100 {
            if needsSave.jobs.first?.state == .done { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        guard let resaved = needsSave.jobs.first?.file, needsSave.jobs.first?.state == .done else {
            fatalError("Could not save the retained complete file to another folder")
        }
        let resavedBytes = try Data(contentsOf: resaved)
        precondition(resavedBytes == expected)
        await needsSave.stop()?.value
        print("PASS completed file retained after save failure; saved to another folder without redownloading")

        // Re-create the persisted shape left by build 14 when a 416 had set
        // restartRequired even though all bytes had already been written.
        let legacy = temp.appending(path: "legacy")
        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
        let legacyID = UUID()
        let knownID = UUID()
        let unknownID = UUID()
        let restartID = UUID()
        func failedJob(_ id: UUID, name: String, knownSize: Bool) -> WebDownloads.Job {
            var job = WebDownloads.Job(id: id, url: offline, folder: dest, name: name)
            job.state = .failed
            job.restartRequired = true
            job.written = Int64(expected.count)
            job.total = knownSize ? Int64(expected.count) : nil
            return job
        }
        let legacyRecord = failedJob(legacyID, name: "legacy.zip", knownSize: true)
        let brokenRecord = failedJob(knownID, name: "broken.zip", knownSize: true)
        let unknownRecord = failedJob(unknownID, name: "unknown.zip", knownSize: false)
        let retryRecord = failedJob(restartID, name: "restart.zip", knownSize: false)
        for id in [legacyID, knownID, unknownID, restartID] {
            try expected.write(to: legacy.appending(path: id.uuidString + ".part"))
        }
        try JSONEncoder().encode([legacyRecord, brokenRecord, unknownRecord, retryRecord]).write(to: legacy.appending(path: "jobs.json"))
        try JSONEncoder().encode(WebCheckpoint(validator: "\"strong\"", effectiveURL: offline, expected: Int64(expected.count), suggestedName: "legacy.zip"))
            .write(to: legacy.appending(path: legacyID.uuidString + ".checkpoint"))
        try Data("corrupt".utf8).write(to: legacy.appending(path: knownID.uuidString + ".checkpoint"))
        let migration = WebDownloads(directory: legacy, resolveInbox: { inbox })
        migration.start { dest.path }
        migration.resume(legacyRecord, destination: dest)
        for _ in 0..<100 {
            if migration.jobs.first(where: { $0.id == legacyID })?.state == .done { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        let legacyJob = migration.jobs.first(where: { $0.id == legacyID })
        precondition(legacyJob?.state == .done && legacyJob?.restartRequired == false)
        let legacyBytes = try Data(contentsOf: dest.appending(path: "legacy.zip"))
        precondition(legacyBytes == expected)
        print("PASS build-14 fully staged job saves offline despite the obsolete restartRequired flag")
        for item in [brokenRecord, unknownRecord] {
            guard let recovered = migration.forget(item) else { fatalError("Clearing a row must preserve unverified staged bytes") }
            let archived = try Data(contentsOf: recovered)
            precondition(recovered.pathExtension == "partial" && archived == expected)
            precondition(!migration.jobs.contains(where: { $0.id == item.id }))
        }
        migration.resume(retryRecord, startOver: true)
        let archiveRoot = legacy.appending(path: "Recovery")
        let files = FileManager.default.enumerator(at: archiveRoot, includingPropertiesForKeys: nil)!
        let archive = files.compactMap { $0 as? URL }.first { $0.lastPathComponent == "restart.zip.partial" }
        guard let archive else { fatalError("Restart must archive the old bytes even without metadata") }
        let restartBytes = try Data(contentsOf: archive)
        precondition(restartBytes == expected)
        await migration.stop()?.value
        func resolved(_ text: String) -> String {
            FileShare.target(WebDownloads.directLink(text)!).absoluteString
        }
        let drive = "https://drive.google.com/"
        let shared = drive + "file/d/abc1_-2/view?usp=sharing&resourcekey=key-1"
        let target = drive + "uc?export=download&id=abc1_-2&resourcekey=key-1"
        precondition(resolved(shared) == target && resolved(target) == target)
        precondition(resolved(drive + "open?id=abc1_-2&resourcekey=key-1") == target)
        print("PASS Drive sharing formats preserve resource keys and resolve once")
        let dropbox = "https://www.dropbox.com/scl/fi/id/photo%20one.raf?"
        let shareOriginal = dropbox + "dl=0&rlkey=a%2Bb%3D&raw=1&st=token"
        let file = dropbox + "rlkey=a%2Bb%3D&st=token&dl=1"
        precondition(resolved(shareOriginal) == file && resolved(file) == file)
        precondition(resolved("https://dropbox.com/s/key/name") == "https://dropbox.com/s/key/name?dl=1")
        print("PASS Dropbox legacy and current links preserve encoded keys and filenames")
        for raw in [drive + "open?id=a&id=b",drive + "file/d/id/view?resourcekey=x&resourcekey=y",
                    "https://drive.google.com.example.org/file/d/id/view","https://dropbox.com.example.org/s/k/file",
                    "https://example.org/file?sig=x%2By&dl=0","https://drive.google.com:8443/file/d/id/view"] {
            precondition(resolved(raw) == raw)
        }
        print("PASS unrelated hosts, ambiguous IDs, custom ports and signed URLs unchanged")
        let sample = WebDownloads.Job(id: UUID(), url: URL(string: file)!, sourceURL: URL(string: shareOriginal), folder: dest, name: "test")
        let restored = try JSONDecoder().decode(WebDownloads.Job.self, from: JSONEncoder().encode(sample))
        precondition(restored.browserURL.absoluteString == shareOriginal && restored.url.absoluteString == file)
        print("PASS browser fallback keeps the original link after queue restoration")
        let manual = WebDownloads(directory: temp.appending(path: "manual"), resolveInbox: { throw CocoaError(.fileNoSuchFile) })
        manual.start { dest.path }
        for folder in [drive + "drive/u/0/folders/id", "https://www.dropbox.com/scl/fo/key/share", "https://dropbox.com/sh/id/key"] {
            precondition(!manual.enqueueDirect(URL(string: folder)!, folder: dest.path))
        }
        precondition(manual.jobs.isEmpty)
        print("PASS cloud folders never enter the manual queue")
        let direct = WebDownloads.directLink("  " + base + "/get?token=a%2Bb&n=1#part  ")!
        precondition(direct.absoluteString == base + "/get?token=a%2Bb&n=1")
        for bad in ["search", "file:///tmp/test", "https://a.test https://b.test", "https://u:p@a.test", "https://a.test/?q=https://b.test"] {
            precondition(WebDownloads.directLink(bad) == nil)
        }
        precondition(manual.enqueueDirect(direct, folder: dest.path))
        precondition(manual.enqueueDirect(direct, folder: dest.path))
        precondition(manual.jobs.count == 1)
        for _ in 0..<100 where manual.jobs.first?.state != .done {
            try await Task.sleep(for: .milliseconds(100))
        }
        guard let result = manual.jobs.first?.file else { fatalError("No manual download") }
        let downloaded = try Data(contentsOf: result)
        precondition(downloaded == expected)
        await manual.stop()?.value
        let multiRoot = temp.appending(path: "multi")
        let multi = WebDownloads(directory: multiRoot, resolveInbox: { throw CocoaError(.fileNoSuchFile) })
        multi.start { dest.path }
        for number in 1...5 {
            precondition(multi.enqueueDirect(URL(string: base + "/pause.zip?id=\(number)")!, folder: dest.path))
        }
        precondition(multi.jobs.filter { $0.state == .running }.count == 3)
        precondition(multi.jobs.filter { $0.state == .queued }.count == 2)
        let promoted = multi.jobs[0]
        multi.prioritize(promoted)
        for _ in 0..<100 {
            if multi.jobs.filter({ $0.written > 0 }).count == 3 { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        precondition(multi.jobs.filter { $0.written > 0 }.count == 3)
        let pausedJob = multi.jobs.first { $0.state == .running }!
        multi.pause(pausedJob)
        for _ in 0..<100 {
            if multi.jobs.contains(where: { $0.id == promoted.id && $0.state == .running }) { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        precondition(multi.jobs.contains { $0.id == promoted.id && $0.state == .running })
        multi.setAllPaused(true)
        await multi.stop()?.value
        let resumedQueue = WebDownloads(directory: multiRoot, resolveInbox: { throw CocoaError(.fileNoSuchFile) })
        resumedQueue.start { dest.path }
        precondition(resumedQueue.jobs.count == 5 && resumedQueue.jobs.allSatisfy { $0.state == .paused })
        resumedQueue.setAllPaused(false)
        for _ in 0..<220 {
            precondition(resumedQueue.jobs.filter { $0.state == .running }.count <= 3)
            if resumedQueue.jobs.allSatisfy({ $0.state == .done }) { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        let outputs = resumedQueue.jobs.compactMap(\.file)
        precondition(Set(outputs).count == 5 && resumedQueue.jobs.allSatisfy { $0.state == .done })
        for file in outputs {
            let content = try Data(contentsOf: file)
            precondition(content == expected)
        }
        await resumedQueue.stop()?.value
        print("PASS three concurrent streams, promotion, pause all, restart, five unique verified files")
        print("PASS manual link without Safari, query, duplicate, extensionless file and byte equality")
        print("PASS corrupt, missing and unknown-length checkpoints retain all bytes when cleared or restarted")
    }
}
