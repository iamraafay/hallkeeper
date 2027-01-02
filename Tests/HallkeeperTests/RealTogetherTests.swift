import AppKit
import XCTest
@testable import HallkeeperCore
@testable import HallkeeperPhone
@testable import HallkeeperSimulators
@testable import HallkeeperUI

/// Several places using one simulator, with real simulators. They start and shut down only the ones that are named.
@MainActor final class RealTogetherTests: XCTestCase {
    private func setting(_ name: String) throws -> String {
        guard let value = ProcessInfo.processInfo.environment[name] else { throw XCTSkip("Set \(name) to a simulator's ID to run this.") }
        return value
    }
    private func simctl(_ arguments: String...) async {
        await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun"); process.arguments = ["simctl"] + arguments
            process.standardOutput = FileHandle.nullDevice
            try? process.run(); process.waitUntilExit()
        }.value
    }

    /// The Mac's window, the phone page and something outside the app turn one real simulator, in Safari and on its
    /// home screen, which stays upright on an iPhone. Then taps right after a turn.
    func testRealRotate() async throws {
        let id = try setting("HALLKEEPER_SIMULATOR")
        NSApplication.shared.setActivationPolicy(.accessory)
        staysBehind = true; OnScreen.forbid()
        defer { OnScreen.assertNothing() }
        Reader.turnOn()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("hallkeeper-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let host = XcodeHost(only: [id]), hall = try Hall(host: host, clock: MacClock(), processes: MacProcesses(), storage: Storage(folder: folder))
        await hall.refresh()
        guard hall.simulator(id)?.state == .shutDown else { return XCTFail("It must be on this Mac and shut down. It may be someone else's.") }
        try hall.add(id)
        let phones = Phones(hall: hall, folder: folder, screenshotFolder: folder, port: 0) { .on(address: "127.0.0.1", interface: "lo0") }
        phones.turn(on: true)
        let refreshing = Task { while !Task.isCancelled { await hall.refresh(); phones.refresh(); try? await Task.sleep(for: .seconds(1)) } }
        let windows = LiveWindows(hall: hall, screenshotFolder: folder), web = Browser(CGSize(width: 402, height: 740)), page = try await TouchPage()
        defer { phones.turn(on: false); refreshing.cancel(); web.close(); windows.open[id]?.window.close() }
        phones.newCode(); web.open(phones.code!.link); await web.sees("Simulators")

        for start in 1...2 {
            windows.show(id, start: true)
            await eventually("running", seconds: 120) { hall.row(id).isRunning && !hall.row(id).isBusy }
            await web.run("open('\(id)'); 1")
            await eventually("pictures", seconds: 30) { let there = (await web.run("!!picture")) as? Bool; return windows.open[id]?.model.hasPicture == true && there == true }
            let model = try XCTUnwrap(windows.open[id]?.model), outside = try await host.connect(to: id)
            defer { outside.close() }
            func press(_ who: String) async {
                if who == "Mac" { return model.rotate() }
                // While its picture is old, the page shows its buttons off. A person would wait.
                let began = Date()
                while await web.run("document.querySelector('[data-do=rotate]').disabled") as? Bool != false, Date().timeIntervalSince(began) < 10 {
                    print("The page's Rotate is off: \(await web.run("JSON.stringify({ old: picture && Date.now() - picture.asOf, turning, mode, can: canControl(), seen: Date.now() - lastSeen })") ?? "")"); await settle(0.1)
                }
                await web.press("Rotate")
            }
            /// Presses from everywhere in turn, and a turn from outside now and then.
            func turns(_ place: String, follows: Bool) async {
                var stands = await outside.isOnItsSide() ?? false
                for who in ["Mac", "page", "Mac", "outside", "page", "page", "outside", "Mac", "Mac", "page"] {
                    let began = Date()
                    stands.toggle()
                    if who == "outside" { outside.send(.rotate(landscape: stands)) { _ in } } else { await press(who) }
                    await eventually("\(place), start \(start): turned by \(who)", seconds: 5) { await outside.isOnItsSide() == stands && (!follows || outside.quarterTurns % 2 == (stands ? 1 : 0)) }
                    print("\(place), start \(start), \(who): \(stands ? "on its side" : "upright") after \(Int(Date().timeIntervalSince(began) * 1000)) ms")
                    await settle(1)
                }
                // Two quick presses, from one place and from two.
                for pair in [["page", "page"], ["Mac", "Mac"], ["Mac", "page"]] {
                    for who in pair { await press(who) }
                    await eventually("quick presses end", seconds: 8) { !hall.turning.contains(id) }
                    let now = await outside.isOnItsSide()
                    XCTAssertEqual(now ?? false, stands, "\(place): \(pair) turns it there and back")
                }
                if stands { await press("Mac"); await settle(1.5) }
            }
            // Right after the start, when iOS may not listen yet.
            await turns("home screen", follows: false)
            await simctl("openurl", id, page.address)
            await eventually("the page opens", seconds: 60) { !page.all("loaded").isEmpty }
            await settle(4)
            await turns("Safari", follows: true)
            XCTAssertNil(hall.inputProblems[id])

            guard start == 1 else { break }
            func told(_ who: String) async -> Bool {
                let words = who == "Mac" ? Reader.words(in: windows.open[id]?.window).joined(separator: " ") : await web.words()
                return words.contains("It was still turning, so that tap did nothing.")
            }
            for who in ["Mac", "page"] {
                for gap in [0, 0.1, 0.2, 0.3, 0.45, 0.6, 0.8, 1.2] {
                    page.forget()
                    let old = outside.quarterTurns
                    await press(who)
                    await eventually("turned", seconds: 5) { outside.quarterTurns != old }
                    if who == "page" { await eventually("turned there", seconds: 5) { (await web.run("picture.turns")) as? Int == outside.quarterTurns } }
                    await settle(gap)
                    if who == "Mac", let view = model.view {
                        let place = CGPoint(x: view.pictureFrame.midX, y: view.pictureFrame.minY + view.pictureFrame.height * 0.6)
                        mouse(.leftMouseDown, at: place, in: view); await settle(0.06); mouse(.leftMouseUp, at: place, in: view)
                    } else { await web.finger("down", 0.5, 0.6); await settle(0.06); await web.finger("up", 0.5, 0.6) }
                    let asked = Date()
                    while page.all("start").isEmpty, Date().timeIntervalSince(asked) < 6 {
                        if Date().timeIntervalSince(asked) > 1, await told(who) { break }
                        await settle(0.05)
                    }
                    if !page.all("start").isEmpty { print("It took \(Int(Date().timeIntervalSince(asked) * 1000)) ms") }
                    let arrived = page.all("start").count, wasTold = await told(who)
                    print("A tap \(Int(gap * 1000)) ms after turning, from the \(who): \(arrived == 1 ? "arrived" : wasTold ? "not taken, and it says so" : "LOST")")
                    XCTAssertEqual(arrived, wasTold ? 0 : 1, "\(gap) from the \(who)")
                    if gap > 1 { XCTAssertEqual(arrived, 1) }
                }
            }
            await web.press("Rotate"); await settle(1.5) // It ends on its side, and starts upright again.
            await hall.done(with: id)
            await eventually("gone", seconds: 10) { (await web.run("picture === null")) as? Bool == true }
        }
        await hall.done(with: id)
        XCTAssertEqual(hall.simulator(id)?.state, .shutDown)
    }

    /// Two simulators are Raafay's iPhone and iPad, each with the page in its own Safari, and the Mac's window is open too.
    /// All of them use made-up simulators. HALLKEEPER_SECOND is the other one.
    func testTwoRealPhones() async throws {
        let ids = [try setting("HALLKEEPER_SIMULATOR"), try setting("HALLKEEPER_SECOND")]
        NSApplication.shared.setActivationPolicy(.accessory)
        staysBehind = true; OnScreen.forbid()
        defer { OnScreen.assertNothing() }
        Reader.turnOn()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("hallkeeper-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let host = XcodeHost(only: Set(ids)), real = try Hall(host: host, clock: MacClock(), processes: MacProcesses(), storage: Storage(folder: folder))
        await real.refresh()
        guard ids.allSatisfy({ real.simulator($0)?.state == .shutDown }) else { return XCTFail("They must be on this Mac and shut down. They may be someone else's.") }
        let scene = try await Scene()
        scene.port = 47_255
        scene.phones.turn(on: true)
        let upkeep = Task { while !Task.isCancelled { await scene.hall.refresh(); scene.phones.refresh(); try? await Task.sleep(for: .seconds(1)) } }
        let windows = LiveWindows(hall: scene.hall, screenshotFolder: scene.folder)
        defer { upkeep.cancel(); scene.phones.turn(on: false); for (window, _) in windows.open.values { window.close() } }
        var glasses: [Glass] = []
        for id in ids {
            try real.add(id); try await real.start(id)
            await settle(3)
            glasses.append(Glass(try await host.connect(to: id)))
            scene.phones.newCode()
            let count = scene.phones.devices.count
            await simctl("openurl", id, scene.phones.code!.link)
            await eventually("Safari pairs", seconds: 60) { scene.phones.devices.count == count + 1 }
        }
        defer { for glass in glasses { glass.screen.close() } }
        await settle(4)
        let one = glasses[0], two = glasses[1]
        /// What reached it, in the order it came. Kept after it shut down.
        var last: SampleDevice?
        func inputs(_ name: String) -> [SimulatorInput] { last = scene.host.devices[scene.id(name)] ?? last; return last?.inputs ?? [] }
        /// The dialog's right button has the same name as the one behind it, so go by Cancel's other side.
        func yes(_ glass: Glass) async -> CGPoint {
            await glass.sees("Cancel"); await settle(0.5)
            guard let cancel = await glass.find("Cancel") else { XCTFail("No question"); return .zero }
            return CGPoint(x: 1 - cancel.x, y: cancel.y) // A dialog is in the middle of the page.
        }
        /// Anywhere on the live picture. My own dots can cover some of its words.
        func onPicture(_ glass: Glass) async -> CGPoint? {
            let words = await glass.read().filter { one in ["Made-", "Input rec", "touch(", "screen", "Phase"].contains { one.0.contains($0) } }
            return words.max { $0.1.x < $1.1.x }?.1 // On an iPad, the one in the list is further left.
        }
        /// The card with this name.
        func open(_ name: String, _ glass: Glass) async {
            if await glass.find("Take Control") == nil, let back = await glass.find("‹") , glass.screen.surface?.width ?? 0 < 1500 { await glass.touch([back]); await settle(1) }
            for _ in 1...20 { if await glass.find("Simulators") != nil { break }; await settle(0.5) }
            guard let place = await glass.read().first(where: { $0.0 == name })?.1 else { return XCTFail("No \(name). There is \(await glass.read().map(\.0))") }
            await glass.touch([place]); await settle(1.5)
        }

        // Take Control, confirmed on the phone first, on the Mac first, and on both at once. Each time anew.
        for first in ["phone", "Mac", "both"] {
            let agent = #"{"simulators": [{"name": "Dora", "state": "running"}], "turns": [{"id": "\#(first)", "role": "qa", "project": "Example", "simulators": ["Dora"]}]}"#
            try scene.load(agent); await scene.hall.refresh(); await settle(2)
            windows.show(scene.id("Dora"))
            if first == "phone" { for glass in glasses { await open("Dora", glass) } } else { await settle(1) }
            let model = try XCTUnwrap(windows.open[scene.id("Dora")]?.model)
            await one.tap("Take Control", wait: 0.5)
            model.ask()
            XCTAssertNotNil(model.question)
            one.picture("together-question")
            switch first {
            case "phone": await one.touch([await yes(one)])
            case "Mac": model.confirm(try XCTUnwrap(model.question))
            default: 
                let question = try XCTUnwrap(model.question), place = await yes(one)
                async let there: Void = one.touch([place])
                await settle(0.07); model.confirm(question); await there
            }
            await eventually("taken over", seconds: 10) { scene.status("Dora") == .yours }
            await settle(2)
            for glass in glasses {
                let words = await glass.read().map(\.0).joined(separator: " ")
                XCTAssertTrue(words.contains("This one is yours"), "\(first): \(words)"); XCTAssertFalse(words.contains("nothing was changed") || words.contains("Cancel"), "\(first): \(words)")
            }
            let words = Reader.words(in: windows.open[scene.id("Dora")]?.window).joined(separator: " ")
            XCTAssertTrue(words.contains("This one is yours"), words); XCTAssertFalse(words.contains("nothing was changed"), words); XCTAssertNil(model.question)
            print("Take Control, \(first) first: everyone shows it is yours. Record: \(scene.hall.record.last?.text ?? "")")
            one.picture("together-yours-\(first)"); two.picture("together-yours-tablet-\(first)")
        }

        // Rotate from everywhere.
        let device = try XCTUnwrap(scene.host.devices[scene.id("Dora")]), model = try XCTUnwrap(windows.open[scene.id("Dora")]?.model)
        var stands = false
        for who in ["Mac", "one", "two", "Mac", "two", "one", "one", "Mac", "two", "two"] {
            stands.toggle()
            switch who { case "Mac": model.rotate(); case "one": await one.tap("Rotate", wait: 0.2); default: await two.tap("Rotate", wait: 0.2) }
            await eventually("turned by \(who)", seconds: 3) { device.isOnItsSide == stands }
            await settle(1.2)
        }
        print("Rotate: 10 presses from the Mac, \(ids.count) phones, 10 turns")
        XCTAssertEqual(device.lost, [])

        // Taps from each arrive, in their place.
        for (name, glass) in [("one", one), ("two", two)] {
            let before = inputs("Dora").count
            if let place = await onPicture(glass) { await glass.touch([place]) } else { XCTFail("No picture on \(name)") }
            await eventually("a tap from \(name)", seconds: 5) { inputs("Dora").count == before + 2 }
        }
        let view = try XCTUnwrap(model.view), count = inputs("Dora").count
        mouse(.leftMouseDown, at: CGPoint(x: view.pictureFrame.midX, y: view.pictureFrame.midY), in: view); mouse(.leftMouseUp, at: CGPoint(x: view.pictureFrame.midX, y: view.pictureFrame.midY), in: view)
        await eventually("a click") { inputs("Dora").count == count + 2 }

        // Typing: symbols, and a long text, from both at once.
        func letters(_ all: [SimulatorInput]) -> String {
            var shift = false, text = ""
            for case .key(let usage, let down) in all { if usage == 0xE1 { shift = down } else if down { text += (32...126).map { String(UnicodeScalar($0)) }.first { let press = Keys.presses(for: Character($0))!; return press.usage == usage && press.shift == shift } ?? "?" } }
            return text
        }
        let odd = "Hi! @#$%^&*()_+-=[]{}|;:,.<>/?~ 'a' \"b\" \\ `c`", long = String(repeating: "The quick brown fox jumps over 13 lazy dogs. ", count: 8).trimmingCharacters(in: .whitespaces)
        await one.tap("Keyboard")
        for (text, name) in [(odd, "symbols"), (long, "\(long.count) letters")] {
            let before = inputs("Dora").count
            await one.type(text)
            await eventually("typed \(name)", seconds: 30) { letters(Array(inputs("Dora").dropFirst(before))).count >= text.count }
            await settle(0.5)
            let got = letters(Array(inputs("Dora").dropFirst(before)))
            XCTAssertEqual(got, text); if got == text { print("Typing \(name) arrived exactly") }
        }
        one.picture("together-typing")
        await two.tap("Keyboard")
        let before = inputs("Dora").count
        async let left: Void = one.type("ABCDEFGHIJ"); async let right: Void = two.type("klmnopqrst"); _ = await (left, right)
        await eventually("both typed", seconds: 20) { letters(Array(inputs("Dora").dropFirst(before))).count >= 20 }
        let mixed = letters(Array(inputs("Dora").dropFirst(before)))
        XCTAssertEqual(mixed.filter(\.isUppercase), "ABCDEFGHIJ"); XCTAssertEqual(mixed.filter(\.isLowercase), "klmnopqrst")
        print("Both typed at once: \(mixed)")
        await one.tap("Close"); await two.tap("Close")

        // No new picture comes through, while the Mac still answers.
        let screens = scene.host.screens[scene.id("Dora")]!
        for screen in screens { screen.isStuck = true }
        await one.sees("picture is behind", seconds: 6)
        one.picture("together-behind"); two.picture("together-behind-tablet")
        let still = inputs("Dora").count
        await one.touch([CGPoint(x: 0.5, y: 0.35)]); await two.touch([CGPoint(x: 0.7, y: 0.4)])
        if let home = await one.find("Home") { await one.touch([home]) }
        await settle(1.5)
        XCTAssertEqual(inputs("Dora").count, still, "taps do nothing")
        for screen in screens { screen.isStuck = false }
        await settle(1.5)
        for glass in glasses { let place = await glass.find("picture is behind"); XCTAssertNil(place, "it goes away") }
        await one.touch([CGPoint(x: 0.5, y: 0.35)])
        await eventually("taps work again", seconds: 5) { inputs("Dora").count == still + 2 }
        print("Behind: said so, took no taps, and went away")

        // The phones themselves turned.
        for (glass, name) in [(one, "one"), (two, "two")] {
            glass.send(.rotate(landscape: true)); await settle(3)
            glass.picture("together-turned-\(name)")
            let words = await glass.read().map(\.0).joined(separator: " ")
            for part in ["Rotate", "Done", "Yours"] { XCTAssertTrue(words.contains(part), "\(part) on \(name) on its side: \(words)") }
            let before = inputs("Dora").count
            if let place = await onPicture(glass) { await glass.touch([place]) } else { XCTFail("No picture on \(name)") }
            await eventually("a tap from \(name) on its side", seconds: 5) { inputs("Dora").count >= before + 2 }
            glass.send(.rotate(landscape: false)); await settle(3)
        }

        // Typing when the phone is removed, and Done on the other one.
        await one.tap("Keyboard")
        let typing = Task { await one.type(String(repeating: "x", count: 200)) }
        await settle(1)
        scene.phones.remove(scene.phones.devices[0].id)
        await settle(0.1)
        let atRemoval = inputs("Dora").count
        await typing.value
        XCTAssertLessThanOrEqual(inputs("Dora").count, atRemoval + 2, "nothing more arrives")
        await one.sees("Pair this device")
        one.picture("together-removed")
        await two.tap("Done")
        await eventually("done", seconds: 10) { scene.status("Dora") == .free }
        two.picture("together-done")
        await eventually("the Mac's window shows it") { Reader.words(in: windows.open[scene.id("Dora")]?.window).joined(separator: " ").contains("It is shut down and free.") }
        for id in ids { await real.done(with: id); XCTAssertEqual(real.simulator(id)?.state, .shutDown) }
    }
}
