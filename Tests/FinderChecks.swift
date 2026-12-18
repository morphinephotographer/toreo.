import AppKit

@main enum FinderChecks {
    @MainActor static func main() throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appending(path: UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: folder) }
        let file = folder.appending(path: "Знімок №1 # 50%.raf")
        try Data("fixture".utf8).write(to: file)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let provider = FinderActions.provider(file)
        precondition(provider?.hasItemConformingToTypeIdentifier("public.file-url") == true)
        print("PASS Finder drag exposes a local file URL")
        let copy = FinderActions.clipboardItem(.copyFile, for: file)!
        precondition(copy.string(forType: .fileURL).flatMap(URL.init(string:))?.path == file.path)
        print("PASS Finder file representation round-trips a Unicode path")
        let path = FinderActions.clipboardItem(.copyPath, for: file)!
        precondition(path.string(forType: .string) == file.path)
        print("PASS plain path keeps spaces, # and %")
        if !board.name.rawValue.isEmpty {
            precondition(FinderActions.perform(.copyFile, on: file, pasteboard: board) == nil)
            let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
            precondition(urls?.first?.path == file.path)
            precondition(FinderActions.perform(.copyPath, on: file, pasteboard: board) == nil)
            precondition(board.string(forType: .string) == file.path)
            print("PASS system pasteboard round-trip")
        } else { print("SKIP system pasteboard unavailable") }
        let generation = board.changeCount
        let alias = folder.appending(path: "symlink")
        try fm.createSymbolicLink(at: alias, withDestinationURL: file)
        for bad in [folder, alias, URL(string: "https://example.org/test.zip")!] {
            precondition(FinderActions.provider(bad) == nil)
        }
        try fm.removeItem(at: file)
        precondition(FinderActions.provider(file) == nil)
        precondition(FinderActions.perform(.copyFile, on: file, pasteboard: board) != nil)
        precondition(board.changeCount == generation)
        print("PASS missing files, symbolic links, folders and web links rejected without changing clipboard")
    }
}
