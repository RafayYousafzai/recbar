import SwiftUI

/// RecBar's small design vocabulary. Monochrome, adaptive to light and dark glass,
/// with one accent: the record red.
enum RB {
    static let red = Color(red: 1.0, green: 0.271, blue: 0.227) // #FF453A
    static let corner: CGFloat = 14

    static func title(_ size: CGFloat = 12.5) -> Font { .system(size: size, weight: .semibold) }
    static func body(_ size: CGFloat = 12) -> Font { .system(size: size, weight: .medium) }
    static func caption(_ size: CGFloat = 10.5) -> Font { .system(size: size, weight: .medium) }
    static func mono(_ size: CGFloat = 12.5) -> Font { .system(size: size, weight: .semibold, design: .rounded).monospacedDigit() }
}

struct FrostedCardModifier: ViewModifier {
    var cornerRadius: CGFloat = RB.corner
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color.primary.opacity(scheme == .dark ? 0.065 : 0.045))
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color.primary.opacity(scheme == .dark ? 0.10 : 0.07), lineWidth: 1)
            )
    }
}

extension View {
    func frostedGlassCard(cornerRadius: CGFloat = RB.corner) -> some View {
        modifier(FrostedCardModifier(cornerRadius: cornerRadius))
    }
}

/// Monochrome pill switch (no AppKit NSSwitch), as in KeyRemapper.
struct MinimalPillSwitch: View {
    @Binding var isOn: Bool
    var width: CGFloat = 32
    var height: CGFloat = 18

    var body: some View {
        Button { isOn.toggle() } label: {
            ZStack(alignment: isOn ? .trailing : .leading) {
                Capsule(style: .continuous)
                    .fill(Color.primary.opacity(isOn ? 0.88 : 0.14))
                    .frame(width: width, height: height)
                Circle()
                    .fill(isOn ? Color(nsColor: .windowBackgroundColor) : Color.primary.opacity(0.55))
                    .frame(width: height - 4, height: height - 4)
                    .padding(.horizontal, 2)
            }
            .animation(.snappy(duration: 0.18), value: isOn)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// A row of equal-width glass pills; the selected one is filled.
struct GlassSegmented<Value: Hashable>: View {
    let options: [Value]
    @Binding var selection: Value
    let title: (Value) -> String
    var symbol: ((Value) -> String)? = nil
    var compact = false

    @Namespace private var ns

    var body: some View {
        HStack(spacing: 3) {
            ForEach(options, id: \.self) { option in
                let selected = option == selection
                Button {
                    withAnimation(.snappy(duration: 0.2)) { selection = option }
                } label: {
                    Group {
                        if let symbol, !compact {
                            VStack(spacing: 4) {
                                Image(systemName: symbol(option)).font(.system(size: 15, weight: .medium))
                                Text(title(option)).font(RB.caption(10.5))
                            }
                            .padding(.vertical, 8)
                        } else {
                            Text(title(option)).font(RB.caption(11)).padding(.vertical, 5)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .foregroundStyle(Color.primary.opacity(selected ? 0.95 : 0.6))
                    .background {
                        if selected {
                            RoundedRectangle(cornerRadius: compact ? 8 : 11, style: .continuous)
                                .fill(Color.primary.opacity(0.12))
                                .overlay(
                                    RoundedRectangle(cornerRadius: compact ? 8 : 11, style: .continuous)
                                        .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.75)
                                )
                                .matchedGeometryEffect(id: "seg", in: ns)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .frostedGlassCard(cornerRadius: compact ? 11 : 14)
    }
}

/// The primary record button: a red capsule with a soft glow.
struct RecordButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 9)
            .background(
                Capsule(style: .continuous)
                    .fill(RB.red.opacity(configuration.isPressed ? 0.78 : 1))
                    .shadow(color: RB.red.opacity(0.35), radius: 8, y: 2)
            )
            .overlay(Capsule(style: .continuous).strokeBorder(.white.opacity(0.22), lineWidth: 0.75))
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.snappy(duration: 0.12), value: configuration.isPressed)
    }
}

/// Small round icon button used in the HUD and toast.
struct GlassIconButtonStyle: ButtonStyle {
    var tint: Color? = nil
    var size: CGFloat = 28

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(tint ?? Color.primary.opacity(0.85))
            .frame(width: size, height: size)
            .background(Circle().fill(Color.primary.opacity(configuration.isPressed ? 0.18 : 0.08)))
            .contentShape(Circle())
    }
}

/// Text capsule button (Show in Finder, Copy…).
struct GlassPillButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(RB.caption(11))
            .foregroundStyle(Color.primary.opacity(0.9))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Capsule(style: .continuous).fill(Color.primary.opacity(configuration.isPressed ? 0.18 : 0.09)))
            .overlay(Capsule(style: .continuous).strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.75))
            .contentShape(Capsule())
    }
}

struct Keycap: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold, design: .rounded))
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(.white.opacity(0.2)))
    }
}
