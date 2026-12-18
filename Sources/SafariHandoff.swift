import Foundation

struct SafariHandoff: Codable, Sendable {
    static var group: String { Bundle.main.object(forInfoDictionaryKey: "ToreoSafariAppGroup") as? String ?? "group.local.rill.torrent.safari" }
    let id: UUID
    let url: URL

    init?(id: String, rawURL: String) {
        guard let uuid = UUID(uuidString: id), rawURL.utf8.count <= 8192,
              let url = URL(string: rawURL), Self.accepts(url) else { return nil }
        self.id = uuid
        self.url = url
    }

    static func accepts(_ url: URL) -> Bool {
        ["https", "http"].contains(url.scheme?.lowercased() ?? "") &&
        url.host?.isEmpty == false && url.user == nil && url.password == nil && url.fragment == nil
    }

    static func inbox() throws -> URL {
        // A standalone release has no App Group entitlement.
        guard Bundle.main.object(forInfoDictionaryKey: "ToreoSafariAppGroup") != nil,
              let base = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else {
            throw CocoaError(.fileNoSuchFile)
        }
        let inbox = base.appending(path: "ToreoSafariInbox", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        return inbox
    }

    func write() throws -> URL {
        let location = try Self.inbox().appending(path: id.uuidString + ".json")
        try JSONEncoder().encode(self).write(to: location, options: .atomic)
        return location
    }
}
