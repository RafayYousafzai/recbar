import AppKit
import QuartzCore
import SwiftUI

/// Borderless, non-activating panel used for every RecBar surface (menu panel, HUD, toast, countdown).
final class LiquidGlassPanel: NSPanel {
    var onEscapePressed: (() -> Void)?
    var allowsKey = true

    override var canBecomeKey: Bool { allowsKey }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onEscapePressed?()
    }
}

final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private final class PassThroughView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Draws a soft rounded shadow only outside the card, so the translucent glass is never darkened.
private final class ExteriorRoundedShadowView: NSView {
    var cardFrameInSelf: NSRect = .zero { didSet { needsLayout = true } }
    var cornerRadius: CGFloat = 22

    private let shadowCaster = CALayer()
    private let cutoutMask = CAShapeLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        guard let root = layer else { return }
        shadowCaster.shadowColor = NSColor.black.cgColor
        shadowCaster.shadowOpacity = 0.26
        shadowCaster.shadowRadius = 15
        shadowCaster.shadowOffset = CGSize(width: 0, height: -6)
        root.addSublayer(shadowCaster)
        cutoutMask.fillRule = .evenOdd
        root.mask = cutoutMask
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shadowCaster.frame = bounds
        let cardPath = CGPath(roundedRect: cardFrameInSelf, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
        shadowCaster.shadowPath = cardPath
        let maskPath = CGMutablePath()
        maskPath.addRect(bounds.insetBy(dx: -40, dy: -40))
        maskPath.addPath(cardPath)
        cutoutMask.frame = bounds
        cutoutMask.path = maskPath
        CATransaction.commit()
    }
}

/// Hosts SwiftUI content on a Liquid Glass card (NSGlassEffectView on macOS 26+,
/// a HUD-material NSVisualEffectView before that) with a hairline rim and an exterior shadow.
@MainActor
final class GlassWindow<Content: View> {
    static var marginSide: CGFloat { 24 }
    static var marginTop: CGFloat { 6 }
    static var marginBottom: CGFloat { 28 }

    let panel: LiquidGlassPanel
    let hosting: FirstMouseHostingView<Content>
    private let shadowView: ExteriorRoundedShadowView
    private let cornerRadius: CGFloat

    init(rootView: Content, cornerRadius: CGFloat = 22, level: NSWindow.Level = .statusBar, movable: Bool = false) {
        self.cornerRadius = cornerRadius
        let hosting = FirstMouseHostingView(rootView: rootView)
        hosting.translatesAutoresizingMaskIntoConstraints = false
        self.hosting = hosting

        let cardSize = hosting.fittingSize
        let total = NSSize(
            width: cardSize.width + Self.marginSide * 2,
            height: cardSize.height + Self.marginTop + Self.marginBottom
        )

        let panel = LiquidGlassPanel(
            contentRect: NSRect(origin: .zero, size: total),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = level
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isMovable = movable
        panel.isMovableByWindowBackground = movable
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        self.panel = panel

        let container = NSView(frame: NSRect(origin: .zero, size: total))
        container.wantsLayer = true

        let shadow = ExteriorRoundedShadowView(frame: container.bounds)
        shadow.translatesAutoresizingMaskIntoConstraints = false
        shadow.cornerRadius = cornerRadius
        container.addSubview(shadow)
        self.shadowView = shadow

        let card: NSView
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView(frame: .zero)
            glass.translatesAutoresizingMaskIntoConstraints = false
            glass.style = .regular
            glass.cornerRadius = cornerRadius
            if #available(macOS 27.0, *) { glass.effectIsInteractive = false }
            glass.contentView = hosting
            NSLayoutConstraint.activate([
                hosting.leadingAnchor.constraint(equalTo: glass.leadingAnchor),
                hosting.trailingAnchor.constraint(equalTo: glass.trailingAnchor),
                hosting.topAnchor.constraint(equalTo: glass.topAnchor),
                hosting.bottomAnchor.constraint(equalTo: glass.bottomAnchor)
            ])
            card = glass
        } else {
            let blur = NSVisualEffectView(frame: .zero)
            blur.translatesAutoresizingMaskIntoConstraints = false
            blur.material = .hudWindow
            blur.blendingMode = .behindWindow
            blur.state = .active
            blur.wantsLayer = true
            blur.layer?.cornerRadius = cornerRadius
            blur.layer?.cornerCurve = .continuous
            blur.layer?.masksToBounds = true
            blur.addSubview(hosting)
            NSLayoutConstraint.activate([
                hosting.leadingAnchor.constraint(equalTo: blur.leadingAnchor),
                hosting.trailingAnchor.constraint(equalTo: blur.trailingAnchor),
                hosting.topAnchor.constraint(equalTo: blur.topAnchor),
                hosting.bottomAnchor.constraint(equalTo: blur.bottomAnchor)
            ])
            card = blur
        }
        container.addSubview(card)

        let rim = PassThroughView(frame: .zero)
        rim.translatesAutoresizingMaskIntoConstraints = false
        rim.wantsLayer = true
        rim.layer?.cornerRadius = cornerRadius
        rim.layer?.cornerCurve = .continuous
        rim.layer?.borderWidth = 0.75
        rim.layer?.borderColor = NSColor.white.withAlphaComponent(0.22).cgColor
        container.addSubview(rim)

        NSLayoutConstraint.activate([
            shadow.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            shadow.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            shadow.topAnchor.constraint(equalTo: container.topAnchor),
            shadow.bottomAnchor.constraint(equalTo: container.bottomAnchor),

            card.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: Self.marginSide),
            card.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -Self.marginSide),
            card.topAnchor.constraint(equalTo: container.topAnchor, constant: Self.marginTop),
            card.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -Self.marginBottom),

            rim.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            rim.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            rim.topAnchor.constraint(equalTo: card.topAnchor),
            rim.bottomAnchor.constraint(equalTo: card.bottomAnchor)
        ])
        panel.contentView = container
    }

    /// The card's current SwiftUI size.
    func fittingCardSize() -> NSSize {
        hosting.invalidateIntrinsicContentSize()
        hosting.layoutSubtreeIfNeeded()
        return hosting.fittingSize
    }

    /// Positions the window so the visible card's frame is `cardFrame` (screen coordinates).
    func place(cardFrame: NSRect, display: Bool = true) {
        shadowView.cardFrameInSelf = NSRect(
            x: Self.marginSide, y: Self.marginBottom, width: cardFrame.width, height: cardFrame.height
        )
        let frame = NSRect(
            x: cardFrame.minX - Self.marginSide,
            y: cardFrame.minY - Self.marginBottom,
            width: cardFrame.width + Self.marginSide * 2,
            height: cardFrame.height + Self.marginTop + Self.marginBottom
        )
        panel.setFrame(frame, display: display)
    }

    /// The visible card's frame in screen coordinates.
    var cardFrame: NSRect {
        let f = panel.frame
        return NSRect(
            x: f.minX + Self.marginSide,
            y: f.minY + Self.marginBottom,
            width: f.width - Self.marginSide * 2,
            height: f.height - Self.marginTop - Self.marginBottom
        )
    }

    func show(makeKey: Bool = false, animated: Bool = true) {
        if animated {
            panel.alphaValue = 0
            if makeKey { panel.makeKeyAndOrderFront(nil) } else { panel.orderFrontRegardless() }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.16
                panel.animator().alphaValue = 1
            }
        } else {
            panel.alphaValue = 1
            if makeKey { panel.makeKeyAndOrderFront(nil) } else { panel.orderFrontRegardless() }
        }
    }

    func hide(animated: Bool = true) {
        guard panel.isVisible else { return }
        guard animated else {
            panel.orderOut(nil)
            return
        }
        let p = panel
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.14
            p.animator().alphaValue = 0
        }, completionHandler: {
            MainActor.assumeIsolated {
                p.orderOut(nil)
                p.alphaValue = 1
            }
        })
    }
}
