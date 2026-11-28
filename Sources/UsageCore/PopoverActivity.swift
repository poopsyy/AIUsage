import Foundation

/// What runs only while the popover is open. The popover window reports each open and close here;
/// repeated reports of the same state do nothing, so the sampler is started and stopped once each time.
@MainActor
public final class PopoverActivity {
    public private(set) var isOpen = false
    private let sampler: SystemStatsSampler?
    /// Called on each open, after the sampler starts. The app loads today's usage here.
    public var onOpen: (() -> Void)?

    public init(sampler: SystemStatsSampler?) { self.sampler = sampler }

    public func setOpen(_ open: Bool) {
        guard open != isOpen else { return }
        isOpen = open
        if open {
            sampler?.start()
            onOpen?()
        } else {
            sampler?.stop()
        }
    }
}
