import Foundation
import HallkeeperCore
import XcodeBridge
import XPC

/// One thing a finger, a key or the Home button does.
enum InputEvent: Equatable {
    case touch(SimulatorInput.Phase, x: Double, y: Double)
    case key(UInt32, down: Bool)
    case home(down: Bool)
}

/// An open way into one running simulator.
@MainActor protocol InputChannel: AnyObject {
    /// False once the simulator hung up.
    var isOpen: Bool { get }
    func send(_ event: InputEvent)
    /// Answers true once the simulator has dealt with everything sent so far, and false if it hung up first.
    func confirm(_ answer: @escaping @MainActor (Bool) -> Void)
    func close()
}

/// Sends input in order, and says for each event whether the simulator took it.
///
/// Opening a channel takes about half a second. Events that come meanwhile wait, and then go out with
/// the time between them that they had. All at once, a swipe would arrive as a tap.
@MainActor final class InputLine {
    typealias Done = @MainActor (HallError?) -> Void
    static let failure = HallError("That didn’t reach the simulator, so it did nothing there. Try again. If it keeps happening, press Done and start the simulator again.")

    private let open: @MainActor () async throws -> InputChannel
    private let patience: Duration
    private var channel: InputChannel?
    private var waiting: [(event: InputEvent, time: ContinuousClock.Instant, done: Done)] = []
    private var isSending = false
    private var isClosed = false

    init(patience: Duration = .seconds(5), open: @escaping @MainActor () async throws -> InputChannel) {
        self.patience = patience; self.open = open
    }

    func send(_ event: InputEvent, done: @escaping Done) {
        guard !isClosed else { return done(Self.failure) }
        if !isSending, let channel, channel.isOpen { return pass(event, to: channel, done) }
        waiting.append((event, .now, done))
        if !isSending { isSending = true; Task { await sendWaiting() } }
    }

    /// Lets everything already sent arrive first, so nothing stays pressed.
    func close() {
        isClosed = true
        if !isSending { channel?.close(); channel = nil }
    }

    private func sendWaiting() async {
        defer {
            isSending = false
            if isClosed { channel?.close(); channel = nil }
        }
        do {
            channel?.close(); channel = nil
            let new = try await open()
            channel = new
            guard await withCheckedContinuation({ done in confirm(new) { done.resume(returning: $0) } }) else { throw Self.failure }
            guard let first = waiting.first?.time else { return }
            let late = first.duration(to: .now)
            while let next = waiting.first {
                try? await Task.sleep(until: next.time + late, tolerance: .zero)
                guard channel === new, new.isOpen else { throw Self.failure }
                waiting.removeFirst()
                pass(next.event, to: new, next.done)
            }
        } catch {
            channel?.close(); channel = nil
            let lost = waiting
            waiting = []
            for one in lost { one.done(error as? HallError ?? Self.failure) }
        }
    }

    private func pass(_ event: InputEvent, to channel: InputChannel, _ done: @escaping Done) {
        channel.send(event)
        // Moves come many times a second and get no answer. The end of the same touch answers for them.
        if case .touch(.moved, _, _) = event { return }
        confirm(channel) { [weak self] arrived in
            if !arrived, let self, self.channel === channel { channel.close(); self.channel = nil }
            done(arrived ? nil : Self.failure)
        }
    }

    /// Answers once, and with false when the simulator says nothing for too long.
    private func confirm(_ channel: InputChannel, _ answer: @escaping @MainActor (Bool) -> Void) {
        var hasAnswered = false
        let once: @MainActor (Bool) -> Void = { arrived in
            guard !hasAnswered else { return }
            hasAnswered = true
            answer(arrived)
        }
        channel.confirm(once)
        Task { [patience] in try? await Task.sleep(for: patience); once(false) }
    }
}

/// The input service that Xcode's own Device Hub uses. When it is running, a simulator stops listening
/// to SimulatorKit's older way in, without an error. It starts by itself when something connects to it.
@MainActor final class DeviceInput: InputChannel {
    private let connection: xpc_connection_t
    private(set) var isOpen = true

    /// `connection` comes from HKConnectInput and hasn't been resumed yet.
    init(connection: xpc_connection_t) {
        self.connection = connection
        xpc_connection_set_target_queue(connection, .main)
        xpc_connection_set_event_handler(connection) { [weak self] event in
            MainActor.assumeIsolated { if xpc_get_type(event) == XPC_TYPE_ERROR { self?.isOpen = false } }
        }
        xpc_connection_resume(connection)
    }

    func send(_ event: InputEvent) { xpc_connection_send_message(connection, Self.message(event)) }

    func confirm(_ answer: @escaping @MainActor (Bool) -> Void) {
        let message = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_bool(message, "isBarrier", true)
        xpc_connection_send_message_with_reply(connection, message, .main) { reply in
            MainActor.assumeIsolated { answer(xpc_get_type(reply) == XPC_TYPE_DICTIONARY) }
        }
    }

    func close() {
        isOpen = false
        xpc_connection_send_barrier(connection) { [connection] in xpc_connection_cancel(connection) }
    }

    static func message(_ event: InputEvent) -> xpc_object_t {
        let payload = xpc_dictionary_create(nil, nil, 0), type: String
        func state(_ down: Bool) { xpc_dictionary_set_uint64(payload, "state", down ? 1 : 2) }
        switch event {
        case .touch(let phase, let x, let y):
            type = "IndigoDigitizerEvent"
            let point = xpc_dictionary_create(nil, nil, 0)
            xpc_dictionary_set_double(point, "x", x)
            xpc_dictionary_set_double(point, "y", y)
            xpc_dictionary_set_value(payload, "pointOne", point)
            let step: UInt64 = switch phase { case .down: 0; case .moved: 1; case .up: 2 }
            xpc_dictionary_set_uint64(payload, "eventType", step)
            xpc_dictionary_set_uint64(payload, "edge", 0)
            xpc_dictionary_set_uint64(payload, "target", 0) // the main screen
        case .key(let usage, let down):
            type = "IndigoKeyboardButtonEvent"
            xpc_dictionary_set_uint64(payload, "usageCode", UInt64(usage))
            state(down)
        case .home(let down):
            type = "IndigoButtonEvent"
            xpc_dictionary_set_uint64(payload, "usagePage", 0x0C)
            xpc_dictionary_set_uint64(payload, "usageCode", 0x40)
            state(down)
        }
        let message = xpc_dictionary_create(nil, nil, 0)
        xpc_dictionary_set_string(message, "featureIdentifier", HKInputService)
        xpc_dictionary_set_string(message, "messageType", type)
        xpc_dictionary_set_value(message, "payload", payload)
        return message
    }
}
