import XCTest
@testable import HallkeeperCore
@testable import HallkeeperPhone
@testable import HallkeeperUI

/// A device that talks to the phone page without a browser, so it can also break the rules.
struct Device: Sendable {
    let port: UInt16
    var address = "127.0.0.1", secret: String?

    struct Reply { var status: Int, head: String, body: Data
        var json: [String: Any] { (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:] }
        var problem: String? { json["problem"] as? String }
        var cookie: String? { head.components(separatedBy: "hallkeeper=").dropFirst().first?.components(separatedBy: ";").first }
    }

    /// Nil when nobody answers.
    func raw(_ text: String) async -> Reply? {
        await withCheckedContinuation { done in
            Thread.detachNewThread { done.resume(returning: rawNow(text)) }
        }
    }
    private func rawNow(_ text: String) -> Reply? {
        let one = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(one) }
        var place = sockaddr_in(), patience = timeval(tv_sec: 5, tv_usec: 0)
        place.sin_family = sa_family_t(AF_INET); place.sin_port = port.bigEndian
        inet_pton(AF_INET, address, &place.sin_addr)
        setsockopt(one, SOL_SOCKET, SO_RCVTIMEO, &patience, socklen_t(MemoryLayout<timeval>.size))
        let isOpen = withUnsafePointer(to: &place) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(one, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0 } }
        guard isOpen, text.withCString({ Darwin.send(one, $0, strlen($0), 0) }) > 0 else { return nil }
        var all = Data(), bytes = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = recv(one, &bytes, bytes.count, 0)
            if count <= 0 { return nil }
            all.append(contentsOf: bytes[0..<count])
            guard let end = all.range(of: Data("\r\n\r\n".utf8)) else { continue }
            let head = String(decoding: all[..<end.lowerBound], as: UTF8.self), body = Data(all[end.upperBound...])
            let length = head.components(separatedBy: "Content-Length: ").dropFirst().first.flatMap { Int($0.prefix { $0.isNumber }) } ?? 0
            if body.count >= length { return Reply(status: Int(head.split(separator: " ")[1]) ?? 0, head: head, body: body) }
        }
    }
    func get(_ path: String, host: String? = nil) async -> Reply? { await raw("GET \(path) HTTP/1.1\r\nHost: \(host ?? "\(address):\(port)")\r\n\r\n") }
    func ask(_ what: String, _ body: [String: Any] = [:], change: [String: String?] = [:]) async -> Reply? {
        let data = String(decoding: try! JSONSerialization.data(withJSONObject: body), as: UTF8.self)
        var headers: [String: String?] = ["Host": "\(address):\(port)", "Origin": "http://\(address):\(port)", "Content-Type": "application/json",
                                          "Sec-Fetch-Site": "same-origin", "Content-Length": "\(data.utf8.count)", "Cookie": secret.map { "hallkeeper=\($0)" }]
        headers.merge(change) { $1 }
        return await raw("POST /hallkeeper/\(what) HTTP/1.1\r\n" + headers.compactMap { name, value in value.map { "\(name): \($0)\r\n" } }.joined() + "\r\n" + data)
    }
    /// Something that changes a simulator, as the page sends it: with a fresh look at the Mac.
    func act(_ what: String, _ body: [String: Any]) async -> Reply? {
        let beat = await ask("state")?.json["beat"] ?? 0
        return await ask(what, body.merging(["beat": beat]) { mine, _ in mine })
    }
}

@MainActor final class PhoneTests: XCTestCase {
    private var scene: Scene!
    private var phones: Phones { scene.phones }

    private func open(_ json: String = Scene.standard) async throws -> Device {
        scene = try await Scene(json)
        phones.turn(on: true)
        return Device(port: try port())
    }
    private func port() throws -> UInt16 { try XCTUnwrap(phones.address.flatMap { UInt16($0.components(separatedBy: ":").last!) }) }
    private func code() -> String { phones.newCode(); return phones.code!.link.components(separatedBy: "#").last! }
    private func paired(_ json: String = Scene.standard) async throws -> Device {
        var device = try await open(json)
        device.secret = await device.ask("pair", ["code": code(), "kind": "iPhone"])?.cookie
        XCTAssertNotNil(device.secret)
        return device
    }
    override func tearDown() async throws { scene?.phones.turn(on: false); scene = nil }
    private func inputs(_ name: String) -> [SimulatorInput] { scene.host.screens[scene.id(name), default: []].flatMap(\.inputs) }

    // MARK: Where the page is

    func testOnlyTailscalesOwnAddressCounts() {
        typealias A = Tailscale.Address
        let home = A(interface: "en0", text: "192.168.1.20"), loop = A(interface: "lo0", text: "127.0.0.1")
        XCTAssertNil(Tailscale.pick([home, loop]))
        XCTAssertNil(Tailscale.pick([home, A(interface: "utun4", text: "100.96.0.7")]), "another private network")
        XCTAssertNil(Tailscale.pick([A(interface: "en0", text: "100.96.0.7"), A(interface: "en0", text: "fd7a:115c:a1e0::1")]), "a provider's own network")
        XCTAssertEqual(Tailscale.pick([home, A(interface: "utun2", text: "100.96.0.7"), A(interface: "utun4", text: "100.101.2.3"), A(interface: "utun4", text: "fd7a:115c:a1e0::1")]),
                       .on(address: "100.101.2.3", interface: "utun4"))
        for (address, isIt) in [("100.63.1.1", false), ("100.64.0.1", true), ("100.127.9.9", true), ("100.128.0.1", false), ("10.0.0.1", false)] {
            XCTAssertEqual(Tailscale.isTailscale(address), isIt, address)
        }
    }

    func testThePageIsOnlyThereWhenItShouldBe() async throws {
        scene = try await Scene()
        XCTAssertFalse(phones.isOn, "off until Raafay turns it on")
        XCTAssertNil(phones.address)
        phones.newCode()
        XCTAssertNil(phones.code, "no code without a page")
        phones.turn(on: true)
        let here = Device(port: try port())
        let first = await here.get("/")
        XCTAssertEqual(first?.status, 200)
        // Every other address this Mac has.
        for address in Host.current().addresses where address.contains(".") && address != "127.0.0.1" {
            let other = await Device(port: here.port, address: address).get("/")
            XCTAssertNil(other, address)
        }
        phones.newCode()
        scene.tailscale = .off
        phones.refresh()
        XCTAssertNil(phones.address); XCTAssertNil(phones.code); XCTAssertEqual(phones.network, .off)
        let gone = await here.get("/")
        XCTAssertNil(gone)
        scene.tailscale = .on(address: "127.0.0.1", interface: "lo0")
        phones.refresh()
        let back = await Device(port: try port()).get("/")
        XCTAssertEqual(back?.status, 200)
        // The right address on the wrong way in, as a device on the home network could try.
        phones.turn(on: false)
        scene.tailscale = .on(address: "127.0.0.1", interface: "en0")
        phones.turn(on: true)
        if let port = try? port() { let wrong = await Device(port: port).get("/"); XCTAssertNil(wrong) }
    }

    func testAPortInUse() async throws {
        let first = try await open()
        let second = Phones(hall: scene.hall, folder: scene.folder, screenshotFolder: scene.folder, port: first.port) { .on(address: "127.0.0.1", interface: "lo0") }
        XCTAssertEqual(second.problem, "Another app uses port \(first.port), so the phone page can’t open.")
        XCTAssertNil(second.address)
    }

    // MARK: Who gets in

    func testACodeWorksOnceAndForFiveMinutes() async throws {
        var device = try await open()
        let code = code()
        XCTAssertGreaterThanOrEqual(code.count, 22, "128 bits")
        let reply = await device.ask("pair", ["code": code, "kind": "iPhone"])
        device.secret = reply?.cookie
        XCTAssertEqual(reply?.status, 200)
        XCTAssertGreaterThanOrEqual(device.secret?.count ?? 0, 43, "256 bits")
        for part in ["HttpOnly", "SameSite=Strict", "Path=/hallkeeper/;"] { XCTAssertTrue(reply?.head.contains(part) == true, part) }
        XCTAssertNil(phones.code)
        let state = await device.ask("state")
        XCTAssertEqual(state?.status, 200)
        let again = await device.ask("pair", ["code": code, "kind": "iPhone"])
        XCTAssertEqual(again?.status, 403)

        let old = self.code()
        scene.clock.pass(minutes: 5)
        let late = await device.ask("pair", ["code": old, "kind": "iPhone"])
        XCTAssertEqual(late?.status, 403)
        phones.refresh()
        XCTAssertNil(phones.code)
        let replaced = self.code(), new = self.code()
        let older = await device.ask("pair", ["code": replaced, "kind": "iPad"]), newer = await device.ask("pair", ["code": new, "kind": "<b>"])
        XCTAssertEqual(older?.status, 403); XCTAssertEqual(newer?.status, 200)
        XCTAssertEqual(phones.devices.map(\.name), ["iPhone", "Device"], "a name it can't choose")
        XCTAssertEqual(scene.hall.record.map(\.text).filter { $0.contains("paired") }, ["You paired iPhone.", "You paired Device."])

        // Only a hash is kept, in a file only Raafay can read.
        let file = scene.folder.appendingPathComponent("phones.json"), saved = try String(contentsOf: file, encoding: .utf8)
        XCTAssertFalse(saved.contains(try XCTUnwrap(device.secret)))
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int, 0o600)
        // Opening the app again keeps the page on and the device paired.
        phones.turn(on: false); phones.turn(on: true)
        let reopened = scene.openPhones()
        XCTAssertTrue(reopened.isOn)
        XCTAssertNotNil(reopened.device(with: device.secret!, from: "x"))
        reopened.turn(on: false)
    }

    func testWrongTriesAreBlocked() async throws {
        let device = try await open()
        for _ in 1...10 { let wrong = await device.ask("pair", ["code": "wrong", "kind": "iPhone"]); XCTAssertEqual(wrong?.status, 403) }
        let code = code()
        let blocked = await device.ask("pair", ["code": code, "kind": "iPhone"])
        XCTAssertEqual(blocked?.status, 429)
        XCTAssertNotNil(phones.code, "somebody else's wrong tries don't use up the code")
        scene.clock.pass(minutes: 5)
        let later = await device.ask("pair", ["code": self.code(), "kind": "iPhone"])
        XCTAssertEqual(later?.status, 200)
    }

    func testStrangersLearnNothing() async throws {
        let device = try await open()
        for secret in [nil, "", "wrong"] as [String?] {
            var stranger = device; stranger.secret = secret
            for what in ["state", "frame", "input", "start", "done", "take", "screenshot", "front", "nothing"] {
                let reply = await stranger.ask(what, ["id": scene.id("A"), "beat": 1])
                XCTAssertEqual(reply?.status, 401, what); XCTAssertEqual(reply?.body.count, 0, what)
            }
        }
        // What they can read: the page's own files, which name nothing on this Mac.
        for path in ["/", "/page.js", "/page.css"] {
            let reply = await device.get(path)
            XCTAssertEqual(reply?.status, 200)
            for rule in ["default-src 'none'", "frame-ancestors 'none'", "nosniff", "no-referrer", "no-store"] { XCTAssertTrue(reply?.head.contains(rule) == true, rule) }
            let text = String(decoding: reply?.body ?? Data(), as: UTF8.self)
            for word in ["https://", "http://", "Example", "sample-"] { XCTAssertFalse(text.contains(word), "\(word) in \(path)") }
        }
        for path in ["/phones.json", "/../phones.json", "/hallkeeper/state", "/%2e%2e/", "//"] { let reply = await device.get(path); XCTAssertEqual(reply?.status, 404, path) }
    }

    func testOtherPagesCantUseAPairedPhone() async throws {
        let device = try await paired(), id = scene.id("A")
        let beat = await device.ask("state")?.json["beat"] ?? 0
        let tries: [(String, [String: String?], Int)] = [
            ("another site's name for this Mac", ["Host": "evil.example:\(device.port)"], 421), ("no name", ["Host": nil], 421),
            ("another site", ["Origin": "https://evil.example"], 403), ("another port on this Mac", ["Origin": "http://127.0.0.1:8080"], 403),
            ("no origin", ["Origin": nil], 403), ("a hidden origin", ["Origin": "null"], 403),
            ("a plain form", ["Content-Type": "text/plain"], 403), ("another tab", ["Sec-Fetch-Site": "same-site"], 403),
        ]
        for (who, change, status) in tries {
            let reply = await device.ask("start", ["id": id, "beat": beat], change: change)
            XCTAssertEqual(reply?.status, status, who)
        }
        XCTAssertEqual(scene.status("A"), .free)
        let right = await device.ask("start", ["id": id, "beat": beat])
        XCTAssertEqual(right?.status, 200)
        XCTAssertEqual(scene.status("A"), .yours)
    }

    func testBrokenRequestsAreHungUpOn() async throws {
        let device = try await open(), host = "Host: 127.0.0.1:\(device.port)\r\n"
        for text in ["nonsense\r\n\r\n", "GET / HTTP/1.0\r\n\(host)\r\n", "GET / HTTP/1.1\r\n\(host)\(host)\r\n",
                     "POST /hallkeeper/state HTTP/1.1\r\n\(host)Transfer-Encoding: chunked\r\n\r\n0\r\n\r\n", "POST / HTTP/1.1\r\n\(host)Content-Length: 99999999\r\n\r\n",
                     "POST / HTTP/1.1\r\n\(host)Content-Length: -1\r\n\r\n", "GET / HTTP/1.1\r\n\(host)X: \(String(repeating: "x", count: 20_000))\r\n\r\n"] {
            let reply = await device.raw(text)
            XCTAssertNil(reply, String(text.prefix(60)))
        }
        let still = await device.get("/")
        XCTAssertEqual(still?.status, 200)
    }

    func testRemovingADeviceCutsItOffAtOnce() async throws {
        let device = try await paired(), id = scene.id("A")
        _ = await device.act("start", ["id": id])
        _ = await device.act("input", ["id": id, "events": [["kind": "down", "x": 0.5, "y": 0.5, "turns": 0, "at": 0]]])
        await eventually("finger down") { inputs("A").count == 1 }
        let first = await device.ask("frame", ["id": id, "width": 200])
        XCTAssertEqual(first?.status, 200); XCTAssertEqual(first?.body.prefix(2), Data([0xFF, 0xD8]))
        let number = Int(first?.head.components(separatedBy: "X-Picture: ").last?.prefix { $0.isNumber } ?? "") ?? 0
        // It is waiting for the next picture when it is removed.
        let waiting = Task { await device.ask("frame", ["id": id, "width": 200, "after": number, "wait": true]) }
        await settle(0.2)
        let began = Date()
        phones.remove(phones.devices[0].id)
        let cut = await waiting.value
        XCTAssertEqual(cut?.status, 401); XCTAssertLessThan(Date().timeIntervalSince(began), 0.3)
        for what in ["state", "frame", "input", "done"] { let reply = await device.ask(what, ["id": id, "beat": 1]); XCTAssertEqual(reply?.status, 401, what) }
        XCTAssertEqual(inputs("A").last, .touch(.up, x: 0.5, y: 0.5), "its finger is lifted")
        XCTAssertEqual(scene.status("A"), .yours, "what it controlled stays Raafay's")
        XCTAssertEqual(scene.hall.record.last?.text, "You removed iPhone.")
    }

    func testRemovingADeviceStopsWhatItWasTyping() async throws {
        let device = try await paired(), id = scene.id("A")
        _ = await device.act("start", ["id": id])
        _ = await device.act("input", ["id": id, "events": [["kind": "text", "text": String(repeating: "a", count: 200), "at": 0]]])
        await eventually("typing") { inputs("A").count > 10 }
        phones.remove(phones.devices[0].id)
        await settle(0.05)
        let count = inputs("A").count
        await settle(0.5)
        XCTAssertEqual(inputs("A").count, count); XCTAssertLessThan(count, 100)
        XCTAssertEqual(inputs("A").last, .key(0x04, down: false), "no key stays down")
    }

    // MARK: What a paired device can do

    func testTheSameRulesAsOnTheMac() async throws {
        let device = try await paired()
        func id(_ name: String) -> String { scene.id(name) }
        let state = await device.ask("state")?.json, rows = state?["rows"] as? [[String: Any]] ?? []
        XCTAssertEqual(rows.compactMap { $0["name"] as? String }, scene.hall.rows.map(\.name))
        XCTAssertEqual(rows.compactMap { $0["status"] as? String }, ["free", "free", "ci", "inUse", "inUse", "inUse", "outside"])
        XCTAssertEqual(rows[3]["detail"] as? String, "QA, Example · 012 · 41 min left")
        XCTAssertEqual((state?["building"] as? [[String: Any]])?.first?["detail"] as? String, "Builder, Example · 013 · 20 min left")
        let waiting = state?["waiting"] as? [[String: Any]] ?? []
        XCTAssertEqual(waiting.compactMap { $0["detail"] as? String }, ["Needs B", "Needs no simulator"])

        // Watching is harmless, and CI's can't be started or taken.
        let tap: [[String: Any]] = [["kind": "down", "x": 0.5, "y": 0.5, "at": 0], ["kind": "up", "x": 0.5, "y": 0.5, "at": 50], ["kind": "home", "at": 60], ["kind": "text", "text": "a", "at": 70]]
        for name in ["D", "F", "X"] {
            let frame = await device.ask("frame", ["id": id(name), "width": 200]); XCTAssertEqual(frame?.status, 200, name)
            for (what, body) in [("input", ["id": id(name), "events": tap]), ("screenshot", ["id": id(name)]), ("start", ["id": id(name)])] as [(String, [String: Any])] {
                let reply = await device.act(what, body); XCTAssertEqual(reply?.status, 409, "\(what) \(name)")
            }
            _ = await device.act("done", ["id": id(name)])
            XCTAssertEqual(inputs(name), [], name)
        }
        let ci = await device.act("start", ["id": id("C")]), taken = await device.act("take", ["id": id("F"), "turn": "ci"])
        XCTAssertEqual(ci?.problem, "C is kept for CI, so you can’t start it."); XCTAssertEqual(taken?.status, 409)
        XCTAssertEqual(scene.hall.state.turns.count, 3)

        // Taking over ends the turn that was asked about, and no other.
        let wrong = await device.act("take", ["id": id("D"), "turn": "an older turn"])
        XCTAssertEqual(wrong?.problem, "That turn has already ended, so nothing was changed.")
        XCTAssertEqual(scene.hall.state.turns.count, 3)
        let question = rows[3]["question"] as? [String: Any]
        XCTAssertEqual(question?["message"] as? String, scene.hall.takeOverQuestion(for: id("D"))?.message)
        let right = await device.act("take", ["id": id("D"), "turn": question?["turn"] as? String ?? ""])
        XCTAssertEqual(right?.status, 200)
        XCTAssertEqual(scene.status("D"), .yours)
        try await eventually("E is off") { try await scene.state("E") == .shutDown }

        // The line.
        let moved = await device.act("front", ["id": waiting[1]["id"] as? String ?? ""])
        XCTAssertEqual(moved?.status, 200)
        XCTAssertEqual(scene.hall.state.waiting.map(\.agent.role), [.builder, .qa])

        let shot = await device.act("screenshot", ["id": id("D")])
        XCTAssertEqual(shot?.status, 200)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: scene.folder.path).filter { $0.hasPrefix("D 20") }.count, 1)
        let done = await device.act("done", ["id": id("D")])
        XCTAssertEqual(done?.status, 200)
        XCTAssertEqual(scene.status("D"), .free)
    }

    func testInputKeepsItsOrderPlaceAndPace() async throws {
        let device = try await paired(#"{"simulators": [{"name": "A", "state": "running", "yours": true}]}"#), id = scene.id("A")
        scene.clock.pass(minutes: 14)
        var events: [[String: Any]] = [["kind": "down", "x": 0.2, "y": 0.3, "turns": 1, "at": 1000]]
        for step in 1...10 { events.append(["kind": "move", "x": 0.2 + Double(step) * 0.05, "y": 0.3, "turns": 1, "at": 1000 + step * 30]) }
        events.append(["kind": "up", "x": 0.7, "y": 0.3, "turns": 1, "at": 1330])
        events += [["kind": "text", "text": "a’É", "at": 1340], ["kind": "key", "text": "Backspace", "at": 1350], ["kind": "home", "at": 1360], ["kind": "rotate", "at": 1370], ["kind": "rotate", "at": 1380]]
        let began = Date()
        let reply = await device.act("input", ["id": id, "events": events])
        XCTAssertEqual(reply?.problem, "This can’t be typed from here: É")
        await eventually("all of it") { inputs("A").last == .rotate(landscape: false) }
        XCTAssertGreaterThan(Date().timeIntervalSince(began), 0.33, "a swipe takes as long as it did")
        let all = inputs("A")
        guard case .touch(.down, let x, let y) = all[0], case .touch(.up, _, let end) = all[11] else { return XCTFail("\(all)") }
        XCTAssertEqual(x, 0.3, accuracy: 0.001); XCTAssertEqual(y, 0.8, accuracy: 0.001); XCTAssertEqual(end, 0.3, accuracy: 0.001)
        XCTAssertEqual(Array(all[12...]), [.key(4, down: true), .key(4, down: false), .key(0x34, down: true), .key(0x34, down: false),
                                           .key(0x2A, down: true), .key(0x2A, down: false), .home, .rotate(landscape: true), .rotate(landscape: false)])
        scene.clock.pass(minutes: 2)
        await scene.hall.refresh(); await settle()
        XCTAssertEqual(scene.status("A"), .yours, "input from the phone counts as input")
        scene.clock.pass(minutes: 15)
        await scene.hall.refresh()
        await eventually("15 minutes without input") { scene.status("A") == .free }
    }

    func testAPhoneThatGoesQuietLetsGo() async throws {
        let device = try await paired(#"{"simulators": [{"name": "A", "state": "running", "yours": true}]}"#), id = scene.id("A")
        _ = await device.act("input", ["id": id, "events": [["kind": "down", "x": 0.5, "y": 0.25, "turns": 0, "at": 0]]])
        await settle(2); phones.refresh()
        XCTAssertEqual(inputs("A").count, 1, "a finger may rest")
        await settle(1.3); phones.refresh()
        XCTAssertEqual(inputs("A"), [.touch(.down, x: 0.5, y: 0.25), .touch(.up, x: 0.5, y: 0.25)])
        // A tap that waited somewhere for long must not land.
        let now = await device.ask("state")?.json["beat"] as? Double ?? 0
        for beat in [now - 11, 0, now + 60] {
            let late = await device.ask("input", ["id": id, "beat": beat, "events": [["kind": "home", "at": 0]]])
            XCTAssertEqual(late?.status, 409)
        }
        let without = await device.ask("done", ["id": id])
        XCTAssertEqual(without?.status, 409)
        await settle(0.2)
        XCTAssertEqual(inputs("A").count, 2)
        XCTAssertEqual(scene.status("A"), .yours)
    }

    func testEveryLetterHasAKey() {
        for letter in (32...126).map({ Character(UnicodeScalar($0)) }) { XCTAssertNotNil(Keys.presses(for: letter), "\(letter)") }
        XCTAssertEqual(Keys.presses(for: "?")?.usage, 0x38); XCTAssertEqual(Keys.presses(for: "?")?.shift, true)
        XCTAssertNil(Keys.presses(for: "é"))
    }
}
