import AppKit

@MainActor
enum FinderActions {
    enum Action { case reveal, copyFile, copyPath }

    static func available(_ url: URL) -> Bool {
        guard url.isFileURL, let values = try? URL(fileURLWithPath: url.path).resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { return false }
        return values.isRegularFile == true && values.isSymbolicLink != true
    }

    static func provider(_ url: URL) -> NSItemProvider? {
        guard available(url) else { return nil }
        return NSItemProvider(object: url as NSURL)
    }

    static func clipboardItem(_ action: Action, for url: URL) -> NSPasteboardItem? {
        let item = NSPasteboardItem()
        switch action {
        case .copyFile: return item.setString(url.absoluteString, forType: .fileURL) ? item : nil
        case .copyPath: return item.setString(url.path, forType: .string) ? item : nil
        case .reveal: return nil
        }
    }

    static func perform(_ action: Action, on url: URL, pasteboard: NSPasteboard = .general) -> String? {
        guard available(url) else { return tr("Файл перемещён или недоступен.") }
        switch action {
        case .reveal:
            NSWorkspace.shared.activateFileViewerSelecting([url])
        case .copyFile, .copyPath:
            guard let item = clipboardItem(action, for: url) else { return tr("Не удалось скопировать в буфер обмена.") }
            pasteboard.clearContents()
            if !pasteboard.writeObjects([item]) { return tr("Не удалось скопировать в буфер обмена.") }
        }
        return nil
    }
}
