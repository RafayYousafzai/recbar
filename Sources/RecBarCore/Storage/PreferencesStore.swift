import Combine
import Foundation
import ServiceManagement

public enum CaptureMode: String, CaseIterable, Sendable {
    case display, window, area

    public var title: String {
        switch self {
        case .display: return "Display"
        case .window: return "Window"
        case .area: return "Area"
        }
    }

    public var symbol: String {
        switch self {
        case .display: return "display"
        case .window: return "macwindow"
        case .area: return "rectangle.dashed"
        }
    }
}

public enum FrameRate: Int, CaseIterable, Sendable {
    case fps30 = 30, fps60 = 60
    public var title: String { "\(rawValue) fps" }
}

public enum ResolutionCap: String, CaseIterable, Sendable {
    case native, p1080, p720

    public var title: String {
        switch self {
        case .native: return "Native"
        case .p1080: return "1080p"
        case .p720: return "720p"
        }
    }

    /// Bounding box (long × short side) or `nil` for native.
    public var bounds: CGSize? {
        switch self {
        case .native: return nil
        case .p1080: return CGSize(width: 1920, height: 1080)
        case .p720: return CGSize(width: 1280, height: 720)
        }
    }
}

public enum VideoCodec: String, CaseIterable, Sendable {
    case hevc, h264
    public var title: String { self == .hevc ? "HEVC" : "H.264" }
}

@MainActor
public final class PreferencesStore: ObservableObject {
    private enum Keys {
        static let mode = "captureMode"
        static let micEnabled = "micEnabled"
        static let micDeviceID = "micDeviceID"
        static let systemAudioEnabled = "systemAudioEnabled"
        static let cameraEnabled = "cameraEnabled"
        static let cameraDeviceID = "cameraDeviceID"
        static let frameRate = "frameRate"
        static let resolution = "resolution"
        static let codec = "codec"
        static let showCursor = "showCursor"
        static let countdown = "countdownEnabled"
        static let saveFolder = "saveFolderPath"
        static let hotKey = "globalHotKeyEnabled"
    }

    private let defaults: UserDefaults

    @Published public var mode: CaptureMode { didSet { defaults.set(mode.rawValue, forKey: Keys.mode) } }
    @Published public var micEnabled: Bool { didSet { defaults.set(micEnabled, forKey: Keys.micEnabled) } }
    @Published public var micDeviceID: String? { didSet { defaults.set(micDeviceID, forKey: Keys.micDeviceID) } }
    @Published public var systemAudioEnabled: Bool { didSet { defaults.set(systemAudioEnabled, forKey: Keys.systemAudioEnabled) } }
    @Published public var cameraEnabled: Bool { didSet { defaults.set(cameraEnabled, forKey: Keys.cameraEnabled) } }
    @Published public var cameraDeviceID: String? { didSet { defaults.set(cameraDeviceID, forKey: Keys.cameraDeviceID) } }
    @Published public var frameRate: FrameRate { didSet { defaults.set(frameRate.rawValue, forKey: Keys.frameRate) } }
    @Published public var resolution: ResolutionCap { didSet { defaults.set(resolution.rawValue, forKey: Keys.resolution) } }
    @Published public var codec: VideoCodec { didSet { defaults.set(codec.rawValue, forKey: Keys.codec) } }
    @Published public var showCursor: Bool { didSet { defaults.set(showCursor, forKey: Keys.showCursor) } }
    @Published public var countdownEnabled: Bool { didSet { defaults.set(countdownEnabled, forKey: Keys.countdown) } }
    @Published public var saveFolder: URL { didSet { defaults.set(saveFolder.path, forKey: Keys.saveFolder) } }
    @Published public var globalHotKeyEnabled: Bool {
        didSet {
            defaults.set(globalHotKeyEnabled, forKey: Keys.hotKey)
            onHotKeySettingChanged?(globalHotKeyEnabled)
        }
    }

    public var onHotKeySettingChanged: ((Bool) -> Void)?

    public static var defaultSaveFolder: URL {
        FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first!
            .appendingPathComponent("RecBar", isDirectory: true)
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        func bool(_ key: String, _ fallback: Bool) -> Bool {
            defaults.object(forKey: key) == nil ? fallback : defaults.bool(forKey: key)
        }
        mode = CaptureMode(rawValue: defaults.string(forKey: Keys.mode) ?? "") ?? .display
        micEnabled = bool(Keys.micEnabled, true)
        micDeviceID = defaults.string(forKey: Keys.micDeviceID)
        systemAudioEnabled = bool(Keys.systemAudioEnabled, true)
        cameraEnabled = bool(Keys.cameraEnabled, false)
        cameraDeviceID = defaults.string(forKey: Keys.cameraDeviceID)
        frameRate = FrameRate(rawValue: defaults.integer(forKey: Keys.frameRate)) ?? .fps60
        resolution = ResolutionCap(rawValue: defaults.string(forKey: Keys.resolution) ?? "") ?? .native
        codec = VideoCodec(rawValue: defaults.string(forKey: Keys.codec) ?? "") ?? .hevc
        showCursor = bool(Keys.showCursor, true)
        countdownEnabled = bool(Keys.countdown, true)
        if let path = defaults.string(forKey: Keys.saveFolder), !path.isEmpty {
            saveFolder = URL(fileURLWithPath: path, isDirectory: true)
        } else {
            saveFolder = Self.defaultSaveFolder
        }
        globalHotKeyEnabled = bool(Keys.hotKey, true)
    }

    public var launchAtLoginEnabled: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            objectWillChange.send()
            do {
                if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                // Fails when running unbundled (swift run / swift test).
            }
        }
    }
}
