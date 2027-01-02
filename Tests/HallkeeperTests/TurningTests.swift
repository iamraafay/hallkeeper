import AppKit
import XCTest
@testable import HallkeeperCore
@testable import HallkeeperPhone
@testable import HallkeeperUI

/// The Mac's window and two phones on one simulator, all at once.
@MainActor final class TurningTests: XCTestCase {
    private var scene: Scene!, windows: LiveWindows!, phone: Browser!, tablet: Browser!
    private var device: SampleDevice { scene.host.devices[scene.id("A")]! }
    private var window: NSWindow? { windows.open[scene.id("A")]?.window }
    private var model: LiveModel { windows.open[scene.id("A")]!.model }
    private var inputs: [SimulatorInput] { scene.host.screens[scene.id("A"), default: []].flatMap(\.inputs) }

    private func open(_ more: String = "") async throws {
        NSApplication.shared.setActivationPolicy(.accessory)
        staysBehind = true
        Reader.turnOn()
        scene = try await Scene(#"{"simulators": [{"name": "A", "state": "running", "yours": true\#(more)}]}"#)
        scene.phones.turn(on: true)
        windows = LiveWindows(hall: scene.hall, screenshotFolder: scene.folder)
        windows.show(scene.id("A"))
        phone = Browser(CGSize(width: 402, height: 740)); tablet = Browser(CGSize(width: 1180, height: 750))
        for web in [phone!, tablet!] {
            scene.phones.newCode()
            web.open(scene.phones.code!.link)
            await web.sees("Simulators")
            await web.run("open('\(scene.id("A"))'); 1")
            await eventually("a picture") { (await web.run("!!picture")) as? Bool == true }
        }
        await eventually("the window's picture") { model.hasPicture }
        await settle(0.5)
    }
    override func tearDown() async throws {
        guard scene != nil else { return }
        if windows != nil { window?.close() }; phone?.close(); tablet?.close(); scene?.phones.turn(on: false)
        await settle(0.3)
        windows = nil; phone = nil; tablet = nil; scene = nil
        OnScreen.assertNothing()
    }

    private func presses() -> [(name: String, press: () async -> Void)] {
        [("the Mac", { await self.press("Rotate", in: self.window) }), ("a phone", { await self.phone.press("Rotate") }), ("another phone", { await self.tablet.press("Rotate") })]
    }

    /// Whoever turned it last, each press turns it from how it stands.
    func testEveryPressOfRotateTurnsIt() async throws {
        for staysUpright in [false, true] {
            try await open(#", "staysUpright": \#(staysUpright)"#)
            let all = presses()
            var stands = false
            for index in [0, 1, 0, 2, 1, 1, 2, 0, 0, 1, 2] {
                await all[index].press()
                stands.toggle()
                await eventually("turned by \(all[index].name)", seconds: 3) { device.isOnItsSide == stands }
                await settle(0.5)
                XCTAssertEqual(device.isOnItsSide, stands); XCTAssertEqual(device.quarterTurns, stands && !staysUpright ? 3 : 0)
            }
            // Something outside the app turns it, such as Xcode.
            for one in all {
                stands.toggle(); device.turn(landscape: stands)
                await settle(0.3)
                await one.press(); stands.toggle()
                await eventually("turned by \(one.name) after a turn outside", seconds: 3) { device.isOnItsSide == stands }
                await settle(0.3)
            }
            // Two quick presses turn it there and back, from one place or from two.
            for (first, second) in [(0, 0), (1, 1), (0, 1), (1, 2)] {
                let before = device.asked.count
                await all[first].press(); await all[second].press()
                await eventually("two turns, \(first) \(second)", seconds: 3) { device.asked.count == before + 2 }
                await settle(0.3)
                XCTAssertEqual(device.isOnItsSide, stands, "\(first) \(second)")
                XCTAssertEqual(Array(device.asked.suffix(2)), [!stands, stands])
            }
            try await tearDown()
        }
    }

    /// It stands upright again after a restart, whatever was asked for before.
    func testRotateAfterAStartAgain() async throws {
        try await open()
        for one in presses() {
            await one.press()
            await eventually("turned by \(one.name)", seconds: 3) { device.isOnItsSide }
            let id = scene.id("A")
            try await scene.host.shutDown(id); await scene.hall.refresh(); scene.phones.refresh()
            await eventually("no picture", seconds: 3) { !model.hasPicture }
            for web in [phone!, tablet!] { await eventually("no picture there", seconds: 5) { (await web.run("picture === null")) as? Bool == true } }
            try await scene.hall.start(id); await scene.hall.refresh()
            await eventually("a picture") { model.hasPicture && scene.host.devices[id] != nil }
            for web in [phone!, tablet!] { await eventually("a picture there", seconds: 8) { (await web.run("!!picture && picture.turns === 0")) as? Bool == true } }
            await settle(0.5)
            XCTAssertFalse(device.isOnItsSide)
        }
    }

    /// iOS ignores touches while it turns. So a tap then is either delivered, or the person is told.
    func testNoTapVanishesWhileItTurns() async throws {
        try await open()
        for gap in [0, 0.1, 0.25, 0.4, 0.6, 1.2] {
            for place in ["the Mac", "the phone"] {
                let turns = device.quarterTurns, before = inputs.count
                if place == "the Mac" { model.rotate() } else { await phone.press("Rotate") }
                await eventually("turned") { device.quarterTurns != turns }
                if place == "the phone" { await eventually("turned there") { (await phone.run("picture.turns")) as? Int == device.quarterTurns } }
                await settle(gap)
                if place == "the Mac", let view = model.view {
                    let middle = CGPoint(x: view.pictureFrame.midX, y: view.pictureFrame.midY)
                    mouse(.leftMouseDown, at: middle, in: view); mouse(.leftMouseUp, at: middle, in: view)
                } else { await phone.finger("down", 0.5, 0.5); await phone.finger("up", 0.5, 0.5) }
                await settle(0.3)
                XCTAssertEqual(device.lost, [], "lost at \(gap) from \(place)")
                let arrived = inputs.count - before - 1
                let words = place == "the Mac" ? Reader.words(in: window).joined(separator: " ") : await phone.words()
                if arrived == 0 { XCTAssertTrue(words.contains("It was still turning, so that tap did nothing."), "\(gap) from \(place): \(words)") } else { XCTAssertEqual(arrived, 2) }
                if gap > 1 { XCTAssertEqual(arrived, 2, "it takes taps again soon") }
                await settle(0.8)
            }
        }
    }

    /// Another one's turn shows here too, and ends by itself.
    func testEveryoneSeesThatItTurns() async throws {
        try await open()
        for (turn, name) in [({ await self.press("Rotate", in: self.window) }, "the Mac"), ({ self.device.turn(landscape: false) }, "outside")] as [(() async -> Void, String)] {
            Task { await turn() }
            await eventually("the Mac says so, \(name)", seconds: 2) { Reader.words(in: window).contains("Turning…") }
            for web in [phone!, tablet!] { await eventually("a phone says so, \(name)", seconds: 2) { await web.words().contains("Turning…") } }
            await settle(1.3)
            XCTAssertFalse(Reader.words(in: window).contains("Turning…"))
            for web in [phone!, tablet!] { let words = await web.words(); XCTAssertFalse(words.contains("Turning…")) }
        }
    }

    /// A simulator has one finger. The newest touch gets it, and the older one's rest goes nowhere.
    func testTwoFingersTakeTurns() async throws {
        try await open()
        await phone.finger("down", 0.2, 0.2); await settle(0.2)
        await tablet.finger("down", 0.8, 0.8); await settle(0.2)
        await phone.finger("move", 0.3, 0.3); await phone.finger("up", 0.3, 0.3); await settle(0.2)
        await tablet.finger("up", 0.8, 0.8); await settle(0.3)
        // A finger that rests says so again now and then, as a move.
        let kinds = inputs.compactMap { input -> String? in if case .touch(let phase, let x, _) = input, phase != .moved { "\(phase) \(x < 0.5 ? "left" : "right")" } else { nil } }
        XCTAssertEqual(kinds, ["down left", "up left", "down right", "up right"])
        // Nor do two people's letters mix.
        for web in [phone!, tablet!] { await web.press("Keyboard") }
        await phone.run("send({ kind: 'text', text: 'ABCABC' }); 1"); await tablet.run("send({ kind: 'text', text: 'xyzxyz' }); 1")
        await eventually("all letters") { inputs.filter { if case .key = $0 { true } else { false } }.count == 24 + 12 }
        var shift = false, wrong = 0
        for case .key(let usage, let down) in inputs { if usage == 0xE1 { shift = down } else if shift != (usage < 7) { wrong += 1 } }
        XCTAssertEqual(wrong, 0)
    }

    /// Only the picture itself, in its own shape and with its own corners, in the middle of the card.
    func testATurnedSmallPicture() async throws {
        try await open(#", "white": true"#)
        for turned in [false, true] {
            if turned { device.turn(landscape: true) }
            for (web, name) in [(phone!, "phone"), (tablet!, "tablet")] {
                await web.press("‹ Simulators"); await settle(1.2)
                let all = await web.run("""
                (() => { const c = document.querySelector('.card canvas'), b = c.getBoundingClientRect(), card = c.closest('.card').getBoundingClientRect(), r = getComputedStyle(c).borderRadius.match(/[\\d.]+/g).map(Number)
                  return [b.width / b.height, c.width / c.height, (b.left + b.right) / 2 - (card.left + card.right) / 2, r[0] / 100 * b.width, r[1] / 100 * b.height, Math.min(b.width, b.height), card.width - 24 - b.width, getComputedStyle(c).boxShadow === 'none' ? 0 : 1] })()
                """) as? [Double] ?? []
                guard all.count == 8 else { return XCTFail("\(all)") }
                XCTAssertEqual(all[0], all[1], accuracy: 0.02, "the picture's own shape, \(name), \(turned)")
                XCTAssertEqual(all[0] > 1, turned)
                XCTAssertEqual(all[2], 0, accuracy: 1, "in the middle")
                XCTAssertEqual(all[3], all[5] * 0.15, accuracy: 1, "round corners, \(name), \(turned)"); XCTAssertEqual(all[4], all[3], accuracy: 1)
                XCTAssertGreaterThanOrEqual(all[6], -0.5)
                XCTAssertEqual(all[7], 1, "a light screen has an edge")
                await web.picture("\(name)-card-\(turned ? "turned" : "upright")")
                await web.run("open('\(scene.id("A"))'); 1"); await settle(0.8)
                await web.picture("\(name)-white-\(turned ? "turned" : "upright")")
            }
        }
    }

    /// A small picture of a white screen is white to its edges, at every size the page asks for.
    func testASmallPictureHasNoDarkEdge() async throws {
        scene = try await Scene(#"{"simulators": [{"name": "A", "state": "running", "white": true}]}"#)
        let screen = try await scene.host.connect(to: scene.id("A"))
        for turned in [false, true] {
            if turned { device.turn(landscape: true); await settle(0.3) }
            for width in [160, 196, 274, 333, 399, 401] {
                let image = try XCTUnwrap(NSBitmapImageRep(data: XCTUnwrap(Picture(screen)?.jpeg(maxWidth: CGFloat(width)))))
                let (wide, high) = (image.pixelsWide, image.pixelsHigh)
                for (x, y) in [(wide / 2, 0), (wide / 2, high - 1), (0, high / 2), (wide - 1, high / 2)] {
                    XCTAssertGreaterThan(image.colorAt(x: x, y: y)?.brightnessComponent ?? 0, 0.97, "\(width), \(turned), \(x) \(y) of \(wide) \(high)")
                }
            }
        }
    }
}
