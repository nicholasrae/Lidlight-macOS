import SwiftUI
import AppKit

// Scroll just enough to expose the newly focused control. The same rows are
// also used in menus that fit without scrolling and have no scroll proxy.
private struct ControlsScrollKey: EnvironmentKey {
    static var defaultValue: ScrollViewProxy? { nil }
}

private extension EnvironmentValues {
    var controlsScroll: ScrollViewProxy? {
        get { self[ControlsScrollKey.self] }
        set { self[ControlsScrollKey.self] = newValue }
    }
}

struct ControlsScrollView<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                content.environment(\.controlsScroll, proxy)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicators(.visible, axes: .vertical)
            .scrollIndicatorsFlash(onAppear: true)
        }
    }
}

private struct RevealOnFocus: ViewModifier {
    @Environment(\.controlsScroll) private var proxy
    @FocusState private var focused: Bool
    @Namespace private var target

    func body(content: Content) -> some View {
        content.focused($focused).id(target).onChange(of: focused) {
            if focused { proxy?.scrollTo(target) }
        }
    }
}

extension View {
    func revealOnFocus() -> some View { modifier(RevealOnFocus()) }
}

struct MenuView: View {
    @EnvironmentObject private var c: Controller
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss
    @State private var showingDetails = false
    @State private var detectionFailed = false
    private let heightLimit: CGFloat
    private let reduceMotionOverride: Bool?

    init(heightLimit: CGFloat = 600, reduceMotionOverride: Bool? = nil) {
        self.heightLimit = heightLimit
        self.reduceMotionOverride = reduceMotionOverride
    }

    var body: some View {
        Group {
            if c.available { menu } else { unavailable }
        }
        .padding(.horizontal, 13)
        .padding(.top, 12)
        .padding(.bottom, 7)
        .frame(width: 320)
        .frame(maxHeight: heightLimit, alignment: .top)
        .onAppear { c.menuOpened() }
        .onChange(of: c.mode) {
            showingDetails = false
        }
        .onChange(of: c.lightError) { showingDetails = false }
        .onChange(of: c.audio) { showingDetails = false }
    }

    private var menu: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Lidlight").font(.system(size: 16, weight: .bold)).accessibilityAddTraits(.isHeader)
                Spacer()
                Toggle("Logo power", isOn: Binding(get: { c.enabled }, set: c.setEnabled))
                    .toggleStyle(.switch).labelsHidden()
                    .disabled(!c.prepared || c.quitting)
                    .accessibilityLabel("Logo power")
                    .help(c.hotKeyAvailable ? "Turn the logo on or off (\(c.shortcut.selection.title))" : "Turn the logo on or off")
            }
            .padding(.bottom, 12)
            .fixedSize(horizontal: false, vertical: true)

            EffectPreview(status: c.menuStatus, glow: c.glow, mode: c.mode,
                          reduceMotion: reduceMotionOverride ?? reduceMotion)

            HStack(spacing: 3) {
                ForEach(GlowMode.allCases) { mode in
                    ModeButton(mode: mode, selected: c.mode == mode) { c.mode = mode }
                }
            }
            .padding(3)
            .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 13))
            .padding(.vertical, 13)
            .disabled(c.quitting)

            // Only the middle can scroll. Keep mode buttons and Quit in reach
            // even when the user opens details or several errors coincide.
            ViewThatFits(in: .vertical) {
                controls.fixedSize(horizontal: false, vertical: true)
                ControlsScrollView {
                    controls.fixedSize(horizontal: false, vertical: true)
                }
                .id(c.mode)
            }
            .layoutPriority(-1)

            footer.fixedSize(horizontal: false, vertical: true)
        }
    }

    private var unavailable: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("No lit logo found").font(.headline).accessibilityAddTraits(.isHeader)
            Text("Lidlight needs a MacBook Pro with a PROLED XDR display and an illuminated Apple logo.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Retry Logo Detection") {
                c.retryLight()
                detectionFailed = !c.available
                AccessibilityNotification.Announcement(c.available ? c.menuStatus.spokenTitle : "No lit logo found.").post()
            }
            .disabled(c.quitting)
            if detectionFailed {
                Text("Still unavailable. Open the lid and try again after the display wakes.")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            footer
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let error = c.lightError {
                Recovery(message: error, audio: false, quitting: c.quitting,
                         expanded: $showingDetails, retry: c.retryLight)
            } else if case .failed(let error) = c.audio, c.mode == .music {
                Recovery(message: error, audio: true, quitting: false,
                         expanded: $showingDetails, retry: c.retryMusic)
            }

            VStack(alignment: .leading, spacing: 12) {
                ValueSlider(title: c.mode == .steady ? "Brightness" : "Brightness limit",
                            value: $c.brightness, reading: c.brightnessControlValue, low: "sun.min", high: "sun.max",
                            spokenReading: c.brightnessAccessibilityValue)
                if let hint = c.brightnessHint {
                    Text(hint).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else if (reduceMotionOverride ?? reduceMotion), c.targetNits != nil,
                          c.mode == .breathe || c.mode == .music || c.mode == .agents {
                    Text("Reduce Motion keeps the preview still. The logo can still change.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                switch c.mode {
                case .steady, .battery:
                    EmptyView()
                case .breathe:
                    ValueSlider(title: "Cycle speed", value: $c.breatheSpeed,
                                reading: c.cycleDuration, low: "Slow", high: "Fast", textEndpoints: true)
                case .music:
                    if c.musicIntroAccepted {
                        ValueSlider(title: "Intensity", value: $c.musicIntensity,
                                    reading: c.musicIntensity.formatted(.percent.precision(.fractionLength(0))),
                                    low: "speaker", high: "speaker.wave.3")
                        Toggle("Strobe on big hits", isOn: $c.strobe).font(.callout).revealOnFocus()
                    } else {
                        Text("Music follows the bass in your Mac’s playback. macOS may ask for System Audio Recording access. Lidlight never uses the microphone, saves audio or sends it anywhere.")
                            .font(.callout).fixedSize(horizontal: false, vertical: true)
                        Button("Start Music", action: c.confirmMusic)
                            .buttonStyle(.borderedProminent)
                            .disabled(!c.enabled || c.paused || c.lightError != nil)
                            .accessibilityHint("Allow Music to use system playback while this mode is active.")
                            .revealOnFocus()
                    }
                case .agents:
                    Divider()
                    AgentPanel { openSettings(.agents) }
                }
            }
            .disabled(c.quitting)
            if let error = c.shortcut.error, !c.hotKeyAvailable && c.prepared {
                Text(error).font(.caption).foregroundStyle(.secondary).padding(.top, 10)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func openSettings(_ tab: SettingsTab? = nil) {
        dismiss()
        SettingsWindow.present(for: c, tab: tab)
    }

    private var footer: some View {
        VStack(spacing: 0) {
            Divider().padding(.top, 13).padding(.bottom, 6)
            MenuCommand(title: "Settings…", icon: "gearshape", shortcut: "⌘,") { openSettings() }
                .keyboardShortcut(",", modifiers: .command)
            MenuCommand(title: "Quit Lidlight", icon: "power", shortcut: "⌘Q", action: c.quit)
                .keyboardShortcut("q", modifiers: .command)
        }
    }
}

private struct EffectPreview: View {
    let status: MenuStatus
    let glow: Double
    let mode: GlowMode
    let reduceMotion: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    private var detail: String {
        reduceMotion ? (status.stableDetail ?? status.detail) : status.detail
    }

    var body: some View {
        HStack(spacing: 0) {
            ZStack {
                if let symbol = status.previewSymbol {
                    Image(systemName: symbol).font(.system(size: 28, weight: .medium))
                        .foregroundStyle(Color(white: 0.76))
                } else if reduceMotion && (mode == .music || mode == .breathe || mode == .agents) {
                    Image(systemName: "apple.logo").font(.system(size: 32))
                        .foregroundStyle(Color(white: 0.9))
                } else {
                    if !reduceTransparency {
                        RadialGradient(colors: [.white.opacity(0.24 * glow), .clear],
                                       center: .center, startRadius: 2, endRadius: 46)
                    }
                    Image(systemName: "apple.logo").font(.system(size: 32))
                        .foregroundStyle(Color(white: 0.28 + 0.72 * glow))
                        .shadow(color: .white.opacity(0.9 * glow), radius: 9)
                        .shadow(color: .white.opacity(0.5 * glow), radius: 18)
                }
            }
            .frame(width: 92)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: glow)

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 5) {
                    if status.attention {
                        Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
                    }
                    Text(status.title).foregroundStyle(.white)
                        .lineLimit(2).minimumScaleFactor(0.92)
                }
                .font(.system(size: 14, weight: .semibold))
                Text(detail).foregroundStyle(Color(white: contrast == .increased ? 1 : 0.8))
                    .font(.system(size: 12)).monospacedDigit().lineLimit(2)
            }
            Spacer(minLength: 8)
        }
        .frame(height: 82)
        .background(LinearGradient(colors: [Color(white: 0.105), Color(white: 0.035)],
                                   startPoint: .top, endPoint: .bottom))
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.white.opacity(0.09)))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(status.title)
        .accessibilityValue(status.stableDetail ?? detail)
        .accessibilityHint("This preview shows the requested lighting. The logo can respond differently.")
        .help("Preview of the requested effect. macOS can smooth or limit the light.")
    }
}

private struct ValueSlider: View {
    let title: String
    @Binding var value: Double
    let reading: String
    let low: String
    let high: String
    var spokenReading: String? = nil
    var textEndpoints = false

    @ViewBuilder private func endpoint(_ value: String) -> some View {
        if textEndpoints {
            Text(value).font(.caption).fixedSize()
        } else {
            Image(systemName: value).frame(width: 18)
        }
    }

    var body: some View {
        VStack(spacing: 6) {
            HStack {
                Text(title).fontWeight(.medium)
                Spacer()
                Text(reading).fontWeight(.semibold).monospacedDigit()
            }
            .font(.callout)
            .accessibilityHidden(true)
            HStack(spacing: 7) {
                endpoint(low).foregroundStyle(.secondary).accessibilityHidden(true)
                Slider(value: $value, in: 0...1)
                    .accessibilityLabel(title).accessibilityValue(spokenReading ?? reading)
                    .accessibilityHint(textEndpoints ? "Increase speed for a shorter cycle." : "")
                    .revealOnFocus()
                endpoint(high).foregroundStyle(.secondary).accessibilityHidden(true)
            }
        }
    }
}

private struct ModeButton: View {
    let mode: GlowMode
    let selected: Bool
    let action: () -> Void
    @State private var hover = false
    @FocusState private var focused: Bool
    @Environment(\.self) private var environment

    // Preserve the user's accent hue, but give white labels enough contrast
    // even with a light accent such as yellow. Work in linear sRGB.
    private var selectionColor: Color {
        let accent = Color.accentColor.resolve(in: environment)
        let r = Double(accent.linearRed), g = Double(accent.linearGreen), b = Double(accent.linearBlue)
        let luminance = 0.2126 * r + 0.7152 * g + 0.0722 * b
        let scale = min(1, 0.155 / max(0.001, luminance)) * (hover ? 0.8 : 1)
        return Color(.sRGBLinear, red: r * scale, green: g * scale, blue: b * scale)
    }

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: mode.symbol).font(.system(size: 16, weight: .semibold)).frame(height: 20)
                Text(mode.title).font(.system(size: 11, weight: selected ? .semibold : .medium))
                    .lineLimit(1).minimumScaleFactor(0.9)
            }
            .frame(maxWidth: .infinity).frame(height: 54)
            .foregroundStyle(selected ? Color.white : Color.primary)
            .background {
                let shape = RoundedRectangle(cornerRadius: 10)
                if selected {
                    shape.fill(selectionColor)
                    if environment.accessibilityDifferentiateWithoutColor || environment.colorSchemeContrast == .increased {
                        Capsule().fill(.white).frame(width: 14, height: 2)
                            .frame(maxHeight: .infinity, alignment: .bottom).padding(.bottom, 2)
                    }
                } else {
                    shape.fill(Color.primary.opacity(hover ? 0.09 : 0))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focused($focused)
        .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(focused ? Color.primary : .clear, lineWidth: 2)
            .allowsHitTesting(false))
        .onHover { hover = $0 }
        .accessibilityLabel("\(mode.title) mode")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct MenuCommand: View {
    let title: String
    let icon: String
    let shortcut: String
    let action: () -> Void
    @State private var hover = false
    @FocusState private var focused: Bool

    var body: some View {
        Button(action: action) {
            HStack {
                Image(systemName: icon).frame(width: 16).foregroundStyle(.secondary)
                Text(title)
                Spacer()
                Text(shortcut).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 6)
            .frame(height: 27)
            .background(Color.primary.opacity(hover ? 0.1 : 0), in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focused($focused)
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(focused ? Color.primary : .clear, lineWidth: 2)
            .allowsHitTesting(false))
        .padding(.horizontal, -6)
        .accessibilityLabel(title)
        .onHover { hover = $0 }
    }
}

private struct Recovery: View {
    let message: String
    let audio: Bool
    let quitting: Bool
    @Binding var expanded: Bool
    let retry: () -> Void

    private var checkAccess: Bool {
        audio && (message.localizedCaseInsensitiveContains("permission") ||
                  message.localizedCaseInsensitiveContains("System Audio Recording"))
    }

    private var guidance: String {
        if quitting { return "Lidlight couldn’t restore the logo. Check Details and retry before quitting." }
        if !audio { return message }
        if checkAccess { return "Check Lidlight’s access in Privacy & Security → Screen & System Audio Recording." }
        return "Check your audio output and try again."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(guidance).font(.callout).fixedSize(horizontal: false, vertical: true)
            if checkAccess {
                Button("Open System Settings…", action: SystemPane.audio)
                    .buttonStyle(.borderedProminent).controlSize(.small).revealOnFocus()
            }
            HStack {
                Button(quitting ? "Retry Quit" : audio ? "Retry Audio" : "Retry Logo Control", action: retry)
                    .revealOnFocus()
                if audio || quitting {
                    Spacer(minLength: 0)
                    Button {
                        expanded.toggle()
                    } label: {
                        HStack(spacing: 4) {
                            Text("Details")
                            Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption)
                        }
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(expanded ? "Hide error details" : "Show error details")
                    .revealOnFocus()
                }
            }
            .controlSize(.small)
            if expanded {
                Text(message).font(.caption).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.bottom, 14)
    }

}
