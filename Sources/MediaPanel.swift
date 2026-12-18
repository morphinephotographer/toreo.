import SwiftUI

@MainActor @Observable
final class MediaSession {
    static let shared = MediaSession()
    struct Transfer: Codable, Identifiable {
        enum Phase: String, Codable { case queued, running, done, failed, cancelled }
        enum Stage: String, Codable { case downloading, assembling, quickTime }
        let id: UUID
        let link: URL
        let site: String
        let audio: Bool
        let workspace: URL
        var phase: Phase = .running
        var file: URL?
        var error: String?
        var fraction = 0.0
        var stage: Stage?
        var title: String {
            if let file { return file.lastPathComponent }
            let id = URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems?
                .first(where: { $0.name == "v" })?.value ?? link.lastPathComponent
            let format = audio ? "M4A" : mediaText("Video", "Видео", "Відео")
            return "\(site) · \(format) · \(id)"
        }
    }

    typealias Download = @Sendable (MediaLink, URL, Bool, @escaping @Sendable (MediaProgress) -> Void) async throws -> URL
    @ObservationIgnored private var loaders: [UUID: Download] = [:]
    @ObservationIgnored private var stopping = false
    private(set) var queuePaused = false
    var hasWaiting: Bool { transfers.contains { $0.phase == .queued } }
    func setAllPaused(_ pause: Bool) {
        queuePaused = pause && (job != nil || hasWaiting)
        setDownloadPaused(pause)
        persist()
        if !pause { pump() }
    }

    private let defaults: UserDefaults
    var enabled: Bool {
        didSet {
            defaults.set(enabled, forKey: "MediaCapture")
            monitor()
        }
    }
    var sites: Set<String> {
        didSet {
            defaults.set(Array(sites).sorted(), forKey: "MediaSites")
            monitor()
        }
    }
    private(set) var transfers: [Transfer]
    @ObservationIgnored private var watcher: Task<Void, Never>?
    @ObservationIgnored private var capture = MediaCapture()
    @ObservationIgnored var onSuggestion: (() -> Void)?
    var paused = false
    var suggestion: MediaLink?
    private(set) var job: Task<URL, Error>?
    @ObservationIgnored var onActivity: (() -> Void)?
    @ObservationIgnored private var gate: MediaPauseGate?
    private(set) var downloadPaused = false
    private var speed: Int64 = 0
    private var lastProgress = 0.0
    var rateNow: Int64 {
        !downloadPaused && ProcessInfo.processInfo.systemUptime - lastProgress < 3 ? speed : 0
    }
    func setDownloadPaused(_ value: Bool) {
        guard job != nil, gate?.set(value) == true else { return }
        downloadPaused = value
        speed = 0
        onActivity?()
    }
    private var active: UUID?
    @ObservationIgnored private var activeTrack: String?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        queuePaused = defaults.bool(forKey: "MediaQueuePaused")
        enabled = defaults.bool(forKey: "MediaCapture")
        sites = Set(defaults.stringArray(forKey: "MediaSites") ?? ["YouTube"]).intersection(MediaLink.sites)
        transfers = (defaults.data(forKey: "MediaTransfers").flatMap {
            try? JSONDecoder().decode([Transfer].self, from: $0)
        } ?? []).map {
            var item = $0
            if item.phase == .running {
                item.phase = .cancelled
                item.stage = nil
            }
            return item
        }
    }

    private func persist() {
        defaults.set(queuePaused, forKey: "MediaQueuePaused")
        let saved = transfers.enumerated().compactMap { i, item in
            i < 100 || item.phase == .queued || item.phase == .running ? item : nil
        }
        if let data = try? JSONEncoder().encode(saved) {
            defaults.set(data, forKey: "MediaTransfers")
        }
    }

    func monitor() {
        watcher?.cancel()
        capture = MediaCapture()
        suggestion = nil
        paused = false
        guard enabled, !sites.isEmpty else { return }
        watcher = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                self.poll()
                do { try await Task.sleep(for: .milliseconds(900)) } catch { return }
            }
        }
    }

    private var copyBarIsRunning: Bool {
        NSWorkspace.shared.runningApplications.contains {
            $0.bundleURL?.deletingPathExtension().lastPathComponent.caseInsensitiveCompare("CopyBar") == .orderedSame
        }
    }

    private func poll() {
        paused = copyBarIsRunning
        if paused { suggestion = nil }
        if let found = capture.poll(enabled: enabled, sites: sites, copyBar: paused,
            count: { NSPasteboard.general.changeCount },
            read: {
                guard !copyBarIsRunning,
                      let items = NSPasteboard.general.pasteboardItems, items.count == 1 else { return nil }
                return items.first?.string(forType: .string) ?? items.first?.string(forType: .URL)
            }) {
            suggestion = found
            onSuggestion?()
        }
    }

    func stop() -> Task<URL, Error>? {
        stopping = true
        watcher?.cancel()
        job?.cancel()
        return job
    }

    @discardableResult
    func start(_ link: MediaLink, folder: String, audio: Bool,
               download: @escaping @Sendable (MediaLink, URL, Bool, @escaping @Sendable (MediaProgress) -> Void) async throws -> URL = {
                   try await MediaDownloadEngine.download($0, into: $1, audio: $2, progress: $3)
               }) -> Bool {
        guard !stopping, !transfers.contains(where: {
            $0.link == link.url && $0.audio == audio && ($0.phase == .queued || $0.phase == .running)
        }) else { return false }
        if job == nil && !hasWaiting { queuePaused = false }
        let id = UUID()
        let directory = (folder.isEmpty ? URL.downloadsDirectory : URL(fileURLWithPath: folder, isDirectory: true))
            .appending(path: "Toreo Media " + id.uuidString, directoryHint: .isDirectory)
        loaders[id] = download
        transfers.insert(Transfer(id: id, link: link.url, site: link.site, audio: audio, workspace: directory, phase: .queued), at: 0)
        persist()
        if suggestion == link { suggestion = nil }
        pump()
        return true
    }

    func prioritize(_ item: Transfer) {
        guard let i = transfers.firstIndex(where: { $0.id == item.id && $0.phase == .queued }) else { return }
        let next = transfers.remove(at: i)
        transfers.append(next)
        persist()
        pump()
    }

    func pump() {
        guard !stopping, !queuePaused, job == nil else { return }
        while let i = transfers.lastIndex(where: { $0.phase == .queued }) {
            let item = transfers[i]
            guard let link = MediaLink(item.link.absoluteString) else {
                transfers[i].phase = .failed
                transfers[i].error = MediaFailure.unavailable.localizedDescription
                persist()
                continue
            }
            transfers[i].phase = .running
            active = item.id
            activeTrack = nil
            persist()
            let download: Download = loaders.removeValue(forKey: item.id) ?? { link, folder, audio, progress in
                try await MediaDownloadEngine.download(link, into: folder, audio: audio, progress: progress)
            }
            launch(link, item: item, download: download)
            break
        }
    }

    private func launch(_ link: MediaLink, item: Transfer, download: @escaping Download) {
        let id = item.id
        let directory = item.workspace
        let audio = item.audio
        let pauseGate = MediaPauseGate()
        gate = pauseGate
        onActivity?()
        let task = Task.detached { [weak self] in
            try await MediaPauseGate.$current.withValue(pauseGate) {
                try await download(link, directory, audio) { [weak self] value in
                    Task { @MainActor in self?.report(value, id: id) }
                }
            }
        }
        job = task
        Task {
            let result = await task.result
            defer {
                job = nil; active = nil; gate = nil; downloadPaused = false; speed = 0
                persist()
                onActivity?()
                pump()
            }
            guard let index = transfers.firstIndex(where: { $0.id == id }) else { return }
            var updated = transfers[index]
            updated.stage = nil
            switch result {
            case .success(let file):
                updated.file = file
                updated.phase = .done
                updated.fraction = 1
            case .failure(let error):
                updated.phase = error is CancellationError ? .cancelled : .failed
                if !(error is CancellationError) { updated.error = error.localizedDescription }
            }
            transfers[index] = updated
        }
    }

    private func report(_ value: MediaProgress, id: UUID) {
        guard active == id, let index = transfers.firstIndex(where: { $0.id == id }),
              transfers[index].phase == .running else { return }
        var updated = transfers[index]
        switch value {
        case .downloading(let track, let fraction, let bytesPerSecond):
            guard updated.stage != .assembling, updated.stage != .quickTime else { return }
            speed = bytesPerSecond
            lastProgress = ProcessInfo.processInfo.systemUptime
            updated.stage = .downloading
            updated.fraction = track == activeTrack ? max(updated.fraction, fraction) : fraction
            activeTrack = track
        case .assembling:
            guard updated.stage != .quickTime else { return }
            updated.stage = .assembling
        case .quickTime:
            updated.stage = .quickTime
        }
        if updated.stage != .downloading { speed = 0 }
        transfers[index] = updated
        onActivity?()
    }

    func retry(_ item: Transfer, folder: String) {
        guard let link = MediaLink(item.link.absoluteString) else { return }
        start(link, folder: folder, audio: item.audio)
    }

    func cancel(_ item: Transfer) {
        if active == item.id { job?.cancel(); return }
        guard let i = transfers.firstIndex(where: { $0.id == item.id && $0.phase == .queued }) else { return }
        transfers[i].phase = .cancelled
        loaders[item.id] = nil
        persist()
        onActivity?()
    }

    func remove(_ item: Transfer) {
        clearHistory([item.id])
    }

    func clearHistory(_ ids: Set<UUID>) {
        let previous = transfers.count
        transfers.removeAll { ids.contains($0.id) && $0.phase != .queued && $0.phase != .running }
        if transfers.count != previous { persist() }
    }
}
