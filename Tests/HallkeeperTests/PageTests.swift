import AppKit
import XCTest
@testable import HallkeeperCore
@testable import HallkeeperPhone
@testable import HallkeeperUI

/// The phone page in this Mac's own WebKit, which is Safari's, at iPhone and iPad sizes.
@MainActor final class PageTests: XCTestCase {
    private var scene: Scene!, web: Browser!
    private static let phone = CGSize(width: 402, height: 740), tablet = CGSize(width: 1180, height: 750)

    private func open(_ size: CGSize = CGSize(width: 402, height: 740), _ json: String = Scene.standard, dark: Bool = false, pair: Bool = true) async throws {
        scene = try await Scene(json)
        scene.host.delay = .milliseconds(300)
        scene.phones.turn(on: true)
        web = Browser(size, dark: dark)
        if pair { scene.phones.newCode() }
        web.open(pair ? scene.phones.code!.link : scene.phones.address! + "/")
        if pair { await sees("Simulators"); await settle(1) } else { await sees("Pair this device") }
    }
    override func tearDown() async throws {
        web?.close(); scene?.phones.turn(on: false)
        web = nil; scene = nil
        OnScreen.assertNothing()
    }

    private func run(_ script: String) async -> Any? { await web.run(script) }
    private func sees(_ text: String, seconds: Double = 8, line: UInt = #line) async { await web.sees(text, seconds: seconds, line: line) }
    private func press(_ name: String, line: UInt = #line) async { await web.press(name, line: line) }
    private func finger(_ kind: String, _ x: Double, _ y: Double) async { await web.finger(kind, x, y) }
    private func inputs(_ name: String) -> [SimulatorInput] { scene.host.screens[scene.id(name), default: []].flatMap(\.inputs) }

    /// Nothing may stick out sideways, overlap the edge, or be too small for a finger.
    private func assertFits(_ what: String, line: UInt = #line) async {
        let wrong = await run("""
        (() => { const wrong = []; if (document.documentElement.scrollWidth > innerWidth) wrong.push('wider than the page')
          for (const e of document.querySelectorAll('button, h1, h2, strong, p, input, canvas')) { if (!e.checkVisibility()) continue
            const b = e.getBoundingClientRect(), name = e.tagName + ' ' + (e.ariaLabel || e.innerText || e.id)
            if (!b.width) continue
            if (b.left < 0 || b.right > innerWidth + .5) wrong.push(name + ' sticks out')
            if (e.closest('.card') && e.closest('.card').getBoundingClientRect().bottom - b.bottom < 11) wrong.push(name + ' cuts its words')
            if (e.tagName === 'BUTTON' && (b.height < 44 || b.width < 44)) wrong.push(name + ' is small')
            if (!document.getElementById('one').hidden && e.closest('#one') && (b.top < 0 || b.bottom > innerHeight + .5)) wrong.push(name + ' is below the page') }
          const box = document.getElementById('screen').getBoundingClientRect(), stage = document.getElementById('stage').getBoundingClientRect()
          if (box.width && (box.top < stage.top - 1 || box.bottom > stage.bottom + 1)) wrong.push('the screen covers the words around it')
          return wrong.join(', ') })()
        """) as? String
        XCTAssertEqual(wrong, "", what, line: line)
    }

    func testAStrangerSeesOnlyHowToPair() async throws {
        try await open(pair: false)
        await settle(1.5)
        // The watch for windows on the Mac's screen does see this program's windows, and this one can't be seen.
        XCTAssertEqual(OnScreen.windows().map { $0[kCGWindowAlpha as String] as? Double }, [0])
        let seen = await web.words()
        XCTAssertTrue(seen.contains("Under Phones and iPads, press Pair a Device."))
        for name in ["Example", "Notes", "Start", "Free", "Waiting"] { XCTAssertFalse(seen.contains(name), name) }
        await assertFits("pairing")
        await web.picture("phone-pair")
        // An old code explains itself, and the code never stays in the address.
        web.open(scene.phones.address! + "/#old")
        await sees("already used")
        XCTAssertEqual(web.view.url?.absoluteString, scene.phones.address! + "/")
    }

    func testTheList() async throws {
        for (size, name) in [(Self.phone, "phone"), (Self.tablet, "tablet"), (CGSize(width: 820, height: 1106), "tablet-upright"), (CGSize(width: 320, height: 500), "small")] {
            for dark in [false, true] {
                if dark && name == "small" { continue }
                try await open(size, dark: dark)
                let seen = await web.words()
                for part in ["Kept for CI · Example", "In use · QA, Example · 012 · 41 min left", "Outside the line", "Builder, Example · 013 · 20 min left", "Needs B", "Needs no simulator"] {
                    XCTAssertTrue(seen.contains(part), "\(part) in \(seen)")
                }
                let starts = await run("[...document.querySelectorAll('#free button')].filter(b => b.checkVisibility()).map(b => b.ariaLabel).join()") as? String
                XCTAssertEqual(starts, "Start A,Start B", "none for CI's")
                let fronts = await run("[...document.querySelectorAll('#waiting button')].map(b => b.checkVisibility()).join()") as? String
                XCTAssertEqual(fronts, "false,true", "the first is already there")
                let columns = await run("new Set([...document.querySelectorAll('.card')].map(c => Math.round(c.getBoundingClientRect().left))).size") as? Int
                XCTAssertEqual(columns, name == "tablet" ? 4 : name == "tablet-upright" ? 3 : 2, name)
                await eventually("live pictures") { (await run("[...document.querySelectorAll('.card canvas')].every(c => c.width > 100)")) as? Bool == true }
                await assertFits("list, \(name)")
                await web.picture("\(name)-list-\(dark ? "dark" : "light")")
                if size != Self.phone || dark { try await tearDown(); continue }
                await press("Move Builder, Notes to the front")
                await eventually("moved") { scene.hall.state.waiting.first?.agent.role == .builder }
                try await tearDown()
            }
        }
    }

    func testWithoutXcodeAndWithoutSimulators() async throws {
        try await open(CGSize(width: 320, height: 500), #"{"simulators": [{"name": "A"}]}"#)
        scene.host.isXcodeMissing = true
        await scene.hall.refresh()
        await sees("Xcode is missing")
        await sees("Free · Not on this Mac right now")
        let starts = "[...document.querySelectorAll('#free button')].filter(b => b.checkVisibility()).length"
        await eventually("no Start") { await run(starts) as? Int == 0 }
        await assertFits("without Xcode")
        await web.picture("phone-no-xcode")
        scene.host.isXcodeMissing = false
        await scene.hall.refresh()
        await eventually("Start is back") { await run(starts) as? Int == 1 }
        let seen = await web.words()
        XCTAssertFalse(seen.contains("Xcode is missing"))
        // One that was open when Xcode went says why it can't start.
        await press("Start A")
        await sees("Done")
        await eventually("running") { scene.hall.canControl(scene.id("A")) }
        scene.host.isXcodeMissing = true
        await scene.hall.refresh()
        await sees("It isn’t on this Mac right now"); await sees("Xcode is missing")
        await eventually("only Done") { await run("[...document.querySelectorAll('#buttons button')].filter(b => b.checkVisibility()).map(b => b.innerText).join()") as? String == "Done" }
        try await tearDown()
        try await open(Self.phone, #"{"simulators": []}"#)
        await sees("There are no simulators on this Mac. Make one in Xcode. Then add it in Hallkeeper’s Settings on your Mac.")
        await assertFits("without simulators")
        await web.picture("phone-no-simulators")
    }

    /// The Mac still answers, but no new picture gets through. A tap now would land on something nobody sees.
    func testAnOldPictureTakesNoTaps() async throws {
        try await open()
        await press("Start A")
        await sees("This one is yours.")
        await eventually("picture") { (await run("!!picture")) as? Bool == true }
        await settle(3)
        let calm = await run("isBehind()") as? Bool
        XCTAssertEqual(calm, false, "a still screen isn't an old one")
        await finger("down", 0.5, 0.5)
        await eventually("finger down") { inputs("A").count == 1 }
        await run("window.real = fetch; window.fetch = (to, all) => to.endsWith('frame') ? new Promise(() => {}) : real(to, all); 1")
        await sees("The picture is behind. Taps do nothing until it catches up.", seconds: 11)
        await web.picture("phone-behind")
        await eventually("the finger is lifted") { if case .touch(.up, _, _) = inputs("A").last { true } else { false } }
        let count = inputs("A").count
        await finger("down", 0.5, 0.5); await finger("up", 0.5, 0.5)
        await run("send({ kind: 'home' }); document.querySelector('[data-do=home]').click(); 1")
        await settle(1)
        XCTAssertEqual(inputs("A").count, count, "nothing gets through")
        XCTAssertEqual(scene.status("A"), .yours)
        // The stuck question gives up by itself.
        await run("window.fetch = real; watch(); 1")
        await eventually("fresh again") { (await run("document.getElementById('behind').checkVisibility()")) as? Bool == false }
        await finger("down", 0.5, 0.5); await finger("up", 0.5, 0.5)
        await eventually("a tap") { inputs("A").count == count + 2 }
    }

    /// The phone's question is open, and then Raafay takes it over on the Mac, or the turn ends.
    func testAQuestionAnsweredOnTheMac() async throws {
        for takes in [true, false] {
            try await open()
            await run("open('\(scene.id("D"))'); 1")
            await press("Take Control")
            await sees("Its turn will end.")
            if takes { try scene.hall.confirm(try XCTUnwrap(scene.hall.takeOverQuestion(for: scene.id("D")))) }
            else { scene.hall.load(list: scene.hall.state.list, turns: [], waiting: [], holds: [:], events: nil) }
            await eventually("closed") { (await run("document.getElementById('question').open")) as? Bool == false }
            if takes { await sees("This one is yours.") } else { await sees("nothing was changed") }
            await settle(0.5)
            let words = await web.words()
            XCTAssertEqual(words.contains("nothing was changed"), !takes)
            try await tearDown()
        }
    }

    func testStartControlAndDone() async throws {
        for (size, name) in [(Self.phone, "phone"), (Self.tablet, "tablet")] {
            try await open(size)
            await press("Start A")
            await sees("This one is yours. It shuts down after 15 minutes without input.")
            await eventually("picture") { (await run("!document.getElementById('screen').hidden && document.getElementById('screen').width > 1")) as? Bool == true }
            await assertFits("one, \(name)")
            let round = await run("parseFloat(document.getElementById('screen').style.borderRadius) / 100") as? Double ?? 0
            XCTAssertEqual(round, 0.15, accuracy: 0.01)
            await web.picture("\(name)-yours")

            await finger("down", 0.25, 0.4); await settle(0.05); await finger("move", 0.5, 0.5); await settle(0.05); await finger("up", 0.75, 0.6)
            await eventually("a swipe") { if case .touch(.up, let x, let y) = inputs("A").last { abs(x - 0.75) < 0.02 && abs(y - 0.6) < 0.02 } else { false } }
            guard case .touch(.down, let x, let y) = inputs("A").first else { return XCTFail() }
            XCTAssertEqual(x, 0.25, accuracy: 0.02); XCTAssertEqual(y, 0.4, accuracy: 0.02)

            await press("Home")
            await eventually("home") { inputs("A").last == .home }
            await press("Keyboard")
            await sees("Type on the simulator")
            await settle(0.3)
            await assertFits("typing, \(name)")
            let isFocused = await run("document.activeElement.id") as? String
            XCTAssertEqual(isFocused, "type")
            await web.picture("\(name)-typing")
            // With the phone's keyboard over the lower half of the page.
            web.view.setFrameSize(CGSize(width: size.width, height: 400))
            await settle(0.5)
            await assertFits("typing above a keyboard, \(name)")
            await web.picture("\(name)-typing-keyboard")
            web.view.setFrameSize(size)
            await settle(0.3)
            await run("document.execCommand('insertText', false, 'Hi')")
            await run("document.getElementById('type').dispatchEvent(new KeyboardEvent('keydown', { key: 'Backspace', cancelable: true }))")
            await eventually("typing") { inputs("A").suffix(8) == [.key(0xE1, down: true), .key(0x0B, down: true), .key(0x0B, down: false), .key(0xE1, down: false), .key(0x0C, down: true), .key(0x0C, down: false), .key(0x2A, down: true), .key(0x2A, down: false)] }
            await press("Close")
            await press("Screenshot")
            await sees("Saved to your Mac’s Desktop.")

            await press("Rotate")
            await eventually("turned") { (await run("document.getElementById('screen').width > document.getElementById('screen').height")) as? Bool == true }
            await settle(1)
            await assertFits("turned, \(name)")
            await web.picture("\(name)-turned")
            await finger("down", 0.1, 0.2); await finger("up", 0.1, 0.2)
            await eventually("a turned tap") { if case .touch(.up, let x, let y) = inputs("A").last { abs(x - 0.8) < 0.03 && abs(y - 0.1) < 0.03 } else { false } }
            await press("Done")
            await eventually("done") { scene.status("A") == .free }
            await sees("Waiting")
            try await tearDown()
        }
    }

    /// A phone on its side, with Safari's bars and without, and the smallest one. Everything is in reach.
    func testAPhoneOnItsSide() async throws {
        for (size, name) in [(CGSize(width: 874, height: 292), "large"), (CGSize(width: 874, height: 402), "large-full"), (CGSize(width: 667, height: 270), "small")] {
            try await open(size)
            await assertFits("list on its side, \(name)")
            await press("Start A")
            await sees("This one is yours.")
            await eventually("picture") { (await run("!!picture")) as? Bool == true }
            await settle(0.3)
            await assertFits("on its side, \(name)")
            let list = await run("document.getElementById('list').checkVisibility()") as? Bool
            XCTAssertEqual(list, false, "no room for the list beside it")
            await web.picture("side-\(name)")
            await press("Rotate"); await settle(1)
            await assertFits("both on their side, \(name)")
            await web.picture("side-\(name)-turned")
            await press("Keyboard"); await settle(0.3)
            await assertFits("typing on its side, \(name)")
            try await tearDown()
        }
    }

    /// The keyboard covers the page without changing its size. It leaves about this much of it, above Safari's own bars.
    func testTypingOnItsSide() async throws {
        let name = "A very long name for a simulator that takes three whole lines"
        for (size, left, kind) in [(CGSize(width: 874, height: 292), 130.0, "phone"), (CGSize(width: 667, height: 270), 110, "small"), (CGSize(width: 1180, height: 750), 370, "tablet")] {
            for turned in [false, true] {
                try await open(size, #"{"simulators": [{"name": "\#(name)", "state": "running", "yours": true}]}"#)
                await press(name)
                await eventually("picture") { (await run("!!picture")) as? Bool == true }
                if turned { await press("Rotate"); await settle(1) }
                func high() async -> Double { await run("document.getElementById('screen').getBoundingClientRect().height") as? Double ?? 0 }
                let before = await high()
                await press("Keyboard")
                await run("Object.defineProperty(visualViewport, 'height', { configurable: true, get: () => \(left) }); visualViewport.dispatchEvent(new Event('resize'))")
                await settle(0.4)
                await assertFits("typing on its side, \(kind)")
                for id in ["type", "stop-typing"] {
                    let bottom = await run("document.getElementById('\(id)').getBoundingClientRect().bottom") as? Double ?? 9999
                    XCTAssertLessThan(bottom, left - 20, "\(id) is clear of Safari's bar, \(kind)")
                }
                // Nothing beside it could make the picture larger: it fills the height, or all the width there is.
                let share = await run("(() => { const b = document.getElementById('screen').getBoundingClientRect(), s = document.getElementById('stage').getBoundingClientRect(); return Math.max(b.height / (\(left) - 20), b.width / (innerWidth - 32 - 310 - 16)) })()") as? Double ?? 0
                XCTAssertGreaterThan(share, 0.97, "\(kind), \(turned)")
                await web.picture("typing-side-\(kind)\(turned ? "-turned" : "")")
                await run("delete visualViewport.height; visualViewport.dispatchEvent(new Event('resize'))")
                await press("Close"); await settle(0.4)
                let after = await high()
                XCTAssertEqual(after, before, accuracy: 1, "as it was")
                await assertFits("after typing, \(kind)")
                try await tearDown()
            }
        }
    }

    func testWatchingAndTakingOver() async throws {
        try await open()
        await press("D")
        await sees("You are watching. Nothing you tap here reaches the agent.")
        await settle(0.8)
        await finger("down", 0.5, 0.5); await finger("up", 0.5, 0.5); await settle(0.3)
        XCTAssertEqual(inputs("D"), [])
        for name in ["home", "keyboard", "rotate", "screenshot", "done", "start"] {
            let isThere = await run("document.querySelector('[data-do=\(name)]').checkVisibility()") as? Bool
            XCTAssertEqual(isThere, false, name)
        }
        await assertFits("watching")
        await press("Take Control")
        await sees("QA, Example, 012, is using it. Its turn will end. It will also lose E, which will be shut down.")
        await web.picture("phone-question")
        XCTAssertEqual(scene.hall.state.turns.count, 3, "nothing happens before the answer")
        await press("Cancel")
        XCTAssertEqual(scene.hall.state.turns.count, 3)
        await press("Take Control")
        await run("document.getElementById('question-yes').click()")
        await eventually("yours") { scene.status("D") == .yours }
        await sees("This one is yours.")
        await press("‹ Simulators")
        await sees("Waiting")
        XCTAssertEqual(scene.status("D"), .yours, "going back keeps it")
    }

    func testLosingTheMac() async throws {
        try await open(Self.phone, #"{"simulators": [{"name": "A", "state": "running", "yours": true}]}"#)
        await press("A")
        await settle(1)
        let port = UInt16(scene.phones.address!.components(separatedBy: ":").last!)!
        let gone = Date()
        scene.tailscale = .off
        scene.phones.refresh()
        await sees("Your Mac isn’t reachable", seconds: 10)
        print("Said so after \(Date().timeIntervalSince(gone)) seconds")
        await sees("Last seen at")
        let canTap = await run("document.getElementById('app').checkVisibility()") as? Bool
        XCTAssertEqual(canTap, false)
        await web.picture("phone-lost")
        // The same port again, as the real app always uses.
        let again = Phones(hall: scene.hall, folder: scene.folder, screenshotFolder: scene.folder, port: port) { .on(address: "127.0.0.1", interface: "lo0") }
        defer { again.turn(on: false) }
        XCTAssertNotNil(again.address)
        let back = Date()
        await sees("This one is yours.", seconds: 10)
        print("Came back after \(Date().timeIntervalSince(back)) seconds")
        XCTAssertEqual(inputs("A"), [])
    }

    func testRemovingTheDevice() async throws {
        try await open()
        await press("D"); await settle(0.5)
        scene.phones.remove(scene.phones.devices[0].id)
        await sees("Pair this device", seconds: 2)
        let left = await run("document.getElementById('screen').width + document.querySelectorAll('.card, .lines li').length") as? Int
        XCTAssertEqual(left, 0, "nothing of what it saw is left")
    }
}
