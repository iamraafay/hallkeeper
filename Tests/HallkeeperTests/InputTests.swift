import XCTest
import XPC
@testable import HallkeeperCore
@testable import HallkeeperSimulators

/// Sending input to a simulator, with a made-up way in.
@MainActor final class InputTests: XCTestCase {
    final class Channel: InputChannel {
        enum Answer { case took, hungUp, nothing }
        var isOpen = true
        var answers = Answer.took
        var got: [(event: InputEvent, time: ContinuousClock.Instant)] = []
        var isClosed = false
        func send(_ event: InputEvent) { got.append((event, .now)) }
        func confirm(_ answer: @escaping @MainActor (Bool) -> Void) {
            if answers != .nothing { let arrived = answers == .took; Task { answer(arrived) } }
        }
        func close() { isOpen = false; isClosed = true }
    }
    private var channels: [Channel] = []
    private var results: [HallError?] = []
    private func line(slow: Duration = .zero, _ make: @escaping @MainActor () throws -> Channel = { Channel() }) -> InputLine {
        InputLine(patience: .milliseconds(200)) { [unowned self] in
            try await Task.sleep(for: slow)
            let new = try make()
            channels.append(new)
            return new
        }
    }
    private func send(_ event: InputEvent, on line: InputLine) { line.send(event) { self.results.append($0) } }

    func testASwipeKeepsItsTimingWhileTheWayInOpens() async throws {
        let line = line(slow: .milliseconds(1500))
        let swipe: [InputEvent] = [.touch(.down, x: 0.5, y: 0.7)] + (1...5).map { .touch(.moved, x: 0.5, y: 0.7 - Double($0) * 0.05) } + [.touch(.up, x: 0.5, y: 0.45)]
        for event in swipe { send(event, on: line); await settle(0.03) }
        XCTAssertTrue(channels.isEmpty, "still opening")
        await eventually("all sent") { channels.first?.got.count == swipe.count && results.count == 2 }
        let got = try XCTUnwrap(channels.first?.got)
        XCTAssertEqual(got.map(\.event), swipe)
        XCTAssertGreaterThan(got[0].time.duration(to: got[6].time), .milliseconds(150), "all at once would be a tap")
        XCTAssertEqual(results, [nil, nil])
        send(.home(down: true), on: line)
        XCTAssertEqual(channels[0].got.last?.event, .home(down: true), "no wait once it is open")
        XCTAssertEqual(channels.count, 1)
    }

    func testNoWayInIsReportedForEachAndTriedAgain() async {
        var works = false
        let line = line { if !works { throw HallError("Closed.") }; return Channel() }
        send(.key(4, down: true), on: line); send(.key(4, down: false), on: line)
        await eventually("answers") { results.count == 2 }
        XCTAssertEqual(results, [HallError("Closed."), HallError("Closed.")])
        works = true
        send(.key(4, down: true), on: line)
        await eventually("works again") { results.count == 3 }
        XCTAssertEqual(results.last, .some(nil))
    }

    func testSilenceAndHangingUpAreFailuresAndOpenANewWayIn() async {
        let line = line()
        send(.home(down: true), on: line)
        await eventually("first") { results == [nil] }
        for (index, answer) in [Channel.Answer.nothing, .hungUp].enumerated() {
            results = []
            channels[index].answers = answer
            send(.home(down: true), on: line)
            await eventually("failed") { results == [InputLine.failure] }
            XCTAssertTrue(channels[index].isClosed)
            send(.home(down: true), on: line)
            await eventually("works again") { results == [InputLine.failure, nil] }
            XCTAssertEqual(channels.count, index + 2)
        }
        // It hung up while nothing was being sent.
        channels[2].isOpen = false; results = []
        send(.home(down: true), on: line)
        await eventually("works again") { results == [nil] }
        XCTAssertEqual(channels.count, 4)
        line.close()
        XCTAssertTrue(channels[3].isClosed)
    }

    func testMessages() {
        func fields(_ event: InputEvent) -> [String: Any] {
            func plain(_ object: xpc_object_t) -> Any {
                switch xpc_get_type(object) {
                case XPC_TYPE_DICTIONARY:
                    var all: [String: Any] = [:]
                    xpc_dictionary_apply(object) { key, value in all[String(cString: key)] = plain(value); return true }
                    return all
                case XPC_TYPE_DOUBLE: return xpc_double_get_value(object)
                case XPC_TYPE_UINT64: return xpc_uint64_get_value(object)
                default: return String(cString: xpc_string_get_string_ptr(object)!)
                }
            }
            return plain(DeviceInput.message(event)) as! [String: Any]
        }
        let service = "com.apple.coredevice.feature.remote.hid.digitizer"
        XCTAssertEqual(fields(.touch(.up, x: 0.25, y: 0.5)) as NSDictionary, ["featureIdentifier": service, "messageType": "IndigoDigitizerEvent",
            "payload": ["pointOne": ["x": 0.25, "y": 0.5], "eventType": 2, "edge": 0, "target": 0]])
        XCTAssertEqual(fields(.key(0xE1, down: false)) as NSDictionary, ["featureIdentifier": service, "messageType": "IndigoKeyboardButtonEvent",
            "payload": ["usageCode": 0xE1, "state": 2]])
        XCTAssertEqual(fields(.home(down: true)) as NSDictionary, ["featureIdentifier": service, "messageType": "IndigoButtonEvent",
            "payload": ["usagePage": 12, "usageCode": 64, "state": 1]])
    }
}

final class CornerTests: XCTestCase {
    private func corner(_ kind: String, screen: UInt32 = 1) throws -> Double {
        let file = URL(fileURLWithPath: "/Library/Developer/CoreSimulator/Profiles/DeviceTypes/\(kind).simdevicetype/Contents/Resources/capabilities.plist")
        guard let data = try? Data(contentsOf: file) else { throw XCTSkip("No \(kind) in this Xcode") }
        return XcodeHost.corner(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any], screen: screen)
    }
    func testCornersFitEachDevice() throws {
        XCTAssertEqual(try corner("iPhone 18 Pro"), 62.0 / 402, accuracy: 0.001)
        XCTAssertEqual(try corner("iPad Air 11-inch (M4)"), 18.0 / 820, accuracy: 0.001)
        XCTAssertEqual(try corner("iPhone SE (3rd generation)"), 0)
        XCTAssertEqual(try corner("iPhone Duo"), 8 * 3.0 / 1398, accuracy: 0.001)
        XCTAssertEqual(XcodeHost.corner(nil, screen: 1), 0)
    }
}
