import AppKit
import SwiftUI
import ServiceManagement
import UserNotifications
import UsageCore

extension Notification.Name { static let agentMonitoringWillStop = Notification.Name("AIUsageAgentMonitoringWillStop") }
typealias ProviderState = AgentState

private struct ScopedSnapshot: Codable {
    var scope: String
    var snapshot: UsageSnapshot
}

/// Light, Dark, or follow the Mac.
enum AppearanceChoice: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var title: String { self == .system ? "System" : self == .light ? "Light" : "Dark" }
    var appearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
}

/// The system row's numbers. Kept apart from `MonitorStore` so a tick every 1.5 seconds
/// redraws only that row.
@MainActor
final class SystemStatsModel: ObservableObject {
    @Published private(set) var reading: SystemStatsReading
    /// Nil in preview, where the numbers are fixed.
    let sampler: SystemStatsSampler?

    init(preview: SystemStatsReading? = nil) {
        if let preview {
            reading = preview; sampler = nil
        } else {
            reading = SystemStatsReading(); sampler = SystemStatsSampler()
            sampler?.onReading = { [weak self] in self?.reading = $0 }
        }
    }
}

@MainActor
final class MonitorStore: ObservableObject {
    @Published var providers: [ProviderID: ProviderState] = [:]
    /// The newest reading per tool, kept after sign-out so the card can still show it.
    @Published var lastReadings: [ProviderID: UsageSnapshot] = [:]
    /// The newest summary per period, so switching back shows a number right away.
    @Published var usage: [UsagePeriod: UsageSummary] = [:]
    @Published private(set) var usagePeriod: UsagePeriod = .today
    @Published var now = Date()
    @Published var alertsEnabled = false
    @Published var notificationStatus = ""
    @Published var statusLineEnabled = false
    @Published var settingsMessage: String?
    @Published var settingsError = false
    @Published var loginEnabled = false
    @Published var codexPath = ""
    @Published var claudePath = ""
    @Published var appearance: AppearanceChoice = .system
    @Published var updateChecksEnabled = true
    /// A release newer than this app, shown as a row at the top of the popover.
    @Published var availableUpdate: AvailableUpdate?
    let preview: Bool
    let system: SystemStatsModel
    private var timer: Timer?
    private var wakeObserver: NSObjectProtocol?
    private var stopObserver: NSObjectProtocol?
    private var monitors: [ProviderID: AgentMonitor] = [:]
    private var ledgers: [String: AlertLedger] = [:]
    private var checkingForUpdate = false
    private var evaluatingAlerts = false
    private var alertsPending = false
    private var history: UsageHistory?
    /// Not published: a ~40 ms reload should not flash the refresh spinner.
    private var loadingUsage = false
    /// The period changed during a load, so load again when it ends.
    private var usageReloadPending = false
    private var lastUsageLoad: Date?
    /// How often usage reloads while the popover is closed. Longer when a scan is slow (very large logs).
    private var usageInterval: TimeInterval = 300
    private let popover: PopoverActivity
    var popoverOpen: Bool { popover.isOpen }
    private let notifications = NotificationDelegate()
    private let directory: URL

    enum PreviewState: String { case normal, signedOut = "signed-out", offline }

    init(preview: Bool = false, previewState: PreviewState = .normal, directory: URL = UsageFiles.directory) {
        self.preview = preview; self.directory = directory
        appearance = AppearanceChoice(rawValue: UserDefaults.standard.string(forKey: "appearance") ?? "") ?? .system
        usagePeriod = UsagePeriod(rawValue: UserDefaults.standard.string(forKey: "usagePeriod") ?? "") ?? .today
        if preview {
            system = SystemStatsModel(preview: SystemStatsReading(cpuPercent: 23, memory: MemoryUsage(used: 18 * 1_073_741_824, total: 36 * 1_073_741_824),
                                                                  network: NetworkSpeed(download: 2_100_000, upload: 340_000)))
            popover = PopoverActivity(sampler: nil)
            loadPreview(previewState)
            return
        }
        system = SystemStatsModel()
        popover = PopoverActivity(sampler: system.sampler)
        let preferences = UserDefaults.standard
        let reenableAlerts = Self.migrateLegacyPreferences(into: preferences)
        alertsEnabled = preferences.bool(forKey: "alertsEnabled") && !reenableAlerts
        loginEnabled = SMAppService.mainApp.status == .enabled
        codexPath = preferences.string(forKey: "codexPath") ?? ""
        claudePath = preferences.string(forKey: "claudePath") ?? ""
        updateChecksEnabled = preferences.object(forKey: "checkForUpdates") as? Bool ?? true
        if updateChecksEnabled { availableUpdate = savedUpdate() }
        UNUserNotificationCenter.current().delegate = notifications
        let integration = ClaudeIntegration(directory: directory)
        statusLineEnabled = integration.isInstalled
        if statusLineEnabled { try? integration.refreshHelper(from: Self.helperURL) }
        history = UsageHistory()
        popover.onOpen = { [weak self] in
            self?.now = Date()
            Task { [weak self] in await self?.tick() }
        }
        for provider in ProviderID.allCases {
            lastReadings[provider] = savedReading(provider)
            configure(provider)
        }
        // Readings change every few minutes and the UI shows minutes, so a coarse, coalescable timer suffices.
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in Task { @MainActor in await self?.tick() } }
        timer?.tolerance = 10
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in Task { @MainActor in await self?.refresh() } }
        stopObserver = NotificationCenter.default.addObserver(forName: .agentMonitoringWillStop, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop() }
        }
        // Its own task: the one below may wait on the notification prompt first.
        Task { [weak self] in await self?.loadUsage() }
        Task { [weak self] in
            // Notification permission belongs to the old bundle ID, so ask once for the new one.
            if reenableAlerts { await self?.setAlerts(true) }
            await self?.refresh(); await self?.updateNotificationStatus()
            await self?.checkForUpdate()
        }
    }
    /// 0.1.0 used the placeholder bundle ID `dev.local.ai-usage-widget`; carry its settings over once.
    /// Returns whether alerts were on, since their permission must be requested again.
    private static func migrateLegacyPreferences(into preferences: UserDefaults) -> Bool {
        guard !preferences.bool(forKey: "migratedLegacyPreferences"),
              let legacy = UserDefaults(suiteName: "dev.local.ai-usage-widget") else { return false }
        preferences.set(true, forKey: "migratedLegacyPreferences")
        for key in ["codexPath", "claudePath", "paused.claude", "paused.codex"] where preferences.object(forKey: key) == nil {
            if let value = legacy.object(forKey: key) { preferences.set(value, forKey: key) }
        }
        return preferences.object(forKey: "alertsEnabled") == nil && legacy.bool(forKey: "alertsEnabled")
    }
    deinit {
        timer?.invalidate()
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        if let stopObserver { NotificationCenter.default.removeObserver(stopObserver) }
    }
    private func quotaURL(_ provider: ProviderID) -> URL { directory.appendingPathComponent("quota-\(provider.rawValue).json") }
    private static func valid(_ snapshot: UsageSnapshot, for provider: ProviderID) -> Bool {
        snapshot.provider == provider && !snapshot.windows.isEmpty
            && snapshot.windows.allSatisfy { $0.usedPercent.isFinite && (0...100).contains($0.usedPercent) }
    }
    /// The saved reading of whichever account was signed in last. Shown only as "last reading".
    private func savedReading(_ provider: ProviderID) -> UsageSnapshot? {
        guard let cached = try? UsageFiles.read(ScopedSnapshot.self, from: quotaURL(provider)), Self.valid(cached.snapshot, for: provider) else { return nil }
        return cached.snapshot
    }
    private func configure(_ provider: ProviderID) {
        monitors[provider]?.cancel()
        let client: any AgentClient = provider == .claude
            ? ClaudeCLIProvider(executableOverride: claudePath, directory: directory, useStatusLine: statusLineEnabled)
            : CodexProvider(executableOverride: codexPath)
        let monitor = AgentMonitor(client: client, paused: UserDefaults.standard.bool(forKey: "paused.\(provider.rawValue)"), cachedSnapshot: { [directory] scope in
            guard let cached = try? UsageFiles.read(ScopedSnapshot.self, from: directory.appendingPathComponent("quota-\(provider.rawValue).json")),
                  cached.scope == scope, Self.valid(cached.snapshot, for: provider) else { return nil }
            return cached.snapshot
        })
        monitors[provider] = monitor; providers[provider] = monitor.state
        monitor.onChange = { [weak self, weak monitor] state in
            guard let self, let monitor, self.monitors[provider] === monitor else { return }
            let previous = self.providers[provider]?.snapshot
            self.providers[provider] = state
            if let snapshot = state.snapshot, self.lastReadings[provider].map({ $0.observedAt <= snapshot.observedAt }) ?? true {
                self.lastReadings[provider] = snapshot
            }
            if state.connected, let scope = state.scope, let snapshot = state.snapshot, snapshot != previous {
                do { try UsageFiles.write(ScopedSnapshot(scope: scope, snapshot: snapshot), to: self.quotaURL(provider)) }
                catch { self.settingsMessage = "Couldn't save the latest reading."; self.settingsError = true }
                Task { await self.evaluateAlerts() }
            }
        }
    }
    var isRefreshing: Bool { providers.values.contains(where: \.refreshing) }
    /// When the newest live reading was taken, for "Updated 1 min ago".
    var lastUpdated: Date? {
        providers.values.filter(\.connected).compactMap(\.snapshot?.observedAt).max()
    }
    /// For VoiceOver on the menu bar icon: the highest limit used per tool.
    func menuValue(_ provider: ProviderID) -> String {
        guard let state = providers[provider], state.connected, let snapshot = state.snapshot, !snapshot.isStale(at: now),
              let used = snapshot.windows.filter({ !$0.isExpired(at: now) }).map(\.usedPercent).max() else { return "not known" }
        return "\(UsageText.percent(used)) used"
    }
    /// A short plain status for Settings.
    func status(_ provider: ProviderID) -> String {
        guard let state = providers[provider] else { return "Checking" }
        switch state.phase {
        case .signingIn: return "Signing in"
        case .signInRequired: return "Signed out"
        case .paused: return "Paused"
        case .notInstalled: return "Not installed"
        case .unsupported: return "No plan limits found"
        case .unavailable: return state.refreshing ? "Checking" : (state.error == nil ? "Checking" : "Couldn't check")
        case .connected:
            if state.refreshing { return "Updating" }
            guard let snapshot = state.snapshot else { return "Signed in" }
            if snapshot.isStale(at: now) { return "Last reading is old" }
            return "Signed in"
        }
    }

    // MARK: Popover

    /// The popover opened or closed. System stats run only while it is open.
    func setPopoverOpen(_ open: Bool) { popover.setOpen(open) }
    /// Today, 7 days or 90 days in the usage section.
    func setUsagePeriod(_ period: UsagePeriod) {
        guard period != usagePeriod else { return }
        usagePeriod = period
        guard !preview else { return }
        UserDefaults.standard.set(period.rawValue, forKey: "usagePeriod")
        Task { [weak self] in await self?.loadUsage() }
    }
    /// Loads the chosen period. The first 90-day load reads those logs once and can take several seconds.
    private func loadUsage() async {
        guard let history else { return }
        guard !loadingUsage else { usageReloadPending = true; return }
        loadingUsage = true
        defer { loadingUsage = false }
        repeat {
            usageReloadPending = false
            let period = usagePeriod
            let started = Date()
            let report = await history.report(period)
            usage[period] = UsageSummary(report: report)
            lastUsageLoad = Date()
            usageInterval = Date().timeIntervalSince(started) > 0.25 ? 900 : 300
        } while usageReloadPending
    }
    /// Open: always reload (about 40 ms with a warm cache). Closed: keep it fresh every few minutes, so
    /// the first open already has the numbers instead of waiting for them.
    private var usageDue: Bool {
        popoverOpen || lastUsageLoad.map { Date().timeIntervalSince($0) >= usageInterval } ?? true
    }
    private func tick() async {
        now = Date()
        let due = usageDue
        async let today: Void = due ? loadUsage() : ()
        async let claude: Void = monitors[.claude]?.refresh() ?? ()
        async let codex: Void = monitors[.codex]?.refresh() ?? ()
        _ = await (today, claude, codex)
        await checkForUpdate()
    }
    func refresh() async {
        guard !preview else { return }
        now = Date()
        // Launch, wake and the Refresh button: always reload usage too, so a morning open isn't yesterday's total.
        async let today: Void = loadUsage()
        async let claude: Void = monitors[.claude]?.refresh(force: true) ?? ()
        async let codex: Void = monitors[.codex]?.refresh(force: true) ?? ()
        _ = await (today, claude, codex)
        now = Date()
    }

    // MARK: Accounts

    func signIn(_ provider: ProviderID) {
        guard !preview else { return }
        Task { [weak self] in
            await self?.monitors[provider]?.signIn { url in await MainActor.run { NSWorkspace.shared.open(url) } }
            await self?.evaluateAlerts()
        }
    }
    func cancelSignIn(_ provider: ProviderID) { monitors[provider]?.cancel() }
    func setPaused(_ provider: ProviderID, _ value: Bool) {
        guard !preview else { return }
        UserDefaults.standard.set(value, forKey: "paused.\(provider.rawValue)")
        Task { [weak self] in await self?.monitors[provider]?.setPaused(value) }
    }
    func savePath(_ provider: ProviderID) {
        guard !preview else { return }
        if provider == .claude { claudePath = claudePath.trimmingCharacters(in: .whitespacesAndNewlines) }
        else { codexPath = codexPath.trimmingCharacters(in: .whitespacesAndNewlines) }
        UserDefaults.standard.set(provider == .claude ? claudePath : codexPath, forKey: provider == .claude ? "claudePath" : "codexPath")
        configure(provider)
        Task { [weak self] in await self?.monitors[provider]?.refresh(force: true) }
    }
    func chooseExecutable(_ provider: ProviderID) {
        guard !preview else { return }
        let panel = NSOpenPanel(); panel.title = "Choose the \(provider == .claude ? "Claude Code" : "Codex") program"
        panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            if provider == .claude { claudePath = url.path } else { codexPath = url.path }
            savePath(provider)
        }
    }
    /// Packaged apps keep the helper in Contents/Helpers; development builds keep it beside the app binary.
    static var helperURL: URL {
        let packaged = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/UsageBridge")
        if FileManager.default.isExecutableFile(atPath: packaged.path) { return packaged }
        return Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("UsageBridge") ?? packaged
    }
    func setStatusLine(_ enabled: Bool) {
        guard !preview else { return }
        let integration = ClaudeIntegration(directory: directory)
        do {
            if enabled {
                try integration.install(helper: Self.helperURL)
                settingsMessage = "Backup on. Starts in new Claude Code sessions."
            } else {
                try integration.restore()
                settingsMessage = "Status line restored. Restart open Claude Code sessions."
            }
            settingsError = false
        } catch { settingsMessage = error.localizedDescription; settingsError = true }
        statusLineEnabled = integration.isInstalled
        configure(.claude)
        Task { [weak self] in await self?.monitors[.claude]?.refresh(force: true) }
    }
    func stop() { timer?.invalidate(); popover.setOpen(false); for monitor in monitors.values { monitor.cancel() } }

    // MARK: Settings

    func setAppearance(_ choice: AppearanceChoice) {
        appearance = choice
        if !preview { UserDefaults.standard.set(choice.rawValue, forKey: "appearance") }
        NSApp.appearance = choice.appearance
    }
    // MARK: Updates

    private static var installedVersion: String? { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String }
    /// The release found by the last check, if this app is still older than it.
    private func savedUpdate() -> AvailableUpdate? {
        guard let installed = Self.installedVersion, let text = UserDefaults.standard.string(forKey: "availableUpdate"),
              let found = AppVersion(text), let current = AppVersion(installed), found > current,
              let url = URL(string: "https://github.com/poopsyy/AIUsage/releases/tag/v\(found)") else { return nil }
        return AvailableUpdate(version: found.description, url: url)
    }
    /// Asks GitHub at most once a day. Failures leave the popover as it was.
    private func checkForUpdate(force: Bool = false) async {
        let preferences = UserDefaults.standard
        guard !preview, updateChecksEnabled, !checkingForUpdate, let installed = Self.installedVersion else { return }
        let last = (preferences.object(forKey: "updateCheckedAt") as? Double).map { Date(timeIntervalSince1970: $0) }
        guard force || UpdateCheck.isDue(lastChecked: last, now: Date()) else { return }
        checkingForUpdate = true; defer { checkingForUpdate = false }
        preferences.set(Date().timeIntervalSince1970, forKey: "updateCheckedAt")
        let found = await UpdateCheck.check(current: installed)
        guard updateChecksEnabled else { return }
        availableUpdate = found
        if let found { preferences.set(found.version, forKey: "availableUpdate") } else { preferences.removeObject(forKey: "availableUpdate") }
    }
    func setUpdateChecks(_ enabled: Bool) {
        updateChecksEnabled = enabled
        if preview { return }
        UserDefaults.standard.set(enabled, forKey: "checkForUpdates")
        if enabled { Task { [weak self] in await self?.checkForUpdate(force: true) } }
        else { availableUpdate = nil }
    }
    func setLogin(_ enabled: Bool) {
        guard !preview else { return }
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginEnabled = SMAppService.mainApp.status == .enabled
            settingsMessage = SMAppService.mainApp.status == .requiresApproval ? "Allow AI Usage in System Settings → General → Login Items." : nil
            settingsError = false
        } catch { loginEnabled = SMAppService.mainApp.status == .enabled; settingsMessage = error.localizedDescription; settingsError = true }
    }
    func setAlerts(_ enabled: Bool) async {
        guard !preview else { return }
        if enabled {
            do {
                alertsEnabled = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
            } catch { alertsEnabled = false }
        } else { alertsEnabled = false }
        UserDefaults.standard.set(alertsEnabled, forKey: "alertsEnabled")
        await updateNotificationStatus()
        await evaluateAlerts()
    }
    func updateNotificationStatus() async {
        let status = await UNUserNotificationCenter.current().notificationSettings()
        if status.authorizationStatus == .denied { notificationStatus = "Allow AI Usage in System Settings → Notifications." }
        else { notificationStatus = "" }
    }
    /// Runs when a reading changes. A request during a run is queued, never dropped.
    private func evaluateAlerts() async {
        guard alertsEnabled, !preview else { return }
        guard !evaluatingAlerts else { alertsPending = true; return }
        evaluatingAlerts = true; defer { evaluatingAlerts = false }
        repeat {
            alertsPending = false
            await deliverAlerts()
        } while alertsPending
    }
    private func deliverAlerts() async {
        let center = UNUserNotificationCenter.current()
        let authorization = await center.notificationSettings()
        guard authorization.authorizationStatus == .authorized || authorization.authorizationStatus == .provisional else { return }
        for provider in ProviderID.allCases {
            guard let state = providers[provider], state.connected, let scope = state.scope, let snapshot = state.snapshot else { continue }
            let url = directory.appendingPathComponent("alerts-\(scope).json")
            var ledger = ledgers[scope] ?? (try? UsageFiles.read(AlertLedger.self, from: url)) ?? AlertLedger()
            for alert in ledger.candidates(for: snapshot, at: Date()) {
                guard providers[provider]?.connected == true, providers[provider]?.scope == scope else { break }
                let content = UNMutableNotificationContent()
                content.title = "\(provider.title) is running low"
                content.body = "\(UsageText.windowLabel(alert.window)) limit: \(UsageText.percent(alert.window.usedPercent)) used, \(UsageText.reset(alert.window.resetsAt, now: Date()))."
                content.sound = .default
                do {
                    try await center.add(UNNotificationRequest(identifier: scope + "|" + alert.key, content: content, trigger: nil))
                    ledger.markDelivered(alert, at: Date()); ledgers[scope] = ledger
                    try UsageFiles.write(ledger, to: url)
                } catch { /* Retry failed notification deliveries; never mark a failed delivery. */ }
            }
        }
    }
    func openDataFolder() { guard !preview else { return }; try? UsageFiles.prepare(directory); NSWorkspace.shared.open(directory) }

    // MARK: Sample data

    /// Made-up numbers for `--preview`. Nothing is read from this Mac.
    private func loadPreview(_ state: PreviewState) {
        let deadline = Calendar.current.date(byAdding: .day, value: 19, to: now) ?? now
        let claudeWindows: [UsageWindow] = state == .signedOut ? [
            UsageWindow(id: "five_hour", title: "Session", usedPercent: 92, resetsAt: now.addingTimeInterval(25 * 60)),
            UsageWindow(id: "seven_day", title: "Weekly", usedPercent: 71, resetsAt: now.addingTimeInterval(3 * 86400 + 4 * 3600))
        ] : [
            UsageWindow(id: "five_hour", title: "Session", usedPercent: 64, resetsAt: now.addingTimeInterval(110 * 60)),
            UsageWindow(id: "seven_day", title: "Weekly", usedPercent: 27, resetsAt: now.addingTimeInterval(3 * 86400 + 4 * 3600)),
            UsageWindow(id: "seven_day_fable", title: "Weekly · Fable", usedPercent: 14, resetsAt: now.addingTimeInterval(3 * 86400 + 4 * 3600))
        ]
        let claude = UsageSnapshot(provider: .claude, observedAt: now.addingTimeInterval(state == .offline ? -25 * 60 : -64), windows: claudeWindows, plan: "max",
                                   extraUsage: state == .signedOut ? nil : ExtraUsage(isEnabled: true, used: 10, monthlyLimit: 40, currency: "USD"),
                                   freeResets: FreeResets(availableCount: 1, nextExpiresAt: deadline, resets: [FreeReset(id: "sample", label: nil, count: 1, expiresAt: deadline, kind: "full")]))
        let codex = UsageSnapshot(provider: .codex, observedAt: now.addingTimeInterval(state == .signedOut ? -16 * 3600 : -40), windows: [
            UsageWindow(id: "codex.primary", title: "5 hours", usedPercent: 12, resetsAt: now.addingTimeInterval(3 * 3600 + 38 * 60)),
            UsageWindow(id: "codex.secondary", title: "Weekly", usedPercent: 34, resetsAt: now.addingTimeInterval(5 * 86400 + 8 * 3600))
        ], plan: "plus")
        switch state {
        case .normal, .signedOut:
            providers[.claude] = ProviderState(snapshot: claude, phase: .connected)
        case .offline:
            providers[.claude] = ProviderState(snapshot: claude, error: AgentError.unavailable(.claude).localizedDescription, phase: .unavailable)
        }
        if state == .signedOut {
            providers[.codex] = ProviderState(error: AgentError.signedOut(.codex).localizedDescription, fixCommand: AgentError.signedOut(.codex).fixCommand, phase: .signInRequired)
        } else {
            providers[.codex] = ProviderState(snapshot: codex, phase: .connected)
        }
        lastReadings = [.claude: claude, .codex: codex]
        if state == .normal, let url = URL(string: "https://github.com/poopsyy/AIUsage/releases/tag/v0.3.1") {
            availableUpdate = AvailableUpdate(version: "0.3.1", url: url)
        }
        usagePeriod = LaunchOptions.previewPeriod
        usage[.today] = UsageSummary(logsFound: true, sessions: 38, models: [
            .init(tool: .claude, name: "claude-opus-5-5", tokens: 2_600_000, cost: 16.2),
            .init(tool: .codex, name: "gpt-6-astra", tokens: 400_000, cost: 5.1),
            .init(tool: .claude, name: "claude-fable-5-2", tokens: 300_000, cost: 2.8),
            .init(tool: .claude, name: "claude-sonnet-5-5", tokens: 500_000, cost: 1.1),
            .init(tool: .codex, name: "codex-auto-review", tokens: 300_000, cost: nil)
        ])
        usage[.week] = UsageSummary(logsFound: true, sessions: 214, models: [
            .init(tool: .claude, name: "claude-opus-5-5", tokens: 2_394_000_000, cost: 1_086.6),
            .init(tool: .claude, name: "claude-fable-5-2", tokens: 224_000_000, cost: 146.8),
            .init(tool: .codex, name: "gpt-6-astra", tokens: 61_000_000, cost: 88.4),
            .init(tool: .claude, name: "claude-sonnet-5-5", tokens: 37_000_000, cost: 11.4)
        ])
        usage[.ninetyDays] = UsageSummary(logsFound: true, sessions: 1_204, models: [
            .init(tool: .claude, name: "claude-opus-5-5", tokens: 12_181_000_000, cost: 4_498.6),
            .init(tool: .codex, name: "gpt-6-astra", tokens: 2_003_000_000, cost: 3_112),
            .init(tool: .codex, name: "gpt-6.1-sol", tokens: 2_854_000_000, cost: 754.8),
            .init(tool: .claude, name: "claude-fable-5-2", tokens: 406_000_000, cost: 334),
            .init(tool: .claude, name: "claude-sonnet-5-5", tokens: 173_000_000, cost: 45.2),
            .init(tool: .codex, name: "gpt-5.6-sol", tokens: 387_000_000, cost: 255),
            .init(tool: .codex, name: "codex-auto-review", tokens: 594_000_000, cost: nil)
        ], firstUse: Calendar.current.date(byAdding: .day, value: -89, to: now))
    }
}

final class NotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions { [.banner, .sound] }
}
