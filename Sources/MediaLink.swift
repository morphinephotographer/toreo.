import Foundation

// Single-item subset of CopyBar SmartContent.mediaDomains. Match authorities
// before parsing paths. Never pass a raw pasteboard string to the downloader.
struct MediaLink: Equatable, Sendable {
  let site: String
  let url: URL

  private static let routes: [String: (hosts: [String], path: String)] = [
    "YouTube": (
      ["youtube.com", "www.youtube.com", "music.youtube.com", "m.youtube.com"],
      "/(?:shorts|embed|live)/[a-zA-Z0-9_-]{11}"
    ),
    "Coub": (["coub.com"], "/(?:view|embed|coubs)/[a-z0-9]+"),
    "Kick": (["kick.com", "www.kick.com"], "/[a-zA-Z0-9_-]+/(?:clips/clip_[a-zA-Z0-9_-]+|videos/[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12})"),
    "Mixcloud": (["mixcloud.com", "www.mixcloud.com", "m.mixcloud.com"], "/[a-zA-Z0-9_-]+/(?!stream|uploads|favorites|listens|playlists)[a-zA-Z0-9_-]+"),
    "Rumble": (["rumble.com", "www.rumble.com"], "/v[a-z0-9]+-[a-zA-Z0-9_.-]+[.]html"),
    "BitChute": (["bitchute.com", "www.bitchute.com"], "/(?:video|embed)/[a-zA-Z0-9_-]+"),
    "Vimeo": (["vimeo.com", "www.vimeo.com"], "/[0-9]+"),
    "Instagram": (["instagram.com", "www.instagram.com"], "/(?:p|reel|tv)/[a-zA-Z0-9_-]+"),
    "TikTok": (["www.tiktok.com", "tiktok.com"], "/@[a-zA-Z0-9_.-]+/video/[0-9]+"),
    "Facebook": (
      ["www.facebook.com", "facebook.com", "m.facebook.com"],
      "/(?:reel|[a-zA-Z0-9.]+/videos)/[0-9]+"
    ),
    "X": (
      ["x.com", "www.x.com", "twitter.com", "www.twitter.com"], "/[a-zA-Z0-9_]+/status/[0-9]+"
    ),
    "SoundCloud": (
      ["soundcloud.com", "www.soundcloud.com"],
      "/(?!discover/|search/|you/|charts/|stations/|stream/)[a-z0-9_-]+/(?!sets$|tracks$|likes$|reposts$|albums$|popular-tracks$|followers$|following$)[a-z0-9_-]+"
    ),
    "Twitch": (
      ["twitch.tv", "www.twitch.tv"], "/(?:videos/[0-9]+|[a-zA-Z0-9_]+/clip/[a-zA-Z0-9_-]+)"
    ),
    "Dailymotion": (["dailymotion.com", "www.dailymotion.com"], "/video/[a-zA-Z0-9]+"),
    "Reddit": (
      ["reddit.com", "www.reddit.com"], "/r/[a-zA-Z0-9_]+/comments/[a-z0-9]+(?:/[a-zA-Z0-9_-]+)?"
    ),
    "Rutube": (["rutube.ru"], "/video/[a-f0-9]{32}"),
    "Bilibili": (["www.bilibili.com", "bilibili.com"], "/video/(?:BV[a-zA-Z0-9]+|av[0-9]+)"),
    "VK": (["vk.com", "www.vk.com"], "/(?:video|clip)-?[0-9]+_[0-9]+"),
    "Pinterest": (["www.pinterest.com", "pinterest.com"], "/pin/[0-9]+"),
    "TED": (["www.ted.com", "ted.com"], "/talks/[a-zA-Z0-9_-]+"),
    "Loom": (["loom.com", "www.loom.com"], "/share/[a-f0-9]{32}"),
    "Streamable": (["streamable.com"], "/[a-z0-9]{6}"),
  ]
  // A status, discussion or pin can be text only. Leave ambiguous pages
  // available for explicit input without offering them from the clipboard.
  static let sites = routes.keys.filter { !["X", "Reddit", "Pinterest"].contains($0) }.sorted()
  var canSuggest: Bool {
    Self.sites.contains(site) && !(site == "Instagram" && url.path.hasPrefix("/p/"))
  }

  // Pasting over an existing value should not leave people stuck on one
  // exact accidental duplicate; never treat a list of distinct links as one.
  static func fromPasted(_ input: String) -> Self? {
    let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
    guard text.hasPrefix("https://"), text.utf8.count <= 8192 else { return nil }
    if let link = Self(text) { return link }
    guard let split = text.range(of: "https://", range: text.index(after: text.startIndex)..<text.endIndex),
          text[..<split.lowerBound] == text[split.lowerBound...] else { return nil }
    return Self(String(text[..<split.lowerBound]))
  }

  init?(_ input: String) {
    let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
    guard text.utf8.count <= 4096, text.hasPrefix("https://"),
      !text.dropFirst(8).lowercased().contains("https://"),
      !text.dropFirst(8).lowercased().contains("http://"),
      text.utf8.allSatisfy({ $0 > 32 && $0 < 127 }), !text.contains("\\"),
      let parts = URLComponents(string: text, encodingInvalidCharacters: false),
      let host = parts.host?.lowercased(),
      text.dropFirst(8).prefix(while: { $0 != "/" }).lowercased() == host
    else { return nil }
    var path = parts.percentEncodedPath
    if path.hasSuffix("/") { path.removeLast() }
    func matches(_ value: String, _ pattern: String) -> Bool {
      value.range(of: "^(?:\(pattern))$", options: .regularExpression) != nil
    }
    if host == "youtu.be" || MediaLink.routes["YouTube"]!.hosts.contains(host) {
      let id: String
      if host == "youtu.be" {
        id = String(path.dropFirst())
      } else if path == "/watch" {
        let items = parts.queryItems?.filter { $0.name == "v" } ?? []
        guard items.count == 1, let value = items.first?.value else { return nil }
        id = value
      } else {
        guard matches(path, MediaLink.routes["YouTube"]!.path) else { return nil }
        id = String(path.split(separator: "/").last!)
      }
      guard matches(id, "[a-zA-Z0-9_-]{11}") else { return nil }
      site = "YouTube"
      url = URL(string: "https://www.youtube.com/watch?v=\(id)")!
    } else {
      guard let route = Self.routes.first(where: { $0.value.hosts.contains(host) }),
        matches(path, route.value.path), let clean = URL(string: "https://\(host)\(path)")
      else { return nil }
      site = route.key
      url = clean
    }
  }
}

struct MediaCapture {
  private var generation: Int?
  private var last: MediaLink?

  mutating func poll(
    enabled: Bool, sites: Set<String>, copyBar: Bool,
    count: () -> Int, read: () -> String?
  ) -> MediaLink? {
    guard enabled, !sites.isEmpty, !copyBar else {
      generation = nil
      last = nil
      return nil
    }
    let current = count()
    defer { generation = current }
    guard let generation, generation != current else { return nil }
    guard let text = read(),
      let link = MediaLink(text), link.canSuggest, sites.contains(link.site)
    else { last = nil; return nil }
    guard link != last else { return nil }
    last = link
    return link
  }
}
