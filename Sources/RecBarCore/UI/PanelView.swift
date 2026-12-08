import AppKit
import SwiftUI

struct PanelView: View {
    @ObservedObject var recorder: RecorderController
    @ObservedObject var prefs: PreferencesStore
    var onLayoutChanged: () -> Void = {}

    @State private var showOptions = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header

            if !recorder.screenPermissionGranted {
                permissionBanner
            }

            GlassSegmented(
                options: CaptureMode.allCases,
                selection: $prefs.mode,
                title: \.title,
                symbol: \.symbol
            )

            sourcesCard

            if showOptions {
                optionsCard
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            Button(action: recorder.startFlow) {
                HStack(spacing: 8) {
                    Circle().fill(.white).frame(width: 9, height: 9)
                    Text(recordTitle)
                    if prefs.globalHotKeyEnabled { Keycap(text: "⌥⌘R") }
                }
            }
            .buttonStyle(RecordButtonStyle())
            .keyboardShortcut(.return, modifiers: [])
        }
        .padding(14)
        .frame(width: 300)
        .onChange(of: showOptions) { _, _ in onLayoutChanged() }
        .onChange(of: recorder.screenPermissionGranted) { _, _ in onLayoutChanged() }
        .onChange(of: prefs.mode) { _, _ in onLayoutChanged() }
        .onChange(of: prefs.cameraEnabled) { _, _ in onLayoutChanged() }
    }

    private var recordTitle: String {
        switch prefs.mode {
        case .display: return NSScreen.screens.count > 1 ? "Choose Display" : "Record Screen"
        case .window: return "Choose Window"
        case .area: return "Select Area"
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("RecBar").font(RB.title(13))
            Spacer()
            Button {
                NSWorkspace.shared.open(prefs.saveFolder.creatingDirectoryIfNeeded())
            } label: {
                Image(systemName: "folder")
            }
            .buttonStyle(GlassIconButtonStyle(size: 24))
            .help("Open recordings folder")

            Button {
                withAnimation(.snappy(duration: 0.22)) { showOptions.toggle() }
            } label: {
                Image(systemName: "slider.horizontal.3")
            }
            .buttonStyle(GlassIconButtonStyle(tint: showOptions ? Color.primary : nil, size: 24))
            .help("Options")
        }
    }

    private var permissionBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "lock.shield").font(.system(size: 15, weight: .medium)).foregroundStyle(RB.red)
            VStack(alignment: .leading, spacing: 2) {
                Text("Screen Recording is off").font(RB.body(11.5))
                Text("Allow RecBar in Privacy & Security.").font(RB.caption(10.5)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            Button("Allow") { recorder.requestScreenPermission() }
                .buttonStyle(GlassPillButtonStyle())
        }
        .padding(10)
        .frostedGlassCard()
    }

    // MARK: - Sources

    private var sourcesCard: some View {
        VStack(spacing: 0) {
            SourceRow(
                symbol: prefs.micEnabled ? "mic.fill" : "mic.slash",
                title: "Microphone",
                isOn: $prefs.micEnabled,
                devices: recorder.microphones,
                selectedID: $prefs.micDeviceID,
                defaultName: "System Default"
            )
            divider
            SourceRow(
                symbol: prefs.systemAudioEnabled ? "speaker.wave.2.fill" : "speaker.slash",
                title: "System Audio",
                isOn: $prefs.systemAudioEnabled,
                subtitle: "Sound from apps"
            )
            divider
            SourceRow(
                symbol: prefs.cameraEnabled ? "video.fill" : "video.slash",
                title: "Camera",
                isOn: $prefs.cameraEnabled,
                devices: recorder.cameras,
                selectedID: $prefs.cameraDeviceID,
                defaultName: "Default Camera"
            )
            if prefs.cameraEnabled && prefs.mode == .window {
                Text("The camera bubble only appears in Display and Area recordings.")
                    .font(RB.caption(10))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
            }
        }
        .frostedGlassCard()
    }

    private var divider: some View {
        Rectangle().fill(Color.primary.opacity(0.07)).frame(height: 0.75).padding(.leading, 44)
    }

    // MARK: - Options

    private var optionsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            OptionLine(title: "Frame rate") {
                GlassSegmented(options: FrameRate.allCases, selection: $prefs.frameRate, title: { "\($0.rawValue)" }, compact: true)
                    .frame(width: 132)
            }
            OptionLine(title: "Resolution") {
                GlassSegmented(options: ResolutionCap.allCases, selection: $prefs.resolution, title: \.title, compact: true)
                    .frame(width: 168)
            }
            OptionLine(title: "Format") {
                GlassSegmented(options: VideoCodec.allCases, selection: $prefs.codec, title: \.title, compact: true)
                    .frame(width: 132)
            }
            OptionLine(title: "Show cursor") { MinimalPillSwitch(isOn: $prefs.showCursor) }
            OptionLine(title: "3-second countdown") { MinimalPillSwitch(isOn: $prefs.countdownEnabled) }
            OptionLine(title: "Shortcut ⌥⌘R") { MinimalPillSwitch(isOn: $prefs.globalHotKeyEnabled) }
            OptionLine(title: "Launch at login") {
                MinimalPillSwitch(isOn: Binding(
                    get: { prefs.launchAtLoginEnabled },
                    set: { prefs.launchAtLoginEnabled = $0 }
                ))
            }
            OptionLine(title: "Save to") {
                Button(action: recorder.chooseSaveFolder) {
                    HStack(spacing: 4) {
                        Image(systemName: "folder").font(.system(size: 10, weight: .semibold))
                        Text(prefs.saveFolder.lastPathComponent).lineLimit(1).truncationMode(.middle)
                    }
                    .frame(maxWidth: 130)
                }
                .buttonStyle(GlassPillButtonStyle())
            }
            HStack {
                Spacer()
                Button("Quit RecBar") { NSApp.terminate(nil) }
                    .buttonStyle(.plain)
                    .font(RB.caption(10.5))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .frostedGlassCard()
    }
}

private struct OptionLine<Control: View>: View {
    let title: String
    @ViewBuilder var control: () -> Control

    var body: some View {
        HStack {
            Text(title).font(RB.body(11.5)).foregroundStyle(Color.primary.opacity(0.85))
            Spacer(minLength: 8)
            control()
        }
        .frame(minHeight: 22)
    }
}

private struct SourceRow: View {
    let symbol: String
    let title: String
    @Binding var isOn: Bool
    var subtitle: String? = nil
    var devices: [CaptureDevice] = []
    var selectedID: Binding<String?>? = nil
    var defaultName: String = ""

    private var selectedName: String {
        guard let id = selectedID?.wrappedValue, let d = devices.first(where: { $0.id == id }) else {
            return defaultName
        }
        return d.name
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(isOn ? Color.primary : Color.primary.opacity(0.45))
                .frame(width: 24, height: 24)
                .background(Circle().fill(Color.primary.opacity(isOn ? 0.12 : 0.06)))
                .contentTransition(.symbolEffect(.replace))

            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(RB.body(12))
                if let selectedID, !devices.isEmpty {
                    Menu {
                        Button {
                            selectedID.wrappedValue = nil
                        } label: {
                            Label(defaultName, systemImage: selectedID.wrappedValue == nil ? "checkmark" : "")
                        }
                        Divider()
                        ForEach(devices) { device in
                            Button {
                                selectedID.wrappedValue = device.id
                            } label: {
                                Label(device.name, systemImage: selectedID.wrappedValue == device.id ? "checkmark" : "")
                            }
                        }
                    } label: {
                        HStack(spacing: 2) {
                            Text(selectedName).lineLimit(1).truncationMode(.tail)
                            Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold))
                        }
                        .font(RB.caption(10.5))
                        .foregroundStyle(.secondary)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                } else if let subtitle {
                    Text(subtitle).font(RB.caption(10.5)).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 6)
            MinimalPillSwitch(isOn: $isOn)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }
}

extension URL {
    func creatingDirectoryIfNeeded() -> URL {
        try? FileManager.default.createDirectory(at: self, withIntermediateDirectories: true)
        return self
    }
}
