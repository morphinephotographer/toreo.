import AppKit
import SafariServices
import OSLog

@objc(SafariWebExtensionHandler)
final class SafariWebExtensionHandler: NSObject, NSExtensionRequestHandling {
    func beginRequest(with context: NSExtensionContext) {
        func reply(_ accepted: Bool, _ reason: String? = nil) {
            let response = NSExtensionItem()
            var message: [String: Any] = ["accepted": accepted]
            if let reason { message["reason"] = reason }
            response.userInfo = [SFExtensionMessageKey: message]
            context.completeRequest(returningItems: [response], completionHandler: nil)
        }
        guard let item = context.inputItems.first as? NSExtensionItem,
              let message = item.userInfo?[SFExtensionMessageKey] as? [String: Any],
              let id = message["id"] as? String, let url = message["url"] as? String,
              let job = SafariHandoff(id: id, rawURL: url) else {
            reply(false, "Unsupported link.")
            return
        }
        let extensionURL = Bundle(for: Self.self).bundleURL
        guard extensionURL.pathExtension == "appex" else { reply(false, "Toreo could not be located."); return }
        let appURL = extensionURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        guard appURL.pathExtension == "app" else { reply(false, "Toreo could not be located."); return }
        let logger = Logger(subsystem: "local.rill.torrent.safari", category: "handoff")
        let request: URL
        do { request = try job.write() }
        catch {
            let e = error as NSError
            logger.error("Cannot write to Toreo inbox: \(e.domain, privacy: .public) \(e.code, privacy: .public)")
            reply(false, "Toreo’s shared inbox is unavailable.")
            return
        }
        logger.info("Download request written")
        DispatchQueue.main.async {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = false
            config.addsToRecentItems = false
            config.arguments = ["--safari-handoff"]
            NSWorkspace.shared.openApplication(at: appURL, configuration: config) { _, error in
                if let e = error as NSError? {
                    logger.error("Launch Services: \(e.domain, privacy: .public) \(e.code, privacy: .public)")
                }
            }
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let files = FileManager.default
            for _ in 0..<60 {
                if !files.fileExists(atPath: request.path) { reply(true); return }
                Thread.sleep(forTimeInterval: 0.1)
            }
            do { try files.removeItem(at: request); reply(false, "Toreo did not claim the request.") }
            catch let error as NSError where error.domain == NSCocoaErrorDomain &&
                [CocoaError.fileNoSuchFile.rawValue, CocoaError.fileReadNoSuchFile.rawValue].contains(error.code) {
                reply(true)
            } catch {
                // An uncertain outcome is not a safe reason to start a second copy.
                reply(true)
            }
        }
    }
}
