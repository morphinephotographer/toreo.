import Foundation
import Darwin

@main enum WebBenchmark {
    static func main() async throws {
        let args = CommandLine.arguments
        let file = URL(fileURLWithPath: args[2])
        let meta = file.appendingPathExtension("json")
        let start = ProcessInfo.processInfo.systemUptime
        let cpu = clock()
        let result = try await WebTransferEngine.download(URL(string: args[1])!, partial: file, metadata: meta) { _,_ in }
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        let used = Double(clock() - cpu) / Double(CLOCKS_PER_SEC)
        var stats = rusage()
        getrusage(RUSAGE_SELF, &stats)
        print(String(format:"%.3f s  %.1f MiB/s  %.3f CPU-s  %.1f MiB RSS", elapsed, Double(result.count)/1048576/elapsed, used, Double(stats.ru_maxrss)/1048576))
    }
}
