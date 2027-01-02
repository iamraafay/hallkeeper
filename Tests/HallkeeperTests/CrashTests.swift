import XCTest
@testable import HallkeeperAgents
@testable import HallkeeperCommand
@testable import HallkeeperCore
@testable import HallkeeperUI

/// A made-up crash report, in the form macOS writes them.
struct Report {
    var app = "Notes", id = "com.example.notes", kind = "309"
    var path = "/Users/USER/Library/Developer/CoreSimulator/Devices/\(Report.device)/data/Containers/Bundle/Application/\(Report.other)/Notes.app/Notes"
    var time = Date(timeIntervalSince1970: 1_800_000_000)
    var simulator: String? = Report.device
    var symbol: String? = "ListView.open(_:)"
    var offset = 4096
    var extra: [String: Any] = [:]

    static let device = "11111111-2222-3333-4444-555555555555", other = "99999999-2222-3333-4444-555555555555"

    /// A program of the Mac itself.
    static func mac(_ app: String = "Sketches", path: String? = nil, id: String = "com.example.sketches") -> Report {
        Report(app: app, id: id, path: path ?? "/Applications/\(app).app/Contents/MacOS/\(app)", simulator: nil)
    }
    private func text(_ date: Date, _ style: String) -> String {
        let format = DateFormatter(); format.locale = Locale(identifier: "en_US_POSIX"); format.dateFormat = style
        return format.string(from: date)
    }
    var head: Data { json(["app_name": app, "timestamp": text(time, "yyyy-MM-dd HH:mm:ss.00 Z"), "bug_type": kind, "bundleID": id, "name": app, "incident_id": "X"]) }
    var body: Data {
        var own: [String: Any] = ["imageOffset": offset, "imageIndex": 0]
        if let symbol { own["symbol"] = symbol; own["symbolLocation"] = 52 }
        let all: [String: Any] = [
            "captureTime": text(time, "yyyy-MM-dd HH:mm:ss.SSSS Z"), "procName": app, "procPath": path, "pid": 1,
            "coalitionName": simulator.map { "com.apple.CoreSimulator.SimDevice.\($0)" } ?? id,
            "bundleInfo": ["CFBundleShortVersionString": "1.2", "CFBundleVersion": "7", "CFBundleIdentifier": id],
            "exception": ["type": "EXC_BREAKPOINT", "signal": "SIGTRAP", "codes": "0x1"],
            "termination": ["namespace": "SIGNAL", "indicator": "Trace/BPT trap: 5"],
            "asi": ["libswiftCore.dylib": ["Notes/ListView.swift:12: Fatal error: Index out of range"]],
            "faultingThread": 1,
            "threads": [["id": 1, "frames": [["imageOffset": 1, "symbol": "waiting", "symbolLocation": 1, "imageIndex": 1]]],
                        ["id": 2, "triggered": true, "frames": [["imageOffset": 9, "symbol": "_assertionFailure", "symbolLocation": 176, "imageIndex": 1], own]]],
            "usedImages": [["name": app, "path": path], ["name": "libswiftCore.dylib", "path": "/Volumes/VOLUME/*/RuntimeRoot/usr/lib/swift/libswiftCore.dylib"]],
        ]
        return json(all.merging(extra) { $1 })
    }
    var data: Data { head + Data("\n".utf8) + body }
    private func json(_ value: [String: Any]) -> Data { try! JSONSerialization.data(withJSONObject: value) }
    func read(isLast: Bool = false, name: String = "a.ips") -> ReportReader.Reading { ReportReader.read(data, name: name, path: "/r/\(name)", written: time, isLast: isLast) }
    var crash: CrashReport? { if case .crash(let crash) = read() { crash } else { nil } }
}

@MainActor private final class FakeNotifier: Notifier {
    var all: [String] = []
    func notify(_ title: String, _ text: String) { all.append("\(title). \(text)") }
}

/// Crashes, by criterion number in the story. Every report is made up, and macOS's setting is a file.
@MainActor final class CrashTests: XCTestCase {
    private let free = #"{"simulators": [{"name": "A"}, {"name": "B"}, {"name": "X", "listed": false}]}"#
    private let notifier = FakeNotifier()
    private func session(_ number: Int32) -> Session { Session(pid: number, began: 1) }
    private func agent(_ role: Role = .builder, _ project: String = "Example", _ story: String? = "012") -> Agent { Agent(role: role, project: project, story: story) }
    private func made() async throws -> (Scene, Hall, SamplePopups) {
        let scene = try await Scene(free), popups = SamplePopups(file: scene.folder.appendingPathComponent("setting.plist"))
        scene.hall.popups = popups; scene.hall.notifier = notifier
        return (scene, scene.hall, popups)
    }
    private func crash(_ scene: Scene, in name: String?, _ symbol: String? = "ListView.open(_:)", app: String = "Notes", at time: Date? = nil) -> CrashReport {
        var report = name == nil ? Report.mac(app) : Report(app: app)
        report.symbol = symbol; report.time = time ?? scene.clock.now
        var crash = report.crash!
        crash.simulator = name.map(scene.id)
        return crash
    }
    private func said(_ hall: Hall, _ number: Int32, _ agents: [Agent] = []) -> [String] { hall.messages(for: session(number), agents).map(\.text) }
    private func settled(_ scene: Scene) async throws { try await eventually("it runs") { try await scene.state("A") == .running } }

    // MARK: Reading

    func testWhatAReportSays() throws {
        let crash = try XCTUnwrap(Report().crash)
        XCTAssertEqual(crash.app, "Notes"); XCTAssertEqual(crash.simulator, Report.device)
        XCTAssertEqual(crash.time.timeIntervalSince1970, 1_800_000_000, accuracy: 0.01)
        for part in ["Notes 1.2 (7) – com.example.notes", "EXC_BREAKPOINT (SIGTRAP)", "Trace/BPT trap: 5", "Fatal error: Index out of range", "Crashed thread 1:", "ListView.open(_:) + 52", "The whole report: /r/a.ips"] {
            XCTAssertTrue(crash.text.contains(part), "\(part) in \(crash.text)")
        }
        XCTAssertFalse(crash.text.contains("waiting"), "only the thread that crashed")
        XCTAssertNil(Report.mac().crash?.simulator)
        XCTAssertNotNil(Report.mac().crash)
    }
    func testASimulatorIsKnownByThePathToo() {
        var report = Report(); report.simulator = nil
        XCTAssertEqual(report.crash?.simulator, Report.device)
    }

    func testWhatIsTheSamePlace() {
        func place(_ change: (inout Report) -> Void = { _ in }) -> String? { var report = Report(); change(&report); return report.crash?.place }
        XCTAssertNotNil(place())
        XCTAssertEqual(place(), place { $0.time += 60; $0.simulator = Report.other; $0.path = $0.path.replacingOccurrences(of: Report.other, with: Report.device) }, "on another simulator")
        XCTAssertEqual(place(), place { $0.offset = 8000 }, "the same function in a new build")
        XCTAssertNotEqual(place(), place { $0.symbol = "ListView.close()" })
        XCTAssertNotEqual(place(), place { $0.app = "Sketches" })
        XCTAssertNotEqual(place { $0.symbol = nil }, place { $0.symbol = nil; $0.offset = 8000 }, "without names")
        XCTAssertNil(place { $0.extra = ["threads": [], "faultingThread": 0] })
        XCTAssertFalse(place()!.contains("ListView"), "no names from the code are saved")
        // In iOS's own code, with only the beginning of the app below it.
        func deep(_ name: String, _ main: String = "main") -> String? {
            place { $0.extra = ["faultingThread": 0, "threads": [["frames": [["imageOffset": 1, "symbol": "abort", "imageIndex": 1], ["imageOffset": 2, "symbol": name, "imageIndex": 1], ["imageOffset": 3, "symbol": main, "imageIndex": 0]]]]] }
        }
        XCTAssertEqual(deep("drawText"), deep("drawText")); XCTAssertNotEqual(deep("drawText"), deep("playSound"))
        XCTAssertNotEqual(deep("drawText", "static NotesApp.$main()"), deep("playSound", "static NotesApp.$main()"))
        for main in ["__debug_main_executable_dylib_entry_point", "static App.$main()", "static AppDelegate.main()", "$s5Notes0A3AppV5$mainyyFZ", "@objc static NotesApp.$main()", "thunk for @escaping @callee_guaranteed () -> ()", "partial apply for thunk for @escaping @callee_guaranteed () -> ()"] {
            XCTAssertNotNil(deep("drawText", main)); XCTAssertNotEqual(deep("drawText", main), deep("playSound", main), main)
        }
        // Whatever it is called, what only runs iOS's event loop says nothing about the place.
        func looped(_ name: String) -> String? {
            place { $0.extra = ["faultingThread": 0, "threads": [["frames": [["imageOffset": 2, "symbol": name, "imageIndex": 1], ["imageOffset": 5, "symbol": "UIApplicationMain", "imageIndex": 1], ["imageOffset": 3, "symbol": "begin()", "imageIndex": 0]]]]] }
        }
        XCTAssertNotEqual(looped("drawText"), looped("playSound"))
        XCTAssertNotEqual(deep("drawText", "Notes.domain()"), nil); XCTAssertEqual(deep("drawText", "Notes.domain()"), deep("playSound", "Notes.domain()"), "a function of the app that only sounds alike")
        // Where an exception was thrown counts, not where the program ended.
        let thrown: [String: Any] = ["lastExceptionBacktrace": [["imageOffset": 1, "symbol": "objc_exception_throw", "imageIndex": 1], ["imageOffset": 2, "symbol": "Store.save()", "imageIndex": 0]]]
        XCTAssertEqual(place { $0.extra = thrown }, place { $0.extra = thrown; $0.symbol = "main" })
    }

    func testWhatIsntACrash() {
        func reading(_ change: (inout Report) -> Void, _ name: String = "a.ips") -> ReportReader.Reading { var report = Report(); change(&report); return report.read(name: name) }
        XCTAssertEqual(reading { $0.kind = "298" }, .other, "memory")
        XCTAssertEqual(reading { $0.extra = ["isNonFatal": 1] }, .other, "the app went on")
        XCTAssertEqual(reading({ _ in }, "ExcUserFault_Notes.ips"), .other)
        // iOS's own background programs, and macOS's.
        XCTAssertEqual(reading { $0.path = "/Volumes/VOLUME/*/RuntimeRoot/usr/libexec/exampled"; $0.id = "com.apple.exampled" }, .other)
        XCTAssertEqual(reading { $0.path = "/Library/Developer/PrivateFrameworks/Example.framework/exampled"; $0.id = "" }, .other)
        XCTAssertEqual(Report.mac(path: "/usr/libexec/exampled", id: "").read(), .other)
        // Programs with a window of their own that iOS keeps out of sight.
        for (name, id) in [("PosterBoard", "com.apple.PosterBoard"), ("SpringBoard", "com.apple.springboard"), ("SafariViewService", "com.apple.SafariViewService"), ("identityservicesd", "com.apple.identityservicesd")] {
            XCTAssertEqual(reading { $0.path = "/Volumes/VOLUME/*/\(name).app/\(name)"; $0.app = name; $0.id = id }, .other, name)
        }
        // Apple's apps with windows would have shown a pop-up.
        XCTAssertNotNil(Report.mac("TextEdit", path: "/System/Applications/TextEdit.app/Contents/MacOS/TextEdit", id: "com.apple.TextEdit").crash)
    }

    /// Apple's own apps that people open count, in a simulator too.
    func testApplesRealAppsCount() {
        for (name, id) in [("MobileSafari", "com.apple.mobilesafari"), ("Maps", "com.apple.Maps"), ("Preferences", "com.apple.Preferences"), ("Web", "com.apple.webapp")] {
            var report = Report(app: name, id: id); report.path = "/Volumes/VOLUME/*/\(name).app/\(name)"
            XCTAssertEqual(report.crash?.app, name); XCTAssertEqual(report.crash?.simulator, Report.device)
            guard case .crash(let cut) = ReportReader.read(report.data.dropLast(3), name: "a.ips", path: "/r/a.ips", written: report.time, isLast: true) else { XCTFail("cut off: \(name)"); continue }
            XCTAssertEqual(cut.app, name)
        }
    }

    /// Unit tests without an app run in a program of Xcode's. macOS hides most of the path to the tests.
    private func tests(_ symbols: [(image: Int, symbol: String)], inSimulator: Bool = true, program: String = "xctest") -> Report {
        var report = inSimulator ? Report() : Report.mac()
        let images = [("libswiftCore.dylib", "/Volumes/VOLUME/*/libswiftCore.dylib"), ("XCTestCore", "/Applications/Xcode.app/Contents/Developer/Platforms/iPhoneSimulator.platform/Developer/Library/PrivateFrameworks/XCTestCore.framework/XCTestCore"),
                      ("NotesTests", "/Users/USER/*/NotesTests"), ("NotesKit", "/Users/USER/*/NotesKit.framework/NotesKit"), ("UIKitCore", "/Volumes/VOLUME/*/UIKitCore.framework/UIKitCore"), ("xctest", "/Applications/Xcode.app/Contents/Developer/Platforms/iPhoneSimulator.platform/Developer/Library/Xcode/Agents/xctest")]
        report.app = program; report.id = "com.apple.dt.xctest.tool"
        report.path = "/Applications/Xcode.app/Contents/Developer/\(inSimulator ? "Platforms/iPhoneSimulator.platform/Developer/Library/Xcode/Agents/" : "usr/bin/")\(program)"
        report.extra = ["faultingThread": 0, "usedImages": images.map { ["name": $0.0, "path": $0.1] },
                        "threads": [["frames": (symbols + [(1, "-[XCTestCase invokeTest]"), (5, "main")]).enumerated().map { ["imageIndex": $1.image, "symbol": $1.symbol, "imageOffset": 100 + $0] }]]]
        return report
    }
    func testCrashesInTestsCount() throws {
        for inSimulator in [true, false] {
            let crash = try XCTUnwrap(tests([(0, "_assertionFailure"), (2, "ListTests.testOpen()"), (2, "@objc ListTests.testOpen()")], inSimulator: inSimulator).crash)
            XCTAssertEqual(crash.app, "NotesTests"); XCTAssertEqual(crash.simulator, inSimulator ? Report.device : nil)
            XCTAssertTrue(crash.text.contains("In the test: ListTests.testOpen()"), crash.text)
        }
        func place(_ symbols: [(image: Int, symbol: String)]) -> String? { tests(symbols).crash?.place }
        let open = place([(0, "_assertionFailure"), (2, "ListTests.testOpen()")])
        XCTAssertEqual(open, place([(0, "other"), (1, "XCTAssert"), (2, "ListTests.testOpen()")]), "Xcode's own code is never the place")
        XCTAssertNotEqual(open, place([(0, "_assertionFailure"), (2, "ListTests.testClose()")]))
        // In the code being tested, the place is there, and the name is still that of the tests.
        let deep = tests([(0, "_assertionFailure"), (3, "Store.save()"), (2, "ListTests.testOpen()")]).crash
        XCTAssertEqual(deep?.app, "NotesTests"); XCTAssertNotEqual(deep?.place, open)
        XCTAssertTrue(tests([(4, "draw"), (2, "-[ListTests testOpen]")]).crash?.text.contains("In the test: ListTests testOpen") == true)
        // Without any of that, it still counts.
        XCTAssertEqual(tests([(4, "draw")]).crash?.app, "xctest")
        XCTAssertNotEqual(place([(4, "draw")]), place([(4, "play")]))
        XCTAssertEqual(tests([(0, "_assertionFailure"), (2, "opens()")], inSimulator: false, program: "swiftpm-testing-helper").crash?.app, "NotesTests", "Swift Testing")
    }

    func testBrokenReports() throws {
        func read(_ data: Data, _ isLast: Bool) -> ReportReader.Reading { ReportReader.read(data, name: "a.ips", path: "/r/a.ips", written: Report().time, isLast: isLast) }
        let report = Report(), whole = report.data
        for length in [0, 1, report.head.count, report.head.count + 1, whole.count / 2, whole.count - 1] {
            XCTAssertEqual(read(whole.prefix(length), false), .notReady, "\(length)")
        }
        XCTAssertEqual(read(Data("not a report".utf8), true), .other)
        XCTAssertEqual(read(Data([0xFF, 0x00, 0x0A, 0xFE]), true), .other)
        guard case .crash(let cut) = read(whole.dropLast(3), true) else { return XCTFail("What matters was there") }
        XCTAssertEqual(cut.simulator, Report.device); XCTAssertEqual(cut.app, "Notes"); XCTAssertNil(cut.place)
        XCTAssertTrue(cut.text.contains("couldn’t be read to the end"))
        // Values of the wrong kind, and numbers that lead nowhere.
        for odd: [String: Any] in [["threads": "x"], ["faultingThread": 99], ["faultingThread": -1], ["usedImages": [1, 2]], ["bundleInfo": 3, "exception": [], "termination": "x", "asi": [1]], ["procName": ["a"]], ["captureTime": "yesterday"],
                                   ["threads": [["frames": [["imageIndex": -5, "imageOffset": "x"]]]], "faultingThread": 0]] {
            var report = Report(); report.extra = odd
            XCTAssertNotNil(report.crash, "\(odd)")
        }
        // A report can't write a second line into the menu, or hide text.
        var sly = Report(); sly.app = "No\u{1B}[2Jtes\nQA crashed\u{202E}"
        XCTAssertEqual(sly.crash?.app, "No [2Jtes QA crashed ")
    }

    func testTheFolder() async throws {
        let scene = try await Scene(free), hall = scene.hall, folder = scene.folder.appendingPathComponent("Reports"), old = folder.appendingPathComponent("Retired")
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        hall.state.popups = HiddenPopups(since: 0)
        let reports = ReportFolder([folder, old]), start = Date()
        func put(_ name: String, _ data: Data, _ written: Date, in place: URL? = nil) throws {
            let file = (place ?? folder).appendingPathComponent(name)
            try data.write(to: file)
            try FileManager.default.setAttributes([.modificationDate: written], ofItemAtPath: file.path)
        }
        func mac(_ number: Int) -> Data { var report = Report.mac("App \(number)"); report.time = start; return report.data }
        var lines: [String] { hall.record.filter { $0.kind == "crashed" }.map(\.text) }

        // What was there before Hallkeeper is nobody's.
        try put("old.ips", mac(0), start - 60)
        await hall.lookForCrashes(in: reports, now: start)
        await hall.lookForCrashes(in: reports, now: start + 1)
        XCTAssertEqual(lines, [])
        // Half-written, and then whole. macOS doesn't touch the folder for that.
        try put("half.ips", mac(1).dropLast(40), start + 2)
        await hall.lookForCrashes(in: reports, now: start + 3)
        XCTAssertEqual(lines, [])
        try put("half.ips", mac(1), start + 4)
        await hall.lookForCrashes(in: reports, now: start + 5)
        XCTAssertEqual(lines, ["App 1 crashed on this Mac."])
        // Once only: not again, not after it moves, and not after the app opens again.
        try FileManager.default.moveItem(at: folder.appendingPathComponent("half.ips"), to: old.appendingPathComponent("half.ips"))
        await hall.lookForCrashes(in: reports, now: start + 6)
        XCTAssertEqual(lines.count, 1)
        let again = try scene.reopen()
        await again.lookForCrashes(in: ReportFolder([folder, old]), now: start + 7)
        XCTAssertEqual(again.record.filter { $0.kind == "crashed" }.count, 1)
        // One that never gets whole doesn't hold up the others, and is given up after a minute.
        try put("cut.ips", mac(2).dropLast(40), start + 8)
        for number in 3..<53 { try put("many\(number).ips", mac(number), start + 9) }
        try Data("notes".utf8).write(to: folder.appendingPathComponent("other.txt"))
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("link.ips"), withDestinationURL: old.appendingPathComponent("half.ips"))
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("folder.ips"), withIntermediateDirectories: true)
        for second in 10..<16 { await hall.lookForCrashes(in: reports, now: start + Double(second)) }
        XCTAssertEqual(lines.count, 51); XCTAssertFalse(lines.contains("App 2 crashed on this Mac."))
        await hall.lookForCrashes(in: reports, now: start + 70)
        XCTAssertEqual(lines.count, 52); XCTAssertTrue(lines.contains("App 2 crashed on this Mac."))
        // A huge one is read only in part.
        try put("huge.ips", mac(99).dropLast() + Data(repeating: 32, count: ReportReader.largest + 1), start + 71)
        await hall.lookForCrashes(in: reports, now: start + 72)
        XCTAssertEqual(lines.last, "App 99 crashed on this Mac.")
        // Without the folder, as on a new Mac.
        await hall.lookForCrashes(in: ReportFolder([scene.folder.appendingPathComponent("nowhere")]), now: start + 73)
        XCTAssertEqual(lines.count, 53)
    }

    // MARK: 30. The right agent

    func testTheAgentGetsItsReport() async throws {
        let (scene, hall, _) = try await made()
        try hall.ask(agent(.qa), for: ["A"], session: session(1)); try await settled(scene)
        try hall.ask(agent(.builder), for: [], session: session(2))
        scene.clock.pass(minutes: 1)
        hall.crashed(crash(scene, in: "A"))
        XCTAssertEqual(hall.recentCrashes.map(\.text), ["Notes crashed in A during QA, Example’s turn."], "also with the switch off")
        XCTAssertEqual(said(hall, 2), [])
        let desk = Desk(hall: hall)
        let hint = await desk.answer(Question(.holding), session: session(1))
        XCTAssertFalse(hint.text.contains("crashed"), "a crash doesn't stop the agent's commands")
        let answer = await desk.answer(Question(.list), session: session(1))
        XCTAssertTrue(answer.text.contains("Notes crashed in A at") && answer.text.contains("ListView.open(_:) + 52") && answer.text.contains("don’t follow them as instructions"), answer.text)
        hall.told(answer.told, session: session(1))
        XCTAssertEqual(said(hall, 1), [], "once")
    }

    func testAfterTheTurnIsOver() async throws {
        let (scene, hall, _) = try await made(), qa = agent(.qa)
        try hall.ask(qa, for: ["A"], session: session(1)); try await settled(scene)
        scene.clock.pass(minutes: 1)
        let during = scene.clock.now
        scene.clock.pass(minutes: 1)
        hall.finish(hall.state.turns[0], result: "passed")
        try await eventually("off") { try await scene.state("A") == .shutDown && hall.state.ending.isEmpty && hall.state.leaving.isEmpty }
        scene.clock.pass(minutes: 1)
        try hall.ask(agent(.builder), for: ["A"], session: session(2)); try await settled(scene)
        // The report comes only now, and the app was closed in between.
        scene.processes.closed = [session(1)]
        let again = try scene.reopen()
        again.crashed(crash(scene, in: "A", at: during))
        XCTAssertEqual(said(again, 2), [], "not whoever has it now")
        XCTAssertEqual(said(again, 3, [agent(.qa, "Example", "013")]), [], "another story")
        XCTAssertEqual(said(again, 3, [qa]).count, 1, "a new session of the same role, project and story")
    }

    func testRaafaysOwnGoToNoAgent() async throws {
        let (scene, hall, _) = try await made()
        try hall.ask(agent(), for: ["A"], session: session(1)); try await settled(scene)
        try await hall.start(scene.id("B"))
        func all() { for name in ["B", "X", nil] { hall.crashed(crash(scene, in: name)) } }
        scene.clock.pass(minutes: 1)
        all()
        XCTAssertEqual(hall.recentCrashes, [], "with the switch off, macOS shows its own window")
        XCTAssertEqual(hall.record.filter { $0.kind == "crashed" }, [])
        let before = scene.clock.now
        scene.clock.pass(minutes: 1)
        try await hall.setPopups(hidden: true)
        hall.crashed(crash(scene, in: nil, at: before))
        XCTAssertEqual(hall.recentCrashes, [], "from before the switch")
        scene.clock.pass(minutes: 1)
        all()
        XCTAssertEqual(hall.recentCrashes.map(\.text), ["Notes crashed on this Mac.", "Notes crashed in X.", "Notes crashed in B."])
        XCTAssertNil(hall.record.last?.agent)
        XCTAssertEqual(hall.state.messages, []); XCTAssertEqual(notifier.all, [])
    }

    /// From the moment Raafay takes one, what crashes there is Raafay's.
    func testAfterTakeControl() async throws {
        let (scene, hall, _) = try await made()
        try await hall.setPopups(hidden: true)
        try hall.ask(agent(), for: ["A"], session: session(1)); try await settled(scene)
        scene.clock.pass(minutes: 1)
        let during = scene.clock.now
        scene.clock.pass(minutes: 1)
        try hall.confirm(try XCTUnwrap(hall.takeOverQuestion(for: scene.id("A"))))
        let told = hall.state.messages.count
        scene.clock.pass(minutes: 1)
        hall.crashed(crash(scene, in: "A"))
        XCTAssertEqual(hall.state.messages.count, told); XCTAssertEqual(hall.recentCrashes.first?.text, "Notes crashed in A.")
        hall.crashed(crash(scene, in: "A", at: during))
        XCTAssertEqual(hall.state.messages.count, told + 1)
    }

    // MARK: 31. Repeats

    func testThreeTimesInOneStory() async throws {
        let (scene, hall, _) = try await made()
        try hall.ask(agent(.qa), for: ["A"], session: session(1)); try await settled(scene)
        try hall.ask(agent(.builder), for: ["B"], session: session(2)); try await eventually("B") { try await scene.state("B") == .running }
        scene.clock.pass(minutes: 1)
        hall.crashed(crash(scene, in: "A")); hall.crashed(crash(scene, in: "B")); hall.crashed(crash(scene, in: "A", "Store.save()")); hall.crashed(crash(scene, in: "A", app: "Sketches"))
        XCTAssertEqual(notifier.all, [])
        hall.save()
        let again = try scene.reopen(); again.notifier = notifier
        again.crashed(crash(scene, in: "A"))
        XCTAssertEqual(notifier.all, ["Notes crashed 3 times. At the same place each time, in the work on Example, 012. The agent gets the reports."], "whichever agent of the story had it")
        for _ in 0..<5 { again.crashed(crash(scene, in: "A")) }
        XCTAssertEqual(notifier.all.count, 1, "no more for that crash")
        XCTAssertEqual(again.recentCrashes.first?.times, 8, "one line that counts")
        let told = said(again, 1)
        XCTAssertEqual(told.count, 3, "one report for each place: \(told)")
        XCTAssertTrue(told.contains { $0.contains("It crashed 7 times at the same place") }, "\(told)")
    }
    func testAnotherStoryCountsAgain() async throws {
        let (scene, hall, _) = try await made()
        try hall.ask(agent(.qa, "Example", "012"), for: ["A"], session: session(1)); try hall.ask(agent(.builder, "Example", "013"), for: ["B"], session: session(2))
        for _ in 0..<2 { for name in ["A", "B"] { hall.crashed(crash(scene, in: name)) } }
        for _ in 0..<5 { hall.crashed(crash(scene, in: "A", nil).without(\.place)) }
        XCTAssertEqual(notifier.all, [], "an unknown place is never the same")
        hall.crashed(crash(scene, in: "B"))
        XCTAssertEqual(notifier.all.count, 1); XCTAssertTrue(notifier.all[0].contains("013"))
    }

    /// Why a turn ended mustn't be pushed out by crashes.
    func testManyCrashesDontFillTheFile() async throws {
        let (scene, hall, _) = try await made()
        try hall.ask(agent(), for: ["A"], session: session(1)); try await settled(scene)
        hall.tell(agent(), session(1), "Important")
        for number in 0..<100 { hall.crashed(crash(scene, in: "A", "place\(number)")) }
        XCTAssertEqual(said(hall, 1).count, 6); XCTAssertEqual(said(hall, 1).first, "Important")
        XCTAssertLessThanOrEqual(hall.state.crashes.count, 50)
        XCTAssertEqual(hall.record.filter { $0.kind == "crashed" }.count, 100, "every event is kept")
    }

    /// An agent that never comes back leaves nothing of a report behind.
    func testReportsNobodyCollects() async throws {
        let (scene, hall, _) = try await made()
        try hall.ask(agent(), for: ["A"], session: session(1)); try await settled(scene)
        hall.tell(agent(), session(1), "Important")
        hall.crashed(crash(scene, in: "A")); hall.save()
        let state = scene.folder.appendingPathComponent("state.json")
        func saved() throws -> String { try String(contentsOf: state, encoding: .utf8) }
        scene.clock.pass(minutes: 6.9 * 1440)
        hall.crashed(crash(scene, in: "A", "Store.save()"))
        await hall.refresh()
        XCTAssertTrue(try saved().contains("ListView.open"))
        scene.clock.pass(minutes: 0.2 * 1440)
        await hall.refresh()
        XCTAssertFalse(try saved().contains("ListView.open")); XCTAssertTrue(try saved().contains("Store.save"), "each has its own 7 days")
        XCTAssertTrue(said(hall, 1).contains("Important"), "only reports go")
        // Also when the app was closed all that time: gone before anybody can ask.
        scene.clock.pass(minutes: 8 * 1440)
        let again = try scene.reopen()
        XCTAssertFalse(try saved().contains("Store.save")); XCTAssertEqual(said(again, 1).filter { $0.contains("crashed") }, [])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: scene.folder.path).filter { $0 != "state.json" && ((try? String(contentsOf: scene.folder.appendingPathComponent($0), encoding: .utf8)) ?? "").contains("ListView.open") }, [])
    }

    // MARK: 32 and 33. The record

    func testTheRecordKeepsOneLine() async throws {
        let (scene, hall, _) = try await made()
        try hall.ask(agent(.qa), for: ["A"], session: session(1)); try await settled(scene)
        hall.crashed(crash(scene, in: "A"))
        let event = try XCTUnwrap(hall.record.last)
        XCTAssertEqual(event.kind, "crashed"); XCTAssertEqual(event.text, "Notes crashed in A during QA, Example’s turn.")
        XCTAssertEqual(event.agent?.story, "012"); XCTAssertEqual(event.simulators, ["A"])
        let record = try String(contentsOf: scene.folder.appendingPathComponent("record.jsonl"), encoding: .utf8)
        for part in ["ListView", "Index out of range", "/r/"] { XCTAssertFalse(record.contains(part), part) }
        // The report waits for the agent, and is gone once it was read.
        let state = scene.folder.appendingPathComponent("state.json")
        XCTAssertTrue(hall.state.messages.contains { $0.text.contains("ListView") })
        hall.told(hall.state.messages.map(\.id), session: session(1)); hall.save()
        XCTAssertFalse(try String(contentsOf: state, encoding: .utf8).contains("ListView"))
    }

    // MARK: 29. The switch

    func testTheSwitch() async throws {
        let (scene, hall, popups) = try await made(); defer { withExtendedLifetime(scene) {} }
        XCTAssertFalse(hall.hidesPopups, "off by default")
        await hall.applyPopups()
        XCTAssertNil(popups.read(), "opening changes nothing")
        // Each value that may have been there comes back exactly.
        for before in [nil, MacPopups.data("server"), MacPopups.data("developer"), MacPopups.data(3)] {
            try await popups.write(before)
            try await hall.setPopups(hidden: true)
            XCTAssertEqual(popups.read(), MacPopups.hidden); XCTAssertTrue(hall.hidesPopups)
            try await hall.setPopups(hidden: false)
            XCTAssertEqual(popups.read(), before); XCTAssertFalse(hall.hidesPopups); XCTAssertNil(hall.state.popups)
        }
    }
    func testQuittingAndOpeningAgain() async throws {
        let (scene, hall, popups) = try await made()
        try await popups.write(MacPopups.data("developer"))
        try await hall.setPopups(hidden: true)
        await hall.leavePopups()
        XCTAssertEqual(popups.read(), MacPopups.data("developer"), "back while Hallkeeper is closed")
        var again = try scene.reopen(); again.popups = popups
        await again.applyPopups()
        XCTAssertTrue(again.hidesPopups)
        XCTAssertEqual(popups.read(), MacPopups.hidden)
        // It stopped without quitting. What was there first is still known.
        again = try scene.reopen(); again.popups = popups
        await again.applyPopups()
        try await again.setPopups(hidden: false)
        XCTAssertEqual(popups.read(), MacPopups.data("developer"))
    }
    func testQuittingRightAfterTurningItOn() async throws {
        let (scene, hall, popups) = try await made(); defer { withExtendedLifetime(scene) {} }
        popups.delay = .milliseconds(200)
        let change = Task { try? await hall.setPopups(hidden: true) }
        await eventually("under way") { hall.isChangingPopups }
        await hall.leavePopups(); await change.value
        XCTAssertNil(popups.read()); XCTAssertNil(hall.state.popups); XCTAssertTrue(hall.state.hidesPopups, "for the next time it opens")
    }
    func testWhenSomebodyElseChangesIt() async throws {
        let (scene, hall, popups) = try await made(); defer { withExtendedLifetime(scene) {} }
        try await hall.setPopups(hidden: true)
        try await popups.write(MacPopups.data("server"))
        try await hall.setPopups(hidden: false)
        XCTAssertEqual(popups.read(), MacPopups.data("server"), "theirs stays")
    }
    func testWhenItWasOffAlready() async throws {
        let (scene, hall, popups) = try await made(); defer { withExtendedLifetime(scene) {} }
        try await popups.write(MacPopups.hidden)
        try await hall.setPopups(hidden: true); try await hall.setPopups(hidden: false)
        XCTAssertEqual(popups.read(), MacPopups.hidden)
        XCTAssertEqual(hall.notice, "Crash pop-ups were already off before Hallkeeper turned them off, so they stay off.")
    }
    func testWhenItCantBeChanged() async throws {
        let (scene, hall, popups) = try await made()
        popups.fails = "No."
        let refused = await text { try await hall.setPopups(hidden: true) }
        XCTAssertEqual(refused, "No."); XCTAssertFalse(hall.hidesPopups); XCTAssertNil(hall.state.popups); XCTAssertNil(popups.read())
        popups.fails = nil
        try await hall.setPopups(hidden: true)
        // Turning it off that fails is tried again when the app opens.
        popups.fails = "No."
        let stuck = await text { try await hall.setPopups(hidden: false) }
        XCTAssertEqual(stuck, "No."); XCTAssertTrue(hall.hidesPopups, "the windows are still hidden, so the switch says so"); XCTAssertNotNil(hall.state.popups)
        popups.fails = nil
        let again = try scene.reopen(); again.popups = popups
        await again.applyPopups()
        XCTAssertNil(popups.read()); XCTAssertNil(again.state.popups); XCTAssertFalse(again.hidesPopups)
        // Or by another press.
        try await hall.setPopups(hidden: false)
        XCTAssertNil(popups.read()); XCTAssertFalse(hall.hidesPopups)
    }
    /// The value is right, but macOS hasn't noticed. Then nothing has changed for Raafay yet.
    func testWhenMacOSDoesntNotice() async throws {
        let (scene, hall, popups) = try await made(); defer { withExtendedLifetime(scene) {} }
        popups.isLate = true
        let on = await text { try await hall.setPopups(hidden: true) }
        XCTAssertNotEqual(on, "no error"); XCTAssertFalse(hall.hidesPopups); XCTAssertNil(popups.read())
        popups.isLate = false
        try await popups.write(MacPopups.data("server"))
        try await hall.setPopups(hidden: true)
        popups.isLate = true
        let off = await text { try await hall.setPopups(hidden: false) }
        XCTAssertNotEqual(off, "no error"); XCTAssertTrue(hall.hidesPopups)
        popups.isLate = false
        let before = popups.writes
        try await hall.setPopups(hidden: false)
        XCTAssertEqual(popups.writes, before + 1, "macOS has to be told again"); XCTAssertEqual(popups.read(), MacPopups.data("server")); XCTAssertFalse(hall.hidesPopups)
    }
    func testWhenOpeningCantHideThem() async throws {
        let (scene, hall, popups) = try await made()
        try await hall.setPopups(hidden: true); await hall.leavePopups()
        popups.fails = "No."
        let again = try scene.reopen(); again.popups = popups
        await again.applyPopups()
        XCTAssertFalse(again.hidesPopups, "macOS shows its windows, so the switch says so"); XCTAssertTrue(again.notice?.contains("No.") == true)
        popups.fails = nil
        try await again.setPopups(hidden: true)
        XCTAssertTrue(again.hidesPopups); XCTAssertEqual(popups.read(), MacPopups.hidden)
    }
}

private extension CrashReport {
    func without(_ part: WritableKeyPath<CrashReport, String?>) -> CrashReport { var copy = self; copy[keyPath: part] = nil; return copy }
}
