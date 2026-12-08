import AppKit

/// Wires the app together: preferences, recorder, menu bar item and the global hotkey.
@MainActor
public final class RecBarApplication {
    private let prefs: PreferencesStore
    private let recorder: RecorderController
    private let statusBar: StatusBarController
    private let hotKey: GlobalHotKeyManager

    public init() {
        prefs = PreferencesStore()
        recorder = RecorderController(prefs: prefs)
        statusBar = StatusBarController(recorder: recorder, prefs: prefs)

        let recorder = self.recorder
        hotKey = GlobalHotKeyManager { recorder.primaryAction() }
        hotKey.setEnabled(prefs.globalHotKeyEnabled)
        prefs.onHotKeySettingChanged = { [hotKey] enabled in hotKey.setEnabled(enabled) }
    }

    public func shutdown() {
        recorder.shutdown()
    }
}
