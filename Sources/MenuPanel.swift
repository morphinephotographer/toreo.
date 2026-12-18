import SwiftUI

struct MenuPanel: View {
    @Bindable var store: Store
    var dismiss: () -> Void
    @State private var clearing = false
    @State private var includeSeeds = false
    @State private var changingDownloads = false
    @State private var foundFiles: [URL] = []
    @FocusState private var magnetFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var canPause: Bool {
        (media.job != nil && !media.downloadPaused) || store.transfers.contains { !$0.complete && !$0.paused } || store.webDownloads.jobs.contains { [.running, .queued, .waiting].contains($0.state) }
    }

    private var canResume: Bool {
        media.downloadPaused || (media.queuePaused && media.hasWaiting) || store.transfers.contains { !$0.complete && $0.paused } || store.webDownloads.jobs.contains { $0.state == .paused }
    }

    private var visibleTransfers: [Transfer] {
        // Prefer active work, then attention and paused states, then completed items.
        let active = store.transfers.filter { !$0.paused && !$0.complete && !$0.hasLocalError }
        let other = store.transfers.filter { $0.hasLocalError || ($0.paused && !$0.complete) || (!$0.paused && $0.complete) }
        let completed = store.transfers.filter { $0.paused && $0.complete && !$0.hasLocalError }
        let transfers = active + other + completed
        return search.isEmpty ? transfers : transfers.filter { $0.name.localizedStandardContains(search) }
    }

    private var media: MediaSession { .shared }
    private var pastedMedia: MediaLink? { MediaLink.fromPasted(store.searchText) }
    private var offeredMedia: MediaLink? { pastedMedia ?? media.suggestion }
    private var mediaFolder: String {
        UserDefaults.standard.string(forKey: "DownloadFolder") ?? store.preferences.downloadDir
    }

    private var search: String {
        let text = store.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return pastedMedia != nil || WebDownloads.directLink(text) != nil || text.lowercased().hasPrefix("magnet:") ? "" : text
    }

    private var mediaTransfers: [MediaSession.Transfer] {
        let all = media.transfers.filter { search.isEmpty || $0.title.localizedStandardContains(search) }
        return all.filter { $0.phase == .running } + Array(all.reversed().filter { $0.phase == .queued })
            + all.filter { $0.phase != .running && $0.phase != .queued }
    }

    private var webJobs: [WebDownloads.Job] {
        let all = store.webDownloads.jobs.filter { search.isEmpty || $0.name.localizedStandardContains(search) }
        return all.filter { $0.state == .running } + Array(all.reversed().filter { $0.state == .queued })
            + all.filter { $0.state != .running && $0.state != .queued }
    }

    var body: some View {
        Group {
            if store.settingsPresented {
                PreferencesPanel(store: store)
            } else if clearing {
                clearPanel
            } else if let draft = store.draft {
                ImportPanel(store: store, draft: draft, goBack: goBack).id(draft.id)

            } else if store.inspector {
                FileInspector(store: store, goBack: goBack)
            } else {
                transferList
                    .transition(.opacity)
            }
        }
        .padding(16)
        .frame(width: 384)
        .fixedSize(horizontal: false, vertical: true)
        .background {
            Color.clear.contentShape(Rectangle())
                .onTapGesture { store.dismissTransientOptions() }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard !urls.isEmpty, !clearing, store.draft == nil, !store.settingsPresented, !store.inspector else { return false }
            if urls.allSatisfy({ $0.scheme?.lowercased() == "magnet" || ($0.isFileURL && $0.pathExtension.lowercased() == "torrent") }) {
                store.enqueue(urls)
                return true
            }
            guard urls.count == 1, let raw = urls.first?.absoluteString,
                  let url = WebDownloads.directLink(raw) else { return false }
            store.dismissTransientOptions()
            store.magnetPrompt = false
            if let link = MediaLink(raw) {
                store.searchText = link.url.absoluteString
                return true
            }
            guard queueWebLink(url) else { return false }
            store.searchText = ""
            media.suggestion = nil
            return true
        }
        .focusEffectDisabled()
        .onReceive(NotificationCenter.default.publisher(for: NSPopover.didShowNotification)) { _ in
            // The popover keeps its views between openings, so the field does not appear again.
            if store.magnetPrompt { magnetFocused = true }
        }
        .onExitCommand { if clearing { clearing = false } else { goBack() } }
        .onReceive(NotificationCenter.default.publisher(for: NSPopover.didCloseNotification)) { _ in clearing = false }
        .task(id: SearchRequest(query: search, folder: store.preferences.downloadDir)) {
            foundFiles = []
            let request = SearchRequest(query: search, folder: store.preferences.downloadDir)
            guard !request.query.isEmpty else { return }
            do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
            let files = await DownloadSearch.files(matching: request.query, in: request.folder)
            guard !Task.isCancelled else { return }
            foundFiles = files
        }
        .onChange(of: store.settingsPresented) { _, shown in if shown { clearing = false } }
    }

    private var transferList: some View {
        // Read the actual collection in the view body, not only its count
        // or inside the lazy row builder. Status changes keep the row count.
        let mediaRows = mediaTransfers
        let resultCount = visibleTransfers.count + foundFiles.count + webJobs.count + mediaRows.count
        return VStack(alignment: .leading, spacing: 12) {
            header
            if let message = store.message ?? store.autoImportError {
                HStack {
                    Label(message, systemImage: "exclamationmark.circle")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)

                    Spacer(minLength: 0)
                    if !store.ready { Button(tr("Повторить")) { store.message = nil; store.start() } }
                    Button(tr("Закрыть сообщение"), systemImage: "xmark") { store.message = nil; store.autoImportError = nil }
                        .labelStyle(.iconOnly)
                }
                .buttonStyle(ClearGlassButtonStyle())
            }
            if let error = store.webDownloads.error {
                Label(error, systemImage: "exclamationmark.circle").font(.caption)
            }
            if resultCount == 0 {
                Text(store.ready ? (search.isEmpty ? tr("Нет передач") : tr("Нет совпадений")) : tr("Открываем передачи…"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 36)
            } else if resultCount > 3 {
                ScrollView { rows(mediaRows) }
                    .frame(height: 188)
            } else {
                rows(mediaRows)
            }
            actions
            if let link = offeredMedia, !store.magnetPrompt, !store.addChoicesPresented {
                mediaFormats(link)
            }
        }
        .animation(reduceMotion ? nil : MenuGrid.choiceAnimation, value: offeredMedia)
    }

    private func mediaFormats(_ link: MediaLink) -> some View {
        HStack(spacing: MenuGrid.gutter) {
            InlineChoices {
                Button {
                    beginMedia(link, audio: false)
                } label: {
                    Label(mediaText("Video", "Видео", "Відео"), systemImage: "play.rectangle")
                }
                Button {
                    beginMedia(link, audio: true)
                } label: {
                    Label(mediaText("Audio · M4A", "Аудио · M4A", "Аудіо · M4A"), systemImage: "waveform")
                }
            }
            MenuCircle(tr("Закрыть"), symbol: "xmark", action: clearOffer)
        }
        .padding(.trailing, MenuGrid.cardInset)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(mediaText("Download from", "Скачать с", "Завантажити з") + " " + link.site)
    }

    private func beginMedia(_ link: MediaLink, audio: Bool) {
        guard media.start(link, folder: mediaFolder, audio: audio) else {
            store.message = mediaText("Already in queue.", "Уже в очереди.", "Уже в черзі.")
            return
        }
        store.searchText = ""
        media.suggestion = nil
    }

    private func clearOffer() {
        if pastedMedia != nil { store.searchText = "" }
        media.suggestion = nil
    }

    private struct SearchRequest: Equatable {
        let query: String
        let folder: String
    }

    private func rows(_ mediaRows: [MediaSession.Transfer]) -> some View {
        LazyVStack(spacing: 4) {
            let torrents = visibleTransfers
            let web = webJobs
            // Positions refer to the full queue even when the search hides rows.
            let mediaOrder = queuePositions(media.transfers.reversed().compactMap { $0.phase == .queued ? $0.id : nil })
            let webOrder = queuePositions(store.webDownloads.jobs.reversed().compactMap { $0.state == .queued ? $0.id : nil })
            ForEach([false, true], id: \.self) { history in
                ForEach(mediaRows.filter { ($0.phase != .running && $0.phase != .queued) == history }) { transfer in
                    mediaRow(transfer, order: mediaOrder)
                }
                ForEach(torrents.filter { ($0.complete || $0.paused || $0.hasLocalError) == history }) { transfer in
                    MenuTransferRow(transfer: transfer, store: store, dismiss: dismiss)
                }
                ForEach(web.filter { (![.running, .queued, .waiting].contains($0.state)) == history }) { job in
                    webRow(job, order: webOrder)
                }
            }
            ForEach(foundFiles, id: \.self) { file in
                Button {
                    store.enqueue([file])
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "doc").frame(width: MenuGrid.control)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(file.lastPathComponent).font(.system(size: 14, weight: .semibold))
                            Text(file.deletingLastPathComponent().path).font(.caption).foregroundStyle(.secondary)
                        }
                        .lineLimit(1)
                        Spacer(minLength: 0)
                        Image(systemName: "plus").frame(width: MenuGrid.control)
                    }
                    .transferCard()
                    .contentShape(Rectangle())
                }
                .buttonStyle(ClearGlassButtonStyle(bordered: false))

            }
        }
    }

    private func mediaRow(_ item: MediaSession.Transfer, order: [UUID: Int]) -> some View {
        let detail: String = switch item.phase {
        case .queued: media.queuePaused ? tr("На паузе") : queueLabel(item.id, in: order)
        case .running:
            switch item.stage {
            case .quickTime: mediaText("Preparing for QuickTime…", "Подготовка для QuickTime…", "Підготовка для QuickTime…")
            case .assembling: mediaText("Assembling the file…", "Сборка файла…", "Збирання файлу…")
            case .downloading where item.fraction >= 1: mediaText("Track received…", "Дорожка получена…", "Доріжку отримано…")
            case .downloading where item.fraction > 0: item.fraction.formatted(.percent.precision(.fractionLength(0)))
            default: mediaText("Connecting…", "Подключение…", "Підключення…")
            }
        case .done: tr("Загружено")
        case .failed: item.error ?? tr("Не удалось скачать файл. Проверь ссылку и подключение.")
        case .cancelled: mediaText("Cancelled", "Отменено", "Скасовано")
        }
        return HStack(spacing: MenuGrid.gutter) {
            Image(systemName: item.audio ? "waveform" : "play.rectangle")
                .frame(width: MenuGrid.control)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title).font(.system(size: 14, weight: .semibold)).lineLimit(1).truncationMode(.middle).help(item.link.absoluteString)
                Text(item.phase == .running && media.downloadPaused ? tr("На паузе") :
                    detail + (item.phase == .running && media.rateNow > 0 ? " · " + rate(media.rateNow) : "")).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                if item.phase == .running {
                    if item.stage == .downloading && item.fraction > 0 && item.fraction < 1 { ProgressView(value: item.fraction) }
                    else { ProgressView().controlSize(.mini) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .fileDrag(item.phase == .done ? item.file : nil, store: store)
            switch item.phase {
            case .queued:
                if media.queuePaused {
                    MenuCircle(tr("Продолжить"), symbol: "play.fill") {
                        media.prioritize(item)
                        media.setAllPaused(false)
                    }
                } else {
                    nextButton { media.prioritize(item) }
                }
                Button(tr("Отмена"), systemImage: "xmark") { media.cancel(item) }.labelStyle(.iconOnly)
            case .running:
                MenuCircle(media.downloadPaused ? tr("Продолжить") : tr("Пауза"),
                           symbol: media.downloadPaused ? "play.fill" : "pause.fill") {
                    media.setAllPaused(!media.downloadPaused)
                }
                Button(tr("Отмена"), systemImage: "xmark") { media.cancel(item) }.labelStyle(.iconOnly)
            case .done:
                if let file = item.file {
                    revealButton(file)
                }
                Button(tr("Убрать из списка"), systemImage: "xmark") { media.remove(item) }.labelStyle(.iconOnly)
            case .failed, .cancelled:
                Button(tr("Повторить"), systemImage: "arrow.clockwise") {
                    media.retry(item, folder: mediaFolder)
                }.labelStyle(.iconOnly)
                if FileManager.default.fileExists(atPath: item.workspace.path) {
                    Button(tr("Показать в Finder"), systemImage: "folder") {
                        NSWorkspace.shared.activateFileViewerSelecting([item.workspace])
                    }.labelStyle(.iconOnly)
                }
                Button(tr("Убрать из списка"), systemImage: "xmark") { media.remove(item) }.labelStyle(.iconOnly)
            }
        }
        .buttonStyle(RowActionStyle())
        .transferCard()
        .fileMenu(item.phase == .done ? item.file : nil, store: store)
    }

    private func revealButton(_ file: URL) -> some View {
        Button(tr("Показать в Finder"), systemImage: "folder") {
            if let error = FinderActions.perform(.reveal, on: file) { store.message = error }
        }.labelStyle(.iconOnly).help(tr("Показать в Finder"))
    }

    private func queuePositions(_ ids: [UUID]) -> [UUID: Int] {
        var positions: [UUID: Int] = [:]
        for (index, id) in ids.enumerated() { positions[id] = index }
        return positions
    }

    private func queueLabel(_ id: UUID, in ids: [UUID: Int]) -> String {
        guard let index = ids[id] else { return tr("В очереди") }
        return tr("В очереди") + " · " + String(index + 1) + "/" + String(ids.count)
    }

    private func nextButton(_ action: @escaping () -> Void) -> some View {
        let title = mediaText("Download next", "Скачать следующим", "Завантажити наступним")
        return Button(title, systemImage: "arrow.up.to.line", action: action)
            .labelStyle(.iconOnly).help(title)
    }

    private func webStatus(_ job: WebDownloads.Job) -> String {
        let speed = store.webDownloads.rateFor(job.id)
        var details = [bytes(job.written)]
        if let total = job.total, total > 0 {
            details[0] = percent(min(1, Double(job.written) / Double(total)))
        }
        if speed > 0 {
            details.append(rate(speed))
            if let total = job.total, total > job.written {
                let remaining = min(3599999, Int(ceil(Double(total - job.written) / Double(speed))))
                details.append(remaining >= 3600 ?
                    String(format: "%d:%02d:%02d", remaining / 3600, remaining / 60 % 60, remaining % 60) :
                    String(format: "%d:%02d", remaining / 60, remaining % 60))
            }
        }
        return details.joined(separator: " · ")
    }

    private func webRow(_ job: WebDownloads.Job, order: [UUID: Int]) -> some View {
        let downloads = store.webDownloads
        let status: String = switch job.state {
        case .queued: queueLabel(job.id, in: order)
        case .running: webStatus(job)
        case .waiting: tr("Ждём соединение…")
        case .paused: tr("На паузе")
        case .failed: job.failure.map { tr($0) + (job.diagnosticCode.map { " · " + $0 } ?? "") } ?? tr("Не удалось скачать файл. Проверь ссылку и подключение.")
        case .done: tr("Загружено") + " · " + bytes(job.written)
        }
        return HStack(spacing: MenuGrid.gutter) {
            Image(systemName: "arrow.down.doc").frame(width: MenuGrid.control)
            VStack(alignment: .leading, spacing: 3) {
                Text(job.name).font(.system(size: 14, weight: .semibold)).lineLimit(1).truncationMode(.middle).help(job.name)
                Text(status).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                if [.running, .waiting, .paused].contains(job.state), let total = job.total, total > 0 {
                    ProgressView(value: min(1, Double(job.written) / Double(total)))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .fileDrag(job.state == .done ? job.file : nil, store: store)
            switch job.state {
            case .done:
                if let file = job.file {
                    revealButton(file)
                }
                Button(tr("Убрать из списка"), systemImage: "xmark") {
                    if let recovered = downloads.forget(job) { NSWorkspace.shared.activateFileViewerSelecting([recovered]) }
                }.labelStyle(.iconOnly)
            case .running, .queued, .waiting:
                if job.state == .queued { nextButton { downloads.prioritize(job) } }
                MenuCircle(tr("Пауза"), symbol: "pause.fill") { downloads.pause(job) }
            case .failed, .paused:
                if downloads.hasCompleteStagedFile(job.id) {
                    Button(tr("Продолжить"), systemImage: "arrow.clockwise") { downloads.resume(job) }.labelStyle(.iconOnly)
                    Button(tr("Выбрать папку"), systemImage: "folder.badge.plus") {
                        let panel = NSOpenPanel()
                        panel.canChooseDirectories = true
                        panel.canChooseFiles = false
                        panel.canCreateDirectories = true
                        if panel.runModal() == .OK, let folder = panel.url { downloads.resume(job, destination: folder) }
                    }.labelStyle(.iconOnly)
                } else if job.restartRequired {
                    Menu {
                        Button(tr("Открыть ссылку в Safari")) { openInSafari(job.browserURL) }
                        Button(tr("Скачать заново"), role: .destructive) { downloads.resume(job, startOver: true) }
                        Button(tr("Убрать из списка")) {
                            if let recovered = downloads.forget(job) { NSWorkspace.shared.activateFileViewerSelecting([recovered]) }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle").accessibilityLabel(tr("Повторить"))
                    }.menuIndicator(.hidden).frame(width: 30, height: 32)
                } else {
                    Button(tr("Продолжить"), systemImage: "arrow.clockwise") { downloads.resume(job) }.labelStyle(.iconOnly)
                    Menu {
                        Button(tr("Открыть ссылку в Safari")) { openInSafari(job.browserURL) }
                        Button(tr("Скачать заново"), role: .destructive) { downloads.resume(job, startOver: true) }
                        Button(tr("Убрать из списка")) {
                            if let recovered = downloads.forget(job) { NSWorkspace.shared.activateFileViewerSelecting([recovered]) }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle").accessibilityLabel(tr("Повторить"))
                    }.menuIndicator(.hidden).frame(width: 30, height: 32)
                }
            }
        }
        .buttonStyle(RowActionStyle())
        .transferCard()
        .fileMenu(job.state == .done ? job.file : nil, store: store)
    }

    private func openInSafari(_ url: URL) {
        guard let safari = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Safari") else { return }
        NSWorkspace.shared.open([url], withApplicationAt: safari, configuration: .init()) { _, _ in }
    }

    private func goBack() {
        if store.settingsPresented {
            store.settingsPresented = false
        } else if store.draft != nil {
            guard !store.busy else { return }
            store.draft = nil
            store.message = nil
            store.nextImport()

        } else if store.inspector {
            store.inspector = false
        } else if store.magnetPrompt || store.addChoicesPresented {
            store.magnetPrompt = false
            store.addChoicesPresented = false
        } else if store.removalOptions != nil || store.expandedProblem != nil || store.armedRemoval != nil {
            store.removalOptions = nil
            store.expandedProblem = nil
            store.armedRemoval = nil
        } else if offeredMedia != nil {
            clearOffer()
        } else {
            dismiss()
        }
    }

    private var magnetURL: URL? {
        let text = store.magnetText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: text), url.scheme?.lowercased() == "magnet" else { return nil }
        return url
    }

    private var finished: [Transfer] {
        store.transfers.filter { $0.complete && !$0.verifying && [0,5,6].contains($0.status) }
    }

    private var clearPanel: some View {
        let torrents = finished.filter { includeSeeds || $0.paused }.map(\.hashString)
        let items = media.transfers.filter { $0.phase != .running && $0.phase != .queued }
        let jobs = store.webDownloads.jobs.filter { store.webDownloads.canClear($0) }
        let count = torrents.count + items.count + jobs.count
        return VStack(alignment: .leading, spacing: 12) {
            Text(tr("Очистить список?")).font(.headline)
            Text(tr("Уберём завершённые, отменённые и неудачные загрузки. Файлы и незаконченные загрузки останутся."))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if finished.contains(where: { !$0.paused }) {
                Toggle(tr("Остановить и убрать раздачи"), isOn: $includeSeeds)
            }
            HStack {
                Spacer()
                Button(tr("Отмена")) { clearing = false }
                Button(tr("Очистить") + " (\(count))") {
                    clearing = false
                    store.webDownloads.clearHistory(Set(jobs.map(\.id)))
                    media.clearHistory(Set(items.map(\.id)))
                    if !torrents.isEmpty {
                        let seeds = includeSeeds
                        changingDownloads = true
                        Task {
                            await store.clearFinished(Set(torrents), includeSeeds: seeds)
                            changingDownloads = false
                        }
                    }
                }.disabled(count == 0)
            }.buttonStyle(.glass)
        }
    }

    private var header: some View {
        PanelHeader(title: { ToreoWordmark() }) {
            let pause = canPause
            MenuCircle(pause ? tr("Приостановить все загрузки") : tr("Продолжить все загрузки"),
                       symbol: pause ? "pause.fill" : "play.fill") {
                changingDownloads = true
                Task {
                    media.setAllPaused(pause)
                    store.webDownloads.setAllPaused(pause)
                    if store.ready { await store.setDownloadsPaused(pause) }
                    changingDownloads = false
                }
            }
            .focusEffectDisabled()
            .disabled(changingDownloads || (!pause && !canResume))

        }
    }

    private var actions: some View {
        GlassEffectContainer(spacing: 0) {
            HStack(spacing: MenuGrid.gutter) {
                if store.magnetPrompt {
                    TextField("magnet:?xt=…", text: Bindable(store).magnetText)
                        .textFieldStyle(.plain)
                        .focused($magnetFocused)
                        .padding(.horizontal, 12)
                        .frame(height: MenuGrid.control)
                        .background(.thinMaterial, in: Capsule())
                        .overlay(Capsule().strokeBorder(.primary.opacity(0.12)))
                        .task {
                            // Wait one turn so the field is in the key window before taking focus.
                            await Task.yield()
                            magnetFocused = true
                        }
                        .onSubmit(submitMagnet)
                    MenuCircle(tr("Добавить magnet"), symbol: "arrow.right", action: submitMagnet)
                        .disabled(magnetURL == nil)
                    MenuCircle(tr("Закрыть"), symbol: "xmark", action: goBack)
                } else if store.addChoicesPresented {
                    InlineChoices {
                        Button(tr("Торрент-файл")) {
                            store.dismissTransientOptions()
                            if NSEvent.modifierFlags.contains(.option) {
                                store.chooseFileWithOptions()
                            } else {
                                store.chooseFile()
                            }
                        }
                        .keyboardShortcut("o")
                        .help(tr("С ⌥ — выбрать папку и файлы перед загрузкой"))
                        Button(tr("Magnet-ссылка")) {
                            store.dismissTransientOptions()
                            store.magnetText = ""
                            store.magnetPrompt = true
                        }
                        .keyboardShortcut("v", modifiers: [.command, .shift])
                    }
                    .padding(.leading, MenuGrid.control + 2 * MenuGrid.gutter)
                    MenuCircle(tr("Закрыть"), symbol: "xmark", action: store.dismissTransientOptions)
                } else {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        TextField(mediaText("Search or paste a link", "Поиск или ссылка", "Пошук або посилання"), text: $store.searchText)
                            .textFieldStyle(.plain)
                            .onSubmit(submitLink)
                    }
                    .padding(.horizontal, 12)
                    .frame(height: MenuGrid.control)
                    .background(.thinMaterial, in: Capsule())
                    .overlay(Capsule().strokeBorder(.primary.opacity(0.12)))
                    .contextMenu {
                        Button(tr("Открыть папку загрузки"), systemImage: "folder") {
                            let folder = URL(fileURLWithPath: store.preferences.downloadDir, isDirectory: true)
                            if NSWorkspace.shared.open(folder) { dismiss() }
                            else { store.message = tr("Не удалось открыть папку загрузки.") }
                        }
                    }
                    MenuCircle(tr("Добавить торрент"), symbol: "plus") {
                        store.dismissTransientOptions()
                        store.addChoicesPresented = true
                    }
                    MenuCircle("Очистить список", symbol: "trash") {
                        includeSeeds = false
                        clearing = true
                    }
                    .help(mediaText("Clear download history and keep files", "Очистить историю загрузок, сохранив файлы", "Очистити історію завантажень і зберегти файли"))
                    .disabled(changingDownloads || !store.searchText.isEmpty || (finished.isEmpty &&
                        !media.transfers.contains { $0.phase != .running && $0.phase != .queued } &&
                        !store.webDownloads.jobs.contains { $0.state == .done || ($0.state == .failed && $0.written == 0) }))
                }
            }
            .buttonStyle(ClearGlassButtonStyle())
            .frame(height: MenuGrid.control)
            .padding(.trailing, MenuGrid.cardInset)
            .animation(reduceMotion ? nil : MenuGrid.choiceAnimation, value: store.addChoicesPresented)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: store.magnetPrompt)
        }
    }

    private func queueWebLink(_ url: URL) -> Bool {
        if FileShare.isFolder(url) {
            store.message = mediaText("Paste a link to a single file.", "Это папка. Вставь ссылку на отдельный файл.", "Це папка. Встав посилання на окремий файл.")
            return false
        }
        guard store.webDownloads.enqueueDirect(url, folder: mediaFolder) else {
            store.message = mediaText("Download queue unavailable.", "Очередь загрузок недоступна.", "Черга завантажень недоступна.")
            return false
        }
        return true
    }

    private func submitLink() {
        let text = store.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if let link = pastedMedia {
            beginMedia(link, audio: link.site == "Mixcloud")
            return
        }
        if text.lowercased().hasPrefix("magnet:"), let url = URL(string: text) {
            store.enqueue([url])
        } else if let url = WebDownloads.directLink(text) {
            guard queueWebLink(url) else { return }
        } else {
            if text.contains("://") {
                store.message = mediaText("Paste one HTTP or HTTPS link.", "Вставь одну ссылку HTTP или HTTPS.", "Встав одне посилання HTTP або HTTPS.")
            }
            return
        }
        store.searchText = ""
        media.suggestion = nil
    }

    private func submitMagnet() {
        guard let url = magnetURL else { return }
        store.magnetPrompt = false
        store.enqueue([url])
    }
}

private struct MenuTransferRow: View {
    let transfer: Transfer
    var store: Store
    var dismiss: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false
    private var showingTrash: Bool { store.armedRemoval == transfer.hashString || showingOptions }
    private var showingOptions: Bool { store.removalOptions == transfer.hashString }
    private var showingProblem: Bool { store.expandedProblem == transfer.hashString }

    private var problem: String? {
        // Tracker messages stay in the tooltip and the context menu: the transfer itself keeps working.
        if transfer.hasLocalError { return transfer.errorString.isEmpty ? tr("Ошибка передачи") : transfer.errorString }
        if store.unavailableFiles.contains(transfer.hashString) { return tr("Скачанный файл недоступен") }
        return nil
    }

    var body: some View {
        HStack(spacing: 8) {
            MenuCircle(tr("Показать в Finder"), symbol: "folder") {
                dismiss()
                store.reveal(transfer)
            }
            if problem != nil && showingProblem && !showingOptions {
                problemActions
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .transition(.opacity)
            } else if showingOptions {
                InlineChoices {
                    Button(tr("Удалить торрент")) {
                        store.dismissTransientOptions()
                        store.command(transfer, "torrent_remove")
                    }
                    Button(tr("Удалить с файлами"), role: .destructive) {
                        store.dismissTransientOptions()
                        store.trash(transfer)
                    }
                    .foregroundStyle(.red)
                    .fontWeight(.semibold)
                    .disabled(transfer.metadataPercentComplete < 1)
                }
            } else {
                Button {
                    if transfer.complete || problem != nil {
                        let revealChoices = !showingTrash
                        store.dismissTransientOptions()
                        if revealChoices {
                            store.armedRemoval = transfer.hashString
                            store.removalOptions = transfer.hashString
                        }
                        store.expandedProblem = nil
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 4) {
                            Text(transfer.name)
                                .font(.system(size: 14, weight: .semibold))
                                .lineLimit(1)
                                .truncationMode(.tail)

                            Spacer(minLength: 4)
                            if transfer.metadataPercentComplete >= 1 && !transfer.complete {
                                Text(percent(transfer.percentDone))
                                    .font(.callout.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .fixedSize()
                            }
                        }
                        Text(metadata)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .help(trackerMessage ?? "")

                        GeometryReader { proxy in
                            Capsule().fill(.primary.opacity(0.14))
                                .overlay(alignment: .leading) {
                                    Capsule().fill(.primary.opacity(transfer.paused && !transfer.complete ? 0.50 : 0.85))
                                        .frame(width: proxy.size.width * min(1, max(0, transfer.percentDone)))
                                        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: transfer.percentDone)
                                }
                        }
                        .frame(height: 4)
                        .accessibilityHidden(true)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(ClearGlassButtonStyle(bordered: false))
                // A card of a running transfer has no tap action, so VoiceOver should not call it a button.
                .accessibilityRemoveTraits(transfer.complete || problem != nil ? AccessibilityTraits() : .isButton)
                .transition(.opacity)
            }
            if showingOptions {
                MenuCircle(tr("Закрыть"), symbol: "xmark", action: store.dismissTransientOptions)
            } else if showingTrash {
                MenuCircle(tr("Удаление торрента"), symbol: "trash", color: .red) {
                    store.removalOptions = transfer.hashString
                }
            } else if problem != nil {
                MenuCircle(tr("Проблема с передачей"), symbol: "exclamationmark.triangle",
                           color: .orange) {
                    store.expandedProblem = showingProblem ? nil : transfer.hashString
                }
            } else if transfer.complete {
                MenuCircle(tr("Открыть скачанные файлы"), symbol: "checkmark", color: .green) {
                    store.openCompleted(transfer)
                }
            } else {
                MenuCircle(transfer.paused ? tr("Продолжить") : tr("Приостановить"),
                           symbol: transfer.paused ? "play.fill" : "pause.fill") {
                    store.toggle(transfer)
                }
                .focusEffectDisabled()
            }
        }
        .transferCard(hovered: hovered)
        .onHover { hovered = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: hovered)
        .animation(reduceMotion ? nil : MenuGrid.choiceAnimation, value: showingOptions)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: showingProblem)
        .contextMenu {
            Button(tr("Показать файлы"), action: openDetails)
            if transfer.complete && !transfer.paused {
                Button(tr("Приостановить раздачу")) { store.toggle(transfer) }
            } else if transfer.complete {
                Button(tr("Продолжить раздачу")) { store.toggle(transfer) }
            }
            Button(tr("Проверить файлы")) { store.command(transfer, "torrent_verify") }
            if let trackerMessage {
                let title: String = tr("Повторить запрос к трекеру") + " — " + trackerMessage
                Button(title) {
                    store.command(transfer, "torrent_reannounce")
                }
            }
            Divider()
            Button(tr("Удалить торрент…"), role: .destructive) {
                store.armedRemoval = transfer.hashString
                store.removalOptions = transfer.hashString
            }
            Button(tr("Удалить с файлами"), role: .destructive) { store.trash(transfer) }
                .disabled(transfer.metadataPercentComplete < 1)
        }
    }

    private var trackerMessage: String? {
        guard transfer.hasTrackerIssue, !transfer.errorString.isEmpty else { return nil }
        return transfer.errorString
    }

    private var problemActions: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(problem ?? tr("Ошибка передачи"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Button(problemAction.title) {
                switch problemAction {
                case .chooseFolder: store.relocate(transfer)
                case .verify:
                    store.unavailableFiles.remove(transfer.hashString)
                    store.command(transfer, "torrent_verify")
                case .retry:
                    store.command(transfer, transfer.paused ? "torrent_start" : "torrent_reannounce")
                case .details: openDetails()
                }
            }
            .font(.caption)
            .buttonStyle(ClearGlassButtonStyle())
        }
    }

    private var problemAction: ProblemAction {
        ProblemAction.resolve(code: transfer.error, message: problem ?? "",
                              missingFile: store.unavailableFiles.contains(transfer.hashString))
    }

    private func openDetails() {
        store.selection = transfer.id
        store.inspector = true
    }

    private var metadata: String {
        if let problem { return problem }
        if transfer.status == 6 { return "\(tr("Раздача")) · \(rate(transfer.rateUpload))" }
        if transfer.complete { return "\(tr("Завершено")) · \(bytes(transfer.sizeWhenDone))" }
        if transfer.paused { return tr("Приостановлено") }
        if !transfer.downloading { return transfer.state }
        let completed = max(0, transfer.sizeWhenDone - transfer.leftUntilDone)
        return "\(bytes(completed)) \(tr("из")) \(bytes(transfer.sizeWhenDone)) · \(rate(transfer.rateDownload))"
    }
}

enum MenuGrid {
    static let cardInset: CGFloat = 12
    static let gutter: CGFloat = 8
    static let control: CGFloat = 40
    static let titleSize: CGFloat = 24
    static let choiceWidth: CGFloat = 112
    static let choiceAnimation = Animation.easeInOut(duration: 0.2)
}

private struct InlineChoices<Choices: View>: View {
    @ViewBuilder var choices: () -> Choices

    var body: some View {
        HStack(spacing: MenuGrid.gutter, content: choices)
            .font(.system(size: 11, weight: .medium))
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .buttonStyle(ClearGlassButtonStyle(inlineChoice: true))
            .frame(maxWidth: .infinity)
            .transition(.opacity)
    }
}

struct MenuCircle: View {
    let title: String
    let symbol: String
    @Environment(\.colorScheme) private var scheme
    let color: Color?
    let action: () -> Void

    /// Pass `localized: false` for user data such as file names.
    init(_ title: String, symbol: String, color: Color? = nil, localized: Bool = true,
         action: @escaping () -> Void) {
        self.title = localized ? tr(title) : title
        self.symbol = symbol
        self.color = color
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .labelStyle(.iconOnly)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(color ?? (scheme == .dark ? Color.white.opacity(0.92) : Color.black.opacity(0.82)))
                .frame(width: MenuGrid.control, height: MenuGrid.control)
        }
        .buttonStyle(ClearGlassButtonStyle(compact: true))
        .focusEffectDisabled()
        .help(title)
    }
}

private struct RowActionStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .medium))
            .frame(width: 30, height: 32)
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}

struct ClearGlassButtonStyle: ButtonStyle {
    var compact = false
    var horizontalInset: CGFloat = 12
    var verticalInset: CGFloat = 6
    var bordered = true
    var inlineChoice = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let label = configuration.label
            .opacity(configuration.isPressed ? 0.78 : 1)
            .scaleEffect(!reduceMotion && configuration.isPressed ? 0.96 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: configuration.isPressed)
        if inlineChoice {
            label
                .padding(.horizontal, 6)
                .frame(width: MenuGrid.choiceWidth, height: MenuGrid.control)
                .contentShape(Capsule())
                .glassEffect(.clear.interactive(), in: .capsule)
        } else if bordered {
            label
                .padding(.horizontal, compact ? 0 : horizontalInset)
                .padding(.vertical, compact ? 0 : verticalInset)
                .contentShape(Capsule())
                .glassEffect(.clear.interactive(), in: .capsule)
        } else {
            label
        }
    }
}


enum ProblemAction {
    case retry, verify, chooseFolder, details

    var title: String {
        switch self {
        case .retry: tr("Повторить")
        case .verify: tr("Проверить файл")
        case .chooseFolder: tr("Выбрать папку")
        case .details: tr("Подробнее")
        }
    }

    /// Transmission is built without NLS, so its messages are always English.
    /// Toreo's own localized texts are passed as flags and never parsed.
    static func resolve(code: Int, message: String, missingFile: Bool) -> Self {
        if missingFile { return .verify }
        let text = message.lowercased()
        if ["set location", "no data found", "permission", "read-only", "no space", "not a directory"]
            .contains(where: text.contains) {
            return .chooseFolder
        }
        if ["not found", "no such file", "missing"].contains(where: text.contains) {
            return .verify
        }
        if code == 1 || code == 2 { return .retry }
        return .details
    }
}

struct PanelHeader<Title: View, Controls: View>: View {
    let title: Title
    @ViewBuilder var controls: () -> Controls

    init(@ViewBuilder title: () -> Title, @ViewBuilder controls: @escaping () -> Controls) {
        self.title = title()
        self.controls = controls
    }

    var body: some View {
        HStack(spacing: 8) {
            title.font(.system(size: MenuGrid.titleSize, weight: .bold))
            Spacer(minLength: 8)
            controls()
        }
        .frame(height: MenuGrid.control)
        .padding(.trailing, MenuGrid.cardInset)
    }
}

extension PanelHeader where Title == Text {
    init(_ title: String, @ViewBuilder controls: @escaping () -> Controls) {
        self.init(title: { Text(tr(title)) }, controls: controls)
    }
}

extension View {
    func transferCard(hovered: Bool = false) -> some View {
        self.padding(.horizontal, MenuGrid.cardInset)
            .frame(height: 60)
            .background(.primary.opacity(hovered ? 0.08 : 0.05), in: RoundedRectangle(cornerRadius: 26))
    }
}

private extension View {
    @ViewBuilder func fileDrag(_ file: URL?, store: Store) -> some View {
        if let file {
            self.contentShape(Rectangle()).onDrag {
                if let provider = FinderActions.provider(file) { return provider }
                store.message = tr("Файл перемещён или недоступен.")
                return NSItemProvider()
            }
        } else { self }
    }

    @ViewBuilder func fileMenu(_ file: URL?, store: Store) -> some View {
        if let file {
            self.contextMenu {
                Button(tr("Показать в Finder"), systemImage: "folder") {
                    if let error = FinderActions.perform(.reveal, on: file) { store.message = error }
                }
                Divider()
                Button(tr("Скопировать файл"), systemImage: "doc.on.doc") {
                    if let error = FinderActions.perform(.copyFile, on: file) { store.message = error }
                }
                Button(tr("Скопировать путь"), systemImage: "link") {
                    if let error = FinderActions.perform(.copyPath, on: file) { store.message = error }
                }
            }
        } else { self }
    }
}
