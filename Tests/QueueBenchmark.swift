import Foundation

@main enum QueueBenchmark {
    @MainActor static func main() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        for count in [25, 100, 250] {
            for run in 1...3 {
                let queue = WebDownloads(directory: root, resolveInbox: { throw CocoaError(.fileNoSuchFile) })
                queue.start { root.path }
                queue.jobs = (0..<count).map { i in
                    WebDownloads.Job(id: UUID(), url: URL(string: "https://example.invalid/\(i)")!,
                                     folder: root, name: "sample-\(i).zip")
                }
                let start = ProcessInfo.processInfo.systemUptime
                queue.setAllPaused(true)
                let ms = (ProcessInfo.processInfo.systemUptime - start) * 1000
                let saved = try JSONDecoder().decode([WebDownloads.Job].self, from: Data(contentsOf: root.appending(path: "jobs.json")))
                precondition(saved.count == count && saved.allSatisfy { $0.state == .paused })
                print("\(count),\(run),\(String(format: "%.3f", ms))")
                await queue.stop()?.value
            }
        }
    }
}
