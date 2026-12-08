import AppKit
import AVFoundation
import SwiftUI

// MARK: - Recording HUD

struct RecordingHUDView: View {
    @ObservedObject var recorder: RecorderController
    @State private var pulse = false

    private var paused: Bool { recorder.phase == .paused }

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 7) {
                Circle()
                    .fill(paused ? Color.primary.opacity(0.45) : RB.red)
                    .frame(width: 8, height: 8)
                    .opacity(paused ? 1 : (pulse ? 0.35 : 1))
                    .animation(paused ? nil : .easeInOut(duration: 0.9).repeatForever(autoreverses: true), value: pulse)
                Text(RecordingFileNamer.formatDuration(recorder.elapsed))
                    .font(RB.mono(13))
                    .frame(minWidth: 40, alignment: .leading)
            }
            .padding(.leading, 6)

            Rectangle().fill(Color.primary.opacity(0.12)).frame(width: 0.75, height: 18)

            Button(action: recorder.togglePause) {
                Image(systemName: paused ? "play.fill" : "pause.fill")
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(GlassIconButtonStyle())
            .help(paused ? "Resume" : "Pause")

            Button(action: recorder.stop) {
                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                    .fill(.white)
                    .frame(width: 10, height: 10)
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(RB.red))
            }
            .buttonStyle(.plain)
            .help("Stop and save (⌥⌘R)")

            Button(action: recorder.discard) {
                Image(systemName: "trash")
            }
            .buttonStyle(GlassIconButtonStyle())
            .help("Discard recording")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .onAppear { pulse = true }
    }
}

// MARK: - Countdown

struct CountdownView: View {
    @ObservedObject var recorder: RecorderController

    var body: some View {
        let value: Int = {
            if case .countdown(let n) = recorder.phase { return n }
            return 0
        }()
        VStack(spacing: 2) {
            Text("\(value)")
                .font(.system(size: 54, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .contentTransition(.numericText(countsDown: true))
                .animation(.snappy(duration: 0.3), value: value)
            Text("Esc to cancel").font(RB.caption(10)).foregroundStyle(.secondary)
        }
        .frame(width: 120, height: 120)
    }
}

// MARK: - Saved / error toast

struct ToastContent: Equatable {
    enum Kind: Equatable {
        case saved(URL, duration: Double, bytes: Int64)
        case error(String, settingsPane: String?)
    }
    var kind: Kind
}

@MainActor
final class ToastModel: ObservableObject {
    @Published var content: ToastContent?
    @Published var thumbnail: NSImage?
    var onClose: () -> Void = {}
}

struct ToastView: View {
    @ObservedObject var model: ToastModel

    var body: some View {
        Group {
            switch model.content?.kind {
            case .saved(let url, let duration, let bytes):
                saved(url: url, duration: duration, bytes: bytes)
            case .error(let message, let pane):
                error(message: message, pane: pane)
            case nil:
                EmptyView()
            }
        }
        .frame(width: 320)
    }

    private func saved(url: URL, duration: Double, bytes: Int64) -> some View {
        HStack(spacing: 12) {
            Button { NSWorkspace.shared.open(url) } label: {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.black.opacity(0.35))
                    if let thumb = model.thumbnail {
                        Image(nsImage: thumb).resizable().aspectRatio(contentMode: .fill)
                    }
                    Image(systemName: "play.fill")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white)
                        .shadow(radius: 3)
                }
                .frame(width: 96, height: 60)
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(.white.opacity(0.15), lineWidth: 0.75))
            }
            .buttonStyle(.plain)
            .help("Play")

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Recording saved").font(RB.title(12))
                        Text("\(RecordingFileNamer.formatDuration(duration)) · \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))")
                            .font(RB.caption(10.5)).foregroundStyle(.secondary).lineLimit(1)
                            .help(url.lastPathComponent)
                    }
                    Spacer(minLength: 0)
                    closeButton
                }
                HStack(spacing: 6) {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    Button("Copy") {
                        let pb = NSPasteboard.general
                        pb.clearContents()
                        pb.writeObjects([url as NSURL])
                    }
                }
                .buttonStyle(GlassPillButtonStyle())
            }
        }
        .padding(12)
    }

    private func error(message: String, pane: String?) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 14))
                .foregroundStyle(RB.red)
            VStack(alignment: .leading, spacing: 8) {
                Text(message).font(RB.body(11.5)).fixedSize(horizontal: false, vertical: true)
                if let pane {
                    Button("Open Settings") { Permissions.openPrivacySettings(pane) }
                        .buttonStyle(GlassPillButtonStyle())
                }
            }
            Spacer(minLength: 0)
            closeButton
        }
        .padding(12)
    }

    private var closeButton: some View {
        Button(action: model.onClose) { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
            .buttonStyle(GlassIconButtonStyle(size: 20))
    }
}

// MARK: - Area frame (shown around the recorded area; excluded from the capture)

final class AreaFrameWindow: NSWindow {
    init(around rect: CGRect) {
        let frame = rect.insetBy(dx: -3, dy: -3)
        super.init(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        level = .statusBar
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        contentView = AreaFrameView(frame: NSRect(origin: .zero, size: frame.size))
    }
}

private final class AreaFrameView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(rect: bounds.insetBy(dx: 1.5, dy: 1.5))
        path.lineWidth = 1.5
        path.setLineDash([6, 4], count: 2, phase: 0)
        NSColor.white.withAlphaComponent(0.85).setStroke()
        path.stroke()
    }
}
