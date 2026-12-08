import AppKit

/// Only created and consumed on the main actor.
public enum SelectionResult: @unchecked Sendable {
    case display(NSScreen)
    case window(CGWindowID, NSScreen)
    /// Area in AppKit global coordinates, clamped to one screen.
    case area(NSScreen, CGRect)
}

struct WindowCandidate {
    let id: CGWindowID
    let frame: CGRect // AppKit global coordinates
    let title: String
}

enum WindowCandidates {
    /// On-screen app windows, front to back (CGWindowList order), excluding RecBar's own.
    static func current() -> [WindowCandidate] {
        guard let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return [] }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let ownPID = ProcessInfo.processInfo.processIdentifier
        return info.compactMap { w in
            guard
                (w[kCGWindowLayer as String] as? Int) == 0,
                let pid = w[kCGWindowOwnerPID as String] as? pid_t, pid != ownPID,
                let number = w[kCGWindowNumber as String] as? CGWindowID,
                let boundsDict = w[kCGWindowBounds as String] as? NSDictionary,
                let bounds = CGRect(dictionaryRepresentation: boundsDict),
                bounds.width >= 60, bounds.height >= 40
            else { return nil }
            if let alpha = w[kCGWindowAlpha as String] as? Double, alpha < 0.05 { return nil }
            let owner = w[kCGWindowOwnerName as String] as? String ?? ""
            let name = w[kCGWindowName as String] as? String ?? ""
            let title = name.isEmpty ? owner : "\(owner) — \(name)"
            return WindowCandidate(
                id: number,
                frame: CaptureGeometry.cocoaRect(fromQuartz: bounds, primaryScreenHeight: primaryHeight),
                title: title
            )
        }
    }
}

/// Full-screen, transparent overlays (one per display) for picking what to record.
@MainActor
final class SelectionOverlay {
    let mode: CaptureMode
    let candidates: [WindowCandidate]
    private var windows: [OverlayWindow] = []
    private var completion: ((SelectionResult?) -> Void)?

    // Shared state across all screens.
    var mouse: CGPoint = NSEvent.mouseLocation
    var dragStart: CGPoint?
    var dragRect: CGRect?
    var dragScreen: NSScreen?

    init(mode: CaptureMode, candidates: [WindowCandidate] = []) {
        self.mode = mode
        self.candidates = candidates
    }

    func begin(completion: @escaping (SelectionResult?) -> Void) {
        self.completion = completion
        for screen in NSScreen.screens {
            let win = OverlayWindow(screen: screen, overlay: self)
            windows.append(win)
            win.orderFrontRegardless()
        }
        NSApp.activate(ignoringOtherApps: true)
        let key = windows.first { $0.screen == NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } } ?? windows.first
        key?.makeKey()
        refresh()
    }

    var hoveredWindow: WindowCandidate? {
        candidates.first { $0.frame.contains(mouse) }
    }

    var hoveredScreen: NSScreen? {
        NSScreen.screens.first { $0.frame.contains(mouse) }
    }

    func refresh() {
        windows.forEach { $0.contentView?.needsDisplay = true }
    }

    func cancel() { finish(nil) }

    func finish(_ result: SelectionResult?) {
        let done = completion
        completion = nil
        windows.forEach { $0.orderOut(nil) }
        windows.removeAll()
        done?(result)
    }

    // MARK: - Events (global AppKit coordinates)

    func mouseMoved(to point: CGPoint) {
        mouse = point
        refresh()
    }

    func mouseDown(at point: CGPoint) {
        mouse = point
        switch mode {
        case .display:
            if let screen = hoveredScreen { finish(.display(screen)) }
        case .window:
            if let w = hoveredWindow {
                let screen = NSScreen.screens.max { a, b in
                    a.frame.intersection(w.frame).area < b.frame.intersection(w.frame).area
                } ?? NSScreen.main!
                finish(.window(w.id, screen))
            }
        case .area:
            dragStart = point
            dragScreen = hoveredScreen
            dragRect = nil
        }
    }

    func mouseDragged(to point: CGPoint) {
        mouse = point
        guard mode == .area, let start = dragStart, let screen = dragScreen else { return }
        let clamped = CGPoint(
            x: min(max(point.x, screen.frame.minX), screen.frame.maxX),
            y: min(max(point.y, screen.frame.minY), screen.frame.maxY)
        )
        dragRect = CaptureGeometry.normalizedSelection(from: start, to: clamped)
        refresh()
    }

    func mouseUp(at point: CGPoint) {
        guard mode == .area else { return }
        defer { dragStart = nil }
        guard let rect = dragRect, let screen = dragScreen,
              rect.width >= CaptureGeometry.minimumSelectionSide,
              rect.height >= CaptureGeometry.minimumSelectionSide else {
            dragRect = nil
            refresh()
            return
        }
        finish(.area(screen, rect))
    }
}

private extension CGRect {
    var area: CGFloat { isNull ? 0 : width * height }
}

private final class OverlayWindow: NSWindow {
    init(screen: NSScreen, overlay: SelectionOverlay) {
        super.init(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        setFrame(screen.frame, display: false)
        level = .screenSaver
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = false
        acceptsMouseMovedEvents = true
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        contentView = OverlayView(frame: NSRect(origin: .zero, size: screen.frame.size), overlay: overlay)
    }

    override var canBecomeKey: Bool { true }
}

private final class OverlayView: NSView {
    private unowned let overlay: SelectionOverlay
    private var tracking: NSTrackingArea?

    init(frame: NSRect, overlay: SelectionOverlay) {
        self.overlay = overlay
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) { nil }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .activeAlways, .inVisibleRect, .cursorUpdate, .mouseEnteredAndExited],
            owner: self
        )
        addTrackingArea(area)
        tracking = area
    }

    override func cursorUpdate(with event: NSEvent) {
        (overlay.mode == .area ? NSCursor.crosshair : NSCursor.pointingHand).set()
    }

    override func mouseEntered(with event: NSEvent) {
        window?.makeKey()
        cursorUpdate(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { overlay.cancel() } else { super.keyDown(with: event) }
    }

    override func mouseMoved(with event: NSEvent) { overlay.mouseMoved(to: NSEvent.mouseLocation) }
    override func mouseDown(with event: NSEvent) { overlay.mouseDown(at: NSEvent.mouseLocation) }
    override func mouseDragged(with event: NSEvent) { overlay.mouseDragged(to: NSEvent.mouseLocation) }
    override func mouseUp(with event: NSEvent) { overlay.mouseUp(at: NSEvent.mouseLocation) }
    override func rightMouseDown(with event: NSEvent) { overlay.cancel() }

    private var screenOrigin: CGPoint { window?.frame.origin ?? .zero }

    private func local(_ rect: CGRect) -> CGRect {
        rect.offsetBy(dx: -screenOrigin.x, dy: -screenOrigin.y)
    }

    override func draw(_ dirtyRect: NSRect) {
        let dim = NSColor.black.withAlphaComponent(0.28)
        let highlight: CGRect?
        var label: String?

        switch overlay.mode {
        case .display:
            let isHovered = overlay.hoveredScreen?.frame.origin == screenOrigin
            highlight = isHovered ? bounds : nil
            label = isHovered ? "Click to record this display" : nil
        case .window:
            if let w = overlay.hoveredWindow {
                highlight = local(w.frame)
                label = w.title
            } else {
                highlight = nil
            }
        case .area:
            if let rect = overlay.dragRect {
                highlight = local(rect)
                label = "\(Int(rect.width)) × \(Int(rect.height))"
            } else {
                highlight = nil
            }
        }

        // Dim everything except the highlighted region.
        let path = NSBezierPath(rect: bounds)
        if let h = highlight, overlay.mode != .display {
            path.append(NSBezierPath(roundedRect: h, xRadius: overlay.mode == .window ? 10 : 0, yRadius: overlay.mode == .window ? 10 : 0))
            path.windingRule = .evenOdd
        }
        dim.setFill()
        if overlay.mode == .display && highlight != nil {
            NSColor.white.withAlphaComponent(0.08).setFill()
        }
        path.fill()

        if let h = highlight {
            let border = NSBezierPath(
                roundedRect: overlay.mode == .display ? h.insetBy(dx: 3, dy: 3) : h.insetBy(dx: -1, dy: -1),
                xRadius: overlay.mode == .area ? 0 : 10,
                yRadius: overlay.mode == .area ? 0 : 10
            )
            border.lineWidth = overlay.mode == .display ? 4 : 2
            if overlay.mode == .area { border.setLineDash([6, 4], count: 2, phase: 0) }
            NSColor.white.withAlphaComponent(0.92).setStroke()
            border.stroke()
        }

        // Crosshair guides while choosing an area.
        if overlay.mode == .area, overlay.dragRect == nil, bounds.contains(overlay.mouse.applying(.init(translationX: -screenOrigin.x, y: -screenOrigin.y))) {
            let p = CGPoint(x: overlay.mouse.x - screenOrigin.x, y: overlay.mouse.y - screenOrigin.y)
            let guide = NSBezierPath()
            guide.move(to: CGPoint(x: 0, y: p.y)); guide.line(to: CGPoint(x: bounds.maxX, y: p.y))
            guide.move(to: CGPoint(x: p.x, y: 0)); guide.line(to: CGPoint(x: p.x, y: bounds.maxY))
            guide.lineWidth = 0.5
            NSColor.white.withAlphaComponent(0.45).setStroke()
            guide.stroke()
        }

        // Hint at the centre of the screen under the mouse; label next to the highlight.
        let isMouseScreen = overlay.hoveredScreen?.frame.origin == screenOrigin
        if let label, let h = highlight {
            let anchor = overlay.mode == .display
                ? CGPoint(x: h.midX, y: h.midY)
                : CGPoint(x: h.midX, y: max(h.minY - 22, 20))
            drawPill(label, centeredAt: anchor, large: overlay.mode == .display)
        }
        if isMouseScreen, highlight == nil || overlay.mode == .display {
            let hint: String
            switch overlay.mode {
            case .display: hint = "Esc to cancel"
            case .window: hint = "Click a window to record it  ·  Esc to cancel"
            case .area: hint = "Drag to select an area  ·  Esc to cancel"
            }
            drawPill(hint, centeredAt: CGPoint(x: bounds.midX, y: overlay.mode == .display ? bounds.midY - 46 : bounds.midY), large: false)
        }
    }

    private func drawPill(_ text: String, centeredAt center: CGPoint, large: Bool) {
        let font = NSFont.systemFont(ofSize: large ? 15 : 12.5, weight: .semibold)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.white]
        let string = NSAttributedString(string: text.count > 70 ? String(text.prefix(70)) + "…" : text, attributes: attrs)
        let size = string.size()
        let padX: CGFloat = large ? 18 : 13, padY: CGFloat = large ? 10 : 7
        let rect = CGRect(
            x: center.x - size.width / 2 - padX, y: center.y - size.height / 2 - padY,
            width: size.width + padX * 2, height: size.height + padY * 2
        )
        let pill = NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2)
        NSColor.black.withAlphaComponent(0.62).setFill()
        pill.fill()
        NSColor.white.withAlphaComponent(0.18).setStroke()
        pill.lineWidth = 0.75
        pill.stroke()
        string.draw(at: CGPoint(x: rect.minX + padX, y: rect.minY + padY))
    }
}
