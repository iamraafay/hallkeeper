import CoreGraphics
// Lists which processes own windows on screen. Used to see whether a crash pop-up is showing.
let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
for window in list {
    let bounds = window["kCGWindowBounds"] as? [String: Any] ?? [:]
    print(window["kCGWindowOwnerName"] ?? "?", window["kCGWindowOwnerPID"] ?? 0, window["kCGWindowNumber"] ?? 0, "\(bounds["Width"] ?? 0)x\(bounds["Height"] ?? 0)", separator: "|")
}
