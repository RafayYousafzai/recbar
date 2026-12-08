@preconcurrency import AVFoundation
import AppKit
import Combine
@preconcurrency import ScreenCaptureKit
import SwiftUI

/// Owns the recording flow: permissions, choosing a target, countdown, capture, HUD and the saved toast.
@MainActor
public final class RecorderController: ObservableObject {
    public enum Phase: Equatable {
        case idle, preparing, selecting, countdown(Int), recording, paused, saving

        public var isCapturing: Bool { self == .recording || self == .paused }
    }

    @Published public private(set) var phase: Phase = .idle {
        didSet { if phase != oldValue { onPhaseChanged?() } }
    }
    @Published public private(set) var elapsed: Double = 0
    @Published public private(set) var microphones: [CaptureDevice] = []
    @Published public private(set) var cameras: [CaptureDevice] = []
    @Published public private(set) var screenPermissionGranted = Permissions.hasScreenRecording

    public let prefs: PreferencesStore
    /// Phase changed (update the menu bar icon).
    public var onPhaseChanged: (() -> Void)?
    /// Elapsed time changed while recording (update the menu bar timer).
    public var onTick: (() -> Void)?
    /// A recording is about to start (close the menu panel).
    public var onWillStart: (() -> Void)?

    private var engine: RecordingEngine?
    private var overlay: SelectionOverlay?
    private var countdownWindow: GlassWindow<CountdownView>?
    private var countdownCancelled = false
    private var hud: GlassWindow<RecordingHUDView>?
    private var areaFrame: AreaFrameWindow?
    private let toastModel = ToastModel()
    private var toast: GlassWindow<ToastView>?
    private var toastDismissTask: Task<Void, Never>?
    private var cameraBubble: CameraBubble?
    private var timer: Timer?
    private var cancellables: Set<AnyCancellable> = []

    public init(prefs: PreferencesStore) {
        self.prefs = prefs
        // Never turn the camera on by itself at launch.
        prefs.cameraEnabled = false

        prefs.$cameraEnabled.combineLatest(prefs.$cameraDeviceID)
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] enabled, deviceID in
                self?.updateCameraBubble(enabled: enabled, deviceID: deviceID)
            }
            .store(in: &cancellables)

        let center = NotificationCenter.default
        for name in [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification] {
            center.publisher(for: name)
                .receive(on: RunLoop.main)
                .sink { [weak self] _ in self?.refreshDevices() }
                .store(in: &cancellables)
        }

        toastModel.onClose = { [weak self] in self?.hideToast() }
    }

    // MARK: - Panel support

    public func refreshDevices() {
        microphones = DeviceCatalog.microphones()
        cameras = DeviceCatalog.cameras()
    }

    public func refreshPermission() {
        screenPermissionGranted = Permissions.hasScreenRecording
    }

    public func requestScreenPermission() {
        if !Permissions.requestScreenRecording() {
            Permissions.openPrivacySettings("Privacy_ScreenCapture")
        }
        refreshPermission()
    }

    public func chooseSaveFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        panel.directoryURL = prefs.saveFolder
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url {
            prefs.saveFolder = url
        }
    }

    // MARK: - Hotkey / menu bar

    public func primaryAction() {
        switch phase {
        case .idle: startFlow()
        case .recording, .paused: stop()
        case .countdown: cancelCountdown()
        case .selecting: overlay?.cancel()
        case .preparing, .saving: break
        }
    }

    // MARK: - Flow

    public func startFlow() {
        guard phase == .idle else {
            if phase.isCapturing { stop() }
            return
        }
        onWillStart?()
        hideToast()
        phase = .preparing
        Task { await runFlow() }
    }

    private func runFlow() async {
        // 1. Screen Recording permission.
        refreshPermission()
        if !screenPermissionGranted {
            Permissions.requestScreenRecording()
            refreshPermission()
            guard screenPermissionGranted else {
                phase = .idle
                showError(RecBarError.screenPermissionDenied.localizedDescription, pane: "Privacy_ScreenCapture")
                return
            }
        }

        // 2. Microphone permission (recording continues without it if denied).
        var useMic = prefs.micEnabled
        if useMic, !(await Permissions.request(.audio)) {
            useMic = false
            showError("Microphone access is off, so this recording won't include your voice.", pane: "Privacy_Microphone")
        }

        // 3. Choose what to record.
        let selection: SelectionResult?
        if prefs.mode == .display, NSScreen.screens.count == 1, let screen = NSScreen.screens.first {
            selection = .display(screen)
        } else {
            phase = .selecting
            selection = await select(mode: prefs.mode)
        }
        guard let selection else {
            phase = .idle
            return
        }

        // 4. Countdown.
        if prefs.countdownEnabled {
            guard await runCountdown(on: selection.screen) else {
                phase = .idle
                return
            }
        }

        // 5. Record.
        phase = .preparing
        await begin(selection, useMic: useMic)
    }

    private func select(mode: CaptureMode) async -> SelectionResult? {
        let candidates = mode == .window ? WindowCandidates.current() : []
        return await withCheckedContinuation { cont in
            let overlay = SelectionOverlay(mode: mode, candidates: candidates)
            self.overlay = overlay
            overlay.begin { [weak self] result in
                self?.overlay = nil
                cont.resume(returning: result)
            }
        }
    }

    private func runCountdown(on screen: NSScreen) async -> Bool {
        countdownCancelled = false
        let window = countdownWindow ?? GlassWindow(rootView: CountdownView(recorder: self), cornerRadius: 30, level: .screenSaver)
        countdownWindow = window
        window.panel.onEscapePressed = { [weak self] in self?.cancelCountdown() }
        phase = .countdown(3)
        let size = window.fittingCardSize()
        let vf = screen.frame
        window.place(cardFrame: NSRect(x: vf.midX - size.width / 2, y: vf.midY - size.height / 2, width: size.width, height: size.height))
        NSApp.activate(ignoringOtherApps: true)
        window.show(makeKey: true)

        for n in [3, 2, 1] {
            phase = .countdown(n)
            try? await Task.sleep(for: .seconds(1))
            if countdownCancelled { break }
        }
        window.hide(animated: false)
        return !countdownCancelled
    }

    private func cancelCountdown() {
        countdownCancelled = true
        countdownWindow?.hide(animated: false)
    }

    private func begin(_ selection: SelectionResult, useMic: Bool) async {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            let pid = ProcessInfo.processInfo.processIdentifier
            let ownApps = content.applications.filter { $0.processID == pid }
            let keepWindows: [SCWindow]
            if let bubble = cameraBubble, bubble.isVisible {
                keepWindows = content.windows.filter { $0.windowID == bubble.windowID }
            } else {
                keepWindows = []
            }

            let filter: SCContentFilter
            var sourceRect: CGRect?
            let pointSize: CGSize

            switch selection {
            case .display(let screen):
                guard let display = content.displays.first(where: { $0.displayID == screen.displayID }) else {
                    throw RecBarError.targetUnavailable
                }
                filter = SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: keepWindows)
                pointSize = filter.contentRect.size
            case .window(let id, _):
                guard let window = content.windows.first(where: { $0.windowID == id }) else {
                    throw RecBarError.targetUnavailable
                }
                filter = SCContentFilter(desktopIndependentWindow: window)
                pointSize = filter.contentRect.size
            case .area(let screen, let rect):
                guard let display = content.displays.first(where: { $0.displayID == screen.displayID }) else {
                    throw RecBarError.targetUnavailable
                }
                filter = SCContentFilter(display: display, excludingApplications: ownApps, exceptingWindows: keepWindows)
                let local = CaptureGeometry.displayLocalRect(cocoaRect: rect, screenFrame: screen.frame)
                sourceRect = local
                pointSize = local.size
            }

            let pixels = CaptureGeometry.outputPixelSize(
                pointSize: pointSize,
                scale: CGFloat(filter.pointPixelScale),
                cap: prefs.resolution.bounds
            )

            let folder = prefs.saveFolder.creatingDirectoryIfNeeded()
            guard FileManager.default.isWritableFile(atPath: folder.path) else {
                throw RecBarError.writerSetupFailed("RecBar can't write to “\(folder.lastPathComponent)”. Choose another folder in Options.")
            }

            let configuration = RecordingConfiguration(
                outputURL: RecordingFileNamer.fileURL(in: folder),
                pixelWidth: pixels.width,
                pixelHeight: pixels.height,
                fps: prefs.frameRate.rawValue,
                codec: prefs.codec,
                captureSystemAudio: prefs.systemAudioEnabled,
                captureMicrophone: useMic,
                microphoneDeviceID: prefs.micDeviceID,
                showsCursor: prefs.showCursor,
                sourceRect: sourceRect
            )
            let engine = RecordingEngine(configuration: configuration)
            engine.onUnexpectedStop = { [weak self] result in
                self?.finish(result)
            }
            try await engine.start(filter: filter)
            self.engine = engine
            elapsed = 0
            phase = .recording
            showHUD(on: selection.screen)
            if case .area(_, let rect) = selection {
                let frame = AreaFrameWindow(around: rect)
                frame.orderFrontRegardless()
                areaFrame = frame
            }
            startTimer()
        } catch {
            phase = .idle
            let nsError = error as NSError
            if nsError.domain == SCStreamErrorDomain, nsError.code == SCStreamError.userDeclined.rawValue {
                showError(RecBarError.screenPermissionDenied.localizedDescription, pane: "Privacy_ScreenCapture")
            } else {
                showError(error.localizedDescription, pane: nil)
            }
        }
    }

    public func togglePause() {
        guard let engine else { return }
        if phase == .recording {
            engine.pause()
            phase = .paused
        } else if phase == .paused {
            engine.resume()
            phase = .recording
        }
    }

    public func stop() {
        guard phase.isCapturing, let engine else { return }
        phase = .saving
        tearDownRecordingUI()
        Task {
            do {
                finish(.success(try await engine.stop()))
            } catch {
                finish(.failure(error))
            }
        }
    }

    public func discard() {
        guard phase.isCapturing, let engine else { return }
        phase = .saving
        tearDownRecordingUI()
        Task {
            await engine.cancel()
            self.engine = nil
            phase = .idle
        }
    }

    private func finish(_ result: Result<URL, Error>) {
        tearDownRecordingUI()
        engine = nil
        phase = .idle
        switch result {
        case .success(let url):
            showSaved(url)
        case .failure(let error):
            showError(error.localizedDescription, pane: nil)
        }
    }

    public func shutdown() {
        if phase.isCapturing, let engine {
            // Best effort: finish the file before quitting.
            let done = DispatchSemaphore(value: 0)
            Task.detached {
                _ = try? await engine.stop()
                done.signal()
            }
            _ = done.wait(timeout: .now() + 3)
        }
        cameraBubble?.hide()
    }

    // MARK: - Recording UI

    private func showHUD(on screen: NSScreen) {
        let hud = self.hud ?? GlassWindow(rootView: RecordingHUDView(recorder: self), cornerRadius: 21, level: .statusBar, movable: true)
        self.hud = hud
        hud.panel.allowsKey = false
        let size = hud.fittingCardSize()
        let vf = screen.visibleFrame
        hud.place(cardFrame: NSRect(x: vf.midX - size.width / 2, y: vf.minY + 22, width: size.width, height: size.height))
        hud.show()
    }

    private func tearDownRecordingUI() {
        stopTimer()
        hud?.hide()
        areaFrame?.orderOut(nil)
        areaFrame = nil
    }

    private func startTimer() {
        stopTimer()
        let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let engine = self.engine else { return }
                let value = engine.elapsedSeconds
                if Int(value) != Int(self.elapsed) {
                    self.elapsed = value
                    self.onTick?()
                }
            }
        }
        t.tolerance = 0.1
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    // MARK: - Camera

    private func updateCameraBubble(enabled: Bool, deviceID: String?) {
        guard enabled else {
            cameraBubble?.hide()
            return
        }
        Task {
            guard await Permissions.request(.video) else {
                prefs.cameraEnabled = false
                showError("Camera access is off.", pane: "Privacy_Camera")
                return
            }
            guard prefs.cameraEnabled else { return }
            let bubble = cameraBubble ?? CameraBubble()
            cameraBubble = bubble
            bubble.show(deviceID: deviceID)
        }
    }

    // MARK: - Toasts

    private func showSaved(_ url: URL) {
        toastModel.thumbnail = nil
        Task {
            let asset = AVURLAsset(url: url)
            let duration = (try? await asset.load(.duration))?.seconds ?? 0
            let bytes = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            presentToast(ToastContent(kind: .saved(url, duration: duration, bytes: bytes)), seconds: 8)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 320, height: 200)
            if let (image, _) = try? await generator.image(at: CMTime(seconds: min(0.5, duration / 2), preferredTimescale: 600)) {
                toastModel.thumbnail = NSImage(cgImage: image, size: .zero)
            }
        }
    }

    private func showError(_ message: String, pane: String?) {
        presentToast(ToastContent(kind: .error(message, settingsPane: pane)), seconds: 12)
    }

    private func presentToast(_ content: ToastContent, seconds: Double) {
        toastModel.content = content
        let toast = self.toast ?? GlassWindow(rootView: ToastView(model: toastModel), cornerRadius: 20, level: .statusBar)
        self.toast = toast
        toast.panel.allowsKey = false
        let size = toast.fittingCardSize()
        let screen = NSScreen.screens.first ?? NSScreen.main!
        let vf = screen.visibleFrame
        toast.place(cardFrame: NSRect(x: vf.maxX - size.width - 14, y: vf.maxY - size.height - 10, width: size.width, height: size.height))
        toast.show()

        toastDismissTask?.cancel()
        toastDismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self else { return }
            // Don't vanish from under the pointer.
            while let toast = self.toast, toast.panel.frame.contains(NSEvent.mouseLocation) {
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
            }
            self.hideToast()
        }
    }

    private func hideToast() {
        toastDismissTask?.cancel()
        toast?.hide()
    }
}

extension SelectionResult {
    var screen: NSScreen {
        switch self {
        case .display(let s), .window(_, let s), .area(let s, _): return s
        }
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }
}
