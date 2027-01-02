import AppKit
import XCTest
@testable import HallkeeperCore
@testable import HallkeeperPhone
@testable import HallkeeperUI

/// The real panel and live windows, with made-up simulators.
@MainActor final class WindowTests: XCTestCase {
    private var scene: Scene!, bar: MenuBar!

    private func open(_ json: String = Scene.standard, dark: Bool = false) async throws {
        NSApplication.shared.setActivationPolicy(.accessory)
        staysBehind = true
        Reader.turnOn()
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        scene = try await Scene(json)
        bar = MenuBar(hall: scene.hall, phones: scene.phones, screenshotFolder: scene.folder)
        // Normally it closes when another app comes forward, which can happen at any time during a test.
        bar.popover.behavior = .applicationDefined
    }
    override func tearDown() async throws {
        guard bar != nil else { return }
        for (window, _) in bar.windows.open.values { window.close() }
        if bar.panelWindow?.isVisible == true { bar.toggle() }
        bar.remove()
        await settle(0.3)
        bar = nil; scene = nil
    }
    private func live(_ name: String) -> NSWindow? { bar.windows.open[scene.id(name)]?.window }
    private func model(_ name: String) -> LiveModel? { bar.windows.open[scene.id(name)]?.model }
    private func inputs(_ name: String) -> [SimulatorInput] { scene.host.screens[scene.id(name), default: []].flatMap(\.inputs) }
    /// The menu bar takes a moment to place a new item, and a panel can't open under one without a place.
    /// These tests add and remove an item every few seconds, so press again if it wasn't ready.
    private func openPanel() async {
        await eventually("menu bar place") { (bar.itemFrame?.minY ?? 0) > 100 }
        for press in 1...5 {
            bar.toggle()
            await settle(0.5)
            if bar.isOpen { break }
            print("The panel didn't open on press \(press). Item at \(String(describing: bar.itemFrame))")
        }
        XCTAssertTrue(bar.isOpen)
        assertOnScreen(bar.panelWindow, "panel")
        Reader.turnOn()
        await settle(0.7)
    }

    /// All of it, and not under the menu bar. A panel's own frame has a see-through edge, so measure what is in it.
    private func assertOnScreen(_ window: NSWindow?, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        guard let window, let screen = window.screen ?? NSScreen.main else { return XCTFail("No \(what)", file: file, line: line) }
        let seen = window.contentView.map { window.convertToScreen($0.convert($0.bounds, to: nil)) } ?? window.frame
        let part = window === bar.panelWindow ? seen : window.frame
        XCTAssertTrue(screen.visibleFrame.insetBy(dx: -1, dy: -1).contains(part), "\(what) is at \(part), but the screen is \(screen.visibleFrame)", file: file, line: line)
    }

    func testWithoutXcodeAndWithoutSimulators() async throws {
        try await open(#"{"simulators": [{"name": "A"}, {"name": "B", "listed": false}]}"#)
        await openPanel()
        func words(_ section: PanelSection) async -> [String] { bar.panel.section = section; await settle(0.5); return Reader.words(in: bar.panelWindow) }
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

    /// Opens the panel under keys at both ends and the middle of every display's menu bar.
    func testThePanelStaysOnScreen() async throws {
        try await open()
        for screen in NSScreen.screens {
            for x in [screen.frame.minX, screen.frame.midX, screen.frame.maxX - 40] {
                let key = NSWindow(contentRect: CGRect(x: x, y: screen.visibleFrame.maxY, width: 40, height: 24), styleMask: .borderless, backing: .buffered, defer: false)
                key.isReleasedWhenClosed = false
                key.level = .statusBar
                key.contentView = NSView()
                key.orderFrontRegardless()
                bar.open(under: key.contentView!)
                await settle(0.5)
                for section in PanelSection.allCases {
                    bar.panel.section = section
                    await settle(0.2)
                    assertOnScreen(bar.panelWindow, "\(section) under a key at \(x)")
                }
                let panel = try XCTUnwrap(bar.panelWindow).frame
                XCTAssertEqual(panel.height, 566, accuracy: 30, "the whole panel, with its arrow")
                XCTAssertTrue(panel.minX <= x + 40 && panel.maxX >= x, "it is under its key")
                bar.popover.close()
                key.close()
                await settle(0.3)
            }
        }
    }

    func testSizesOnASmallScreen() async throws {
        XCTAssertEqual(MenuBar.size(in: CGSize(width: 1440, height: 870)), PanelModel.fullSize)
        XCTAssertEqual(MenuBar.size(in: CGSize(width: 800, height: 500)).height, 470)
        let space = CGRect(x: -1000, y: 50, width: 1000, height: 600)
        XCTAssertEqual(LiveWindows.inside(space, CGRect(x: -100, y: 400, width: 300, height: 500)), CGPoint(x: -300, y: 150))
        XCTAssertEqual(LiveWindows.inside(space, CGRect(x: -1200, y: 0, width: 300, height: 500)), CGPoint(x: -1000, y: 50))
        XCTAssertEqual(LiveWindows.inside(space, CGRect(x: -900, y: 50, width: 300, height: 700)).y, -50, "too tall: the top still shows")
    }

    /// Turning makes the window wider, and the question opens on it. Try both in each corner.
    func testLiveWindowsStayOnScreen() async throws {
        try await open(#"{"simulators": [{"name": "A", "state": "running", "yours": true}, {"name": "D", "state": "running"}], "turns": [{"role": "qa", "project": "Example", "simulators": ["D"]}]}"#)
        let space = try XCTUnwrap(NSScreen.main).visibleFrame
        for name in ["A", "D"] {
            bar.windows.show(scene.id(name))
            await eventually("picture") { model(name)?.hasPicture == true }
            assertOnScreen(live(name), name)
        }
        let window = try XCTUnwrap(live("A")), asked = try XCTUnwrap(live("D"))
        for (x, y) in [(space.minX, space.minY), (space.maxX, space.minY), (space.minX, space.maxY), (space.maxX, space.maxY)] {
            for w in [window, asked] { w.setFrameOrigin(LiveWindows.inside(space, CGRect(origin: CGPoint(x: x, y: y), size: w.frame.size))) }
            for _ in 1...2 {
                model("A")?.rotate()
                await settle(0.3)
                assertOnScreen(window, "turned at \(x), \(y)")
            }
            model("D")?.ask()
            await settle(0.7)
            assertOnScreen(asked.attachedSheet, "question at \(x), \(y)")
            model("D")?.question = nil
            await settle(0.5)
        }
    }

    func testThePanel() async throws {
        for dark in [false, true] {
            if dark { try await tearDown() }
            try await open(dark: dark)
            XCTAssertEqual(bar.title, " 3")
            await openPanel()
            let words = Reader.words(in: bar.panelWindow)
            for name in ["Start A", "Start B", "View C", "Watch D", "Watch E", "Watch F", "Watch X"] {
                XCTAssertNotNil(Reader.button(name, in: bar.panelWindow), "\(name) in \(words)")
            }
            XCTAssertNil(Reader.button("Start Y", in: bar.panelWindow))
            for part in ["Waiting", "Building", "Outside the line", "Free, kept for CI · Example", "Needs no simulator"] {
                XCTAssertTrue(words.contains { $0.contains(part) }, "\(part) in \(words)")
            }
            XCTAssertNil(Reader.button("Move QA, Notes to the front", in: bar.panelWindow), "it is first already")
            XCTAssertNotNil(Reader.button("Move Builder, Notes to the front", in: bar.panelWindow))
            picture(bar.panelWindow, dark ? "panel-now-dark" : "panel-now-light")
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
        await press("Start A", in: bar.panelWindow)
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

    func testTakeControlAsksFirst() async throws {
        try await open()
        bar.windows.show(scene.id("D"))
        await eventually("picture") { model("D")?.hasPicture == true }
        await press("Take Control", in: live("D"))
        await settle(0.6)
        XCTAssertEqual(scene.hall.state.turns.count, 3, "nothing happens before the answer")
        let sheet = try XCTUnwrap(live("D")?.attachedSheet)
        let words = Reader.words(in: sheet)
        XCTAssertTrue(words.contains { $0.contains("QA, Example, 012, is using it") && $0.contains("E, which will be shut down") }, "\(words)")
        picture(live("D"), "window-question-light")
        await press("Take Control", in: sheet)
        await eventually("yours") { scene.status("D") == .yours }
        try await eventually("E is off") { try await scene.state("E") == .shutDown }
    }

    /// The Mac's question is open, and then Raafay answers it on the phone.
    func testAQuestionAnsweredOnThePhone() async throws {
        for takes in [true, false] {
            try await open()
            bar.windows.show(scene.id("D"))
            await eventually("picture") { model("D")?.hasPicture == true }
            await press("Take Control", in: live("D"))
            await settle(0.6)
            XCTAssertNotNil(live("D")?.attachedSheet)
            let question = try XCTUnwrap(scene.hall.takeOverQuestion(for: scene.id("D")))
            if takes { try scene.hall.confirm(question) } else { scene.hall.load(list: scene.hall.state.list, turns: [], waiting: [], holds: [:], events: nil) }
            await settle(1)
            XCTAssertNil(live("D")?.attachedSheet)
            let words = Reader.words(in: live("D")).joined(separator: " | ")
            XCTAssertEqual(words.contains("nothing was changed"), !takes, words)
            XCTAssertEqual(words.contains("This one is yours."), takes, words)
            if takes {
                // Answering it on the Mac as well changes nothing, and isn't a problem.
                try scene.hall.confirm(question)
                XCTAssertEqual(scene.status("D"), .yours)
            }
            try await tearDown()
        }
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
        picture(bar.panelWindow, "panel-settings-light")
        XCTAssertEqual(Reader.button("Remove D", in: bar.panelWindow)?.isEnabled, false)
        XCTAssertTrue(Reader.words(in: bar.panelWindow).contains { $0.contains("Can’t be changed now: QA, Example is using it.") })
        XCTAssertNotNil(Reader.button("Who A is for: any agent", in: bar.panelWindow))
        await press("Add Y, iOS 26.4", in: bar.panelWindow)
        XCTAssertEqual(scene.status("Y"), .free)
        await press("Remove Y", in: bar.panelWindow)
        XCTAssertNil(scene.hall.listed(scene.id("Y")))
        bar.panel.section = .history
        await settle(0.5)
        let sentences = Reader.words(in: bar.panelWindow).filter { $0.contains("the list.") }
        XCTAssertEqual(sentences.count, 2, "\(Reader.words(in: bar.panelWindow))")
        XCTAssertTrue(sentences.first?.contains("You removed Y") == true, "newest first")
        picture(bar.panelWindow, "panel-history-light")
    }

    func testMovingToTheFront() async throws {
        try await open()
        await openPanel()
        await press("Move Builder, Notes to the front", in: bar.panelWindow)
        XCTAssertEqual(scene.hall.state.waiting.map(\.agent.role), [.builder, .qa])
        await press("Move QA, Notes to the front", in: bar.panelWindow)
        XCTAssertEqual(scene.hall.state.waiting.map(\.agent.role), [.qa, .builder], "the latest move goes first")
        XCTAssertEqual(scene.hall.record.suffix(2).map(\.text), ["You moved Builder, Notes to the front of the line.", "You moved QA, Notes to the front of the line."])
        XCTAssertEqual(try scene.reopen().state.waiting.map(\.agent.role), [.qa, .builder])
    }

    func testPairingInSettings() async throws {
        try await open()
        await openPanel()
        bar.panel.section = .settings
        await settle(0.5)
        func words() -> String { Reader.words(in: bar.panelWindow).joined(separator: " | ") }
        XCTAssertNil(Reader.button("Pair a Device", in: bar.panelWindow), "off until Raafay turns it on")
        for (now, says) in [(Tailscale.missing, "Tailscale isn’t installed on this Mac."), (.off, "Tailscale is off, so the phone page isn’t there.")] {
            scene.tailscale = now
            for isOn in [false, true] {
                scene.phones.turn(on: isOn)
                await settle()
                XCTAssertTrue(words().contains(says), words())
                XCTAssertNil(Reader.button("Pair a Device", in: bar.panelWindow))
            }
        }
        scene.tailscale = .on(address: "127.0.0.1", interface: "lo0")
        scene.phones.refresh()
        await settle()
        await press("Pair a Device", in: bar.panelWindow)
        XCTAssertTrue(words().contains("Code to scan") && words().contains("It works once, until"), words())
        // All of the code is in sight without scrolling, with a long list and on a small screen too, and it is the real one.
        let full = bar.panel.size
        scene.hall.load(list: (1...30).map { ListedSimulator(id: "\($0)", name: "Phone \($0)") }, turns: [], waiting: [], holds: [:], events: nil)
        for (size, name) in [(full, "long"), (MenuBar.size(in: CGSize(width: 800, height: 430)), "small")] {
            bar.panel.size = size
            await settle(0.5)
            if let image = capture(bar.panelWindow) {
                let found = CIDetector(ofType: CIDetectorTypeQRCode, context: nil)?.features(in: CIImage(cgImage: image)).compactMap { ($0 as? CIQRCodeFeature)?.messageString }
                XCTAssertEqual(found, [try XCTUnwrap(scene.phones.code).link], name)
            }
            picture(bar.panelWindow, "panel-code-\(name)")
            XCTAssertNotNil(Reader.button("Cancel the code", in: bar.panelWindow))
        }
        bar.panel.size = full
        let code = try XCTUnwrap(scene.phones.code).link.components(separatedBy: "#").last!
        XCTAssertNotNil(scene.phones.pair(with: code, kind: "iPhone", from: "here"))
        await settle()
        XCTAssertFalse(words().contains("Code to scan"), "used")
        scrollDown(); await settle(0.5)
        picture(bar.panelWindow, "panel-phones-light")
        await press("Remove iPhone", in: bar.panelWindow)
        XCTAssertEqual(scene.phones.devices, [])
        scene.phones.turn(on: false)
    }
    private func scrollDown() {
        func below(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(below) }
        guard let content = bar.panelWindow?.contentView, let scroll = below(content).compactMap({ $0 as? NSScrollView }).first, let all = scroll.documentView else { return }
        all.scroll(CGPoint(x: 0, y: all.isFlipped ? all.bounds.height : 0))
    }
}
