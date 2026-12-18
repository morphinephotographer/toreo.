import Foundation
import AVFoundation

@main enum MediaChecks {
  @MainActor static func main() async throws {
    let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    let url = URL(string: CommandLine.arguments[2])!
    for (site, sample) in [
      ("Coub", "coub.com/view/abc123"), ("Kick", "kick.com/demo/clips/clip_abc"),
      ("Mixcloud", "www.mixcloud.com/dj/mix-1/"), ("Rumble", "rumble.com/v123-test.html"),
      ("BitChute", "www.bitchute.com/video/Abc123/")
    ] {
      let link = MediaLink("https://" + sample)
      precondition(link?.site == site && link?.canSuggest == true)
    }
    for page in ["kick.com/demo/videos", "www.mixcloud.com/dj/uploads/", "coub.com/explore", "rumble.com/videos", "www.bitchute.com/channel/abc"] {
      precondition(MediaLink("https://" + page) == nil)
    }
    print("PASS five additional media sites and rejection of collection pages")
    let good = "https://youtu.be/ABCDEFGHIJK?list=test"
    let canonical = "https://www.youtube.com/watch?v=ABCDEFGHIJK"
    precondition(MediaLink(good)?.url.absoluteString == canonical)
    precondition(MediaLink.fromPasted("") == nil)
    precondition(MediaLink.fromPasted(canonical + canonical)?.url.absoluteString == canonical)
    precondition(MediaLink.fromPasted(canonical + "https://youtu.be/ABCDEFGHIJK") == nil)
    for bad in [
      "hello " + good, good + "\n" + good, "--exec " + good, "https://youtube.com/playlist?list=x",
      "https://youtube.com/", "https://youtube.com/watch?v=a&v=b", "https://youtube.com/@user",
      "https://vimeo.com/channels/test", "https://soundcloud.com/user/sets",
      "https://example.org/file.mp4",
    ] {
      precondition(MediaLink(bad) == nil, bad)
    }
    for host in [
      "youtube.com.evil.org", "evilyoutube.com", "youtube.com@evil.org", "evil@youtube.com",
      "youtube.com:443", "youtube.com.", "youtu%62e.com", "yоutube.com", "evil.youtube.com",
      "youtube.com\\@evil.org",
    ] {
      precondition(MediaLink("https://\(host)/watch?v=ABCDEFGHIJK") == nil, host)
    }
    precondition(MediaLink("https://www.instagram.com/p/abc/")?.canSuggest == false)
    precondition(MediaLink("https://www.instagram.com/reel/abc/")?.canSuggest == true)
    precondition(MediaLink("https://x.com/name/status/12345")?.canSuggest == false)
    var capture = MediaCapture()
    var reads = 0
    func poll(_ n: Int, _ input: String, enabled: Bool = true, paused: Bool = false) -> MediaLink? {
      capture.poll(
        enabled: enabled, sites: ["YouTube"], copyBar: paused,
        count: {
          reads += 1
          return n
        }, read: { input })
    }
    precondition(poll(1, good, enabled: false) == nil && reads == 0)
    precondition(poll(2, good, paused: true) == nil && reads == 0)
    precondition(poll(3, good) == nil && poll(3, good) == nil)
    precondition(
      MediaLink("https://vimeo.com/123") != nil && poll(4, "https://vimeo.com/123") == nil)
    precondition(poll(5, good) != nil && poll(6, canonical) == nil)
    precondition(poll(7, good, paused: true) == nil && poll(8, good) == nil)
    precondition(MediaLink.fromPasted(good + "https://youtu.be/ZYXWVUTSRQP") == nil)
    precondition(MediaLink.fromPasted(good + good)?.url.absoluteString == canonical)
    precondition(poll(9, good) != nil && poll(10, "text") == nil && poll(11, good) != nil)
    do {
      _ = try MediaDownloadEngine.tools(at: folder)
      fatalError()
    } catch MediaFailure.missing {}
    print("PASS URL, allowlist, duplicate, CopyBar, disabled and missing tools")
    func attempt() -> URL {
      folder.appending(path: "Attempt-" + UUID().uuidString, directoryHint: .isDirectory)
    }
    let first = try await MediaDownloadEngine.fixture(url, into: attempt())
    let bytes = try Data(contentsOf: first)
    let original = try Data(contentsOf: folder.appending(path: "sample.mp4"))
    precondition(bytes == original)
    let next = try await MediaDownloadEngine.fixture(url, into: attempt())
    let preserved = try Data(contentsOf: first)
    precondition(first != next && preserved == original)
    let audio = try await MediaDownloadEngine.fixture(url, into: attempt(), audio: true)
    precondition(audio.pathExtension == "m4a")
    print("PASS video byte equality, collision, audio and ffprobe")

    let sourceWithOtherCodecs = url.deletingLastPathComponent().appending(path: "other-codecs.webm")
    let compatible = try await MediaDownloadEngine.fixture(sourceWithOtherCodecs, into: attempt())
    precondition(compatible.pathExtension == "mp4")
    let playable = try await AVURLAsset(url: compatible).load(.isPlayable)
    precondition(playable)
    let tools = try MediaDownloadEngine.tools(at: MediaDownloadEngine.engines)
    let probe = try await ProcessRunner.run(tools.probe, [
      "-v", "error", "-show_entries", "stream=codec_name", "-of", "csv=p=0", compatible.path,
    ])
    let codecs = Set(String(decoding: probe.data, as: UTF8.self).split(whereSeparator: \.isNewline))
    precondition(codecs == ["h264", "aac"])
    print("PASS downloaded VP9/Opus is converted to H.264/AAC MP4 and marked playable by AVFoundation")
    let partial = folder.appending(path: "preserve.part")
    try bytes.write(to: partial)
    let task = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      return try MediaDownloadEngine.publish(partial, into: folder)
    }
    do {
      _ = try await task.value
      fatalError()
    } catch is CancellationError {}
    let restored = try Data(contentsOf: partial)
    precondition(restored == original)
    let failed = attempt()
    do {
      _ = try await MediaDownloadEngine.fixture(
        url.deletingLastPathComponent().appending(path: "broken.mp4"), into: failed)
      fatalError()
    } catch { precondition(FileManager.default.fileExists(atPath: failed.path)) }
    let damaged = try FileManager.default.contentsOfDirectory(at: failed, includingPropertiesForKeys: nil)
    precondition(damaged.contains { $0.pathExtension == "mp4" })
    print("PASS cancellation before publish and retained invalid media")
    let interrupted = attempt()
    let slow = url.deletingLastPathComponent().appending(path: "slow.mp4")
    let gate = MediaPauseGate()
    let running = Task { try await MediaPauseGate.$current.withValue(gate) {
      try await MediaDownloadEngine.fixture(slow, into: interrupted)
    }}
    func partialSize() throws -> Int {
      let files = try FileManager.default.contentsOfDirectory(at: interrupted, includingPropertiesForKeys: [.fileSizeKey])
      guard let file = files.first(where: { $0.pathExtension == "part" }) else { return 0 }
      return try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
    }
    for _ in 0..<300 {
      if (try? partialSize()) ?? 0 > 0 { break }
      try await Task.sleep(for: .milliseconds(100))
    }
    precondition(gate.set(true))
    try await Task.sleep(for: .milliseconds(200))
    let stopped = try partialSize()
    try await Task.sleep(for: .milliseconds(700))
    let still = try partialSize()
    precondition(stopped > 0 && still == stopped)
    precondition(gate.set(false))
    for _ in 0..<35 {
      if try partialSize() > stopped { break }
      try await Task.sleep(for: .milliseconds(100))
    }
    let before = try partialSize()
    precondition(before > stopped && gate.set(true))
    print("PASS media paused at \(stopped) and resumed to \(before)")
    running.cancel()
    do { _ = try await running.value; fatalError() } catch is CancellationError {}
    let after = try partialSize()
    precondition(before > 0 && after >= before)
    print("PASS live cancellation retained \(after) bytes")

    let suite = "ToreoMediaChecks." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let history = MediaSession(defaults: defaults)
    let link = MediaLink(canonical)!
    precondition(history.transfers.isEmpty && !history.enabled)
    for audioOnly in [false, true] {
      let started = history.start(link, folder: folder.path, audio: audioOnly) { _, workspace, type, _ in
        try await MediaDownloadEngine.fixture(url, into: workspace, audio: type)
      }
      precondition(started && history.transfers.first?.phase == .running)
      precondition(!history.start(link, folder: folder.path, audio: audioOnly))
      _ = await history.job?.result
      for _ in 0..<100 where history.job != nil {
        try await Task.sleep(for: .milliseconds(10))
      }
      precondition(history.job == nil && history.transfers.first?.phase == .done)
    }
    let reloaded = MediaSession(defaults: defaults)
    precondition(reloaded.transfers.count == 2 && reloaded.transfers[0].audio)
    let firstOutput = reloaded.transfers[0].file!
    reloaded.remove(reloaded.transfers[0])
    precondition(reloaded.transfers.count == 1 && FileManager.default.fileExists(atPath: firstOutput.path))
    let second = MediaLink("https://youtu.be/ZYXWVUTSRQP")!
    let third = MediaLink("https://youtu.be/ZYXWVUTSRQ1")!
    let entries = MediaSession(defaults: defaults)
    let loader: MediaSession.Download = { _, workspace, _, _ in
      try await Task.sleep(for: .milliseconds(180))
      return workspace
    }
    precondition(entries.start(link, folder: folder.path, audio: false, download: loader))
    precondition(entries.start(link, folder: folder.path, audio: true, download: loader))
    precondition(entries.start(second, folder: folder.path, audio: false, download: loader))
    precondition(!entries.start(second, folder: folder.path, audio: false, download: loader))
    let promoted = entries.transfers[0]
    entries.prioritize(promoted)
    precondition(entries.start(third, folder: folder.path, audio: false, download: loader))
    entries.cancel(entries.transfers[0])
    entries.setAllPaused(true)
    let snapshot = MediaSession(defaults: defaults)
    precondition(snapshot.queuePaused && snapshot.transfers.filter { $0.phase == .queued }.count == 2)
    precondition(snapshot.transfers.last?.id == promoted.id)
    try await Task.sleep(for: .milliseconds(300))
    precondition(entries.job == nil && entries.hasWaiting)
    entries.setAllPaused(false)
    precondition(entries.transfers.first { $0.phase == .running }?.id == promoted.id)
    for _ in 0..<100 where entries.job != nil || entries.hasWaiting {
      try await Task.sleep(for: .milliseconds(15))
    }
    precondition(entries.transfers.filter { $0.phase == .done }.count == 4)
    precondition(entries.transfers.contains { $0.link == third.url && $0.phase == .cancelled })
    let cleanup = MediaSession(defaults: defaults)
    precondition(cleanup.start(link, folder: folder.path, audio: false, download: loader))
    precondition(cleanup.start(second, folder: folder.path, audio: false, download: loader))
    cleanup.clearHistory(Set(cleanup.transfers.map(\.id)))
    precondition(cleanup.transfers.count == 2 && cleanup.hasWaiting && cleanup.job != nil)
    precondition(MediaSession(defaults: defaults).transfers.count == 2)
    precondition(FileManager.default.fileExists(atPath: firstOutput.path))
    for _ in 0..<100 where cleanup.job != nil || cleanup.hasWaiting {
      try await Task.sleep(for: .milliseconds(15))
    }
    precondition(cleanup.transfers.allSatisfy { $0.phase == .done })
    print("PASS batch media cleanup preserves running and queued jobs and completed output")
    print("PASS media queue, separate audio/video, priority, cancellation, pause and persisted order")
    print("PASS media rows start immediately, reject concurrent duplicate requests, persist video/audio separately and never delete output")
  }
}
