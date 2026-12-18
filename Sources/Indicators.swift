import AppKit
import SwiftUI

@MainActor
final class Indicators: NSObject, NSPopoverDelegate {
    private weak var store: Store?
    private var item: NSStatusItem?
    private let popover = NSPopover()
    private var statusIcon: MenuBarIcon?
    private var lastClose: TimeInterval = 0
    var completionPending: Bool { statusIcon?.completionPending == true }
    private let completionSound: @MainActor () -> Void

    init(store: Store, completionSound: @escaping @MainActor () -> Void = Indicators.playCompletionSound) {
        self.store = store
        self.completionSound = completionSound
        super.init()
        popover.behavior = .transient
        popover.delegate = self
        popover.animates = false
        let controller = NSHostingController(rootView: LocalizedPanel(store: store, dismiss: { [weak self] in
            self?.popover.performClose(nil)
        }, contentSizeChanged: { [weak self] size in
            self?.resizeContent(to: size)
        }))
        controller.sizingOptions = []
        popover.contentViewController = controller

    }

    func update(from store: Store) {
        if item == nil {
            let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            status.button?.target = self
            status.button?.action = #selector(togglePopover)
            status.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
            status.button?.imagePosition = .imageOnly
            item = status
            if let button = status.button {
                button.toolTip = nil
                statusIcon = MenuBarIcon(button: button, completionSound: completionSound)
            }
        }
        let length = store.menuBarShowsSpeeds ? NSStatusItem.variableLength : NSStatusItem.squareLength
        if item?.length != length { item?.length = length }
        statusIcon?.setShowsSpeeds(store.menuBarShowsSpeeds, download: store.down, upload: store.up)
        var items = store.transfers.map {
            MenuBarIcon.Activity(hashString: $0.hashString, downloading: $0.downloading,
                                 complete: $0.complete, hasLocalError: $0.hasLocalError, verifying: $0.verifying)
        }
        for job in store.webDownloads.jobs {
            items.append(.init(hashString: "web-" + job.id.uuidString, downloading: job.state == .running,
                               complete: job.state == .done, hasLocalError: job.state == .failed, verifying: false))
        }
        let media = MediaSession.shared
        for job in media.transfers {
            items.append(.init(hashString: "media-" + job.id.uuidString,
                               downloading: job.phase == .running && !media.downloadPaused,
                               complete: job.phase == .done, hasLocalError: job.phase == .failed || job.phase == .cancelled,
                               verifying: false))
        }
        statusIcon?.update(transfers: items)
    }

    @objc private func togglePopover() {
        let event = NSApp.currentEvent
        let settings = event?.type == .rightMouseUp ||
            (event?.type == .leftMouseUp && event?.modifierFlags.contains(.control) == true)
        handleStatusClick(settings: settings)
    }

    func handleStatusClick(settings: Bool) {
        guard let store else { return }
        if !settings && completionPending { acknowledgeCompletion() }
        if popover.isShown && store.settingsPresented == settings {
            popover.close()
            return
        }
        // A transient panel may already have closed on mouse-down.
        if !popover.isShown && lastWasSettings == settings &&
            ProcessInfo.processInfo.systemUptime - lastClose < 0.30 { return }
        store.settingsPresented = settings
        showPanel()
    }

    private var lastWasSettings = false

    func popoverDidClose(_ notification: Notification) {
        lastWasSettings = store?.settingsPresented == true
        lastClose = ProcessInfo.processInfo.systemUptime
        store?.settingsPresented = false
    }

    func showPanel() {
        present(activate: true)
    }

    private func present(activate: Bool) {
        guard let button = item?.button, let window = button.window,
              let host = popover.contentViewController?.view else { return }
        if activate && !NSApp.isActive { _ = NSRunningApplication.current.activate(options: []) }
        popover.appearance = NSApp.effectiveAppearance
        window.contentView?.layoutSubtreeIfNeeded()
        host.layoutSubtreeIfNeeded()
        resizeContent(to: host.fittingSize)
        if !popover.isShown {
            // An empty rect tracks the entire button, including changes in speed mode.
            popover.show(relativeTo: .zero, of: button, preferredEdge: .minY)
        }
        if activate { host.window?.makeKey() }
    }

    // The clipboard feature is explicitly enabled by the owner. Offer the
    // choices without activating Toreo or moving keyboard focus.
    func offerMediaFormats() {
        guard !popover.isShown else { return }
        present(activate: false)
    }

    private func resizeContent(to size: CGSize) {
        let requested = NSSize(width: 384, height: ceil(size.height))
        guard requested.height > 0,
              abs(popover.contentSize.height - requested.height) > 0.5 ||
              abs(popover.contentSize.width - requested.width) > 0.5 else { return }
        popover.contentSize = requested
    }

    private static let completionAudio = NSSound(named: NSSound.Name("Pop"))?.copy() as? NSSound

    private static func playCompletionSound() {
        guard let sound = completionAudio else { return }
        sound.volume = 0.25
        sound.play()
    }

    func acknowledgeCompletion() {
        statusIcon?.acknowledgeCompletion()
    }

    func showPopoverForSnapshot() -> NSWindow? {
        guard item?.button?.window != nil else { return nil }
        // Keep the test window open if the host changes focus while taking a snapshot.
        popover.behavior = .applicationDefined
        showPanel()
        return popover.contentViewController?.view.window
    }

    func checkPanelPlacement() throws {
        guard let button = item?.button, let statusWindow = button.window,
              let host = popover.contentViewController?.view, let window = host.window else {
            throw RillError("Панель не открыта.")
        }
        let anchor = statusWindow.convertToScreen(button.convert(button.bounds, to: nil))
        let gap = anchor.minY - window.frame.maxY
        guard abs(gap) < 24, abs(host.bounds.width - 384) < 2,
              abs(host.bounds.height - popover.contentSize.height) < 2 else {
            throw RillError("Неверная геометрия панели: gap=\(gap), host=\(host.bounds), content=\(popover.contentSize)")
        }
        print("PASS panel anchor gap=\(gap), content=\(popover.contentSize)")
    }

    func reset() {
        popover.performClose(nil)
        statusIcon?.stop()
        statusIcon = nil
        if let item {
            NSStatusBar.system.removeStatusItem(item)
            self.item = nil
        }
    }

    var statusIconIsVisible: Bool { item?.button?.image != nil }
    var statusIconIsTemplate: Bool { item?.button?.image?.isTemplate == true }
    var popoverHasTextFocus: Bool { popover.contentViewController?.view.window?.firstResponder is NSTextView }
    var statusButtonForSnapshot: NSStatusBarButton? { item?.button }
    var popoverIsShown: Bool { popover.isShown }
}



private struct LocalizedPanel: View {
    var store: Store
    var dismiss: () -> Void
    var contentSizeChanged: (CGSize) -> Void

    var body: some View {
        MenuPanel(store: store, dismiss: dismiss)
            .environment(\.locale, store.language.locale)
            .id(store.language)
            .onGeometryChange(for: CGSize.self, of: { $0.size }, action: contentSizeChanged)
    }
}
