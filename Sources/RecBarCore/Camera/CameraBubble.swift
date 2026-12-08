@preconcurrency import AVFoundation
import AppKit

/// A round, draggable camera preview that floats above other windows.
/// It is deliberately *included* in Display and Area recordings, so the camera
/// appears in the video without any compositing work.
@MainActor
final class CameraBubble {
    private static let sizes: [CGFloat] = [150, 210, 290]
    private static let originKey = "cameraBubbleOrigin"
    private static let sizeKey = "cameraBubbleSizeIndex"

    private let panel: BubblePanel
    private let previewView: PreviewView
    private let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "com.rafay.recbar.camera")
    private var currentDeviceID: String?
    private var sizeIndex: Int

    var windowID: CGWindowID { CGWindowID(panel.windowNumber) }
    var isVisible: Bool { panel.isVisible }

    init() {
        sizeIndex = min(max(UserDefaults.standard.integer(forKey: Self.sizeKey), 0), Self.sizes.count - 1)
        if UserDefaults.standard.object(forKey: Self.sizeKey) == nil { sizeIndex = 1 }
        let side = Self.sizes[sizeIndex]

        panel = BubblePanel(
            contentRect: NSRect(x: 0, y: 0, width: side, height: side),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .statusBar
        panel.isFloatingPanel = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]

        previewView = PreviewView(frame: NSRect(x: 0, y: 0, width: side, height: side), session: session)
        panel.contentView = previewView
        previewView.onDoubleClick = { [weak self] in self?.cycleSize() }
        panel.onMoved = { [weak self] in self?.saveOrigin() }

        session.sessionPreset = .high
    }

    func show(deviceID: String?) {
        configure(deviceID: deviceID)
        if !panel.isVisible {
            panel.setFrameOrigin(restoredOrigin(for: Self.sizes[sizeIndex]))
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.2
                panel.animator().alphaValue = 1
            }
        }
        let session = self.session
        sessionQueue.async { if !session.isRunning { session.startRunning() } }
    }

    func hide() {
        panel.orderOut(nil)
        let session = self.session
        sessionQueue.async { if session.isRunning { session.stopRunning() } }
    }

    private func configure(deviceID: String?) {
        let wanted = deviceID ?? DeviceCatalog.defaultCameraID
        guard wanted != currentDeviceID || session.inputs.isEmpty else { return }
        currentDeviceID = wanted
        let session = self.session
        sessionQueue.async {
            session.beginConfiguration()
            session.inputs.forEach { session.removeInput($0) }
            let device = wanted.flatMap { AVCaptureDevice(uniqueID: $0) } ?? AVCaptureDevice.default(for: .video)
            if let device, let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) {
                session.addInput(input)
            }
            session.commitConfiguration()
        }
    }

    private func cycleSize() {
        sizeIndex = (sizeIndex + 1) % Self.sizes.count
        UserDefaults.standard.set(sizeIndex, forKey: Self.sizeKey)
        let side = Self.sizes[sizeIndex]
        let old = panel.frame
        let frame = NSRect(x: old.midX - side / 2, y: old.midY - side / 2, width: side, height: side)
        panel.setFrame(clamped(frame), display: true, animate: true)
        previewView.frame = NSRect(x: 0, y: 0, width: side, height: side)
        saveOrigin()
    }

    private func saveOrigin() {
        UserDefaults.standard.set(NSStringFromPoint(panel.frame.origin), forKey: Self.originKey)
    }

    private func restoredOrigin(for side: CGFloat) -> NSPoint {
        if let s = UserDefaults.standard.string(forKey: Self.originKey) {
            let p = NSPointFromString(s)
            let frame = NSRect(origin: p, size: NSSize(width: side, height: side))
            if NSScreen.screens.contains(where: { $0.visibleFrame.intersects(frame) }) { return clamped(frame).origin }
        }
        let vf = NSScreen.main?.visibleFrame ?? .zero
        return NSPoint(x: vf.minX + 32, y: vf.minY + 32)
    }

    private func clamped(_ frame: NSRect) -> NSRect {
        guard let vf = (NSScreen.screens.first { $0.visibleFrame.intersects(frame) } ?? NSScreen.main)?.visibleFrame else { return frame }
        var f = frame
        f.origin.x = min(max(f.minX, vf.minX), vf.maxX - f.width)
        f.origin.y = min(max(f.minY, vf.minY), vf.maxY - f.height)
        return f
    }
}

private final class BubblePanel: NSPanel {
    var onMoved: (() -> Void)?
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        onMoved?()
    }
}

private final class PreviewView: NSView {
    var onDoubleClick: (() -> Void)?
    private let previewLayer: AVCaptureVideoPreviewLayer
    private let ring = CAShapeLayer()

    init(frame: NSRect, session: AVCaptureSession) {
        previewLayer = AVCaptureVideoPreviewLayer(session: session)
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false

        previewLayer.videoGravity = .resizeAspectFill
        previewLayer.masksToBounds = true
        previewLayer.backgroundColor = NSColor.black.cgColor
        if let connection = previewLayer.connection, connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = true
        }
        layer?.addSublayer(previewLayer)

        ring.fillColor = nil
        ring.strokeColor = NSColor.white.withAlphaComponent(0.55).cgColor
        ring.lineWidth = 2.5
        layer?.addSublayer(ring)
        layoutLayers()
    }

    required init?(coder: NSCoder) { nil }

    override var frame: NSRect {
        didSet { layoutLayers() }
    }

    override func layout() {
        super.layout()
        layoutLayers()
    }

    private func layoutLayers() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        previewLayer.frame = bounds
        previewLayer.cornerRadius = bounds.width / 2
        ring.frame = bounds
        ring.path = CGPath(ellipseIn: bounds.insetBy(dx: 1.25, dy: 1.25), transform: nil)
        CATransaction.commit()
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { true }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { onDoubleClick?() } else { super.mouseDown(with: event) }
    }
}
