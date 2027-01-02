import AppKit
import HallkeeperCore
import HallkeeperPhone
import SwiftUI

/// Test builds can stay behind other apps, so a test doesn't take the keyboard from whoever is using the Mac.
@MainActor public var staysBehind = false
@MainActor func comeForward() { if !staysBehind { NSApp.activate() } }

#if TEST_BUILD
/// Tests put nothing on the Mac's screen or in its menu bar, unless they are about exactly that.
@MainActor public var staysHidden = false
#else
@MainActor let staysHidden = false
#endif

/// The key in the menu bar, and the panel under it.
@MainActor public final class MenuBar: NSObject, NSPopoverDelegate {
    private let hall: Hall
    private let item = staysHidden ? nil : NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let popover = NSPopover()
    let panel: PanelModel
    public let windows: LiveWindows

    public init(hall: Hall, phones: Phones, screenshotFolder: URL) {
        self.hall = hall
        panel = PanelModel(hall: hall, phones: phones)
        windows = LiveWindows(hall: hall, screenshotFolder: screenshotFolder)
        super.init()
        let view = PanelView(model: panel, openWindow: { [weak self] id, start in
            self?.popover.performClose(nil)
            self?.windows.show(id, start: start)
        }, quit: { NSApp.terminate(nil) })
        let hosting = NSHostingController(rootView: view)
        // The contents never resize the panel. macOS keeps its bottom corner when they do, so it grows off the top of the screen.
        hosting.sizingOptions = []
        popover.contentViewController = hosting
        popover.behavior = .transient
        popover.delegate = self
        item?.button?.image = NSImage(systemSymbolName: "key.fill", accessibilityDescription: nil)
        item?.button?.imagePosition = .imageLeading
        item?.button?.target = self
        item?.button?.action = #selector(toggle)
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        showCount()
    }

    /// Runs again by itself whenever the number of turns changes.
    private func showCount() {
        let count = withObservationTracking { hall.state.turns.count } onChange: { [weak self] in
            Task { @MainActor in self?.showCount() }
        }
        item?.button?.title = " \(count)"
        item?.button?.setAccessibilityLabel("Hallkeeper, \(count) running \(count == 1 ? "turn" : "turns")")
    }

    @objc func toggle() {
        guard let button = item?.button else { return }
        if popover.isShown { popover.performClose(nil) } else { open(under: button) }
    }

    func open(under view: NSView) {
        guard Self.isOnAScreen(view) else { return }
        comeForward()
        // Without this the panel copies the menu bar, which can be dark on a light Mac.
        popover.appearance = NSApp.effectiveAppearance
        // macOS picks the place from this size, so it has to be right before the panel opens.
        let screen = view.window?.screen ?? NSScreen.main
        panel.size = Self.size(in: screen?.visibleFrame.size ?? PanelModel.fullSize)
        popover.contentSize = panel.size
        popover.show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
        panel.opened()
    }

    /// A new key is above the screen until macOS gives it a place. The panel would open up there too, with its top cut off.
    static func isOnAScreen(_ view: NSView) -> Bool {
        guard let window = view.window else { return false }
        let key = window.convertToScreen(view.convert(view.bounds, to: nil))
        return NSScreen.screens.contains { $0.frame.contains(CGPoint(x: key.midX, y: key.minY - 1)) }
    }

    /// The panel's full size, or less on a small screen. `space` is the screen without the menu bar and Dock.
    static func size(in space: CGSize) -> CGSize {
        let full = PanelModel.fullSize, edge: CGFloat = 30 // The arrow, and a little room below.
        return CGSize(width: min(full.width, space.width - edge), height: min(full.height, space.height - edge))
    }

    /// The screen it was placed for may be gone or smaller, so the next press places it again.
    @objc private func screensChanged() { popover.close() }

    public func popoverDidClose(_ notification: Notification) { panel.closed() }

    var isOpen: Bool { popover.isShown }
    var hasPlace: Bool { item?.button.map(Self.isOnAScreen) ?? false }
    var itemFrame: CGRect? { item?.button?.window?.frame }
    var title: String { item?.button?.title ?? "" }
    var panelWindow: NSWindow? { popover.contentViewController?.view.window }
    public func remove() { item.map { NSStatusBar.system.removeStatusItem($0) } }
}
