import AppKit
import XCTest
@testable import HallkeeperCore
@testable import HallkeeperPhone
@testable import HallkeeperSimulators
@testable import HallkeeperUI

/// Needs HALLKEEPER_SIMULATOR, which is the phone here: its own Safari shows screens that never stop changing. The
/// age of the picture is read from that simulator's glass, so nothing the page believes about itself counts.
@MainActor final class RealDelayTests: XCTestCase {
    func testThePictureOnTheGlassStaysFresh() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let id = environment["HALLKEEPER_SIMULATOR"] else { throw XCTSkip("Set HALLKEEPER_SIMULATOR to a simulator's ID to run this.") }
        let minutes = Double(environment["HALLKEEPER_MINUTES"] ?? "") ?? 1
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("hallkeeper-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let hall = try Hall(host: XcodeHost(only: [id]), clock: MacClock(), processes: MacProcesses(), storage: Storage(folder: folder))
        await hall.refresh()
        guard hall.simulator(id)?.state == .shutDown else { return XCTFail("It must be on this Mac and shut down. It may be someone else's.") }
        try hall.add(id)
        try await hall.start(id)
        for list in environment["HALLKEEPER_ONLY"].map({ [$0 == "list"] }) ?? [false, true] {
            let scene = try await Scene("""
            {"simulators": [{"name": "A", "state": "running", "moves": true}, {"name": "B", "state": "running", "moves": true},
              {"name": "D", "state": "running", "moves": true}, {"name": "E", "state": "running", "moves": true}]}
            """)
            scene.phones.turn(on: true)
            scene.phones.newCode()
            await simctl("openurl", id, scene.phones.code!.link)
            await eventually("Safari pairs", seconds: 60) { scene.phones.devices.count == 1 }
            let glass = try await hall.host.connect(to: id)
            await settle(4)
            if !list {
                // The first card.
                for phase in [SimulatorInput.Phase.down, .up] { hall.send(.touch(phase, x: 0.25, y: 0.3), to: id, through: glass); await settle(0.1) }
                await settle(2)
            }
            // A slow phone: everything that loads and draws the page runs only a quarter of the time.
            let slow = environment["HALLKEEPER_SLOW"] == nil ? [] : parts(id).map { pid_t($0.pid) }
            let slowing = Task.detached(priority: .high) {
                while !Task.isCancelled, !slow.isEmpty {
                    for one in slow { kill(one, SIGSTOP) }
                    usleep(75_000)
                    for one in slow { kill(one, SIGCONT) }
                    usleep(25_000)
                }
            }
            let name = list ? "the list" : "one simulator"
            await watch(id, glass, name, cards: list ? 4 : 1, seconds: minutes * 60)
            if let pictures = environment["HALLKEEPER_PICTURES"], let image = Picture(glass)?.image() {
                try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: pictures).appendingPathComponent("moving-\(list ? "list" : "one").png"))
            }
            slowing.cancel(); await slowing.value
            glass.close()
            scene.phones.turn(on: false)
        }
        await hall.done(with: id)
        XCTAssertEqual(hall.simulator(id)?.state, .shutDown)
    }

    private func watch(_ id: String, _ glass: ScreenConnection, _ name: String, cards: Int, seconds: Double) async {
        let began = Date()
        var uses: [Int] = []
        var ages: [Int] = [], most = 0, unread = 0, part: [Int] = []
        // If this Mac itself stops for a moment, such as under someone else's work, that isn't the page's doing. Say so.
        var stall = 0, beat = MovingPicture.time()
        let beating = Task { while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(20)); let now = MovingPicture.time(); stall = max(stall, now - beat); beat = now } }
        defer { beating.cancel() }
        while Date().timeIntervalSince(began) < seconds {
            let now = MovingPicture.time()
            let found = await Task.detached { [picture = Picture(glass)] in picture?.image().map(Self.times) ?? [] }.value
            if found.isEmpty { unread += 1 }
            most = max(most, found.count)
            let old = found.map { (now - $0 + 0x100000) & 0xFFFFF }.max()
            if let old { ages.append(old); part.append(old) }
            if part.count == 40 || part.count > 0 && Date().timeIntervalSince(began) >= seconds - 0.3 {
                uses.append(await Task.detached { [self] in parts(id).map(\.size).reduce(0, +) / 1024 }.value)
                print("\(name), after \(Int(Date().timeIntervalSince(began))) s: oldest picture on the glass \(part.max()!) ms, usually \(part.sorted()[part.count / 2]) ms. Safari uses \(uses.last!) MB. This Mac paused up to \(stall) ms"); part = []; stall = 0
            }
            await settle(0.25)
        }
        // A slow moment climbs from look to look. A single jump would be a misread.
        for (index, age) in ages.enumerated() where age > 1000 && (index == 0 || ages[index - 1] <= 1000) { print("\(name), a slow moment: \(ages[max(0, index - 4)..<min(ages.count, index + 8)].map { $0 }) ms") }
        print("\(name): oldest \(ages.max() ?? -1) ms, usually \(ages.sorted().dropFirst(ages.count / 2).first ?? -1) ms, looked \(ages.count) times, couldn't read \(unread)")
        XCTAssertGreaterThan(ages.count, unread * 9, "\(name) can be read"); XCTAssertGreaterThanOrEqual(most, min(cards, 2), name)
        XCTAssertLessThan(ages.max() ?? .max, 2000, name)
        let third = uses.count / 3
        if third > 1 { XCTAssertLessThan(uses.suffix(third).reduce(0, +), uses.prefix(third).reduce(0, +) * 5 / 4, "memory grows, \(name): \(uses)") }
    }

    /// When each picture on the glass was made.
    nonisolated private static func times(_ image: CGImage) -> [Int] {
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        guard let context = CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return [] }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        func color(_ x: Int, _ y: Int) -> (Int, Int, Int) { let at = (y * width + x) * 4; return (Int(pixels[at]), Int(pixels[at + 1]), Int(pixels[at + 2])) }
        func isPink(_ c: (Int, Int, Int)) -> Bool { c.0 > 170 && c.1 < 110 && c.2 > 170 }
        func isGreen(_ c: (Int, Int, Int)) -> Bool { c.1 > 170 && c.0 < 130 && c.2 < 130 }
        var found: [(x: Int, y: Int, time: Int)] = []
        for x in stride(from: 4, to: width, by: max(width / 90, 1)) {
            var y = 0
            while y < height {
                guard isPink(color(x, y)) else { y += 4; continue }
                let top = y
                while y < height, isPink(color(x, y)) { y += 1 }
                let one = Double(y - top)
                // The next green after about 36 more.
                var green = y + Int(one * 31)
                while green < height, green < y + Int(one * 43) + 40, !isGreen(color(x, green)) { green += 1 }
                guard one >= 6, green < height, isGreen(color(x, green)) else { continue }
                let stripe = Double(green - y) / 36
                let bits = (0..<36).map { index -> Int in let c = color(x, y + Int((Double(index) + 0.5) * stripe)); return c.0 + c.1 + c.2 > 384 ? 1 : 0 }
                let gray = bits[..<20].reduce(0) { $0 << 1 | $1 }, check = bits[20...].reduce(0) { $0 << 1 | $1 }
                y = green
                guard MovingPicture.check(gray) == check else { continue }
                var time = gray, shift = gray >> 1
                while shift > 0 { time ^= shift; shift >>= 1 }
                if !found.contains(where: { abs($0.y - top) < 40 && abs($0.x - x) < width / 6 }) { found.append((x, top, time)) }
            }
        }
        return found.map(\.time)
    }

    /// All parts of that simulator's Safari, with their memory in KB.
    nonisolated private func parts(_ id: String) -> [(pid: Int, size: Int)] {
        let all = run("/bin/ps", ["-axwwo", "pid=,ppid=,rss=,command="]).split(separator: "\n").map { $0.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true) }.filter { $0.count == 4 }
        let parent = all.first { $0[3].hasPrefix("launchd_sim") && $0[3].contains(id) }?[0]
        return all.filter { $0[1] == parent && $0[3].contains("WebKit") }.compactMap { line in Int(line[0]).flatMap { pid in Int(line[2]).map { (pid, $0) } } }
    }
    nonisolated private func run(_ tool: String, _ arguments: [String]) -> String {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: tool); process.arguments = arguments; process.standardOutput = pipe
        guard (try? process.run()) != nil else { return "" }
        return String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    }

    private func simctl(_ arguments: String...) async {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun"); process.arguments = ["simctl"] + arguments
        process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
        await withCheckedContinuation { done in
            process.terminationHandler = { _ in done.resume() }
            do { try process.run() } catch { process.terminationHandler = nil; done.resume() }
        }
    }
}
