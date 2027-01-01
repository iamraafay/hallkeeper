import AppKit
import Network
import Vision
import XCTest
@testable import HallkeeperCore
@testable import HallkeeperPhone
@testable import HallkeeperSimulators
@testable import HallkeeperUI

@MainActor final class RealSimulatorTests: XCTestCase {
    /// Only reads the list.
    func testReadingTheList() async throws {
        let found: [Simulator]
        do { found = try await XcodeHost().simulators() } catch { throw XCTSkip("No Xcode here: \(error.localizedDescription)") }
        for simulator in found {
            XCTAssertNotNil(UUID(uuidString: simulator.id))
            XCTAssertFalse(simulator.name.isEmpty)
        }
        let none = try await XcodeHost(only: []).simulators()
        XCTAssertEqual(none, [])
    }

    /// Only runs when HALLKEEPER_SIMULATOR names a simulator that is shut down and free to use.
    /// It starts that one, opens a page of its own in Safari, and shuts it down, twice. It never touches another.
    /// HALLKEEPER_WAIT is how many seconds to wait before doing everything again on the same start.
    func testRealSimulator() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let id = environment["HALLKEEPER_SIMULATOR"] else { throw XCTSkip("Set HALLKEEPER_SIMULATOR to a simulator's ID to run this.") }
        let wait = environment["HALLKEEPER_WAIT"].flatMap(Double.init) ?? 5
        NSApplication.shared.setActivationPolicy(.accessory)
        staysBehind = true
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("hallkeeper-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let host = XcodeHost(only: [id])
        let hall = try Hall(host: host, clock: MacClock(), storage: Storage(folder: folder.appendingPathComponent("first")))
        await hall.refresh()
        guard hall.simulator(id)?.state == .shutDown else { return XCTFail("It must be on this Mac and shut down. It may be someone else's.") }
        let other = try Hall(host: host, clock: MacClock(), storage: Storage(folder: folder.appendingPathComponent("second")))
        let refreshing = Task { while !Task.isCancelled { await hall.refresh(); await other.refresh(); try? await Task.sleep(for: .seconds(1)) } }
        defer { refreshing.cancel() }
        let page = try await TouchPage()
        let hasDeviceHub = !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dt.Devices").isEmpty
        print("Device Hub is \(hasDeviceHub ? "open" : "not open")")

        try hall.add(id)
        let windows = LiveWindows(hall: hall, screenshotFolder: folder)
        for start in ["first start", "second start"] {
            windows.show(id, start: true)
            await eventually("running", seconds: 120) { hall.row(id).isRunning && !hall.row(id).isBusy }
            let began = Date()
            XCTAssertEqual(hall.status(of: id), .yours)
            await eventually("picture", seconds: 30) { windows.open[id]?.model.hasPicture == true }
            try await proveInput(id, windows, page, folder, "\(start), at once")
            if wait > 0 {
                await settle(max(0, wait - Date().timeIntervalSince(began)))
                try await proveInput(id, windows, page, folder, "\(start), after \(Int(Date().timeIntervalSince(began))) seconds")
            }
            windows.open[id]?.window.close()
            await settle(0.5)
            XCTAssertEqual(hall.status(of: id), .yours, "closing the window keeps it")

            if start == "first start" {
                // Another app's view of it: running, not on its list. It can be watched, and nothing else.
                await other.refresh()
                XCTAssertEqual(other.status(of: id), .outside)
                let watching = LiveWindows(hall: other, screenshotFolder: folder)
                let asked = Date()
                watching.show(id)
                await eventually("watched picture", seconds: 1) { watching.open[id]?.model.hasPicture == true }
                print("Picture after \(Date().timeIntervalSince(asked)) seconds")
                let input = try XCTUnwrap(watching.open[id]?.model.screen)
                XCTAssertFalse(other.send(.home, to: id, through: input))
                watching.open[id]?.window.close()
            }
            await hall.done(with: id)
            XCTAssertEqual(hall.status(of: id), .free)
            XCTAssertEqual(hall.simulator(id)?.state, .shutDown)
        }
    }

    /// Also needs HALLKEEPER_SIMULATOR. First the phone page controls that simulator, then the simulator is the
    /// phone: its own Safari opens the page, and a finger there controls a made-up simulator.
    func testRealPhonePage() async throws {
        guard let id = ProcessInfo.processInfo.environment["HALLKEEPER_SIMULATOR"] else { throw XCTSkip("Set HALLKEEPER_SIMULATOR to a simulator's ID to run this.") }
        staysBehind = true
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("hallkeeper-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let hall = try Hall(host: XcodeHost(only: [id]), clock: MacClock(), storage: Storage(folder: folder))
        await hall.refresh()
        guard hall.simulator(id)?.state == .shutDown else { return XCTFail("It must be on this Mac and shut down. It may be someone else's.") }
        try hall.add(id)
        let phones = Phones(hall: hall, folder: folder, screenshotFolder: folder, port: 0) { .on(address: "127.0.0.1", interface: "lo0") }
        phones.turn(on: true)
        defer { phones.turn(on: false) }
        let refreshing = Task { while !Task.isCancelled { await hall.refresh(); phones.refresh(); try? await Task.sleep(for: .seconds(1)) } }
        defer { refreshing.cancel() }

        let page = try await TouchPage(), web = Browser(CGSize(width: 402, height: 740))
        defer { web.close() }
        phones.newCode()
        web.open(phones.code!.link)
        await web.sees("Simulators")
        await web.press("Start")
        await eventually("running", seconds: 120) { hall.row(id).isRunning && !hall.row(id).isBusy }
        XCTAssertEqual(hall.status(of: id), .yours)
        await eventually("picture", seconds: 30) { (await web.run("!!picture")) as? Bool == true }
        await simctl("openurl", id, page.address)
        await eventually("the page opens", seconds: 60) { page.all("loaded").count == 1 }
        await settle(4)
        await provePage(id, hall, web, page, folder)
        await web.picture("real-page")
        await asAPhone(id, hall, web)
        await web.press("Done")
        await eventually("done", seconds: 60) { hall.status(of: id) == .free }
        XCTAssertEqual(hall.simulator(id)?.state, .shutDown)
    }

    private func provePage(_ id: String, _ hall: Hall, _ web: Browser, _ page: TouchPage, _ folder: URL) async {
        // A tap in its place, and how long until the page shows what it did.
        page.forget()
        var delays: [Double] = []
        // Looks at each picture as the page draws it. A timer would be late, as WebKit slows those in a window nobody sees.
        await web.run("""
        (() => { const plain = CanvasRenderingContext2D.prototype.drawImage
        CanvasRenderingContext2D.prototype.drawImage = function (...all) {
          plain.apply(this, all)
          if (this.canvas.id !== 'screen') return
          window.middle = this.getImageData(this.canvas.width / 2, this.canvas.height / 2, 1, 1).data[0]
          if (window.delay === null && Math.abs(window.middle - window.before) > 20) window.delay = performance.now() - window.began
        } })(); 1
        """)
        _ = page.newColor()
        await web.finger("down", 0.25, 0.4); await settle(0.05); await web.finger("up", 0.25, 0.4)
        await settle(1.5)
        page.forget()
        for _ in 1...20 {
            _ = page.newColor()
            await web.run("window.delay = null; window.before = window.middle; window.began = performance.now(); 1")
            await web.finger("down", 0.25, 0.4); await settle(0.05); await web.finger("up", 0.25, 0.4)
            await eventually("the color", seconds: 6) { (await web.run("window.delay")) as? Double != nil }
            delays.append(await web.run("window.delay") as? Double ?? 9999)
            await settle(0.4)
        }
        print("From a finger on the page to the change on the page, in milliseconds: \(delays.map { Int($0) })")
        XCTAssertLessThan(delays.max()!, 2000)
        XCTAssertEqual(page.all("start").count, 20)
        XCTAssertEqual(page.all("start").first?[0] ?? 0, 0.25, accuracy: 0.03)

        page.forget()
        await web.finger("down", 0.5, 0.7)
        for step in 1...15 { await settle(0.016); await web.finger("move", 0.5, 0.7 - Double(step) * 0.02) }
        await web.finger("up", 0.5, 0.4)
        await eventually("a swipe", seconds: 10) { page.all("end").count >= 1 }
        XCTAssertEqual(page.all("start").count, 1); XCTAssertGreaterThan(page.all("move").count, 4)
        if let from = page.all("start").first, let to = page.all("end").first { XCTAssertEqual(from[1] - to[1], 0.3, accuracy: 0.03) }

        // Into the page's own field.
        await web.finger("down", 0.5, page.fieldPlace); await settle(0.05); await web.finger("up", 0.5, page.fieldPlace)
        await settle(1)
        await web.press("Keyboard")
        await web.run("document.execCommand('insertText', false, 'Say \"Hi\", 27 + x!'); 1")
        await eventually("typing", seconds: 10) { page.texts.last == "Say \"Hi\", 27 + x!" }
        XCTAssertEqual(page.texts.last, "Say \"Hi\", 27 + x!")
        await web.press("Close")

        page.forget()
        await web.press("Rotate")
        await eventually("turned", seconds: 10) { (await web.run("picture.turns % 2")) as? Int == 1 && (page.all("size").last.map { $0[0] > $0[1] } ?? false) }
        await settle(1.5)
        await web.picture("real-page-turned")
        // The page refuses a tap on an old picture. A person would see that, and wait.
        if await web.run("isBehind()") as? Bool == true {
            print("The picture was behind after turning.")
            await eventually("fresh", seconds: 10) { (await web.run("isBehind()")) as? Bool == false }
        }
        await web.finger("down", 0.3, 0.6); await settle(0.05); await web.finger("up", 0.3, 0.6)
        await eventually("a turned tap", seconds: 10) { page.all("end").count >= 1 }
        if page.all("start").isEmpty { print("Lost. Behind: \(await web.run("isBehind()") ?? ""), words: \(await web.words())"); await web.picture("real-page-lost-tap") }
        XCTAssertEqual(page.all("start").first?[0] ?? 0, 0.3, accuracy: 0.03)
        await web.press("Rotate")
        await eventually("upright", seconds: 10) { (await web.run("picture.turns")) as? Int == 0 }
        await settle(1)
        await web.press("Screenshot")
        await web.sees("Saved to your Mac’s Desktop.")
        XCTAssertEqual(try? FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".png") }.count, 1)
        XCTAssertEqual(page.all("hidden").count, 0)
        await web.press("Home")
        await eventually("home", seconds: 10) { page.all("hidden").count == 1 }
    }

    /// The simulator's Safari is the phone, with a real finger and a real keyboard on glass.
    private func asAPhone(_ id: String, _ hall: Hall, _ web: Browser) async {
        do {
            let scene = try await Scene()
            scene.port = 47_255
            scene.phones.turn(on: true)
            defer { scene.phones.turn(on: false) }
            let screen = try await hall.host.connect(to: id)
            defer { screen.close() }
            scene.phones.newCode()
            await simctl("openurl", id, scene.phones.code!.link)
            await eventually("Safari pairs", seconds: 30) { scene.phones.devices.count == 1 }
            XCTAssertEqual(scene.phones.devices.first?.name, (screen.surface?.width ?? 0) > 1500 ? "iPad" : "iPhone")
            await settle(4)
            func picture(_ name: String) {
                guard let folder = ProcessInfo.processInfo.environment["HALLKEEPER_PICTURES"], let image = Picture(screen)?.image() else { return }
                try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(name).png"))
            }
            picture("real-safari-list")
            /// Finds words on the glass, the way a person would.
            func find(_ words: String) async -> CGPoint? { await read().first { $0.0.contains(words) }?.1 }
            /// Away from the main thread, where the page's server works. Otherwise the page would call the Mac lost.
            func read() async -> [(String, CGPoint)] {
                await Task.detached { [picture = Picture(screen)] in
                    guard let image = picture?.image() else { return [] }
                    let request = VNRecognizeTextRequest()
                    request.recognitionLanguages = ["en-US"]
                    do { try VNImageRequestHandler(cgImage: image).perform([request]) } catch { print("Reading the glass failed: \(error)") }
                    return (request.results ?? []).map { ($0.topCandidates(1).first?.string ?? "", CGPoint(x: $0.boundingBox.midX, y: 1 - $0.boundingBox.midY)) }
                }.value
            }
            func touch(_ points: [CGPoint]) async {
                hall.send(.touch(.down, x: points[0].x, y: points[0].y), to: id, through: screen)
                for point in points.dropFirst() { await settle(0.016); hall.send(.touch(.moved, x: point.x, y: point.y), to: id, through: screen) }
                await settle(0.06)
                hall.send(.touch(.up, x: points.last!.x, y: points.last!.y), to: id, through: screen)
            }
            func tap(_ words: String) async {
                for _ in 1...20 { if await find(words) != nil { break }; await settle(0.5) }
                guard let place = await find(words) else { return XCTFail("No “\(words)” on the glass. There is: \(await read().map(\.0))") }
                await touch([place]); await settle(1.5)
            }
            func inputs(_ name: String) -> [SimulatorInput] { scene.host.screens[scene.id(name), default: []].flatMap(\.inputs) }

            // Open one of the running ones by its picture, and take it over.
            await tap("41 min left")
            await tap("Take Control"); picture("real-safari-question")
            await settle(0.5)
            guard let cancel = await find("Cancel") else { return XCTFail("No question") }
            await touch([CGPoint(x: 1 - cancel.x, y: cancel.y)])
            await eventually("taken over", seconds: 10) { scene.status("D") == .yours || scene.status("E") == .yours }
            let name = scene.status("D") == .yours ? "D" : "E"
            await settle(1.5)
            picture("real-safari-yours")
            // A swipe on the live screen arrives as one swipe, and Safari neither scrolls nor goes back.
            let middle = await find("Input received") ?? CGPoint(x: 0.5, y: 0.4)
            await touch((0...15).map { CGPoint(x: middle.x, y: middle.y + Double($0) * 0.01) })
            await eventually("a swipe", seconds: 10) { if case .touch(.up, _, _) = inputs(name).last { true } else { false } }
            let all = inputs(name)
            XCTAssertEqual(all.filter { if case .touch(.down, _, _) = $0 { true } else { false } }.count, 1)
            XCTAssertGreaterThan(all.count, 6)
            await tap("Home")
            await eventually("home", seconds: 10) { inputs(name).last == .home }
            await tap("Keyboard")
            await settle(1)
            picture("real-safari-typing")
            do { let place = await find("Type on the simulator"); XCTAssertNotNil(place, "the field stays above the keyboard") }
            do { let place = await find("Yours"); XCTAssertNotNil(place, "the whole screen stays in sight") }
            for usage in [UInt32(0x0B), 0x0C, 0x2A] { hall.send(.key(usage, down: true), to: id, through: screen); await settle(0.05); hall.send(.key(usage, down: false), to: id, through: screen); await settle(0.1) }
            await eventually("typing", seconds: 10) { inputs(name).suffix(2) == [.key(0x2A, down: true), .key(0x2A, down: false)] }
            XCTAssertTrue(inputs(name).contains(.key(0x0B, down: true)) && inputs(name).contains(.key(0x0C, down: true)), "\(inputs(name).suffix(8))")
            func sees(_ words: String, seconds: Double = 10) async {
                let began = Date()
                while await find(words) == nil { guard Date().timeIntervalSince(began) < seconds else { return XCTFail("No “\(words)” on the glass. There is: \(await read().map(\.0))") }; await settle(0.2) }
                print("“\(words)” on the glass after \(String(format: "%.1f", Date().timeIntervalSince(began))) s")
            }
            await tap("Close")

            // The Mac goes away and comes back. Nothing tapped meanwhile arrives.
            let before = inputs(name).count
            scene.phones.turn(on: false)
            await sees("reachable")
            picture("real-safari-lost")
            await touch([middle]); await settle(1)
            scene.phones.turn(on: true)
            await sees("Yours")
            await settle(1)
            XCTAssertEqual(inputs(name).count, before); XCTAssertEqual(scene.status(name), .yours)

            // 15 minutes, which start over with each input from the phone.
            scene.clock.pass(minutes: 14); await scene.hall.refresh()
            await tap("Home")
            await eventually("home") { inputs(name).count == before + 1 }
            scene.clock.pass(minutes: 14); await scene.hall.refresh()
            XCTAssertEqual(scene.status(name), .yours)
            scene.clock.pass(minutes: 1.1); await scene.hall.refresh()
            await eventually("15 minutes") { scene.status(name) == .free }
            await sees("Shut down")
            picture("real-safari-after-15")
            scene.phones.remove(scene.phones.devices[0].id)
            await settle(2)
            picture("real-safari-removed")
            do { let place = await find("Pair this device"); XCTAssertNotNil(place) }
        } catch { XCTFail("\(error)") }
    }

    /// Each check needs something only that input can cause, as seen by a page inside the simulator.
    /// A picture that changes proves nothing, because pictures change by themselves.
    private func proveInput(_ id: String, _ windows: LiveWindows, _ page: TouchPage, _ folder: URL, _ when: String) async throws {
        let model = try XCTUnwrap(windows.open[id]?.model), view = try XCTUnwrap(model.view)
        func at(_ x: Double, _ y: Double) -> CGPoint { let f = view.pictureFrame; return CGPoint(x: f.minX + f.width * x, y: f.minY + f.height * y) }
        func tap(_ x: Double, _ y: Double) async { mouse(.leftMouseDown, at: at(x, y), in: view); await settle(0.08); mouse(.leftMouseUp, at: at(x, y), in: view) }
        func happens(_ what: String, seconds: Double = 10, _ check: () -> Bool) async { await eventually("\(what) (\(when))", seconds: seconds, check) }

        page.forget()
        await simctl("openurl", id, page.address)
        await happens("the page opens", seconds: 60) { page.all("loaded").count == 1 }
        await settle(3)
        page.forget()

        // Two taps, each once and in its own place.
        await tap(0.25, 0.4); await settle(0.5); await tap(0.75, 0.6)
        await happens("two taps") { page.all("end").count >= 2 }
        let starts = page.all("start")
        XCTAssertEqual(starts.count, 2, when); XCTAssertEqual(page.all("move").count, 0, when)
        if starts.count == 2 {
            XCTAssertEqual(starts[0][0], 0.25, accuracy: 0.03, when); XCTAssertEqual(starts[1][0], 0.75, accuracy: 0.03, when)
            XCTAssertEqual(starts[1][1] - starts[0][1], 0.2, accuracy: 0.03, when)
        }

        // One swipe: one finger that moves all the way.
        page.forget()
        mouse(.leftMouseDown, at: at(0.5, 0.7), in: view)
        for step in 1...15 { await settle(0.02); mouse(.leftMouseDragged, at: at(0.5, 0.7 - Double(step) * 0.02), in: view) }
        mouse(.leftMouseUp, at: at(0.5, 0.4), in: view)
        await happens("a swipe") { page.all("end").count >= 1 }
        XCTAssertEqual(page.all("start").count, 1, when); XCTAssertGreaterThan(page.all("move").count, 4, when)
        if let from = page.all("start").first, let to = page.all("end").first { XCTAssertEqual(from[1] - to[1], 0.3, accuracy: 0.03, when) }

        // Keys, with Shift, into the page's own field.
        await tap(0.5, 0.22)
        await settle(1)
        for (code, flags) in [(UInt16(45), true), (31, false), (17, false), (14, false), (26, false)] {
            if flags { shift(true, in: view) }
            key(.keyDown, code, "x", in: view); await settle(0.05); key(.keyUp, code, "x", in: view)
            if flags { shift(false, in: view) }
            await settle(0.1)
        }
        await happens("typing") { page.texts.last == "Note7" }

        // Turned: the page gets wide, and a tap still lands where it was aimed.
        page.forget()
        model.rotate()
        await happens("turned") { model.quarterTurns % 2 == 1 && (page.all("size").last.map { $0[0] > $0[1] } ?? false) }
        await settle(1)
        await tap(0.3, 0.6)
        await happens("a turned tap") { page.all("end").count >= 1 }
        XCTAssertEqual(page.all("start").first?[0] ?? 0, 0.3, accuracy: 0.03, when)
        picture(windows.open[id]?.window, "real-turned")
        model.rotate()
        await happens("upright") { model.quarterTurns == 0 && (page.all("size").last.map { $0[0] < $0[1] } ?? false) }
        await settle(1)

        // A screenshot of a color the page only shows after this tap.
        let color = page.newColor()
        await tap(0.5, 0.6)
        await happens("a new color") { page.all("painted").count >= 1 }
        await settle(1)
        let old = Set(try FileManager.default.contentsOfDirectory(atPath: folder.path))
        model.screenshot()
        let saved = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".png") && !old.contains($0) }
        XCTAssertEqual(saved.count, 1, when)
        let image = try XCTUnwrap(NSBitmapImageRep(data: Data(contentsOf: folder.appendingPathComponent(try XCTUnwrap(saved.first)))))
        XCTAssertEqual(CGSize(width: image.pixelsWide, height: image.pixelsHigh), model.screen?.surface.map { CGSize(width: $0.width, height: $0.height) }, when)
        let middle = try XCTUnwrap(image.colorAt(x: image.pixelsWide / 2, y: image.pixelsHigh / 2))
        for (seen, wanted) in zip([middle.redComponent, middle.greenComponent, middle.blueComponent], color) { XCTAssertEqual(seen, wanted, accuracy: 0.03, when) }
        picture(windows.open[id]?.window, "real-input")

        // Home hides the page. Nothing else here does.
        XCTAssertEqual(page.all("hidden").count, 0, when)
        model.home()
        await happens("home") { page.all("hidden").count == 1 }
        picture(windows.open[id]?.window, "real-home")
        print("Every input arrived: \(when)")
    }

    private func shift(_ down: Bool, in view: NSView) {
        let event = NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: down ? .shift : [], timestamp: ProcessInfo.processInfo.systemUptime,
                                     windowNumber: view.window!.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 56)!
        view.flagsChanged(with: event)
    }

    private func simctl(_ arguments: String...) async {
        await withCheckedContinuation { done in
            DispatchQueue.global().async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
                process.arguments = ["simctl"] + arguments
                process.standardOutput = FileHandle.nullDevice
                try? process.run(); process.waitUntilExit()
                done.resume()
            }
        }
    }
}

/// A page on this Mac that says what reaches it: touches with their place, typed text, its size, and when it is hidden.
@MainActor private final class TouchPage {
    private let listener: NWListener
    private var events: [(kind: String, rest: String)] = []
    private var color = [1.0, 1.0, 1.0]
    /// Where the field is, as a part of the whole screen.
    let fieldPlace = 0.22
    var address: String { "http://127.0.0.1:\(listener.port!.rawValue)/?\(UUID().uuidString)" }

    init() async throws {
        let options = NWParameters.tcp
        options.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: options)
        listener.newConnectionHandler = { [weak self] connection in MainActor.assumeIsolated { self?.answer(connection) } }
        listener.start(queue: .main)
        await eventually("the page is ready") { listener.state == .ready }
    }
    deinit { listener.cancel() }

    func forget() { events = [] }
    func all(_ kind: String) -> [[Double]] { events.filter { $0.kind == kind }.map { $0.rest.split(separator: " ").compactMap { Double($0) } } }
    var texts: [String] { events.filter { $0.kind == "text" }.map(\.rest) }
    func newColor() -> [Double] {
        // A gray, because it looks the same in every color profile. Never the white the page starts with, or the last one.
        color = Array(repeating: [0.2, 0.4, 0.6, 0.8].filter { $0 != color[0] }.randomElement()!, count: 3)
        return color
    }

    private func answer(_ connection: NWConnection) {
        connection.start(queue: .main)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, _, _ in
            MainActor.assumeIsolated {
                let path = String(decoding: data ?? Data(), as: UTF8.self).split(separator: " ").dropFirst().first.map(String.init) ?? ""
                var body = Self.html
                if path.hasPrefix("/e/") {
                    let words = (path.dropFirst(3).removingPercentEncoding ?? "").split(separator: " ", maxSplits: 1).map(String.init)
                    self.events.append((words.first ?? "", words.count > 1 ? words[1] : ""))
                    body = "rgb(" + self.color.map { "\(Int($0 * 255))" }.joined(separator: ",") + ")"
                }
                let head = "HTTP/1.1 200 OK\r\nContent-Type: text/html\r\nCache-Control: no-store\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n"
                connection.send(content: Data((head + body).utf8), isComplete: true, completion: .contentProcessed { _ in connection.cancel() })
            }
        }
    }

    /// Places are parts of the whole screen, apart from a bar at the top that Safari keeps.
    private static let html = """
    <!doctype html><meta name=viewport content="width=device-width,initial-scale=1,viewport-fit=cover,user-scalable=no"><title>Input</title>
    <style>html,body{margin:0;height:100%;background:#fff;touch-action:none;overscroll-behavior:none}input{position:fixed;top:10%;left:5%;width:90%;height:12%;font-size:20px;box-sizing:border-box}</style>
    <input id=t autocorrect=off autocapitalize=off spellcheck=false><script>
    let line = Promise.resolve()
    const say = m => line = line.then(() => fetch('/e/' + encodeURIComponent(m))).then(r => r.text()).catch(() => '')
    const place = e => { const c = e.changedTouches[0], wide = innerWidth > innerHeight, a = Math.max(screen.width, screen.height), b = Math.min(screen.width, screen.height)
      return (c.clientX / innerWidth).toFixed(3) + ' ' + (c.clientY / (wide ? b : a)).toFixed(3) }
    addEventListener('orientationchange', () => document.activeElement.blur()) // Its keyboard would cover the page.
    addEventListener('touchstart', e => say('start ' + place(e)))
    addEventListener('touchmove', e => say('move ' + place(e)))
    addEventListener('touchend', e => say('end ' + place(e)).then(c => { document.documentElement.style.background = document.body.style.background = c; requestAnimationFrame(() => say('painted')) }))
    t.oninput = () => say('text ' + t.value)
    addEventListener('resize', () => say('size ' + innerWidth + ' ' + innerHeight))
    document.onvisibilitychange = () => { if (document.hidden) navigator.sendBeacon('/e/hidden') }
    say('loaded')
    </script>
    """
}
