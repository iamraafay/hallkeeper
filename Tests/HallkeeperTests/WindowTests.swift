import AppKit
import XCTest
@testable import HallkeeperCore
@testable import HallkeeperPhone
@testable import HallkeeperUI

/// The real panel and live windows, with made-up simulators. Nothing is shown: see `OnScreenTests` for the rest.
@MainActor final class WindowTests: XCTestCase {
    private var scene: Scene!, bar: MenuBar!

    private func open(_ json: String = Scene.standard, dark: Bool = false) async throws {
        NSApplication.shared.setActivationPolicy(.accessory)
        staysBehind = true
        Reader.turnOn()
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        scene = try await Scene(json)
        bar = MenuBar(hall: scene.hall, phones: scene.phones, screenshotFolder: scene.folder)
    }
    override func tearDown() async throws {
        guard bar != nil else { return }
        for (window, _) in bar.windows.open.values { window.close() }
        panel?.close(); panel = nil
        await settle(0.3)
        bar = nil; scene = nil
        OnScreen.assertNothing()
    }
    private func live(_ name: String) -> NSWindow? { bar.windows.open[scene.id(name)]?.window }
    private func model(_ name: String) -> LiveModel? { bar.windows.open[scene.id(name)]?.model }
    private func inputs(_ name: String) -> [SimulatorInput] { scene.host.screens[scene.id(name), default: []].flatMap(\.inputs) }
    private var panel: NSWindow?
    /// The real panel, in a window that is never shown instead of under the menu bar.
    private func openPanel() async {
        let window = NSWindow(contentViewController: bar.popover.contentViewController!)
        window.isReleasedWhenClosed = false
        bar.panel.size = PanelModel.fullSize
        window.setContentSize(bar.panel.size)
        bar.panel.opened()
        panel = window
        await settle(0.7)
    }

    func testWithoutXcodeAndWithoutSimulators() async throws {
        try await open(#"{"simulators": [{"name": "A"}, {"name": "B", "listed": false}]}"#)
        await openPanel()
        func words(_ section: PanelSection) async -> [String] { bar.panel.section = section; await settle(0.5); return Reader.words(in: panel) }
        func has(_ part: String, _ words: [String]) -> Bool { words.contains { $0.contains(part) } }
        scene.host.isXcodeMissing = true
        await scene.hall.refresh()
        var seen = await words(.now)
        XCTAssertTrue(has("Xcode is missing", seen) && has("Not on this Mac right now", seen), "\(seen)")
        XCTAssertFalse(has("Start A", seen), "\(seen)")
        seen = await words(.settings)
        XCTAssertTrue(has("Xcode is missing", seen) && has("Remove A", seen), "\(seen)")
        XCTAssertFalse(has("Also on this Mac", seen) || has("Add B", seen), "\(seen)")
        scene.host.isXcodeMissing = false
        await scene.hall.refresh()
        seen = await words(.now)
        XCTAssertTrue(has("Start A", seen), "\(seen)"); XCTAssertFalse(has("Xcode is missing", seen))
        seen = await words(.settings)
        XCTAssertTrue(has("Add B", seen), "\(seen)")
        try scene.load(#"{"simulators": []}"#)
        await scene.hall.refresh()
        seen = await words(.now)
        XCTAssertTrue(has("There are no simulators on this Mac. Make one in Xcode. Then add it in Settings.", seen), "\(seen)")
        seen = await words(.settings)
        XCTAssertTrue(has("There are no simulators on this Mac. Make one in Xcode.", seen), "\(seen)")
    }

    func testSizesOnASmallScreen() async throws {
        XCTAssertEqual(MenuBar.size(in: CGSize(width: 1440, height: 870)), PanelModel.fullSize)
        XCTAssertEqual(MenuBar.size(in: CGSize(width: 800, height: 500)).height, 470)
        let space = CGRect(x: -1000, y: 50, width: 1000, height: 600)
        XCTAssertEqual(LiveWindows.inside(space, CGRect(x: -100, y: 400, width: 300, height: 500)), CGPoint(x: -300, y: 150))
        XCTAssertEqual(LiveWindows.inside(space, CGRect(x: -1200, y: 0, width: 300, height: 500)), CGPoint(x: -1000, y: 50))
        XCTAssertEqual(LiveWindows.inside(space, CGRect(x: -900, y: 50, width: 300, height: 700)).y, -50, "too tall: the top still shows")
    }

    func testThePanel() async throws {
        for dark in [false, true] {
            if dark { try await tearDown() }
            try await open(dark: dark)
            await openPanel()
            let words = Reader.words(in: panel)
            for name in ["Start A", "Start B", "View C", "Watch D", "Watch E", "Watch F", "Watch X"] {
                XCTAssertNotNil(Reader.button(name, in: panel), "\(name) in \(words)")
            }
            XCTAssertNil(Reader.button("Start Y", in: panel))
            for part in ["Waiting", "Building", "Outside the line", "Free, kept for CI · Example", "Needs no simulator"] {
                XCTAssertTrue(words.contains { $0.contains(part) }, "\(part) in \(words)")
            }
            XCTAssertNil(Reader.button("Move QA, Notes to the front", in: panel), "it is first already")
            XCTAssertNotNil(Reader.button("Move Builder, Notes to the front", in: panel))
            picture(panel, dark ? "panel-now-dark" : "panel-now-light")
        }
    }

    func testTheWindowSaysWhenInputDoesntArrive() async throws {
        try await open(#"{"simulators": [{"name": "A", "state": "running", "yours": true, "inputFails": "Nothing arrived."}]}"#)
        bar.windows.show(scene.id("A"))
        await eventually("picture") { model("A")?.hasPicture == true }
        await settle()
        await press("Home", in: live("A"))
        XCTAssertTrue(Reader.words(in: live("A")).contains("Nothing arrived."), "\(Reader.words(in: live("A")))")
    }

    func testStartOpensTheWindowAndDoneClosesIt() async throws {
        try await open()
        await openPanel()
        await press("Start A", in: panel)
        await eventually("picture") { model("A")?.hasPicture == true }
        XCTAssertEqual(scene.status("A"), .yours)
        XCTAssertEqual(scene.hall.sentence(for: scene.id("A")), "This one is yours. It shuts down after 15 minutes without input.")
        for name in ["Home", "Rotate", "Screenshot", "Done"] { XCTAssertNotNil(Reader.button(name, in: live("A")), name) }
        await settle(0.5)
        picture(live("A"), "window-yours-light")
        await press("Home", in: live("A"))
        XCTAssertEqual(inputs("A"), [.home])
        await press("Rotate", in: live("A"))
        XCTAssertEqual(inputs("A").last, .rotate(landscape: true))
        let size = try XCTUnwrap(live("A")).frame.size
        XCTAssertGreaterThan(size.width, size.height, "the window turns too")
        await press("Screenshot", in: live("A"))
        let saved = try FileManager.default.contentsOfDirectory(atPath: scene.folder.path).filter { $0.hasPrefix("A 20") && $0.hasSuffix(".png") }
        XCTAssertEqual(saved.count, 1)
        let image = try XCTUnwrap(NSBitmapImageRep(data: Data(contentsOf: scene.folder.appendingPathComponent(saved[0]))))
        XCTAssertGreaterThan(image.pixelsWide, image.pixelsHigh, "a turned screenshot is upright")
        await press("Rotate", in: live("A"))
        XCTAssertEqual(inputs("A").last, .rotate(landscape: false))
        await press("Done", in: live("A"))
        await eventually("closed") { live("A") == nil }
        XCTAssertEqual(scene.status("A"), .free)
    }

    /// macOS shows a window by itself to ask a question on it, also one that was never opened.
    func testAQuestionShowsNothingEither() async throws {
        try await open()
        bar.windows.show(scene.id("D"))
        await eventually("picture") { model("D")?.hasPicture == true }
        model("D")?.ask()
        await settle(0.7)
        XCTAssertNotNil(model("D")?.question); XCTAssertEqual(live("D")?.isVisible, false)
        model("D")?.confirm(try XCTUnwrap(model("D")?.question))
        await eventually("yours") { scene.status("D") == .yours }
    }

    func testMouseAndKeysReachYours() async throws {
        try await open(#"{"simulators": [{"name": "A", "state": "running", "yours": true}]}"#)
        bar.windows.show(scene.id("A"))
        await eventually("picture") { model("A")?.hasPicture == true }
        await settle()
        let view = try XCTUnwrap(model("A")?.view), frame = view.pictureFrame
        func at(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: frame.minX + frame.width * x, y: frame.minY + frame.height * y) }
        mouse(.leftMouseDown, at: at(0.25, 0.5), in: view)
        mouse(.leftMouseDragged, at: at(0.25, 0.25), in: view)
        mouse(.leftMouseUp, at: at(0.25, 0.25), in: view)
        let touches = inputs("A")
        guard touches.count == 3, case .touch(.down, let x, let y) = touches[0], case .touch(.moved, _, _) = touches[1], case .touch(.up, _, let end) = touches[2]
        else { return XCTFail("\(touches)") }
        XCTAssertEqual(x, 0.25, accuracy: 0.01); XCTAssertEqual(y, 0.5, accuracy: 0.01); XCTAssertEqual(end, 0.25, accuracy: 0.01)

        key(.keyDown, 0, "a", in: view); key(.keyUp, 0, "a", in: view)
        XCTAssertEqual(inputs("A").suffix(2), [.key(4, down: true), .key(4, down: false)])
        key(.keyDown, 11, "b", in: view)
        mouse(.leftMouseDown, at: at(0.5, 0.5), in: view)
        view.letGo()
        XCTAssertTrue(inputs("A").contains(.key(5, down: false)), "nothing stays pressed")
        guard case .touch(.up, _, _) = inputs("A")[inputs("A").count - 2] else { return XCTFail("\(inputs("A"))") }
    }

    func testTapsLandRightWhenTurned() async throws {
        try await open(#"{"simulators": [{"name": "A", "state": "running", "yours": true}]}"#)
        bar.windows.show(scene.id("A"))
        await eventually("picture") { model("A")?.hasPicture == true }
        await press("Rotate", in: live("A"))
        await eventually("turned") { model("A")?.view.map { $0.pictureFrame.width > $0.pictureFrame.height } == true }
        let view = try XCTUnwrap(model("A")?.view), frame = view.pictureFrame
        XCTAssertGreaterThan(frame.width, frame.height)
        // Top left of the turned picture is the top right of the upright screen.
        let point = view.devicePoint(CGPoint(x: frame.minX, y: frame.minY))
        XCTAssertEqual(point.x, 1, accuracy: 0.001); XCTAssertEqual(point.y, 0, accuracy: 0.001)
    }

    func testWatchingSendsNothing() async throws {
        try await open()
        for (name, canTake) in [("D", true), ("F", false), ("X", false)] {
            bar.windows.show(scene.id(name))
            await eventually("picture") { model(name)?.hasPicture == true }
            await settle()
            let view = try XCTUnwrap(model(name)?.view)
            let middle = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
            mouse(.leftMouseDown, at: middle, in: view); mouse(.leftMouseDragged, at: middle, in: view); mouse(.leftMouseUp, at: middle, in: view)
            key(.keyDown, 0, "a", in: view); key(.keyUp, 0, "a", in: view); key(.keyDown, 4, "h", .command, in: view)
            XCTAssertEqual(inputs(name), [], name)
            XCTAssertEqual(Reader.button("Take Control", in: live(name)) != nil, canTake, name)
            for button in ["Home", "Rotate", "Screenshot", "Done", "Start"] { XCTAssertNil(Reader.button(button, in: live(name)), "\(button), \(name)") }
        }
        XCTAssertEqual(scene.hall.sentence(for: scene.id("D")), "You are watching. Nothing you tap here reaches the agent.")
        XCTAssertEqual(scene.hall.state.turns.count, 3)
        picture(live("D"), "window-watching-light")
    }

    /// `OnScreenTests` presses the question's own buttons.
    func testTakeControlAsksFirst() async throws {
        try await open()
        bar.windows.show(scene.id("D"))
        await eventually("picture") { model("D")?.hasPicture == true }
        XCTAssertEqual(Reader.button("Take Control", in: live("D"))?.isEnabled, true)
        let question = try XCTUnwrap(scene.hall.takeOverQuestion(for: scene.id("D")))
        XCTAssertTrue(question.message.contains("QA, Example, 012, is using it") && question.message.contains("E, which will be shut down"), question.message)
        XCTAssertEqual(scene.hall.state.turns.count, 3, "nothing happens before the answer")
        model("D")?.confirm(question)
        await eventually("yours") { scene.status("D") == .yours }
        try await eventually("E is off") { try await scene.state("E") == .shutDown }
    }

    func testClosingTheWindowKeepsItYours() async throws {
        try await open()
        bar.windows.show(scene.id("A"), start: true)
        await eventually("picture") { model("A")?.hasPicture == true }
        live("A")?.performClose(nil)
        await settle()
        XCTAssertNil(live("A"))
        XCTAssertEqual(scene.status("A"), .yours)
    }

    func testSettingsAndHistory() async throws {
        try await open()
        await openPanel()
        bar.panel.section = .settings
        await settle(0.5)
        picture(panel, "panel-settings-light")
        XCTAssertEqual(Reader.button("Remove D", in: panel)?.isEnabled, false)
        XCTAssertTrue(Reader.words(in: panel).contains { $0.contains("Can’t be changed now: QA, Example is using it.") })
        XCTAssertNotNil(Reader.button("Who A is for: any agent", in: panel))
        await press("Add Y, iOS 26.4", in: panel)
        XCTAssertEqual(scene.status("Y"), .free)
        await press("Remove Y", in: panel)
        XCTAssertNil(scene.hall.listed(scene.id("Y")))
        bar.panel.section = .history
        await settle(0.5)
        let sentences = Reader.words(in: panel).filter { $0.contains("the list.") }
        XCTAssertEqual(sentences.count, 2, "\(Reader.words(in: panel))")
        XCTAssertTrue(sentences.first?.contains("You removed Y") == true, "newest first")
        picture(panel, "panel-history-light")
    }

    func testCrashes() async throws {
        try await open()
        let popups = SamplePopups(file: scene.folder.appendingPathComponent("setting.plist"))
        scene.hall.popups = popups
        await openPanel()
        XCTAssertFalse(Reader.words(in: panel).contains("Crashes"), "nothing to say")
        for name in ["Notes", "Notes", "Sketches"] {
            scene.hall.crashed(CrashReport(app: name, time: scene.clock.now, simulator: scene.id("D"), place: name, text: "The report"))
        }
        await settle(0.5)
        var words = Reader.words(in: panel)
        XCTAssertTrue(words.contains { $0.contains("Notes crashed in D during QA, Example’s turn. 2 times at the same place.") }, "\(words)")
        XCTAssertTrue(words.contains { $0.contains("Sketches crashed in D during QA, Example’s turn.") }, "\(words)")
        XCTAssertFalse(words.contains { $0.contains("The report") })
        picture(panel, "panel-crashes-light")
        await press("Clear crashes", in: panel)
        XCTAssertFalse(Reader.words(in: panel).contains { $0.contains("crashed in") })
        bar.panel.section = .history
        await settle(0.5)
        XCTAssertEqual(Reader.words(in: panel).filter { $0.contains("crashed in D") }.count, 3, "all of them")

        bar.panel.section = .settings
        await settle(0.5)
        func toggle() -> Element? { Reader.all(in: panel).first { ["AXCheckBox", "AXSwitch"].contains($0.role) && $0.label.contains("crash pop-ups for every app on this Mac") } }
        words = Reader.words(in: panel)
        XCTAssertTrue(words.contains { $0.contains("macOS has one setting for all apps") }, "\(words)")
        XCTAssertNotNil(toggle()); XCTAssertNil(popups.read())
        toggle()?.press()
        await eventually("on") { popups.read() == MacPopups.hidden && scene.hall.hidesPopups && !scene.hall.isChangingPopups }
        await settle(0.5)
        picture(panel, "panel-crash-switch-light")
        popups.fails = "macOS said no."
        toggle()?.press()
        await settle(0.7)
        words = Reader.words(in: panel)
        XCTAssertTrue(words.contains { $0.contains("Crash pop-ups are still off. macOS said no. You can try again.") }, "\(words)")
        XCTAssertTrue(scene.hall.hidesPopups)
        picture(panel, "panel-crash-switch-refused-light")
        popups.fails = nil
        toggle()?.press()
        await eventually("off") { popups.read() == nil && !scene.hall.hidesPopups }
        await settle(0.5)
        XCTAssertFalse(Reader.words(in: panel).contains { $0.contains("still off") })
    }

    func testMovingToTheFront() async throws {
        try await open()
        await openPanel()
        await press("Move Builder, Notes to the front", in: panel)
        XCTAssertEqual(scene.hall.state.waiting.map(\.agent.role), [.builder, .qa])
        await press("Move QA, Notes to the front", in: panel)
        XCTAssertEqual(scene.hall.state.waiting.map(\.agent.role), [.qa, .builder], "the latest move goes first")
        XCTAssertEqual(scene.hall.record.suffix(2).map(\.text), ["You moved Builder, Notes to the front of the line.", "You moved QA, Notes to the front of the line."])
        XCTAssertEqual(try scene.reopen().state.waiting.map(\.agent.role), [.qa, .builder])
    }

    func testPairingInSettings() async throws {
        try await open()
        await openPanel()
        bar.panel.section = .settings
        await settle(0.5)
        func words() -> String { Reader.words(in: panel).joined(separator: " | ") }
        XCTAssertNil(Reader.button("Pair a Device", in: panel), "off until Raafay turns it on")
        for (now, says) in [(Tailscale.missing, "Tailscale isn’t installed on this Mac."), (.off, "Tailscale is off, so the phone page isn’t there.")] {
            scene.tailscale = now
            for isOn in [false, true] {
                scene.phones.turn(on: isOn)
                await settle()
                XCTAssertTrue(words().contains(says), words())
                XCTAssertNil(Reader.button("Pair a Device", in: panel))
            }
        }
        scene.tailscale = .on(address: "127.0.0.1", interface: "lo0")
        scene.phones.refresh()
        await settle()
        await press("Pair a Device", in: panel)
        XCTAssertTrue(words().contains("Code to scan") && words().contains("It works once, until"), words())
        // All of the code is in sight without scrolling, with a long list and on a small screen too, and it is the real one.
        let full = bar.panel.size
        scene.hall.load(list: (1...30).map { ListedSimulator(id: "\($0)", name: "Phone \($0)") }, turns: [], waiting: [], holds: [:], events: nil)
        for (size, name) in [(full, "long"), (MenuBar.size(in: CGSize(width: 800, height: 430)), "small")] {
            bar.panel.size = size
            await settle(0.5)
            if let image = capture(panel) {
                let found = CIDetector(ofType: CIDetectorTypeQRCode, context: nil)?.features(in: CIImage(cgImage: image)).compactMap { ($0 as? CIQRCodeFeature)?.messageString }
                XCTAssertEqual(found, [try XCTUnwrap(scene.phones.code).link], name)
            }
            picture(panel, "panel-code-\(name)")
            XCTAssertNotNil(Reader.button("Cancel the code", in: panel))
        }
        bar.panel.size = full
        let code = try XCTUnwrap(scene.phones.code).link.components(separatedBy: "#").last!
        XCTAssertNotNil(scene.phones.pair(with: code, kind: "iPhone", from: "here"))
        await settle()
        XCTAssertFalse(words().contains("Code to scan"), "used")
        scrollDown(); await settle(0.5)
        picture(panel, "panel-phones-light")
        await press("Remove iPhone", in: panel)
        XCTAssertEqual(scene.phones.devices, [])
        scene.phones.turn(on: false)
    }
    private func scrollDown() {
        func below(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(below) }
        guard let content = panel?.contentView, let scroll = below(content).compactMap({ $0 as? NSScrollView }).first, let all = scroll.documentView else { return }
        all.scroll(CGPoint(x: 0, y: all.isFlipped ? all.bounds.height : 0))
    }
}
