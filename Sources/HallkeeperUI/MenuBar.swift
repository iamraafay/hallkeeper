import AppKit
import HallkeeperCore
import SwiftUI

/// The key in the menu bar, and the panel under it.
@MainActor public final class MenuBar: NSObject, NSPopoverDelegate {
    private let hall: Hall
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let popover = NSPopover()
    let panel: PanelModel
    public let windows: LiveWindows

    public init(hall: Hall, screenshotFolder: URL) {
        self.hall = hall
        panel = PanelModel(hall: hall)
        windows = LiveWindows(hall: hall, screenshotFolder: screenshotFolder)
        super.init()
        let view = PanelView(model: panel, openWindow: { [weak self] id, start in
            self?.popover.performClose(nil)
            self?.windows.show(id, start: start)
        }, quit: { NSApp.terminate(nil) })
        popover.contentViewController = NSHostingController(rootView: view)
        popover.behavior = .transient
        popover.delegate = self
        item.button?.image = NSImage(systemSymbolName: "key.fill", accessibilityDescription: nil)
        item.button?.imagePosition = .imageLeading
        item.button?.target = self
        item.button?.action = #selector(toggle)
        showCount()
    }

    /// Runs again by itself whenever the number of turns changes.
    private func showCount() {
        let count = withObservationTracking { hall.state.turns.count } onChange: { [weak self] in
            Task { @MainActor in self?.showCount() }
        }
        item.button?.title = " \(count)"
        item.button?.setAccessibilityLabel("Hallkeeper, \(count) running \(count == 1 ? "turn" : "turns")")
    }

    @objc func toggle() {
        guard let button = item.button else { return }
        if popover.isShown { popover.performClose(nil); return }
        NSApp.activate()
        // Without this the panel copies the menu bar, which can be dark on a light Mac.
        popover.appearance = NSApp.effectiveAppearance
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        panel.opened()
    }
    public func popoverDidClose(_ notification: Notification) { panel.closed() }

    var isOpen: Bool { popover.isShown }
    var itemFrame: CGRect? { item.button?.window?.frame }
    var title: String { item.button?.title ?? "" }
    var panelWindow: NSWindow? { popover.contentViewController?.view.window }
    public func remove() { NSStatusBar.system.removeStatusItem(item) }
}
