import AppKit
import SwiftUI
import UsageCore

/// `--preview` shows sample data. `--preview-state signed-out` or `offline` shows other card states.
enum LaunchOptions {
    static let arguments = CommandLine.arguments
    static var preview: Bool { arguments.contains("--preview") || arguments.contains("--render-preview") }
    static var previewState: MonitorStore.PreviewState {
        guard let flag = arguments.firstIndex(of: "--preview-state"), arguments.indices.contains(flag + 1) else { return .normal }
        return MonitorStore.PreviewState(rawValue: arguments[flag + 1]) ?? .normal
    }
    /// `--preview-period week` or `ninetyDays` shows that period's sample usage.
    static var previewPeriod: UsagePeriod {
        guard let flag = arguments.firstIndex(of: "--preview-period"), arguments.indices.contains(flag + 1) else { return .today }
        return UsagePeriod(rawValue: arguments[flag + 1]) ?? .today
    }
}

@main
struct AIUsageApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var store = MonitorStore(preview: LaunchOptions.preview, previewState: LaunchOptions.previewState)

    var body: some Scene {
        MenuBarExtra {
            MonitorView(store: store)
        } label: {
            Image(nsImage: AppImages.menuBar)
                .accessibilityLabel("AI Usage. Claude \(store.menuValue(.claude)). Codex \(store.menuValue(.codex)).")
        }
        .menuBarExtraStyle(.window)

        Settings { SettingsView(store: store) }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var previewWindow: NSWindow?
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        NSApp.appearance = AppearanceChoice(rawValue: UserDefaults.standard.string(forKey: "appearance") ?? "")?.appearance
        if let flag = CommandLine.arguments.firstIndex(of: "--render-preview"), CommandLine.arguments.indices.contains(flag + 1) {
            renderPreviews(to: URL(fileURLWithPath: CommandLine.arguments[flag + 1]))
        }
        if CommandLine.arguments.contains("--preview") {
            // A clear window, so the panel's glass or material shows the desktop behind it like the real popover.
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 412, height: 700), styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
            window.title = "AI Usage Preview"
            window.titlebarAppearsTransparent = true
            window.isOpaque = false
            window.backgroundColor = .clear
            window.isReleasedWhenClosed = false
            let host = NSHostingView(rootView: MonitorView(store: MonitorStore(preview: true, previewState: LaunchOptions.previewState)))
            window.contentView = host
            window.setContentSize(host.fittingSize)
            window.center(); window.makeKeyAndOrderFront(nil)
            previewWindow = window
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    /// Writes sample-data images of the popover and Settings, then quits. Offscreen drawing has no glass or
    /// material, so these show layout and colors only; screenshot the `--preview` window for the real look.
    private func renderPreviews(to directory: URL) {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let cases: [(String, ColorScheme, MonitorStore.PreviewState, UsagePeriod)] = [
                ("light", .light, .normal, .today), ("dark", .dark, .normal, .today),
                ("dark-7-days", .dark, .normal, .week), ("light-90-days", .light, .normal, .ninetyDays),
                ("signed-out", .dark, .signedOut, .today), ("offline", .light, .offline, .today),
                ("readme", .dark, .normal, .week)
            ]
            for (name, scheme, state, period) in cases {
                let store = MonitorStore(preview: true, previewState: state)
                store.setUsagePeriod(period)
                // The README image shows the app as people use it, without the sample update row.
                if name == "readme" { store.availableUpdate = nil }
                let content = MonitorView(store: store, live: false)
                    .background(scheme == .dark ? Color(hex: 0x1E1F28) : Color(hex: 0xEEF1F5))
                    .environment(\.colorScheme, scheme)
                // A hosting view in a window, not ImageRenderer, so native controls such as the period switch draw.
                let host = NSHostingView(rootView: content)
                host.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: [.borderless], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.contentView = host
                window.orderFront(nil)
                host.layoutSubtreeIfNeeded()
                window.display()
                // Twice the point size, for Retina screens.
                let size = host.bounds.size
                guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
                                                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else {
                    throw UsageError.unavailable("Could not render the \(name) preview.")
                }
                bitmap.size = size
                host.cacheDisplay(in: host.bounds, to: bitmap)
                window.close()
                guard let png = bitmap.representation(using: .png, properties: [:]) else {
                    throw UsageError.unavailable("Could not encode the \(name) preview.")
                }
                try png.write(to: directory.appendingPathComponent("preview-\(name).png"))
            }
            // Form contains native scroll views, which ImageRenderer omits. Render its own sample window.
            let settingsHost = NSHostingView(rootView: SettingsView(store: MonitorStore(preview: true)).environment(\.colorScheme, .light))
            let settingsWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 540, height: 760), styleMask: [.titled], backing: .buffered, defer: false)
            settingsWindow.isReleasedWhenClosed = false
            settingsWindow.title = "AI Usage Settings (sample data)"
            settingsWindow.contentView = settingsHost
            settingsWindow.orderFront(nil)
            settingsHost.layoutSubtreeIfNeeded()
            settingsWindow.setContentSize(settingsHost.fittingSize)
            settingsHost.layoutSubtreeIfNeeded()
            settingsWindow.display()
            guard let bitmap = settingsHost.bitmapImageRepForCachingDisplay(in: settingsHost.bounds) else {
                throw UsageError.unavailable("Could not render sample Settings.")
            }
            settingsHost.cacheDisplay(in: settingsHost.bounds, to: bitmap)
            guard let png = bitmap.representation(using: .png, properties: [:]) else { throw UsageError.unavailable("Could not encode sample Settings.") }
            try png.write(to: directory.appendingPathComponent("preview-settings.png"))
            settingsWindow.close()
            print("Rendered sample-data previews in \(directory.path)")
            exit(0)
        } catch { fputs("\(error.localizedDescription)\n", stderr); exit(1) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        NotificationCenter.default.post(name: .agentMonitoringWillStop, object: nil)
        // Give cancelled workers time to terminate/reap their process groups before the app exits.
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(500))
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
    func applicationWillTerminate(_ notification: Notification) { NotificationCenter.default.post(name: .agentMonitoringWillStop, object: nil) }
}
