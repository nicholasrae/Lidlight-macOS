import SwiftUI
import ServiceManagement

struct SettingsView: View {
    static let width: CGFloat = 560
    static let height: CGFloat = 528

    @EnvironmentObject private var c: Controller
    @ObservedObject private var navigation: SettingsNavigation
    @FocusState private var focusedTab: SettingsTab?
    @State private var hoveredTab: SettingsTab?
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate

    init(initialTab: SettingsTab = .general) { navigation = SettingsNavigation(initialTab) }
    init(navigation: SettingsNavigation) { self.navigation = navigation }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                ForEach(SettingsTab.allCases) { tab in
                    let selected = tab == navigation.tab
                    Button {
                        navigation.tab = tab
                    } label: {
                        VStack(spacing: 4) {
                            Image(systemName: tab.symbol).font(.system(size: 18, weight: .medium)).frame(height: 23)
                                .foregroundStyle(selected && contrast != .increased ? Color.accentColor : Color.primary)
                            Text(tab.title).font(.callout.weight(selected ? .semibold : .regular))
                        }
                        .frame(width: 96, height: 56)
                        .background(selected ? Color.accentColor.opacity(0.13) : Color.primary.opacity(hoveredTab == tab ? 0.06 : 0),
                                    in: RoundedRectangle(cornerRadius: 10))
                        .overlay(alignment: .bottom) {
                            if selected && (differentiate || contrast == .increased) {
                                Capsule().fill(.primary).frame(width: 24, height: 2)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .focused($focusedTab, equals: tab)
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(focusedTab == tab ? Color.primary : .clear, lineWidth: 2)
                        .allowsHitTesting(false))
                    .onHover { over in
                        if over { hoveredTab = tab }
                        else if hoveredTab == tab { hoveredTab = nil }
                    }
                    .accessibilityLabel(tab.title)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .background(.bar)
            Divider()
            ControlsScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    switch navigation.tab {
                    case .general: GeneralSettings(shortcut: c.shortcut).disabled(c.quitting)
                    case .lighting: LightingSettings().disabled(c.quitting)
                    case .agents: AgentSettings(alerts: c.notifications).disabled(c.quitting)
                    case .advanced: AdvancedSettings()
                    }
                }
                .toggleStyle(.switch)
                .pickerStyle(.menu)
                .padding(.horizontal, 24)
                .padding(.vertical, navigation.tab == .agents ? 12 : 18)
            }
            .id(navigation.tab)
        }
        .frame(width: Self.width, height: Self.height)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear { c.settingsOpened() }
        .onChange(of: navigation.tab) { c.settingsOpened() }
    }
}

private struct SettingsGroup<Content: View>: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    let title: String
    @ViewBuilder let content: Content
    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 10) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14).padding(.vertical, 12)
                .background(Color(nsColor: .controlBackgroundColor).opacity(reduceTransparency ? 1 : 0.78),
                            in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.primary.opacity(contrast == .increased ? 0.48 : 0.09))
                    .allowsHitTesting(false))
        }
    }
}

private struct SettingRow<Content: View>: View {
    let title: String
    let hint: String?
    let content: Content
    init(_ title: String, hint: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.hint = hint
        self.content = content()
    }
    var body: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                if let hint { Caption(hint) }
            }
            Spacer(minLength: 2)
            content.fixedSize()
        }
        .frame(minHeight: 24)
        .accessibilityElement(children: .contain)
    }
}

private struct Caption: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

private struct GeneralSettings: View {
    @EnvironmentObject private var c: Controller
    @ObservedObject var shortcut: LogoShortcut

    var body: some View {
        SettingsGroup("Startup and appearance") {
            SettingRow("Open at Login", hint: "Start Lidlight when you sign in to this Mac.") {
                if c.loginStatus == .requiresApproval {
                    Button("Approve in Login Items…", action: c.changeLogin).revealOnFocus()
                } else {
                    Toggle("Open at Login", isOn: Binding(get: { c.loginStatus == .enabled },
                                                         set: { _ in c.changeLogin() }))
                        .labelsHidden().revealOnFocus()
                }
            }
            if let error = c.loginError { Caption(error) }
            Divider()
            SettingRow("Menu bar icon", hint: "Warnings and input requests have their own icons.") {
                Picker("Menu bar icon", selection: $c.menuIcon) {
                    ForEach(MenuIcon.allCases) { icon in
                        Label(icon.title, systemImage: icon.symbol(on: true)).tag(icon)
                    }
                }.labelsHidden().frame(width: 128, alignment: .trailing).revealOnFocus()
            }
        }
        SettingsGroup("Keyboard shortcuts") {
            SettingRow("Toggle logo", hint: "Works while you’re using other apps.") {
                Picker("Toggle logo", selection: Binding(get: { shortcut.selection }, set: shortcut.select)) {
                    ForEach(LogoShortcut.Option.allCases) { option in Text(option.title).tag(option) }
                }.labelsHidden().frame(width: 128, alignment: .trailing).disabled(!c.available).revealOnFocus()
            }
            if !c.available {
                Caption("A compatible illuminated logo is required for the global shortcut.")
            } else if let error = shortcut.error {
                SettingRow(error) {
                    if !shortcut.available && shortcut.selection != .off {
                        Button("Retry") { shortcut.select(shortcut.selection) }
                            .accessibilityLabel("Retry logo shortcut")
                            .revealOnFocus()
                    }
                }
            }
            Divider()
            key("Open Settings from the menu", "⌘,")
            key("Close Settings", "⌘W")
            key("Quit Lidlight", "⌘Q")
        }

        HStack(spacing: 16) {
            if let source = URL(string: "https://github.com/nicholasrae/Lidlight-macOS") {
                Link(destination: source) {
                    Label("Source on GitHub", systemImage: "chevron.left.forwardslash.chevron.right")
                }
                .help("View the source code in your browser")
                .revealOnFocus()
            }
            Spacer()
            if let support = URL(string: "https://ko-fi.com/nickrae") {
                Link(destination: support) {
                    Label("Support Nick on Ko-fi", systemImage: "cup.and.saucer")
                }
                .help("Open Ko-fi in your browser. Tips are optional and all features are free.")
                .revealOnFocus()
            }
        }
        .font(.callout)
        .padding(.horizontal, 4)
    }

    private func key(_ label: String, _ value: String) -> some View {
        SettingRow(label) {
            Text(value).font(.callout.weight(.medium))
                .frame(width: 46, height: 23)
                .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 5))
        }
    }
}

private struct LightingSettings: View {
    @EnvironmentObject private var c: Controller

    var body: some View {
        SettingsGroup("Behavior") {
            SettingRow("Mode at launch", hint: startupHint) {
                Picker("Mode at launch", selection: $c.startupMode) {
                    Text("Last used").tag(GlowMode?.none)
                    Divider()
                    ForEach(GlowMode.allCases) { mode in Text(mode.title).tag(Optional(mode)) }
                }.labelsHidden().frame(width: 178, alignment: .trailing).revealOnFocus()
            }
            Divider()
            SettingRow("Low Power Mode", hint: "Display sleep always pauses every effect.") {
                Picker("Low Power Mode", selection: $c.lowPowerPolicy) {
                    ForEach(LowPowerPolicy.allCases) { policy in Text(policy.title).tag(policy) }
                }.labelsHidden().frame(width: 178, alignment: .trailing).revealOnFocus()
            }
        }
        SettingsGroup("Brightness") {
            SettingRow("Logo brightness", hint: c.brightnessControlValue) {
                Slider(value: $c.brightness, in: 0...1)
                    .frame(width: 207)
                    .accessibilityLabel("Logo brightness").accessibilityValue(c.brightnessAccessibilityValue)
                    .revealOnFocus()
            }
            Divider()
            SettingRow("Limit peak brightness", hint: "Sets a ceiling for all five modes.") {
                Toggle("Limit peak brightness", isOn: Binding(get: { c.maximumNits != nil }, set: { enabled in
                    c.maximumNits = enabled ? (c.hasRoomReading ? max(1, Int(c.topNits.rounded())) : 100) : nil
                })).labelsHidden().revealOnFocus()
            }
            if let limit = c.maximumNits {
                SettingRow("Maximum") {
                    let amount = Binding<Int>(get: { c.maximumNits ?? limit }, set: { c.maximumNits = $0 })
                    TextField("Maximum brightness", value: amount, format: .number.grouping(.never))
                        .multilineTextAlignment(.trailing).frame(width: 76)
                        .revealOnFocus()
                    Text("nits")
                    Stepper("Maximum brightness in nits", value: amount, in: 1...100_000)
                        .labelsHidden().revealOnFocus()
                }
            }
            Caption(rangeHint)
        }
    }

    private var startupHint: String {
        guard c.startupMode == .music else { return "Applies the next time Lidlight starts." }
        return c.musicIntroAccepted ? "Music uses system playback when the logo is on."
            : "Choose Start Music in the menu before first use."
    }

    private var rangeHint: String {
        guard c.hasRoomReading else { return "Room limits are available when the logo is active." }
        let range = "Current room range \(Int(c.range.min.rounded()))–\(Int(c.range.max.rounded())) nits."
        if let hint = c.brightnessHint { return range + " " + hint }
        return range
    }
}

private struct AgentSettings: View {
    @EnvironmentObject private var c: Controller
    @ObservedObject var alerts: AgentNotifications

    var body: some View {
        SettingsGroup("Input requests") {
            SettingRow("Show macOS notifications", hint: "New requests in Agents mode show only the agent’s name.") {
                if alerts.busy { ProgressView().controlSize(.small) }
                Toggle("Show macOS notifications", isOn: Binding(get: { alerts.enabled }, set: alerts.setEnabled))
                    .labelsHidden().disabled(alerts.busy || !c.available)
                    .revealOnFocus()
            }
            if let message = alerts.message {
                SettingRow(message) { Button("Notifications…", action: SystemPane.notifications).revealOnFocus() }
            }
            Divider()
            SettingRow("Logo pattern") {
                Picker("Logo pattern", selection: $c.flashPattern) {
                    ForEach(FlashPattern.allCases) { pattern in Text(pattern.title).tag(pattern) }
                }.labelsHidden().frame(width: 166, alignment: .trailing).revealOnFocus()
            }
            if c.flashPattern != .steady {
                SettingRow("Start pattern", hint: c.flashDelay == 0 ? nil : "Stays bright until the keyboard and pointer are idle for this long and the request is at least 2 s old.") {
                    Picker("Start pattern", selection: $c.flashDelay) {
                        ForEach(FlashPattern.delays, id: \.self) { delay in
                            Text(delay == 0 ? "Immediately" : "After \(delay) s away").tag(delay)
                        }
                    }.labelsHidden().frame(width: 166, alignment: .trailing).revealOnFocus()
                }
            }
        }
        SettingsGroup("Connections") {
            AgentPanel()
        }
    }
}

private struct AdvancedSettings: View {
    @EnvironmentObject private var c: Controller
    @State private var confirming = false
    @State private var copied = false
    @State private var resetMessage: String?

    var body: some View {
        SettingsGroup("System audio") {
            SettingRow("Music access", hint: "Uses system playback only. No microphone or saved audio.") {
                Button("Open System Settings…", action: SystemPane.audio).revealOnFocus()
            }
            SettingRow("Audio capture") {
                Text(c.audioSummary).foregroundStyle(.secondary)
                if case .failed = c.audio { Button("Retry Audio", action: c.retryMusic).disabled(c.quitting).revealOnFocus() }
            }
        }

        SettingsGroup("Diagnostics") {
            SettingRow(c.versionDescription, hint: c.menuStatus.title) {
                Button(copied ? "Copied" : "Copy Diagnostics") {
                    let pasteboard = NSPasteboard.general
                    pasteboard.clearContents()
                    copied = pasteboard.setString(c.diagnostics, forType: .string)
                }
                .revealOnFocus()
            }
            Caption("Includes app and macOS versions, logo status, settings and connections. Excludes prompts and file paths.")
        }
        SettingsGroup("Reset") {
            SettingRow("Restore defaults", hint: "Keeps agent connections, Open at Login, logo power and macOS permissions.") {
                Button("Restore Defaults…") { confirming = true }.disabled(c.quitting).revealOnFocus()
            }
            if let resetMessage { Caption(resetMessage) }
        }
        .alert("Restore Lidlight defaults?", isPresented: $confirming) {
            Button("Cancel", role: .cancel) {}
            Button("Restore Defaults", role: .destructive) {
                c.restoreDefaults()
                resetMessage = c.shortcut.error.map { "Other settings restored. " + $0 } ?? "Defaults restored."
            }
        } message: {
            Text("This switches to Steady at 50%, resets effects, startup mode, shortcuts and icon, and turns off notifications. Your connections, login item, power switch and macOS permissions stay as they are.")
        }
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { copied = false }
        }
    }
}

extension Controller {
    var audioSummary: String {
        switch audio {
        case .stopped: mode == .music && !musicIntroAccepted && enabled && !paused ? "Waiting for Start Music" : "Stopped"
        case .starting: "Starting"
        case .running: "Active"
        case .failed: "Unavailable"
        }
    }

    var versionDescription: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "Development"
        let build = info?["CFBundleVersion"] as? String
        return "Lidlight " + version + (build.map { " (\($0))" } ?? "")
    }

    /// An allowlist keeps hook commands, paths, agent text and raw errors out of the clipboard.
    var diagnostics: String {
        let connections = AgentProvider.allCases.map { provider in
            provider.title + " · " + (agentLinks[provider].map { String(describing: $0) } ?? "unchecked")
        }
        return ([
            versionDescription, ProcessInfo.processInfo.operatingSystemVersionString,
            "Logo · " + menuStatus.title, "Mode · " + mode.title,
            "Launch · " + (startupMode?.title ?? "Last used"),
            "Brightness · " + brightnessValue, "Low Power Mode · " + lowPowerPolicy.title,
            "Audio · " + audioSummary,
            "Shortcut · " + (hotKeyAvailable ? shortcut.selection.title : shortcut.selection == .off ? "Off" : "Unavailable"),
            "Input requests · " + flashPattern.title, "Notifications · " + (notifications.enabled ? "On" : "Off")
        ] + connections).joined(separator: "\n")
    }
}
