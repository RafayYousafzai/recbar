import AppKit
import SwiftUI

@MainActor
final class StatusBarController: NSObject {
    private let recorder: RecorderController
    private let prefs: PreferencesStore
    private let statusItem: NSStatusItem
    private var glass: GlassWindow<PanelView>!
    private var globalClickMonitor: Any?
    private var isPanelVisible = false

    init(recorder: RecorderController, prefs: PreferencesStore) {
        self.recorder = recorder
        self.prefs = prefs
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()

        let view = PanelView(recorder: recorder, prefs: prefs, onLayoutChanged: { [weak self] in
            DispatchQueue.main.async { self?.syncPanelSize() }
        })
        glass = GlassWindow(rootView: view, cornerRadius: 22, level: .statusBar)
        glass.panel.onEscapePressed = { [weak self] in self?.closePanel() }

        if let button = statusItem.button {
            button.target = self
            button.action = #selector(handleClick(_:))
            button.sendAction(on: [.leftMouseDown, .rightMouseUp])
            button.imagePosition = .imageLeading
        }

        recorder.onWillStart = { [weak self] in self?.closePanel() }
        recorder.onPhaseChanged = { [weak self] in self?.refreshStatusItem() }
        recorder.onTick = { [weak self] in self?.refreshStatusItem() }
        refreshStatusItem()
    }

    // MARK: - Menu bar item

    private func refreshStatusItem() {
        guard let button = statusItem.button else { return }
        let time = RecordingFileNamer.formatDuration(recorder.elapsed)
        let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        switch recorder.phase {
        case .recording:
            button.image = Self.recordingIcon
            button.attributedTitle = NSAttributedString(string: " \(time)", attributes: [.font: font])
            button.toolTip = "Recording — click to stop (⌥⌘R)"
        case .paused:
            button.image = Self.pausedIcon
            button.attributedTitle = NSAttributedString(string: " \(time)", attributes: [.font: font])
            button.toolTip = "Paused — click to stop"
        case .saving:
            button.image = Self.idleIcon
            button.title = ""
            button.toolTip = "Saving…"
        default:
            button.image = Self.idleIcon
            button.title = ""
            button.toolTip = "RecBar"
        }
    }

    /// Ring + dot, drawn as a template so it matches the menu bar.
    static let idleIcon: NSImage = {
        let img = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            NSColor.black.set()
            let ring = NSBezierPath(ovalIn: NSRect(x: 2.75, y: 2.75, width: 12.5, height: 12.5))
            ring.lineWidth = 1.45
            ring.stroke()
            NSBezierPath(ovalIn: NSRect(x: 6, y: 6, width: 6, height: 6)).fill()
            return true
        }
        img.isTemplate = true
        return img
    }()

    static let recordingIcon: NSImage = {
        let img = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            NSColor(red: 1, green: 0.271, blue: 0.227, alpha: 1).setFill()
            NSBezierPath(ovalIn: NSRect(x: 4, y: 4, width: 10, height: 10)).fill()
            return true
        }
        img.isTemplate = false
        return img
    }()

    static let pausedIcon: NSImage = {
        let img = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: NSRect(x: 5, y: 4, width: 2.8, height: 10), xRadius: 1, yRadius: 1).fill()
            NSBezierPath(roundedRect: NSRect(x: 10.2, y: 4, width: 2.8, height: 10), xRadius: 1, yRadius: 1).fill()
            return true
        }
        img.isTemplate = true
        return img
    }()

    @objc private func handleClick(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        let isRightClick = event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true

        if isRightClick {
            closePanel()
            showContextMenu()
            return
        }
        switch recorder.phase {
        case .recording, .paused:
            recorder.stop()
        case .idle:
            isPanelVisible ? closePanel() : openPanel()
        default:
            recorder.primaryAction()
        }
    }

    // MARK: - Panel

    func togglePanel() {
        isPanelVisible ? closePanel() : openPanel()
    }

    private func openPanel() {
        guard let button = statusItem.button else { return }
        recorder.refreshDevices()
        recorder.refreshPermission()
        glass.place(cardFrame: cardFrame(below: button))
        glass.show(makeKey: true, animated: false)
        isPanelVisible = true
        button.highlight(true)
        installDismissMonitor()
    }

    func closePanel() {
        guard isPanelVisible else { return }
        isPanelVisible = false
        statusItem.button?.highlight(false)
        removeDismissMonitor()
        glass.hide(animated: false)
    }

    private func syncPanelSize() {
        guard isPanelVisible, let button = statusItem.button else { return }
        let frame = cardFrame(below: button)
        if abs(frame.height - glass.cardFrame.height) > 0.5 {
            glass.place(cardFrame: frame)
        }
    }

    private func cardFrame(below button: NSStatusBarButton) -> NSRect {
        let size = glass.fittingCardSize()
        guard let window = button.window else { return NSRect(origin: .zero, size: size) }
        let buttonRect = window.convertToScreen(button.convert(button.bounds, to: nil))
        let screenFrame = window.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .zero
        var x = (buttonRect.midX - size.width / 2).rounded()
        x = min(x, screenFrame.maxX - size.width - 8)
        x = max(x, screenFrame.minX + 8)
        let y = (buttonRect.minY - size.height - GlassWindow<PanelView>.marginTop).rounded()
        return NSRect(x: x, y: y, width: size.width, height: size.height)
    }

    private func installDismissMonitor() {
        removeDismissMonitor()
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            let location = NSEvent.mouseLocation
            Task { @MainActor [weak self] in
                guard let self, self.isPanelVisible else { return }
                if self.glass.panel.frame.contains(location) { return }
                if let button = self.statusItem.button, let w = button.window,
                   w.convertToScreen(button.convert(button.bounds, to: nil)).insetBy(dx: -4, dy: -4).contains(location) {
                    return
                }
                self.closePanel()
            }
        }
    }

    private func removeDismissMonitor() {
        if let m = globalClickMonitor {
            NSEvent.removeMonitor(m)
            globalClickMonitor = nil
        }
    }

    // MARK: - Context menu

    private func showContextMenu() {
        let menu = NSMenu()
        switch recorder.phase {
        case .recording, .paused:
            menu.addItem(item(recorder.phase == .paused ? "Resume" : "Pause", #selector(pauseAction)))
            menu.addItem(item("Stop and Save", #selector(stopAction)))
        default:
            menu.addItem(item("New Recording", #selector(startAction), key: "r"))
        }
        menu.addItem(.separator())
        menu.addItem(item("Open Recordings Folder", #selector(openFolderAction)))
        menu.addItem(.separator())
        menu.addItem(item("Quit RecBar", #selector(quitAction), key: "q"))
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    private func item(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.target = self
        return i
    }

    @objc private func startAction() { recorder.startFlow() }
    @objc private func pauseAction() { recorder.togglePause() }
    @objc private func stopAction() { recorder.stop() }
    @objc private func openFolderAction() { NSWorkspace.shared.open(prefs.saveFolder.creatingDirectoryIfNeeded()) }
    @objc private func quitAction() { NSApp.terminate(nil) }
}
