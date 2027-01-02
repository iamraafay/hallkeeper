import AppKit
import XCTest
@testable import HallkeeperCore
@testable import HallkeeperUI

/// Real crashes and macOS's real setting. These show windows and change a setting of the whole Mac,
/// so they run only on GitHub's Mac, where nobody is, and never anywhere else.
@MainActor final class RealCrashTests: XCTestCase {
    private var folder: URL!
    private let setting = MacPopups()

    override func setUp() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["GITHUB_ACTIONS"] == "true", environment["HALLKEEPER_REAL_CRASHES"] == "1" else { throw XCTSkip("Crashes apps and changes macOS's crash setting, so it runs only on GitHub's Mac.") }
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("hallkeeper-crash-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    override func tearDown() async throws { if let folder { try? FileManager.default.removeItem(at: folder) } }

    @discardableResult private func run(_ tool: String, _ words: [String], file: StaticString = #filePath, line: UInt = #line) async throws -> String {
        let process = Process(), output = folder.appendingPathComponent(UUID().uuidString)
        FileManager.default.createFile(atPath: output.path, contents: nil)
        process.executableURL = URL(fileURLWithPath: tool); process.arguments = words
        let handle = try FileHandle(forWritingTo: output)
        process.standardOutput = handle; process.standardError = handle
        let status: Int32 = try await withCheckedThrowingContinuation { next in
            process.terminationHandler = { next.resume(returning: $0.terminationStatus) }
            do { try process.run() } catch { process.terminationHandler = nil; next.resume(throwing: error) }
        }
        let text = (try? String(contentsOf: output, encoding: .utf8)) ?? ""
        XCTAssertEqual(status, 0, "\(words.joined(separator: " ")): \(text)", file: file, line: line)
        return text
    }
    private func plist(_ name: String, _ more: String = "") -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>com.example.\(name.lowercased())</string><key>CFBundleName</key><string>\(name)</string>
        <key>CFBundleExecutable</key><string>\(name)</string><key>CFBundlePackageType</key><string>APPL</string><key>CFBundleVersion</key><string>1</string><key>CFBundleShortVersionString</key><string>1.0</string>\(more)</dict></plist>
        """
    }

    /// The windows macOS shows about crashes belong to a program of its own.
    private func crashWindows() -> [Int: String] {
        let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return Dictionary(all.compactMap { one in
            guard let owner = one[kCGWindowOwnerName as String] as? String, ["UserNotificationCenter", "Problem Reporter", "ReportCrash"].contains(owner), let number = one[kCGWindowNumber as String] as? Int else { return nil }
            return (number, "\(owner) \(one[kCGWindowBounds as String] ?? "")")
        }, uniquingKeysWith: { $1 })
    }
    /// Closes them, so each crash starts with a clear screen.
    private func clearWindows() async {
        for _ in 0..<5 where !crashWindows().isEmpty {
            for app in NSWorkspace.shared.runningApplications where app.localizedName == "UserNotificationCenter" || app.localizedName == "Problem Reporter" { app.forceTerminate() }
            _ = try? await run("/bin/sh", ["-c", "killall -9 UserNotificationCenter 'Problem Reporter' 2>/dev/null; true"])
            await settle(2)
        }
        print("Windows after clearing: \(crashWindows())")
    }

    /// Every value that may have been there comes back exactly, in a place of its own.
    func testAnyValueComesBack() async throws {
        let place = "com.raafay.hallkeeper.trial.\(UUID().uuidString.prefix(8))", popups = MacPopups(place: place)
        for value: Any in ["server", "none", "", "two words", "3", 3, true, 1.5, ["a": [1, "b"]], "<b>", "(1, 2)"] {
            try await popups.write(nil)
            let none = try await popups.read()
            XCTAssertNil(none)
            try await popups.write(MacPopups.data(value))
            let seen = try await popups.read()
            XCTAssertEqual(seen, MacPopups.data(value), "\(value)")
        }
        try await popups.write(nil)
    }

    // 29
    func testTheRealSwitch() async throws {
        let app = folder.appendingPathComponent("Example.app"), macOS = app.appendingPathComponent("Contents/MacOS")
        try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
        try plist("Example").write(to: app.appendingPathComponent("Contents/Info.plist"), atomically: true, encoding: .utf8)
        let source = folder.appendingPathComponent("main.swift")
        try """
        import AppKit
        final class Delegate: NSObject, NSApplicationDelegate {
            func applicationDidFinishLaunching(_ notification: Notification) { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { crashOnPurpose() } }
        }
        @inline(never) func crashOnPurpose() { fatalError("on purpose") }
        let delegate = Delegate()
        NSApplication.shared.delegate = delegate
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.run()
        """.write(to: source, atomically: true, encoding: .utf8)
        try await run("/usr/bin/xcrun", ["swiftc", "-swift-version", "5", source.path, "-o", macOS.appendingPathComponent("Example").path])

        let scene = try await Scene(#"{"simulators": []}"#), hall = scene.hall, reports = ReportFolder.mac, first = try await setting.read()
        print("The crash setting on this Mac: \(first.map { String(decoding: $0, as: UTF8.self) } ?? "none")")
        // This Mac may come with the windows off, so begin as a Mac normally is.
        try await setting.write(nil)
        hall.popups = setting
        hall.state.reportsSince = Date().timeIntervalSince1970 - 1
        // Made-up time would never match a real report.
        scene.clock.now = Date()
        func crash() async throws -> Bool {
            await clearWindows()
            let before = Set(crashWindows().keys)
            let found = Set((try? FileManager.default.contentsOfDirectory(atPath: reportsPath)) ?? [])
            try await run("/usr/bin/open", ["-n", app.path])
            await eventually("a report", seconds: 60) { Set((try? FileManager.default.contentsOfDirectory(atPath: reportsPath)) ?? []).subtracting(found).contains { $0.hasPrefix("Example-") } }
            var new: [Int: String] = [:]
            for _ in 0..<50 where new.isEmpty { new = crashWindows().filter { !before.contains($0.key) }; await settle(0.2) }
            let value = try await setting.read()
            print("With \(value.map { String(decoding: $0, as: UTF8.self) }?.components(separatedBy: "\n").first { $0.contains("<string>") } ?? "no value"): \(new)")
            scene.clock.now = Date()
            return !new.isEmpty
        }
        let usual = try await crash()
        print("macOS showed a window: \(usual)")
        for round in 1...3 {
            try await hall.setPopups(hidden: true)
            let hidden = try await crash()
            XCTAssertFalse(hidden, "round \(round): a window with the switch on")
            await eventually("the line", seconds: 30) { await hall.lookForCrashes(in: reports); return hall.recentCrashes.first?.times == round }
            XCTAssertEqual(hall.recentCrashes.map(\.text), ["Example crashed on this Mac."], "those without the switch had a window")
            try await hall.setPopups(hidden: false)
            let back = try await setting.read(); XCTAssertNil(back)
            let after = try await crash()
            XCTAssertTrue(after, "round \(round): no window after the switch went off")
        }
        XCTAssertTrue(usual, "Without a window at first, this proves nothing about the switch.")
        try await setting.write(first)
    }
    private var reportsPath: String { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DiagnosticReports").path }

    /// The app itself, with a file instead of macOS's setting: quitting it puts the setting back, and opening it hides the windows again.
    func testQuittingTheApp() async throws {
        let setting = SamplePopups(file: folder.appendingPathComponent("crash-setting.plist")), before = MacPopups.data("developer")
        try await setting.write(before)
        try #"{"hidesPopups": true}"#.write(to: folder.appendingPathComponent("state.json"), atomically: true, encoding: .utf8)
        try #"{"simulators": []}"#.write(to: folder.appendingPathComponent("sample.json"), atomically: true, encoding: .utf8)
        for _ in 0..<2 {
            let app = Process()
            app.executableURL = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("Hallkeeper")
            app.arguments = ["--data", folder.path, "--sample", folder.appendingPathComponent("sample.json").path, "--phone", "off", "--behind"]
            try app.run()
            defer { if app.isRunning { app.terminate() } }
            await eventually("hidden", seconds: 90) { setting.read() == MacPopups.hidden }
            await settle(2)
            XCTAssertEqual(NSRunningApplication(processIdentifier: app.processIdentifier)?.terminate(), true)
            await eventually("quit", seconds: 30) { !app.isRunning }
            XCTAssertEqual(setting.read(), before)
        }
    }

    // 30
    func testARealCrashInASimulator() async throws {
        struct Devices: Decodable { struct Device: Decodable { var udid: String, name: String, state: String, isAvailable: Bool? }; var devices: [String: [Device]] }
        let list = try await run("/usr/bin/xcrun", ["simctl", "list", "devices", "available", "-j"])
        let all = try JSONDecoder().decode(Devices.self, from: Data(list[(list.firstIndex(of: "{") ?? list.startIndex)...].utf8)).devices
        guard let device = all.sorted(by: { $0.key > $1.key }).filter({ $0.key.contains("iOS") }).flatMap(\.value).first(where: { $0.name.hasPrefix("iPhone") && $0.state == "Shutdown" }) else { throw XCTSkip("This Mac has no simulator to use.") }
        let app = folder.appendingPathComponent("Example.app"), source = folder.appendingPathComponent("main.swift")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        try plist("Example", "<key>MinimumOSVersion</key><string>17.0</string><key>CFBundleSupportedPlatforms</key><array><string>iPhoneSimulator</string></array>").write(to: app.appendingPathComponent("Info.plist"), atomically: true, encoding: .utf8)
        try """
        import Foundation
        @inline(never) func crashOnPurpose() { fatalError("on purpose") }
        crashOnPurpose()
        """.write(to: source, atomically: true, encoding: .utf8)
        try await run("/usr/bin/xcrun", ["--sdk", "iphonesimulator", "swiftc", "-swift-version", "5", "-target", "arm64-apple-ios17.0-simulator", source.path, "-o", app.appendingPathComponent("Example").path])
        try await run("/usr/bin/codesign", ["--force", "--sign", "-", app.path])
        try await run("/usr/bin/xcrun", ["simctl", "bootstatus", device.udid, "-b"])
        do {
            try await run("/usr/bin/xcrun", ["simctl", "install", device.udid, app.path])
            let scene = try await Scene(#"{"simulators": []}"#), hall = scene.hall, agent = Agent(role: .qa, project: "Example", story: "012"), session = Session(pid: 1, began: 1)
            let notifications = scene.folder.appendingPathComponent("notifications.txt"), notifier = SampleNotifications(file: notifications)
            hall.notifier = notifier
            hall.state.reportsSince = Date().timeIntervalSince1970 - 1
            hall.state.holdings = [Holding(simulator: device.udid, agent: agent, session: session, from: Date().timeIntervalSince1970 - 1)]
            for number in 1...3 {
                // It may be gone before simctl sees it start.
                try await run("/bin/sh", ["-c", "xcrun simctl launch \(device.udid) com.example.example; true"])
                await eventually("report \(number)", seconds: 180) { scene.clock.now = Date(); await hall.lookForCrashes(in: .mac); return hall.recentCrashes.first { $0.text.hasPrefix("Example crashed") }?.times == number }
            }
            let message = hall.messages(for: session, [agent]).map(\.text).joined(separator: "\n")
            print(message.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
            // iOS may leave out what fatalError said.
            XCTAssertTrue(message.contains("Example  crashOnPurpose()") && message.contains("It crashed 3 times"), message)
            XCTAssertTrue(((try? String(contentsOf: notifications, encoding: .utf8)) ?? "").hasPrefix("Example crashed 3 times\n"))
            // What else the simulator wrote down in that time is left out.
            XCTAssertEqual(hall.recentCrashes.count, 1, "\(hall.recentCrashes.map(\.text))")
        } catch { XCTFail("\(error)") }
        try await run("/usr/bin/xcrun", ["simctl", "shutdown", device.udid])
    }
}
