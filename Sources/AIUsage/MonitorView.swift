import AppKit
import SwiftUI
import UsageCore

/// Tool colors for places that don't follow Light and Dark Mode, such as the old app icon view.
enum Palette {
    static let claude = Color(hex: 0xF0875F)
    static let codex = Color(hex: 0x6D9BFF)
}

/// The popover colors for Light and Dark Mode.
struct Theme {
    let dark: Bool
    var text: Color { dark ? Color(hex: 0xF2F2F5) : Color(hex: 0x17171C) }
    var sub: Color { dark ? Color(hex: 0xA9A9B8) : Color(hex: 0x4A4A55) }
    var chip: Color { dark ? .white.opacity(0.1) : .black.opacity(0.07) }
    var track: Color { dark ? .white.opacity(0.1) : .black.opacity(0.09) }
    var divider: Color { track }
    var card: Color { dark ? .white.opacity(0.06) : .white.opacity(0.6) }
    var grey: Color { dark ? Color(hex: 0x8D8D9C) : Color(hex: 0x6B6B78) }
    var resetBackground: Color { dark ? Color(hex: 0x6D9BFF).opacity(0.14) : Color(hex: 0x2E6BE6).opacity(0.1) }
    var resetText: Color { dark ? Color(hex: 0xC9DAFE) : Color(hex: 0x163F94) }
    var boxBackground: Color { dark ? .black.opacity(0.35) : .black.opacity(0.05) }
    var boxBorder: Color { dark ? .white.opacity(0.1) : .black.opacity(0.1) }
    var statusText: Color { dark ? Color(hex: 0xD4D4DE) : Color(hex: 0x4A4A55) }
    func tool(_ provider: ProviderID) -> Color {
        switch provider {
        case .claude: return dark ? Color(hex: 0xF0875F) : Color(hex: 0xB4532F)
        case .codex: return dark ? Color(hex: 0x6D9BFF) : Color(hex: 0x2E6BE6)
        }
    }
    func lowText(_ provider: ProviderID) -> Color {
        guard dark else { return tool(provider) }
        return provider == .claude ? Color(hex: 0xFFB59A) : Color(hex: 0xB5CFFF)
    }
    func lowBackground(_ provider: ProviderID) -> Color { tool(provider).opacity(dark ? 0.18 : 0.12) }
}

extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

struct MonitorView: View {
    @ObservedObject var store: MonitorStore
    /// False for still images: ImageRenderer can't draw glass or the window hook.
    var live = true
    @Environment(\.openSettings) private var openSettings
    @Environment(\.colorScheme) private var colorScheme
    var theme: Theme { Theme(dark: colorScheme == .dark) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let update = store.availableUpdate { UpdateRow(update: update, theme: theme) }
            header
            ForEach(ProviderID.allCases, id: \.self) { provider in
                ToolCard(provider: provider, state: store.providers[provider] ?? ProviderState(),
                         lastReading: store.lastReadings[provider], now: store.now, theme: theme,
                         resume: { store.setPaused(provider, false) }, cancel: { store.cancelSignIn(provider) })
            }
            UsageSection(period: store.usagePeriod, usage: store.usage, theme: theme, select: { store.setUsagePeriod($0) })
            Rectangle().fill(theme.divider).frame(height: 1)
            SystemRow(model: store.system, theme: theme)
        }
        .background {
            // ⌘Q quits while the popover is open. Quit is also in Settings.
            Button("Quit AI Usage") { NSApp.terminate(nil) }.keyboardShortcut("q")
                .opacity(0).allowsHitTesting(false).accessibilityHidden(true)
        }
        .foregroundStyle(theme.text)
        .padding(16)
        .frame(width: 412)
        .modifier(PanelBackground(live: live))
        .background { if live { WindowVisibility { store.setPopoverOpen($0) } } }
    }

    private var header: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text("AI Usage").font(.system(size: 16, weight: .bold))
                Text(subtitle).font(.system(size: 12)).foregroundStyle(theme.sub).monospacedDigit()
            }
            Spacer()
            HeaderButton(theme: theme, label: "Refresh") {
                if store.isRefreshing { ProgressView().controlSize(.small).scaleEffect(0.7) }
                else { Image(systemName: "arrow.clockwise") }
            } action: { Task { await store.refresh() } }
            .disabled(store.isRefreshing)
            HeaderButton(theme: theme, label: "Settings") { Image(systemName: "gearshape") } action: {
                openSettings()
                NSApp.activate(ignoringOtherApps: true)
            }
        }
    }

    private var subtitle: String {
        if store.preview { return "Sample data" }
        if let updated = store.lastUpdated { return UsageText.updated(updated, now: store.now) }
        return store.isRefreshing ? "Checking…" : "Not updated yet"
    }
}

/// "Version 0.3.1 available", with a link to the release page.
private struct UpdateRow: View {
    let update: AvailableUpdate
    let theme: Theme
    var body: some View {
        HStack(spacing: 10) {
            Text("Version \(update.version) available").font(.system(size: 13, weight: .semibold))
            Spacer()
            Button { NSWorkspace.shared.open(update.url) } label: {
                Text("Get it").font(.system(size: 13, weight: .semibold))
                    .padding(.horizontal, 12).frame(height: 28)
                    .background(theme.chip, in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain)
            .help("Homebrew: brew upgrade --cask ai-usage")
        }
        .foregroundStyle(theme.resetText)
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(theme.resetBackground, in: RoundedRectangle(cornerRadius: 14))
    }
}

private struct HeaderButton<Label: View>: View {
    let theme: Theme
    let label: String
    @ViewBuilder let content: () -> Label
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            content()
                .font(.system(size: 14, weight: .medium))
                .frame(width: 32, height: 32)
                .background(theme.chip, in: RoundedRectangle(cornerRadius: 10))
                .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}

/// Real glass on macOS 26, the normal frosted material on macOS 14 and 15.
private struct PanelBackground: ViewModifier {
    let live: Bool
    func body(content: Content) -> some View {
        if !live { return AnyView(content) }
        return AnyView(glass(content))
    }
    @ViewBuilder private func glass(_ content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26, *) {
            content.glassEffect(.regular, in: .rect(cornerRadius: 0))
        } else {
            content.background(.regularMaterial)
        }
        #else
        content.background(.regularMaterial)
        #endif
    }
}

/// Tells the store when the popover window is on screen, so system stats run only while it is open.
private struct WindowVisibility: NSViewRepresentable {
    let onChange: (Bool) -> Void
    func makeNSView(context: Context) -> VisibilityView { VisibilityView(onChange: onChange) }
    func updateNSView(_ view: VisibilityView, context: Context) { view.onChange = onChange }
    static func dismantleNSView(_ view: VisibilityView, coordinator: ()) { view.detach() }

    final class VisibilityView: NSView {
        var onChange: (Bool) -> Void
        private var observers: [NSObjectProtocol] = []
        private var visible = false
        init(onChange: @escaping (Bool) -> Void) { self.onChange = onChange; super.init(frame: .zero) }
        required init?(coder: NSCoder) { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window else { report(false); return }
            // When the popover changes height, macOS resizes the window a moment before SwiftUI redraws.
            // An opaque window showed that moment as a white flash; a clear one shows nothing.
            window.isOpaque = false
            window.backgroundColor = .clear
            for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.willCloseNotification] {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] note in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.report(note.name == NSWindow.willCloseNotification ? false : window.occlusionState.contains(.visible))
                    }
                })
            }
            // macOS keeps a resized window's bottom edge in place. Move it back so the top stays under
            // the menu bar and only the bottom grows or shrinks, e.g. when switching usage periods.
            observers.append(NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification, object: window, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.visible, let top = self.top, abs(window.frame.maxY - top) > 0.5 else { return }
                    window.setFrameTopLeftPoint(NSPoint(x: window.frame.minX, y: top))
                }
            })
            report(window.occlusionState.contains(.visible))
        }
        func detach() { observers.forEach(NotificationCenter.default.removeObserver); observers = []; report(false) }
        /// The window's top edge while it is open, in screen coordinates.
        private var top: CGFloat?
        private func report(_ value: Bool) {
            guard value != visible else { return }
            visible = value
            top = value ? window?.frame.maxY : nil
            if ProcessInfo.processInfo.environment["AI_USAGE_DEBUG_POPOVER"] != nil { fputs("popover \(value ? "open" : "closed")\n", stderr) }
            onChange(value)
        }
    }
}

// MARK: - Tool card

private struct ToolCard: View {
    let provider: ProviderID
    let state: ProviderState
    let lastReading: UsageSnapshot?
    let now: Date
    let theme: Theme
    let resume: () -> Void
    let cancel: () -> Void
    var color: Color { theme.tool(provider) }

    /// The reading to draw bars from. While a check fails, the monitor keeps the same account's
    /// last reading here. During the first check after launch (no account confirmed yet, no error),
    /// the saved reading is drawn dimmed as "Last reading" instead of an empty "Checking…" card; if the
    /// account changed while the app was closed, that lasts only until the first check finishes.
    var reading: UsageSnapshot? {
        switch state.phase {
        case .connected: return state.snapshot
        case .unavailable: return state.snapshot ?? (state.scope == nil && state.error == nil ? lastReading : nil)
        default: return nil
        }
    }
    var isOld: Bool {
        guard let reading else { return false }
        return !state.connected || reading.isStale(at: now)
    }
    var runningLow: Bool {
        guard state.connected, let reading, !reading.isStale(at: now) else { return false }
        return reading.windows.contains { !$0.isExpired(at: now) && $0.usedPercent >= 80 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            titleRow
            if let reading {
                ForEach(reading.windows) { window in
                    LimitBar(label: UsageText.windowLabel(window),
                             value: window.isExpired(at: now) ? "0%" : UsageText.percent(window.usedPercent),
                             detail: UsageText.reset(window.resetsAt, now: now),
                             fraction: window.isExpired(at: now) ? 0 : window.usedPercent / 100,
                             color: color, dimmed: isOld, theme: theme)
                }
                if let extra = reading.extraUsage, extra.isEnabled, let used = extra.used {
                    let limit = extra.monthlyLimit.flatMap { $0 > 0 ? $0 : nil }
                    LimitBar(label: "Extra usage",
                             value: limit.map { "\(UsageText.money(used, currency: extra.currency)) of \(UsageText.money($0, currency: extra.currency))" }
                                ?? "\(UsageText.money(used, currency: extra.currency)) used",
                             detail: "this month", fraction: limit.map { used / $0 }, color: color, dimmed: isOld, theme: theme)
                }
                if let line = UsageText.freeResets(reading.freeResets, now: now) {
                    HStack {
                        Text(line.count).fontWeight(.semibold)
                        Spacer()
                        if let deadline = line.deadline { Text(deadline).monospacedDigit() }
                    }
                    .font(.system(size: 13)).foregroundStyle(theme.resetText)
                    .padding(.horizontal, 10).padding(.vertical, 8)
                    .background(theme.resetBackground, in: RoundedRectangle(cornerRadius: 10))
                    .accessibilityElement(children: .combine)
                    .help(provider == .claude ? "Use it on claude.ai or in Claude Code." : "")
                }
                if isOld { note("Last reading \(UsageText.readingTime(reading.observedAt, now: now))") }
            }
            switch state.phase {
            case .connected:
                if reading == nil { note("No limits yet") }
            case .unavailable:
                if let error = state.error { note(error) }
                if reading == nil {
                    if state.error == nil { note("Checking…") }
                    lastReadingNote
                }
            case .signInRequired:
                note("Run in Terminal")
                CommandBox(command: state.fixCommand ?? AgentError.signedOut(provider).fixCommand ?? "", theme: theme)
                lastReadingNote
            case .signingIn:
                note("Finish in your browser")
                Button("Cancel", action: cancel).controlSize(.small)
            case .paused:
                Button(action: resume) { Label("Resume", systemImage: "play.fill") }.controlSize(.small)
                lastReadingNote
            case .notInstalled, .unsupported:
                if let error = state.error { note(error) }
            }
        }
        .padding(12)
        .background(theme.card, in: RoundedRectangle(cornerRadius: 16))
    }

    private var titleRow: some View {
        HStack(spacing: 8) {
            if state.phase == .connected || reading != nil {
                Circle().fill(color).frame(width: 8, height: 8)
            } else {
                Circle().strokeBorder(theme.sub, lineWidth: 1.5).frame(width: 8, height: 8)
            }
            Text(provider.title).font(.system(size: 14, weight: .semibold))
            if let plan = UsageText.plan((reading ?? lastReading)?.plan), state.phase != .signInRequired {
                Text(plan).font(.system(size: 12)).foregroundStyle(theme.sub)
            }
            Spacer()
            if runningLow {
                badge("Running low", text: theme.lowText(provider), background: theme.lowBackground(provider))
            } else if let status = statusBadge {
                badge(status, text: theme.statusText, background: theme.chip)
            }
        }
    }

    private var statusBadge: String? {
        switch state.phase {
        case .signInRequired: return "Signed out"
        case .signingIn: return "Signing in"
        case .paused: return "Paused"
        case .notInstalled: return "Not installed"
        case .unsupported: return "No limits"
        case .unavailable: return state.error == nil ? nil : "Couldn't check"
        case .connected: return nil
        }
    }

    @ViewBuilder private var lastReadingNote: some View {
        if let lastReading, let line = UsageText.lastReading(lastReading, now: now) { note(line) }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 12)).foregroundStyle(theme.sub).fixedSize(horizontal: false, vertical: true)
    }

    private func badge(_ title: String, text: Color, background: Color) -> some View {
        Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(text)
            .padding(.horizontal, 8).padding(.vertical, 2)
            .background(background, in: Capsule())
    }
}

private struct LimitBar: View {
    let label: String
    let value: String
    let detail: String
    /// Nil draws no bar, for a value with nothing to compare against.
    let fraction: Double?
    let color: Color
    let dimmed: Bool
    let theme: Theme
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(label)
                Spacer(minLength: 8)
                Text(value).fontWeight(.bold)
                if !detail.isEmpty { Text("· \(detail)").foregroundStyle(theme.sub) }
            }
            .font(.system(size: 13)).monospacedDigit().lineLimit(1)
            if let fraction {
                GeometryReader { proxy in
                    RoundedRectangle(cornerRadius: 4).fill(theme.track)
                        .overlay(alignment: .leading) {
                            RoundedRectangle(cornerRadius: 4).fill(color.opacity(dimmed ? 0.45 : 1))
                                .frame(width: proxy.size.width * min(1, max(0, fraction.isFinite ? fraction : 0)))
                        }
                }
                .frame(height: 8)
                .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// A Terminal command with a Copy button.
private struct CommandBox: View {
    let command: String
    let theme: Theme
    @State private var copied = false
    var body: some View {
        HStack(spacing: 8) {
            Text(command).font(.system(size: 13, design: .monospaced)).textSelection(.enabled)
            Spacer()
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command, forType: .string)
                copied = true
                Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
            } label: {
                Text(copied ? "Copied" : "Copy").font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 12).frame(height: 28)
                    .background(theme.chip, in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Copy \(command)")
        }
        .padding(.leading, 12).padding(.trailing, 8).padding(.vertical, 8)
        .background(theme.boxBackground, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(theme.boxBorder))
    }
}

// MARK: - Usage

private struct UsageSection: View {
    let period: UsagePeriod
    let usage: [UsagePeriod: UsageSummary]
    let theme: Theme
    let select: (UsagePeriod) -> Void

    /// The longest period loaded, shown dimmed while another period loads for the first time.
    private var longest: UsageSummary? { [UsagePeriod.ninetyDays, .week, .today].lazy.compactMap { usage[$0] }.first }
    /// The first load of a period keeps the last numbers on screen, dimmed, so nothing jumps.
    private var loading: Bool { usage[period] == nil }
    private var shown: UsageSummary? { usage[period] ?? longest }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center) {
                Picker("Period", selection: Binding(get: { period }, set: select)) {
                    Text("Today").tag(UsagePeriod.today)
                    Text("7 days").tag(UsagePeriod.week)
                    Text("90 days").tag(UsagePeriod.ninetyDays)
                }
                .pickerStyle(.segmented).labelsHidden().controlSize(.small).fixedSize()
                Spacer(minLength: 8)
                if loading {
                    ProgressView().controlSize(.small).help("Reading logs")
                } else if let summary = shown, summary.tokens > 0 {
                    Text("\(UsageText.tokens(summary.tokens)) tokens · \(UsageText.grouped(summary.sessions)) session\(summary.sessions == 1 ? "" : "s")")
                        .font(.system(size: 12)).foregroundStyle(theme.sub).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
                }
            }
            if let summary = shown {
                if summary.logsFound {
                    details(summary).opacity(loading ? 0.4 : 1)
                } else {
                    Text("No logs found").font(.system(size: 12)).foregroundStyle(theme.sub)
                        .help("No Claude Code or Codex logs on this Mac.")
                }
            } else {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Reading logs").font(.system(size: 12)).foregroundStyle(theme.sub)
                }
            }
        }
        .padding(.horizontal, 4)
    }

    @ViewBuilder private func details(_ summary: UsageSummary) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(UsageText.totalCost(summary.cost)).font(.system(size: 28, weight: .bold)).monospacedDigit()
            Text("API equivalent").font(.system(size: 12)).foregroundStyle(theme.sub)
        }
        .accessibilityElement(children: .combine)
        .help(costHelp(summary))
        costBar(summary)
        VStack(spacing: 5) {
            ForEach(summary.topModels) { model in
                modelRow(dot: model.cost == nil ? theme.grey : theme.tool(model.tool), name: UsageText.modelName(model.name),
                         tokens: model.tokens, cost: model.cost)
                    .help(model.cost == nil ? "No public price" : "")
            }
            if !summary.others.isEmpty {
                modelRow(dot: theme.grey, name: "Other (\(summary.others.count))", tokens: summary.othersTokens, cost: summary.othersCost)
                    .help(summary.others.map { UsageText.modelName($0.name) }.joined(separator: ", "))
            }
        }
        .font(.system(size: 12)).monospacedDigit()
    }

    private func modelRow(dot: Color, name: String, tokens: Int, cost: Double?) -> some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 2).fill(dot).frame(width: 8, height: 8)
            Text(name).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 4)
            Text(UsageText.tokens(tokens)).foregroundStyle(theme.sub).frame(width: 64, alignment: .trailing)
            Text(UsageText.modelCost(cost)).fontWeight(.semibold).foregroundStyle(cost == nil ? theme.sub : theme.text)
                .frame(width: 72, alignment: .trailing)
        }
        .accessibilityElement(children: .combine)
    }

    private func costHelp(_ summary: UsageSummary) -> String {
        var lines = ["What these tokens would cost at public API prices."]
        if let note = UsageText.unpricedNote(summary.unpriced) { lines.append("\(note) (no public price).") }
        // Say when the logs start, if that is well inside the 90 days (Claude Code deletes logs after 30).
        if period == .ninetyDays, let first = summary.firstUse, first.timeIntervalSince(period.start()) > 86_400 {
            lines.insert("\(UsageText.since(first)).", at: 0)
        }
        return lines.joined(separator: " ")
    }

    @ViewBuilder private func costBar(_ summary: UsageSummary) -> some View {
        let parts = ProviderID.allCases.compactMap { tool in summary.costByTool[tool].map { (tool, $0) } }
        let total = parts.reduce(0) { $0 + $1.1 }
        if total <= 0 {
            RoundedRectangle(cornerRadius: 4).fill(theme.track).frame(height: 8)
        } else {
            GeometryReader { proxy in
                let gaps = CGFloat(max(0, parts.count - 1)) * 2
                HStack(spacing: 2) {
                    ForEach(parts, id: \.0) { tool, cost in
                        Rectangle().fill(theme.tool(tool)).frame(width: max(2, (proxy.size.width - gaps) * cost / total))
                    }
                }
            }
            .frame(height: 8)
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .accessibilityLabel(parts.map { "\($0.0.title) \(Int(($0.1 / total * 100).rounded()))%" }.joined(separator: ", "))
        }
    }
}

// MARK: - System

private struct SystemRow: View {
    @ObservedObject var model: SystemStatsModel
    let theme: Theme
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            cell("CPU", model.reading.cpuText)
            cell("Memory", model.reading.memoryText)
            cell("Download", model.reading.downloadText)
            cell("Upload", model.reading.uploadText)
        }
        .padding(.horizontal, 4)
    }
    private func cell(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.system(size: 11)).foregroundStyle(theme.sub)
            Text(value).font(.system(size: 15, weight: .semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
