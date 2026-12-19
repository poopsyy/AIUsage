import AppKit
import Combine
import SwiftUI

/// The menu bar icon and its popover. Replaces SwiftUI's MenuBarExtra, which resizes its window from the
/// bottom edge, so the top moved whenever the content's height changed. This window is ours: every height
/// change sets the whole frame in one step with the top kept under the menu bar.
@MainActor
final class StatusPopover: NSObject {
    private let panel = PopoverPanel()
    private let store: MonitorStore
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private var monitors: [Any] = []
    private var observers: [NSObjectProtocol] = []
    private var storeChange: AnyCancellable?
    /// Top-left corner of the open popover, taken from the clicked menu bar item.
    private var anchor: NSPoint?
    private var height: CGFloat = 0
    private var lastClose = Date.distantPast

    /// The same gap MenuBarExtra left between the menu bar and the popover.
    private static let gapBelowMenuBar: CGFloat = 2
    static let width: CGFloat = 412

    init(store: MonitorStore) {
        self.store = store
        super.init()
        if let button = statusItem.button {
            button.image = AppImages.menuBar
            button.target = self
            button.action = #selector(toggle)
            // Opens on mouse down, like MenuBarExtra.
            button.sendAction(on: [.leftMouseDown])
        }
        updateAccessibilityLabel()
        // objectWillChange fires before the new values are set, so read them on the next turn.
        storeChange = store.objectWillChange.receive(on: RunLoop.main).sink { [weak self] _ in self?.updateAccessibilityLabel() }

        let host = NSHostingView(rootView: PopoverContent(store: store) { [weak self] in self?.contentHeightChanged($0) })
        // AppKit must not size the window from the content: it keeps the bottom edge and moves the top.
        host.sizingOptions = []
        host.autoresizingMask = [.width, .height]
        panel.contentView = host
        panel.onEscape = { [weak self] in self?.close() }
        observers.append(NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        })
    }

    @objc private func toggle() {
        if panel.isVisible { close(); return }
        // A click on the icon while open can first close the popover through resign key; don't reopen it.
        guard Date().timeIntervalSince(lastClose) > 0.2 else { return }
        open()
    }

    private func open() {
        guard let itemWindow = clickedItemWindow() else { return }
        let screen = itemWindow.screen ?? NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        var top = itemWindow.frame.minY - Self.gapBelowMenuBar
        var left = itemWindow.frame.minX
        if let screen {
            top = min(top, screen.frame.maxY)
            left = max(screen.visibleFrame.minX, min(left, screen.visibleFrame.maxX - Self.width))
        }
        anchor = NSPoint(x: left, y: top)
        // The content reports its height during layout; before the first open it may not have laid out yet.
        if height == 0 { panel.contentView?.layoutSubtreeIfNeeded() }
        place()
        panel.makeKeyAndOrderFront(nil)
        statusItem.button?.highlight(true)
        addClickMonitors()
    }

    func close() {
        guard panel.isVisible else { return }
        lastClose = Date()
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        panel.orderOut(nil)
        statusItem.button?.highlight(false)
        anchor = nil
    }

    /// The menu bar item that was clicked. Each screen's menu bar shows its own copy of the icon.
    private func clickedItemWindow() -> NSWindow? {
        let mouse = NSEvent.mouseLocation
        let candidates = [NSApp.currentEvent?.window, statusItem.button?.window].compactMap { $0 }
        return candidates.first { $0.frame.insetBy(dx: -1, dy: -1).contains(mouse) } ?? statusItem.button?.window
    }

    private func contentHeightChanged(_ newHeight: CGFloat) {
        guard newHeight > 0, newHeight != height else { return }
        height = newHeight
        place()
    }

    /// One frame change: same top edge, new height.
    private func place() {
        guard let anchor, height > 0 else { return }
        let frame = NSRect(x: anchor.x, y: anchor.y - height, width: Self.width, height: height).integral
        if frame != panel.frame { panel.setFrame(frame, display: true) }
    }

    private func addClickMonitors() {
        // Clicks in other apps.
        if let global = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown], handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }) { monitors.append(global) }
        // Clicks in this app's other windows, such as Settings. Clicks on the icon go to toggle().
        if let local = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown], handler: { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, let window = event.window, window !== self.panel, window !== self.statusItem.button?.window,
                      !String(describing: type(of: window)).contains("StatusBar") else { return }
                self.close()
            }
            return event
        }) { monitors.append(local) }
    }

    private func updateAccessibilityLabel() {
        statusItem.button?.setAccessibilityLabel("AI Usage. Claude \(store.menuValue(.claude)). Codex \(store.menuValue(.codex)).")
    }
}

/// Borderless, non-activating, above the menu bar: the same kind of window MenuBarExtra used.
final class PopoverPanel: NSPanel {
    var onEscape: (() -> Void)?

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: StatusPopover.width, height: 100),
                   styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView], backing: .buffered, defer: true)
        level = .popUpMenu
        collectionBehavior = [.canJoinAllApplications]
        hasShadow = true
        isOpaque = false
        backgroundColor = .clear
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isMovable = false
    }

    // Borderless panels can't become key by default; Esc and ⌘Q need a key window.
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { onEscape?() }
}

/// MonitorView at the height MenuBarExtra gave it, pinned to the top of the window, reporting that height.
private struct PopoverContent: View {
    @ObservedObject var store: MonitorStore
    let heightChanged: (CGFloat) -> Void

    var body: some View {
        SmallestHeight {
            MonitorView(store: store)
                .background { GeometryReader { proxy in Color.clear.preference(key: HeightKey.self, value: proxy.size.height) } }
        }
        .onPreferenceChange(HeightKey.self) { value in MainActor.assumeIsolated { heightChanged(value) } }
        // Until the window catches up, extra room goes below the content, never above it.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private struct HeightKey: PreferenceKey {
        static let defaultValue: CGFloat = 0
        static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
    }
}

/// Lays its content out at the smallest height it accepts, as MenuBarExtra did (a few points under its
/// ideal height), so the popover looks exactly as before.
private struct SmallestHeight: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(ProposedViewSize(width: proposal.width, height: 0)) ?? .zero
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let content = subviews.first else { return }
        let size = content.sizeThatFits(ProposedViewSize(width: bounds.width, height: 0))
        content.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(size))
    }
}
