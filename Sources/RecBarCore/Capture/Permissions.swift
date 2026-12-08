@preconcurrency import AVFoundation
import AppKit
import CoreGraphics

public struct CaptureDevice: Identifiable, Hashable, Sendable {
    public let id: String // AVCaptureDevice.uniqueID
    public let name: String
}

public enum Permissions {
    public static var hasScreenRecording: Bool { CGPreflightScreenCaptureAccess() }

    /// Shows the system prompt the first time; afterwards macOS only lets the user change it in Settings.
    @discardableResult
    public static func requestScreenRecording() -> Bool { CGRequestScreenCaptureAccess() }

    public static func request(_ type: AVMediaType) async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: type) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: type)
        default: return false
        }
    }

    public static func isDenied(_ type: AVMediaType) -> Bool {
        let status = AVCaptureDevice.authorizationStatus(for: type)
        return status == .denied || status == .restricted
    }

    @MainActor
    public static func openPrivacySettings(_ pane: String) {
        // pane: "Privacy_ScreenCapture", "Privacy_Microphone", "Privacy_Camera"
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }
}

public enum DeviceCatalog {
    public static func microphones() -> [CaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone], mediaType: .audio, position: .unspecified)
            .devices.map { CaptureDevice(id: $0.uniqueID, name: $0.localizedName) }
    }

    public static func cameras() -> [CaptureDevice] {
        AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera],
            mediaType: .video, position: .unspecified
        ).devices.map { CaptureDevice(id: $0.uniqueID, name: $0.localizedName) }
    }

    public static var defaultMicrophoneID: String? { AVCaptureDevice.default(for: .audio)?.uniqueID }
    public static var defaultCameraID: String? { AVCaptureDevice.default(for: .video)?.uniqueID }
}
