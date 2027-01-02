import AppKit
import XCTest
@testable import HallkeeperUI

/// Tests share the Mac with whoever is using it, so they show nothing. The few that are about the screen itself ask first.
@MainActor enum OnScreen {
    /// Looks at the Mac's own list of what is on its screen, all through the run.
    private final class Watch: @unchecked Sendable {
        private let lock = NSLock()
        private var isOn = false, isAllowed = false, seen: Set<String> = []
        func allow(_ allowed: Bool) { lock.withLock { isAllowed = allowed } }
        func takeSeen() -> [String] { lock.withLock { defer { seen = [] }; return seen.sorted() } }
        func begin() {
            guard lock.withLock({ defer { isOn = true }; return !isOn }) else { return }
            Thread.detachNewThread { [self] in while true { look(); Thread.sleep(forTimeInterval: 0.05) } }
        }
        func look() {
            guard lock.withLock({ !isAllowed }) else { return }
            let mine = OnScreen.windows().filter { $0[kCGWindowAlpha as String] as? Double != 0 }
            lock.withLock { if !isAllowed { for one in mine { seen.insert("\(one[kCGWindowName as String] ?? "a window") at \(one[kCGWindowBounds as String] ?? "")") } } }
        }
    }
    private static let watch = Watch()
    /// This program's open windows, the see-through ones too.
    nonisolated static func windows() -> [[String: Any]] {
        (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []).filter { $0[kCGWindowOwnerPID as String] as? Int32 == getpid() }
    }

    static func forbid() { staysHidden = true; watch.allow(false); watch.begin() }
    /// Skips the test unless someone asked for it.
    static func ask() throws {
        guard ProcessInfo.processInfo.environment["HALLKEEPER_ON_SCREEN"] == "1" else { throw XCTSkip("Shows windows on this Mac. Set HALLKEEPER_ON_SCREEN=1 to run it.") }
        allow()
    }
    static func allow() { watch.allow(true); staysHidden = false }
    static func assertNothing(file: StaticString = #filePath, line: UInt = #line) {
        watch.look()
        XCTAssertEqual(watch.takeSeen(), [], "on the Mac's screen", file: file, line: line)
    }
}
