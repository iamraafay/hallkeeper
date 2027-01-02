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
                await eventually("report \(number)", seconds: 400) { scene.clock.now = Date(); await hall.lookForCrashes(in: .mac); return hall.recentCrashes.first { $0.text.hasPrefix("Example crashed") }?.times == number }
            }
            let message = hall.messages(for: session, [agent]).map(\.text).joined(separator: "\n")
            print(message.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
            // iOS may leave out what fatalError said.
            XCTAssertTrue(message.contains("Example  crashOnPurpose()") && message.contains("It crashed 3 times"), message)
            XCTAssertTrue(((try? String(contentsOf: notifications, encoding: .utf8)) ?? "").hasPrefix("Example crashed 3 times\n"))
            // What else the simulator wrote down in that time is left out.
            XCTAssertEqual(hall.recentCrashes.count, 1, "\(hall.recentCrashes.map(\.text))")
            try await debugBuilds(device.udid)
            try await unitTests(device.udid)
        } catch { XCTFail("\(error)") }
        try await run("/usr/bin/xcrun", ["simctl", "shutdown", device.udid])
    }

    /// Waits for the next report that `isIt` accepts, and reads it.
    private func nextCrash(_ what: String, _ known: Set<String>, _ isIt: (CrashReport) -> Bool) async -> (crash: CrashReport, names: [String])? {
        for _ in 0..<400 {
            for name in Set((try? FileManager.default.contentsOfDirectory(atPath: reportsPath)) ?? []).subtracting(known) where name.hasSuffix(".ips") {
                let file = URL(fileURLWithPath: reportsPath).appendingPathComponent(name)
                guard case .crash(let crash) = ReportReader.read(file, isLast: false), isIt(crash), let data = try? Data(contentsOf: file) else { continue }
                // Every function on the way, by the names a real report gives them.
                let body = data.split(separator: 10, maxSplits: 1).last.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
                let threads = body["threads"] as? [[String: Any]] ?? [], index = body["faultingThread"] as? Int ?? 0, images = body["usedImages"] as? [[String: Any]] ?? []
                let frames = body["lastExceptionBacktrace"] as? [[String: Any]] ?? (threads.indices.contains(index) ? threads[index]["frames"] as? [[String: Any]] ?? [] : [])
                let names = frames.map { "\((($0["imageIndex"] as? Int).flatMap { images.indices.contains($0) ? images[$0]["name"] as? String : nil }) ?? "?")  \($0["symbol"] as? String ?? "+\($0["imageOffset"] ?? 0)")" }
                print("== \(what): \(crash.app), \(body["procPath"] as? String ?? "")\n   " + names.joined(separator: "\n   "))
                return (crash, names)
            }
            await settle(1)
        }
        XCTFail("No report: \(what)")
        return nil
    }
    private var known: Set<String> { Set((try? FileManager.default.contentsOfDirectory(atPath: reportsPath)) ?? []) }

    /// Apps as Xcode builds them while people work on them. Two crashes in iOS's own code, started from the event loop, have only the app's start in common.
    private func debugBuilds(_ device: String) async throws {
        let crashes = """
        import UIKit
        final class Crasher: NSObject {
            static let only = Crasher()
            func plan() {
                switch ProcessInfo.processInfo.arguments.last {
                case "timer": Timer.scheduledTimer(timeInterval: 1, target: self, selector: NSSelectorFromString("missing"), userInfo: nil, repeats: false)
                case "notification":
                    NotificationCenter.default.addObserver(self, selector: NSSelectorFromString("missing"), name: Notification.Name("later"), object: nil)
                    NotificationQueue.default.enqueue(Notification(name: Notification.Name("later")), postingStyle: .whenIdle)
                default: DispatchQueue.main.asyncAfter(deadline: .now() + 1) { Self.ownCode() }
                }
            }
            @inline(never) static func ownCode() { fatalError("on purpose") }
        }
        """
        let starts = ["Modern": """
        import SwiftUI
        @main struct ModernApp: App {
            var body: some Scene { WindowGroup { Text("Example").onAppear { Crasher.only.plan() } } }
        }
        """, "Classic": """
        import UIKit
        @main final class AppDelegate: UIResponder, UIApplicationDelegate {
            func application(_ app: UIApplication, configurationForConnecting session: UISceneSession, options: UIScene.ConnectionOptions) -> UISceneConfiguration {
                let configuration = UISceneConfiguration(name: nil, sessionRole: session.role); configuration.delegateClass = SceneDelegate.self; return configuration
            }
        }
        final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
            func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) { Crasher.only.plan() }
        }
        """]
        for (name, start) in starts.sorted(by: { $0.key < $1.key }) {
            let place = folder.appendingPathComponent(name), project = place.appendingPathComponent("Example.xcodeproj")
            try FileManager.default.createDirectory(at: place.appendingPathComponent("Code"), withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
            try start.write(to: place.appendingPathComponent("Code/Start.swift"), atomically: true, encoding: .utf8)
            try crashes.write(to: place.appendingPathComponent("Code/Crasher.swift"), atomically: true, encoding: .utf8)
            try Self.project(name).write(to: project.appendingPathComponent("project.pbxproj"), atomically: true, encoding: .utf8)
            try await run("/usr/bin/xcrun", ["xcodebuild", "-quiet", "-project", project.path, "-target", name, "-configuration", "Debug", "-sdk", "iphonesimulator", "ARCHS=arm64", "ENABLE_XOJIT_PREVIEWS=YES", "ENABLE_DEBUG_DYLIB=YES", "SYMROOT=\(place.path)/built", "OBJROOT=\(place.path)/parts", "build"])
            let app = place.appendingPathComponent("built/Debug-iphonesimulator/\(name).app")
            XCTAssertTrue(FileManager.default.fileExists(atPath: app.appendingPathComponent("\(name).debug.dylib").path), "not the kind of build this is about: \((try? FileManager.default.contentsOfDirectory(atPath: app.path)) ?? [])")
            try await run("/usr/bin/xcrun", ["simctl", "install", device, app.path])
            var places: [String: String] = [:]
            for way in ["timer", "notification", "own"] {
                let before = known
                try await run("/bin/sh", ["-c", "xcrun simctl launch \(device) com.example.\(name.lowercased()) \(way); true"])
                guard let found = await nextCrash("\(name), \(way)", before, { $0.app == name }) else { continue }
                XCTAssertEqual(found.crash.simulator, device)
                places[way] = try XCTUnwrap(found.crash.place)
            }
            XCTAssertEqual(Set(places.values).count, 3, "\(name): different crashes are at different places")
        }
    }

    /// Unit tests without an app, as Xcode runs them in a simulator.
    private func unitTests(_ device: String) async throws {
        let place = folder.appendingPathComponent("Notes")
        for part in ["Sources/Notes", "Tests/NotesTests"] { try FileManager.default.createDirectory(at: place.appendingPathComponent(part), withIntermediateDirectories: true) }
        try """
        // swift-tools-version: 6.0
        import PackageDescription
        let package = Package(name: "Notes", platforms: [.iOS(.v17)], products: [.library(name: "Notes", targets: ["Notes"])], targets: [.target(name: "Notes"), .testTarget(name: "NotesTests", dependencies: ["Notes"])])
        """.write(to: place.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
        try "public func count() -> Int { 1 }".write(to: place.appendingPathComponent("Sources/Notes/Notes.swift"), atomically: true, encoding: .utf8)
        try """
        import XCTest
        final class ListTests: XCTestCase { func testOpen() { let all: [Int] = []; print(all[1]) } }
        """.write(to: place.appendingPathComponent("Tests/NotesTests/ListTests.swift"), atomically: true, encoding: .utf8)
        let before = known
        try await run("/bin/sh", ["-c", "cd '\(place.path)' && xcrun xcodebuild test -scheme Notes -destination 'platform=iOS Simulator,id=\(device)' -parallel-testing-enabled NO -derivedDataPath '\(place.path)/built' | tail -30; true"])
        let found = await nextCrash("unit tests", before) { $0.app == "NotesTests" || $0.app == "xctest" }
        XCTAssertEqual(found?.crash.app, "NotesTests"); XCTAssertEqual(found?.crash.simulator, device)
        XCTAssertTrue(found?.crash.text.contains("In the test: ListTests.testOpen()") == true, found?.crash.text ?? "")
    }

    private static func project(_ name: String) -> String {
        """
        // !$*UTF8*$!
        { archiveVersion = 1; classes = {}; objectVersion = 77; rootObject = A1; objects = {
          A1 = { isa = PBXProject; buildConfigurationList = A2; compatibilityVersion = "Xcode 16.0"; developmentRegion = en; knownRegions = (en, Base); mainGroup = A3; productRefGroup = A4; projectDirPath = ""; projectRoot = ""; targets = (A5); };
          A2 = { isa = XCConfigurationList; buildConfigurations = (A6); defaultConfigurationName = Debug; };
          A3 = { isa = PBXGroup; children = (A7, A4); sourceTree = "<group>"; };
          A4 = { isa = PBXGroup; children = (A8); name = Products; sourceTree = "<group>"; };
          A5 = { isa = PBXNativeTarget; buildConfigurationList = A9; buildPhases = (B1); buildRules = (); dependencies = (); fileSystemSynchronizedGroups = (A7); name = \(name); productName = \(name); productReference = A8; productType = "com.apple.product-type.application"; };
          A6 = { isa = XCBuildConfiguration; name = Debug; buildSettings = { ONLY_ACTIVE_ARCH = YES; SDKROOT = iphoneos; SWIFT_OPTIMIZATION_LEVEL = "-Onone"; DEBUG_INFORMATION_FORMAT = dwarf; ENABLE_TESTABILITY = YES; }; };
          A7 = { isa = PBXFileSystemSynchronizedRootGroup; path = Code; sourceTree = "<group>"; };
          A8 = { isa = PBXFileReference; explicitFileType = wrapper.application; includeInIndex = 0; path = \(name).app; sourceTree = BUILT_PRODUCTS_DIR; };
          A9 = { isa = XCConfigurationList; buildConfigurations = (B2); defaultConfigurationName = Debug; };
          B1 = { isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = (); runOnlyForDeploymentPostprocessing = 0; };
          B2 = { isa = XCBuildConfiguration; name = Debug; buildSettings = { PRODUCT_NAME = "$(TARGET_NAME)"; PRODUCT_BUNDLE_IDENTIFIER = com.example.\(name.lowercased()); GENERATE_INFOPLIST_FILE = YES; INFOPLIST_KEY_UIApplicationSceneManifest_Generation = YES; INFOPLIST_KEY_UILaunchScreen_Generation = YES; IPHONEOS_DEPLOYMENT_TARGET = 17.0; SWIFT_VERSION = 5.0; TARGETED_DEVICE_FAMILY = "1,2"; CODE_SIGN_IDENTITY = "-"; CODE_SIGNING_REQUIRED = NO; ENABLE_PREVIEWS = YES; GCC_OPTIMIZATION_LEVEL = 0; }; };
        }; }
        """
    }
}
