import AppKit
import Network
import XCTest
@testable import HallkeeperCore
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
