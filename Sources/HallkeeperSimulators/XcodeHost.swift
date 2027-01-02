import Foundation
import HallkeeperCore
import IOSurface
@preconcurrency import XcodeBridge

/// The simulators in the Xcode on this Mac.
/// Starting and shutting down go through Apple's own `simctl`. Only the list, the picture and input
/// need private interfaces.
public final class XcodeHost: SimulatorHost, @unchecked Sendable {
    /// Calls into CoreSimulator can wait on its service, so they stay off the main thread.
    private let queue = DispatchQueue(label: "simulators", attributes: .concurrent)
    private let developerDir: String
    /// Test builds can limit the app to a few simulators, so a test never touches the others.
    private let only: Set<String>?

    public init(only: Set<String>? = nil) {
        self.only = only
        let chosen = ProcessInfo.processInfo.environment["DEVELOPER_DIR"]
            ?? (try? FileManager.default.destinationOfSymbolicLink(atPath: "/var/db/xcode_select_link"))
        developerDir = chosen ?? "/Applications/Xcode.app/Contents/Developer"
    }

    private func run<T>(_ work: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { done in
            queue.async { done.resume(with: Result(catching: work)) }
        }
    }

    private func devices() throws -> [HKDevice] {
        var error: NSError?
        var found: [HKDevice] = []
        guard HKEachDevice(developerDir, &error, { found.append($0) }) else {
            throw HallError(error?.localizedDescription ?? "Xcode’s simulators couldn’t be read.")
        }
        return only.map { ids in found.filter { ids.contains($0.udid().uuidString) } } ?? found
    }

    private func device(_ id: String) throws -> HKDevice {
        guard let device = try devices().first(where: { $0.udid().uuidString == id })
        else { throw HallError("It is no longer on this Mac.") }
        return device
    }

    public func simulators() async throws -> [Simulator] {
        try await run { [self] in
            try devices().compactMap { device in
                // No runtime means its iOS version was removed from Xcode, so it can't run.
                guard let system = device.runtime()?.name() else { return nil }
                let state: Simulator.State = switch device.state() { case 2: .starting; case 3: .running; case 4: .shuttingDown; default: .shutDown }
                return Simulator(id: device.udid().uuidString, name: device.name(), system: system, state: state)
            }
        }
    }

    public func isDeleted(_ id: String) async -> Bool {
        let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Developer/CoreSimulator/Devices/\(id)")
        let listed = (try? await run { [self] in try devices().contains { $0.udid().uuidString == id } }) ?? true
        return !listed && !FileManager.default.fileExists(atPath: folder.path)
    }

    public func start(_ id: String) async throws { try await simctl("boot", id, wanted: 3) }
    public func shutDown(_ id: String) async throws { try await simctl("shutdown", id, wanted: 1) }

    public func erase(_ id: String) async throws { try await simctl("erase", id, wanted: 1) }

    private func simctl(_ action: String, _ id: String, wanted: UInt64) async throws {
        try await run { [self] in
            let device = try device(id)
            let process = Process(), errors = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
            process.arguments = ["simctl", action, id]
            process.environment = ProcessInfo.processInfo.environment.merging(["DEVELOPER_DIR": developerDir]) { $1 }
            process.standardOutput = FileHandle.nullDevice
            process.standardError = errors
            try process.run()
            let text = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            // Shutting down one that is already off is fine. Starting one that someone else just started isn't.
            if process.terminationStatus != 0 && !(action == "shutdown" && device.state() == 1) {
                throw HallError(text.split(separator: "\n").last.map(String.init) ?? "Xcode refused.")
            }
            let giveUp = Date().addingTimeInterval(60)
            while device.state() != wanted {
                guard Date() < giveUp else { throw HallError("It took longer than a minute.") }
                Thread.sleep(forTimeInterval: 0.2)
            }
        }
    }

    /// From what Xcode knows about each kind of device. The smallest corner counts when they differ,
    /// as on a folding one, so nothing on the screen is cut off.
    static func corner(_ capabilities: [AnyHashable: Any]?, screen id: UInt32) -> Double {
        let inner = capabilities?["capabilities"] as? [String: Any] ?? capabilities as? [String: Any]
        let displays = inner?["displays"] as? [[String: Any]] ?? []
        func number(_ display: [String: Any], _ key: String) -> Double? { (display[key] as? NSNumber)?.doubleValue }
        guard let display = displays.first(where: { number($0, "screenID") == Double(id) }),
              let width = number(display, "width"), width > 0, let scale = number(display, "scale") else { return 0 }
        let corners = ["UL", "UR", "LL", "LR"].map { number(display, "cornerRadius\($0)") ?? 0 }
        return (corners.min() ?? 0) * scale / width
    }

    @MainActor public func connect(to id: String) async throws -> ScreenConnection {
        let (device, screen, corner) = try await run { [self] in
            let device = try device(id)
            guard device.state() == 3, let screen = HKMainScreen(device) else { throw HallError("Its screen isn’t ready yet.") }
            return (device, screen, Self.corner(device.deviceType()?.capabilities(), screen: screen.screenProperties().screenID()))
        }
        return XcodeScreen(device: device, screen: screen, corner: corner)
    }
}

@MainActor final class XcodeScreen: ScreenConnection {
    private let device: HKDevice
    private let screen: HKScreen
    private let input: InputLine
    private let callbackID = UUID()
    private var orientation: UInt32

    let corner: Double
    private(set) var surface: IOSurface?
    var onChange: (() -> Void)?
    /// uiOrientation: 1 upright, 2 upside down, 3 and 4 landscape.
    var quarterTurns: Int { switch orientation { case 2: 2; case 3: 1; case 4: 3; default: 0 } }

    init(device: HKDevice, screen: HKScreen, corner: Double) {
        self.device = device; self.screen = screen; self.corner = corner
        // Opened only when input is first sent, so watching never opens a way in.
        input = InputLine {
            DeviceInput(connection: try await withCheckedThrowingContinuation { done in
                DispatchQueue.global(qos: .userInteractive).async {
                    var error: NSError?
                    if let connection = HKConnectInput(device, &error) { done.resume(returning: connection) }
                    else { done.resume(throwing: HallError("The simulator isn’t accepting input. \(error?.localizedDescription ?? "")")) }
                }
            })
        }
        orientation = screen.screenProperties().uiOrientation()
        screen.registerCallbacks(
            with: callbackID, callbackQueue: .main,
            frameCallback: { [weak self] in MainActor.assumeIsolated { self?.onChange?() } },
            surfacesChangedCallback: { [weak self] plain, masked in
                MainActor.assumeIsolated { self?.surface = plain ?? masked; self?.onChange?() }
            },
            propertiesChangedCallback: { [weak self] properties in
                MainActor.assumeIsolated {
                    guard let self, let properties else { return }
                    self.orientation = properties.uiOrientation()
                    self.onChange?()
                }
            })
    }

    func isOnItsSide() async -> Bool? {
        let standing = await withCheckedContinuation { done in
            DispatchQueue.global(qos: .userInteractive).async { [device] in done.resume(returning: HKStanding(device)) }
        }
        return switch standing { case 1, 2: false; case 3, 4: true; default: nil }
    }

    func close() {
        onChange = nil
        // Home lets go a moment after it is pressed.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [input] in input.close() }
        screen.unregisterScreenCallbacks(with: callbackID)
    }

    func send(_ event: SimulatorInput, done: @escaping @MainActor (HallError?) -> Void) {
        switch event {
        case .touch(let phase, let x, let y): input.send(.touch(phase, x: x, y: y), done: done)
        case .key(let usage, let down): input.send(.key(usage, down: down), done: done)
        case .home:
            input.send(.home(down: true)) { _ in }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [input] in input.send(.home(down: false), done: done) }
        case .rotate(let landscape):
            var error: NSError?
            let turned = HKRotate(device, landscape ? 3 : 1, &error)
            done(turned ? nil : HallError("Couldn’t rotate it. \(error?.localizedDescription ?? "")"))
        }
    }
}
