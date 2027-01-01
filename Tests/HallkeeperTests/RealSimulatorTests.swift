import AppKit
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
    /// It starts that one, uses Apple's Settings, Safari and Search, and shuts it down. It never touches another.
    func testRealSimulator() async throws {
        guard let id = ProcessInfo.processInfo.environment["HALLKEEPER_SIMULATOR"] else {
            throw XCTSkip("Set HALLKEEPER_SIMULATOR to a simulator's ID to run this.")
        }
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

        // Start, and the picture.
        try hall.add(id)
        let windows = LiveWindows(hall: hall, screenshotFolder: folder)
        windows.show(id, start: true)
        await eventually("running", seconds: 120) { hall.row(id).isRunning && !hall.row(id).isBusy }
        XCTAssertEqual(hall.status(of: id), .yours)
        await eventually("picture") { windows.open[id]?.model.hasPicture == true }
        let model = try XCTUnwrap(windows.open[id]?.model), window = try XCTUnwrap(windows.open[id]?.window)
        let view = try XCTUnwrap(model.view)
        func seen() -> Data? { model.screen?.uprightImage(maxHeight: 400).flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) } }
        func at(_ x: Double, _ y: Double) -> CGPoint { let f = view.pictureFrame; return CGPoint(x: f.minX + f.width * x, y: f.minY + f.height * y) }
        func changes(_ what: String, _ work: () async throws -> Void) async rethrows {
            let before = seen()
            try await work()
            await eventually(what, seconds: 15) { seen() != before }
            await settle(2)
            picture(window, "real-\(what)")
        }

        await changes("app") { await simctl("launch", id, "com.apple.Preferences"); await settle(6) }
        await changes("swipe") {
            mouse(.leftMouseDown, at: at(0.5, 0.75), in: view)
            for step in 1...15 { mouse(.leftMouseDragged, at: at(0.5, 0.75 - Double(step) * 0.03), in: view); await settle(0.02) }
            mouse(.leftMouseUp, at: at(0.5, 0.3), in: view)
        }
        await changes("tap") { mouse(.leftMouseDown, at: at(0.4, 0.5), in: view); await settle(0.08); mouse(.leftMouseUp, at: at(0.4, 0.5), in: view) }
        await changes("safari") { await simctl("launch", id, "com.apple.mobilesafari"); await settle(5) }
        model.rotate()
        await eventually("turned", seconds: 10) { model.quarterTurns % 2 == 1 }
        await settle(1)
        picture(window, "real-turned")
        model.rotate()
        await eventually("upright", seconds: 10) { model.quarterTurns == 0 }
        await changes("home") { model.home() }
        await changes("search") {
            mouse(.leftMouseDown, at: at(0.5, 0.3), in: view)
            for step in 1...10 { mouse(.leftMouseDragged, at: at(0.5, 0.3 + Double(step) * 0.03), in: view); await settle(0.02) }
            mouse(.leftMouseUp, at: at(0.5, 0.6), in: view)
            await settle(4)
        }
        await changes("typed") { for (code, letter) in [(UInt16(45), "n"), (31, "o"), (17, "t"), (14, "e")] { key(.keyDown, code, letter, in: view); await settle(0.05); key(.keyUp, code, letter, in: view); await settle(0.1) } }
        model.screenshot()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".png") }.count, 1)
        window.close()
        await settle(0.5)
        XCTAssertEqual(hall.status(of: id), .yours, "closing the window keeps it")

        // Another app's view of it: running, not on its list. It can be watched, and nothing else.
        await other.refresh()
        XCTAssertEqual(other.status(of: id), .outside)
        let watching = LiveWindows(hall: other, screenshotFolder: folder)
        let began = Date()
        watching.show(id)
        await eventually("watched picture", seconds: 1) { watching.open[id]?.model.hasPicture == true }
        print("Picture after \(Date().timeIntervalSince(began)) seconds")
        await settle(1)
        let watched = try XCTUnwrap(watching.open[id]?.model)
        picture(watching.open[id]?.window, "real-outside")
        let input = try XCTUnwrap(watched.screen)
        XCTAssertFalse(other.send(.home, to: id, through: input))
        watching.open[id]?.window.close()

        await hall.done(with: id)
        XCTAssertEqual(hall.status(of: id), .free)
        XCTAssertEqual(hall.simulator(id)?.state, .shutDown)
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
