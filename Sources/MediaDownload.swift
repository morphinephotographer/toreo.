// Adapted from CopyBar MediaDownload.swift (diagnostics, selection, manifest and probe).
import Foundation

func mediaText(_ en: String, _ ru: String, _ uk: String) -> String {
  switch AppLanguage.current {
  case .en: en
  case .ru: ru
  case .uk: uk
  }
}

enum MediaFailure: LocalizedError, Sendable {
  case access, unavailable, format, network, verification, failed
  case missing(String)
  var errorDescription: String? {
    switch self {
    case .access:
      return mediaText(
        "The site restricted access or requires sign-in. Try another publicly available source.",
        "Сайт ограничил доступ или требует входа. Попробуйте другой общедоступный источник.",
        "Сайт обмежив доступ або вимагає входу. Спробуйте інше загальнодоступне джерело.")
    case .unavailable:
      return mediaText(
        "This media is unavailable or this URL is unsupported.",
        "Материал недоступен или эта ссылка не поддерживается.",
        "Матеріал недоступний або це посилання не підтримується.")
    case .format:
      return mediaText("Format unavailable.", "Формат недоступен.", "Формат недоступний.")
    case .network:
      return mediaText(
        "The media server could not be reached. Check your connection and retry.",
        "Не удалось связаться с сервером медиа. Проверьте соединение и повторите попытку.",
        "Не вдалося зв’язатися із сервером медіа. Перевірте з’єднання та повторіть спробу.")
    case .verification:
      return mediaText(
        "No verified media file.", "Не удалось проверить медиафайл.",
        "Не вдалося перевірити медіафайл.")
    case .failed:
      return mediaText(
        "Download failed. Check the link and tools.",
        "Ошибка загрузки. Проверьте ссылку и инструменты.",
        "Помилка завантаження. Перевірте посилання та інструменти.")
    case .missing(let name):
      return mediaText("Unavailable", "Недоступно", "Недоступно") + " · Toreo/Media/" + name
    }
  }
}
final class MediaDiagnostics: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: MediaFailure?
  func record(_ line: String) {
    guard line.hasPrefix("ERROR:") else { return }
    let text = line.lowercased()
    let failure: MediaFailure?
    if ["sign in", "sign-in", "not a bot", "private video", "age-restricted", "http error 403"]
      .contains(where: text.contains)
    {
      failure = .access
    } else if ["requested format", "no video formats"].contains(where: text.contains) {
      failure = .format
    } else if [
      "unsupported url", "video unavailable", "video is unavailable", "has been removed",
      "not available",
    ].contains(where: text.contains) {
      failure = .unavailable
    } else if ["unable to download", "timed out", "network is unreachable", "name resolution"]
      .contains(where: text.contains)
    {
      failure = .network
    } else {
      failure = nil
    }
    lock.lock()
    defer { lock.unlock() }
    if let failure { stored = failure }
  }
  var issue: MediaFailure? {
    lock.lock()
    defer { lock.unlock() }
    return stored
  }
}

enum MediaProgress: Sendable {
  case downloading(track: String, fraction: Double, speed: Int64)
  case assembling
  case quickTime
}

enum MediaDownloadEngine {
  static func resultFiles(in directory: URL) throws -> [URL] {
    try FileManager.default.contentsOfDirectory(
      at: directory,
      includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
    ).filter { file in
      let values = try file.resourceValues(forKeys: [
        .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
      ])
      guard values.isRegularFile == true, values.isSymbolicLink != true, (values.fileSize ?? 0) > 0
      else { return false }
      return [
        "mp4", "m4v", "mov", "webm", "mkv", "m4a", "mp3", "opus", "ogg", "flac", "wav", "aac",
      ].contains(file.pathExtension.lowercased())
    }.sorted { $0.lastPathComponent < $1.lastPathComponent }
  }

  static func completedFiles(manifest: URL, directory: URL) throws -> [URL] {
    guard FileManager.default.fileExists(atPath: manifest.path) else { return [] }
    let eligible = Set(try resultFiles(in: directory).map { $0.standardizedFileURL.path })
    let lines = try String(contentsOf: manifest, encoding: .utf8).split(whereSeparator: \.isNewline)
    var paths = Set<String>()
    for line in lines {
      let path = try JSONDecoder().decode(String.self, from: Data(line.utf8))
      guard eligible.contains(path) else { throw MediaFailure.verification }
      paths.insert(path)
    }
    return paths.sorted().map { URL(fileURLWithPath: $0) }
  }

  static let engines: URL = {
    #if MEDIA_TEST
    if let app = ProcessInfo.processInfo.environment["TOREO_TEST_APP"] {
      return URL(fileURLWithPath: app, isDirectory: true).appending(path: "Contents/Resources/Media")
    }
    #endif
    return Bundle.main.bundleURL.appending(path: "Contents/Resources/Media", directoryHint: .isDirectory)
  }()

  static func tools(at root: URL) throws -> (executable: URL, probe: URL, encoder: URL, args: [String]) {
    func executable(_ path: String) throws -> URL {
      let file = root.appending(path: path).resolvingSymlinksInPath()
      guard file.path.hasPrefix(root.resolvingSymlinksInPath().path + "/"),
        FileManager.default.isExecutableFile(atPath: file.path),
        (try? file.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey])
          .isRegularFile) == true
      else { throw MediaFailure.missing(path) }
      return file
    }
    let yt = try executable("yt-dlp/yt-dlp_macos")
    let runtime = try executable("deno")
    let ffmpeg = try executable("ffmpeg")
    let probe = try executable("ffprobe")
    let args = [
      "--ignore-config", "--no-cache-dir", "--no-warnings", "--no-plugin-dirs",
      "--socket-timeout", "30", "--retries", "3", "--fragment-retries", "3",
      "--ffmpeg-location", ffmpeg.deletingLastPathComponent().path,
      "--js-runtimes", "deno:" + runtime.path,
    ]
    return (yt, probe, ffmpeg, args)
  }

  static func download(
    _ link: MediaLink, into directory: URL, audio: Bool,
    progress: @escaping @Sendable (MediaProgress) -> Void
  ) async throws -> URL {
    try await transfer(link.url, into: directory, audio: audio, progress: progress)
  }

  #if MEDIA_TEST
    static func fixture(_ url: URL, into directory: URL, audio: Bool = false,
                        progress: @escaping @Sendable (MediaProgress) -> Void = { _ in }) async throws -> URL {
      precondition(url.host == "127.0.0.1")
      return try await transfer(url, into: directory, audio: audio, progress: progress)
    }
  #endif

  private static func transfer(
    _ url: URL, into directory: URL, audio: Bool,
    progress: @escaping @Sendable (MediaProgress) -> Void
  ) async throws -> URL {
    let (executable, probe, encoder, base) = try tools(at: engines)
    try Task.checkCancellation()
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: false,
      attributes: [.posixPermissions: 0o700])
    let manifest = directory.appendingPathComponent("completed-" + UUID().uuidString + ".jsonl")
    var args =
      base + [
        "--progress", "--newline", "--no-mtime", "--no-overwrites", "--restrict-filenames", "--paths",
        directory.path,
        "--output", "%(title).120B [%(id).60B].%(ext)s", "--progress-template",
        "download:CBPROGRESS:%(info.format_id)s|%(progress._percent_str)s|%(progress.speed)s",
        "--progress-template", "postprocess:CBASSEMBLY:%(progress.status)s",
        "--max-filesize", "20G", "--no-playlist", "--playlist-items", "1",
        "--abort-on-unavailable-fragments",
        "--no-simulate", "--print-to-file", "after_move:%(filepath)j", manifest.path,
      ]
    args +=
      audio
      ? ["--format", "bestaudio/best", "--extract-audio", "--audio-format", "m4a"]
      : [
        "--format", "bestvideo[vcodec^=avc1][height<=?2160]+bestaudio[acodec^=mp4a]/best[vcodec^=avc1][acodec^=mp4a][height<=?2160]/bestvideo[height<=?2160]+bestaudio/best[height<=?2160]",
        "--merge-output-format", "mp4",
      ]
    args += ["--", url.absoluteString]
    let diagnostics = MediaDiagnostics()
    do {
      _ = try await ProcessRunner.run(executable, args, directory: directory, captureOutput: false)
      { line in
        diagnostics.record(line)
        if line.hasPrefix("CBASSEMBLY:") { progress(.assembling); return }
        guard line.hasPrefix("CBPROGRESS:") else { return }
        let fields = line.dropFirst(11).split(separator: "|", maxSplits: 2, omittingEmptySubsequences: false)
        if fields.count >= 2, let percent = Double(fields[1].replacingOccurrences(of: "%", with: "")
            .trimmingCharacters(in: .whitespaces)), percent.isFinite {
          let speed = fields.count == 3 ? Double(fields[2]) ?? 0 : 0
          progress(.downloading(track: String(fields[0]), fraction: min(1, max(0, percent / 100)),
                                speed: speed.isFinite ? Int64(min(1e13, max(0, speed))) : 0))
        }
      }
    } catch is CancellationError { throw CancellationError() } catch {
      throw diagnostics.issue ?? error
    }
    progress(.assembling)
    let files = try completedFiles(manifest: manifest, directory: directory)
    guard files.count == 1, let file = files.first else { throw MediaFailure.verification }
    let compatible = try await quickTimeFile(file, audio: audio, probe: probe, encoder: encoder, progress: progress)
    let saved = try publish(compatible, into: directory.deletingLastPathComponent())
    // A verified, successfully published conversion is now the user's file.
    // Never remove the source if encoding, verification or publishing failed.
    if compatible != file {
      try? FileManager.default.removeItem(at: file)
      _ = rmdir(compatible.deletingLastPathComponent().path)
    }
    // Only clear bookkeeping on success. rmdir fails safely if any fragments remain.
    try? FileManager.default.removeItem(at: manifest)
    _ = rmdir(directory.path)
    return saved
  }

  private struct Probe: Decodable {
    struct Stream: Decodable {
      var codec_name: String?
      var codec_type: String?
      var width: Int?
      var height: Int?
      var pix_fmt: String?
      var disposition: Disposition?
      struct Disposition: Decodable { var attached_pic: Int? }
    }
    var streams: [Stream]
    var format: Container?
    struct Container: Decodable { var duration: String?; var format_name: String? }
    var video: Stream? { streams.first { $0.codec_type == "video" && $0.disposition?.attached_pic != 1 } }
    var audio: Stream? { streams.first { $0.codec_type == "audio" } }
    var duration: Double? { format?.duration.flatMap(Double.init) }
    var videoMatches: Bool {
      guard let v = video, let w = v.width, let h = v.height else { return false }
      return v.codec_name == "h264" && v.pix_fmt == "yuv420p" && (2...3840).contains(w) && (2...2160).contains(h)
    }
  }

  private static func inspect(_ file: URL, with probe: URL) async throws -> Probe {
    let result = try await ProcessRunner.run(probe, [
      "-v", "error", "-protocol_whitelist", "file", "-show_entries",
      "stream=codec_name,codec_type,width,height,pix_fmt:stream_disposition=attached_pic:format=duration,format_name", "-of", "json", file.path,
    ])
    return try JSONDecoder().decode(Probe.self, from: result.data)
  }

  private static func isQuickTime(_ probe: Probe, file: URL, audioOnly: Bool) -> Bool {
    let ext = file.pathExtension.lowercased()
    guard probe.format?.format_name?.split(separator: ",").contains("mp4") == true else { return false }
    if audioOnly { return ext == "m4a" && probe.audio?.codec_name == "aac" && probe.video == nil }
    return ext == "mp4" && probe.videoMatches && (probe.audio == nil || probe.audio?.codec_name == "aac")
  }

  private static func quickTimeFile(
    _ file: URL, audio: Bool, probe: URL, encoder: URL,
    progress: @escaping @Sendable (MediaProgress) -> Void
  ) async throws -> URL {
    let info = try await inspect(file, with: probe)
    guard audio ? info.audio != nil : info.video != nil else { throw MediaFailure.verification }
    if isQuickTime(info, file: file, audioOnly: audio) { return file }
    progress(.quickTime)

    // Keep the downloaded source intact until the compatible copy is verified.
    let folder = file.deletingLastPathComponent().appending(path: "QuickTime-" + UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    let output = folder.appending(path: file.deletingPathExtension().lastPathComponent + (audio ? ".m4a" : ".mp4"))
    let base = ["-hide_banner", "-loglevel", "error", "-nostdin", "-n",
                "-protocol_whitelist", "file", "-i", file.path, "-sn", "-dn"]
    let map = audio ? ["-map", "0:a:0", "-vn"] : ["-map", "0:V:0", "-map", "0:a:0?"]
    let sound = info.audio?.codec_name == "aac" ? ["-c:a", "copy"] : ["-c:a", "aac", "-b:a", "192k"]
    let scale = ["-vf", "scale=w=min(3840\\,iw):h=min(2160\\,ih):force_original_aspect_ratio=decrease:force_divisible_by=2", "-pix_fmt", "yuv420p"]
    let suffix = sound + ["-movflags", "+faststart", output.path]
    if audio || info.videoMatches {
      _ = try await ProcessRunner.run(encoder, base + map + (audio ? [] : ["-c:v", "copy"]) + suffix)
    } else {
      let rate = (info.video?.height ?? 0) > 1080 ? "18M" : "8M"
      do {
        _ = try await ProcessRunner.run(encoder, base + map + scale + ["-c:v", "h264_videotoolbox", "-b:v", rate] + suffix)
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        // A failed encoder may leave an incomplete derived output, not the source.
        if FileManager.default.fileExists(atPath: output.path) { try FileManager.default.removeItem(at: output) }
        _ = try await ProcessRunner.run(encoder, base + map + scale + ["-c:v", "libx264", "-preset", "fast", "-crf", "20"] + suffix)
      }
    }
    let verified = try await inspect(output, with: probe)
    guard isQuickTime(verified, file: output, audioOnly: audio),
          info.audio == nil || verified.audio != nil else { throw MediaFailure.verification }
    if let expected = info.duration, expected.isFinite, expected > 0 {
      guard let actual = verified.duration, actual.isFinite, abs(expected - actual) <= 1 else {
        throw MediaFailure.verification
      }
    }
    return output
  }

  static func publish(_ file: URL, into folder: URL) throws -> URL {
    let stem = file.deletingPathExtension().lastPathComponent
    for index in 1...10000 {
      try Task.checkCancellation()
      let suffix = index == 1 ? "" : " (\(index))"
      let target = folder.appendingPathComponent(stem + suffix + "." + file.pathExtension)
      if renamex_np(file.path, target.path, UInt32(RENAME_EXCL)) == 0 { return target }
      if errno != EEXIST { break }
    }
    throw CocoaError(.fileWriteUnknown)
  }
}
