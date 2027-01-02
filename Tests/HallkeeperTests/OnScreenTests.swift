import AppKit
import XCTest
@testable import HallkeeperCore
@testable import HallkeeperPhone
@testable import HallkeeperUI

/// Where macOS puts the panel, the windows and the question. These show on the Mac's screen and in its menu bar,
/// so they only run when someone asks for them by name.
@MainActor final class OnScreenTests: XCTestCase {
    private var scene: Scene!, bar: MenuBar!

    private func open(_ json: String = Scene.standard) async throws {
        try OnScreen.ask()
        NSApplication.shared.setActivationPolicy(.accessory)
        staysBehind = true
        Reader.turnOn()
        NSApp.appearance = NSAppearance(named: .aqua)
        scene = try await Scene(json)
        OnScreen.allow()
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
        OnScreen.forbid()
    }
    private func live(_ name: String) -> NSWindow? { bar.windows.open[scene.id(name)]?.window }
    private func model(_ name: String) -> LiveModel? { bar.windows.open[scene.id(name)]?.model }
    /// The menu bar takes a moment to place a new item, and a panel can't open under one without a place.
    /// These tests add and remove an item every few seconds, so press again if it wasn't ready.
    private func openPanel() async {
        let first = bar.itemFrame, began = Date()
        await eventually("menu bar place") { bar.hasPlace }
        print("The key went from \(String(describing: first)) to \(String(describing: bar.itemFrame)) in \(Date().timeIntervalSince(began)) seconds")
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

    func testTheKeyOpensThePanel() async throws {
        try await open()
        XCTAssertEqual(bar.title, " 3")
        await openPanel()
        XCTAssertNotNil(Reader.button("Start A", in: bar.panelWindow))
        await press("Start A", in: bar.panelWindow)
        await eventually("picture") { model("A")?.hasPicture == true }
        XCTAssertFalse(bar.isOpen)
        XCTAssertEqual(live("A")?.isVisible, true)
        picture(live("A"), "window-yours-light")
    }

    /// macOS puts a new key above the screen at first. Its panel would be cut off, so it waits for a place.
    func testAKeyWithoutAPlace() async throws {
        try await open()
        let screen = try XCTUnwrap(NSScreen.main)
        let key = NSWindow(contentRect: CGRect(x: screen.frame.minX, y: screen.frame.maxY + 4, width: 40, height: 24), styleMask: .borderless, backing: .buffered, defer: false)
        key.isReleasedWhenClosed = false
        key.contentView = NSView()
        bar.open(under: key.contentView!)
        await settle(0.3)
        XCTAssertFalse(bar.isOpen)
        key.setFrameOrigin(CGPoint(x: screen.frame.minX, y: screen.visibleFrame.maxY))
        key.orderFrontRegardless()
        bar.open(under: key.contentView!)
        await settle(0.5)
        XCTAssertTrue(bar.isOpen)
        assertOnScreen(bar.panelWindow, "panel")
        bar.popover.close(); key.close()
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

    /// Turning makes the window wider, and the question opens on it. Try both in each corner.
    /// A window that isn't shown doesn't draw the knob sliding, so only the real panel can say how the switch looks.
    func testTheCrashSwitchLooksTheWayItIs() async throws {
        try await open()
        let popups = SamplePopups(file: scene.folder.appendingPathComponent("setting.plist"))
        scene.hall.popups = popups
        await openPanel()
        bar.panel.section = .settings
        await settle(0.7)
        func switches(_ view: NSView) -> [NSSwitch] { (view as? NSSwitch).map { [$0] } ?? view.subviews.flatMap(switches) }
        let window = try XCTUnwrap(bar.panelWindow), all = switches(try XCTUnwrap(window.contentView))
        let one = try XCTUnwrap(all.min { $0.convert($0.bounds, to: nil).minY < $1.convert($1.bounds, to: nil).minY }, "no switch")
        one.scrollToVisible(one.bounds.insetBy(dx: 0, dy: -40))
        await settle(0.5)
        /// Where the white knob is in the picture of the window.
        func looksOn() -> Bool? {
            guard let image = capture(window) else { return nil }
            let bitmap = NSBitmapImageRep(cgImage: image), place = one.convert(one.bounds, to: nil)
            // The picture may have the shadow around it, the same on the left and right.
            let scale = window.backingScaleFactor, x = (CGFloat(image.width) - window.frame.width * scale) / 2, y = (CGFloat(image.height) - window.frame.height * scale) / 2
            func light(_ part: CGFloat) -> CGFloat {
                let at = CGPoint(x: x + (place.minX + place.width * part) * scale, y: y + (window.frame.height - place.midY) * scale)
                return bitmap.colorAt(x: Int(at.x), y: Int(at.y))?.usingColorSpace(.sRGB).map { min($0.redComponent, $0.greenComponent, $0.blueComponent) } ?? -1
            }
            let left = light(0.25), right = light(0.75)
            print("The switch is \(one.state.rawValue), left \(left), right \(right)")
            return abs(left - right) < 0.02 ? nil : right > left
        }
        await eventually("off at first") { looksOn() == false }
        func toggle() -> Element? { Reader.all(in: window).first { $0.role == "AXCheckBox" && $0.label.contains("crash pop-ups") } }
        for round in 1...2 {
            toggle()?.press()
            await eventually("looks on, round \(round)") { looksOn() == true && one.state == .on && scene.hall.hidesPopups }
            picture(window, "screen-crash-switch-on")
            popups.fails = "No."
            toggle()?.press()
            await settle(1.5)
            XCTAssertEqual(looksOn(), true, "macOS refused, so it is still on")
            popups.fails = nil
            toggle()?.press()
            await eventually("looks off, round \(round)") { looksOn() == false && one.state == .off && !scene.hall.hidesPopups }
            picture(window, "screen-crash-switch-off")
        }
    }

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
}
