// Only in test builds. The version people use has none of this: see Package.swift.
#if TEST_BUILD
import AppKit
import HallkeeperCore
import HallkeeperPhone
import IOSurface

/// Options for a test build. See "Test builds" in the README.
public struct TestOptions {
    public var sample: URL?
    public var clock: URL?
    public var data: URL?
    public var screenshots: URL?
    public var only: Set<String>?
    public var behind = false
    /// Made-up crash reports. A test build never reads the Mac's own.
    public var reports: URL?
    /// Instead of this Mac's Tailscale: only this Mac itself, or Tailscale that is off or missing.
    public var phone: Tailscale?
    public var link: URL?

    public init(_ arguments: [String]) {
        func value(_ name: String) -> String? {
            guard let index = arguments.firstIndex(of: name), index + 1 < arguments.count else { return nil }
            return arguments[index + 1]
        }
        sample = value("--sample").map { URL(fileURLWithPath: $0) }
        clock = value("--clock").map { URL(fileURLWithPath: $0) }
        data = value("--data").map { URL(fileURLWithPath: $0) }
        screenshots = value("--screenshots").map { URL(fileURLWithPath: $0) }
        phone = ["here": .on(address: "127.0.0.1", interface: "lo0"), "off": .off, "missing": .missing][value("--phone") ?? ""]
        link = value("--pairing-link").map { URL(fileURLWithPath: $0) }
        reports = value("--reports").map { URL(fileURLWithPath: $0) }
        behind = arguments.contains("--behind")
        only = value("--only").map { Set($0.uppercased().split(separator: ",").map(String.init)) }
    }
}

/// A clock set by a file: {"now": "2027-01-04T09:00:00Z", "advance": 900, "asleep": 3600, "restart": "b"}.
/// Every part is optional, and changes count as soon as the file is saved.
public final class TestClock: HallClock, @unchecked Sendable {
    private struct Setting: Codable { var now: Date?; var advance: Double?; var asleep: Double?; var restart: String? }
    private let file: URL
    private let mac = MacClock()
    private let began = ProcessInfo.processInfo.systemUptime

    public init(file: URL) { self.file = file }
    private var setting: Setting {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(Setting.self, from: Data(contentsOf: file))) ?? Setting()
    }
    public var now: Date {
        let setting = setting
        let base = setting.now.map { $0.addingTimeInterval(mac.awake - began) } ?? mac.now
        return base.addingTimeInterval((setting.advance ?? 0) + (setting.asleep ?? 0))
    }
    public var awake: TimeInterval { mac.awake + (setting.advance ?? 0) }
    public var bootID: String { mac.bootID + (setting.restart ?? "") }
}

/// Instead of macOS's own crash setting: a file with its value. A test build never touches the real one.
public final class SamplePopups: PopupSetting, @unchecked Sendable {
    private let file: URL
    /// Why it can't be changed, if it should fail.
    public var fails: String?
    /// How long a change takes.
    public var delay = Duration.zero
    /// The value is taken, but macOS doesn't notice.
    public var isLate = false
    public private(set) var writes = 0
    public init(file: URL) { self.file = file }
    public func read() -> Data? { try? Data(contentsOf: file) }
    public func write(_ value: Data?) async throws {
        if let fails { throw HallError(fails) }
        writes += 1
        try await Task.sleep(for: delay)
        if let value { try value.write(to: file) } else if read() != nil { try FileManager.default.removeItem(at: file) }
        if isLate { throw LateChange() }
    }
}
/// Writes down each notification instead of showing it.
@MainActor public final class SampleNotifications: Notifier {
    private let file: URL
    public init(file: URL) { self.file = file }
    public func notify(_ title: String, _ text: String) {
        let old = (try? Data(contentsOf: file)) ?? Data()
        try? (old + Data("\(title)\n\(text)\n".utf8)).write(to: file)
    }
}

/// Made-up simulators, turns and places in line, from a file. It is read again whenever it changes.
public struct Sample: Codable {
    public struct Entry: Codable {
        public var name: String
        public var system: String?
        public var state: Simulator.State?
        /// On the app's list, unless false.
        public var listed: Bool?
        public var ciProject: String?
        public var yours: Bool?
        /// Gone from Xcode, but still on the app's list until it notices.
        public var deleted: Bool?
        /// Starting or shutting down fails with this reason.
        public var fails: String?
        /// Why input to it fails, if it should.
        public var inputFails: String?
        /// Its screen never stops changing, and every picture carries the time. See `MovingPicture`.
        public var moves: Bool?
        /// Its app stays upright when the device turns.
        public var staysUpright: Bool?
        /// Its screen is all white.
        public var white: Bool?
        var id: String { "sample-\(name)-\(system ?? "iOS 27.2")" }
    }
    public struct Place: Codable {
        public var id: String?
        public var role: Role
        public var project: String
        public var story: String?
        public var simulators: [String]?
        public var minutesLeft: Double?
        var agent: Agent { Agent(role: role, project: project, story: story) }
    }
    public struct Past: Codable { public var minutesAgo: Double; public var text: String }

    /// Leave this out to use the Mac's real simulators with made-up turns.
    public var simulators: [Entry]?
    public var turns: [Place]?
    public var waiting: [Place]?
    public var events: [Past]?

    public init(file: URL) throws { self = try JSONDecoder().decode(Sample.self, from: Data(contentsOf: file)) }

    @MainActor public func load(into hall: Hall) {
        if let simulators { (hall.host as? SampleHost)?.load(simulators) }
        func ids(_ names: [String]?) -> [String] {
            (names ?? []).compactMap { name in
                simulators?.first { $0.name == name }?.id
                    ?? hall.state.list.first { $0.name == name || $0.id == name }?.id ?? hall.simulators.first { $0.name == name || $0.id == name }?.id
            }
        }
        let awake = hall.clock.awake, now = hall.clock.now
        hall.load(
            list: simulators?.filter { $0.listed != false }.map { ListedSimulator(id: $0.id, name: $0.name, ciProject: $0.ciProject) } ?? hall.state.list,
            turns: (turns ?? []).map { Turn(id: $0.id ?? UUID().uuidString, agent: $0.agent, simulators: ids($0.simulators), endsAwake: awake + ($0.minutesLeft ?? 30) * 60) },
            waiting: (waiting ?? []).map { Request(id: $0.id ?? UUID().uuidString, agent: $0.agent, simulators: ids($0.simulators)) },
            holds: simulators.map { Dictionary(uniqueKeysWithValues: $0.filter { $0.yours == true }.map { ($0.id, Hold(lastInputAwake: awake)) }) } ?? hall.state.holds,
            events: events?.map { Event(time: now.addingTimeInterval(-$0.minutesAgo * 60), kind: "sample", text: $0.text) }.sorted { $0.time < $1.time })
    }
}

/// Reads the sample file again each time it is saved.
@MainActor public final class SampleFile {
    private let file: URL
    private var last: Data?
    public init(file: URL) { self.file = file }
    public func check(_ hall: Hall) {
        guard let data = try? Data(contentsOf: file), data != last else { return }
        last = data
        do { try Sample(file: file).load(into: hall) } catch { hall.notice = "The sample file couldn’t be read. \(error)" }
    }
}

/// Simulators that only exist in this app. Nothing it does reaches Xcode.
public final class SampleHost: SimulatorHost, @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [Sample.Entry] = []
    public var delay: Duration = .seconds(1)
    @MainActor public private(set) var devices: [String: SampleDevice] = [:]
    @MainActor public private(set) var screens: [String: [SampleScreen]] = [:]

    public init() {}
    public func load(_ new: [Sample.Entry]) { lock.withLock { entries = new } }
    private func entry(_ id: String) -> Sample.Entry? { lock.withLock { entries.first { $0.id == id && $0.deleted != true } } }
    public func set(_ id: String, _ state: Simulator.State) {
        lock.withLock { if let index = entries.firstIndex(where: { $0.id == id }) { entries[index].state = state } }
    }

    /// As when Xcode was removed.
    public var isXcodeMissing = false
    public var collectionName: String? = "made-up"

    public func simulators() async throws -> [Simulator] {
        if isXcodeMissing { throw XcodeMissing() }
        return lock.withLock { entries }.filter { $0.deleted != true }.map { Simulator(id: $0.id, name: $0.name, system: $0.system ?? "iOS 27.2", state: $0.state ?? .shutDown) }
    }
    public func isDeleted(_ id: String) async -> Bool { collectionName != nil && entry(id) == nil }
    public func collection() async -> String? { collectionName }
    public func start(_ id: String) async throws { try await move(id, .starting, .running) }
    public func shutDown(_ id: String) async throws { try await move(id, .shuttingDown, .shutDown) }
    public func erase(_ id: String) async throws {
        guard let entry = entry(id) else { throw HallError("It is no longer on this Mac.") }
        guard entry.state ?? .shutDown == .shutDown else { throw HallError("It has to be shut down first.") }
        lock.withLock { erased.append(id) }
    }
    /// Every one that was erased, in order.
    public private(set) var erased: [String] = []
    private func move(_ id: String, _ first: Simulator.State, _ last: Simulator.State) async throws {
        guard let entry = entry(id) else { throw HallError("It is no longer on this Mac.") }
        if let reason = entry.fails { throw HallError(reason) }
        set(id, first)
        try await Task.sleep(for: delay)
        await MainActor.run { devices[id] = nil }
        set(id, last)
    }
    @MainActor public func connect(to id: String) async throws -> ScreenConnection {
        guard let entry = entry(id), entry.state == .running else { throw HallError("Its screen isn’t ready yet.") }
        let screen = SampleScreen(name: entry.name, device: devices[id] ?? SampleDevice())
        devices[id] = screen.device
        screen.device.staysUpright = entry.staysUpright == true
        screen.isWhite = entry.white == true
        screen.breaks = entry.inputFails
        if entry.moves == true { screen.move() }
        screens[id, default: []].append(screen)
        return screen
    }
}

/// What every connection to one made-up simulator shares. It turns as a real one does: the picture follows a moment
/// later, and touches are ignored until the turn is over.
@MainActor public final class SampleDevice {
    public private(set) var isOnItsSide = false
    public private(set) var quarterTurns = 0
    public var staysUpright = false
    /// From every connection, in the order it came.
    public fileprivate(set) var inputs: [SimulatorInput] = []
    /// Each way it was asked to stand.
    public private(set) var asked: [Bool] = []
    /// Touches that came while it turned.
    public private(set) var lost: [SimulatorInput] = []
    fileprivate var onTurn: [() -> Void] = []
    private var turnedAt: ContinuousClock.Instant?

    public func turn(landscape: Bool) {
        isOnItsSide = landscape; asked.append(landscape)
        Task {
            try? await Task.sleep(for: .milliseconds(80))
            let new = isOnItsSide && !staysUpright ? 3 : 0
            guard new != quarterTurns else { return }
            quarterTurns = new; turnedAt = .now
            for tell in onTurn { tell() }
        }
    }
    fileprivate func ignores(_ input: SimulatorInput) -> Bool {
        guard case .touch = input, let turnedAt, .now < turnedAt + .milliseconds(500) else { return false }
        lost.append(input)
        return true
    }
}

/// A drawn screen that shows what input reached it, so a test can see whether any did.
@MainActor public final class SampleScreen: ScreenConnection {
    public private(set) var surface: IOSurface?
    public var quarterTurns: Int { device.quarterTurns }
    public func isOnItsSide() async -> Bool? { device.isOnItsSide }
    public let device: SampleDevice
    var isWhite = false { didSet { draw() } }
    public var corner = 0.15
    public var onChange: (() -> Void)?
    public private(set) var inputs: [SimulatorInput] = []
    private let name: String

    init(name: String, device: SampleDevice) {
        self.name = name; self.device = device
        draw()
        device.onTurn.append { [weak self] in self?.onChange?() }
    }
    public func close() { onChange = nil; moving?.cancel() }
    private var moving: Task<Void, Never>?
    fileprivate func move() {
        surface = MovingPicture.shared.now
        moving = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(16), tolerance: .zero)
                guard let self else { return }
                surface = MovingPicture.shared.now
                onChange?()
            }
        }
    }
    /// No picture comes through, as when something on the way is stuck.
    public var isStuck = false { didSet { if isStuck { surface = nil } else { draw(); onChange?() } } }
    /// Makes input fail, with this as the reason.
    var breaks: String?
    public func send(_ input: SimulatorInput, done: @escaping @MainActor (HallError?) -> Void) {
        if let breaks { return done(HallError(breaks)) }
        defer { done(nil) }
        if device.ignores(input) { return }
        inputs.append(input); device.inputs.append(input)
        if moving != nil { return }
        if case .rotate(let landscape) = input { device.turn(landscape: landscape) }
        draw()
        onChange?()
    }

    private func draw() {
        let width = 402, height = 874
        guard let new = IOSurface(properties: [.width: width, .height: height, .bytesPerElement: 4, .pixelFormat: kCVPixelFormatType_32BGRA]) else { return }
        new.lock(options: [], seed: nil)
        defer { new.unlock(options: [], seed: nil); surface = new }
        guard let context = CGContext(data: new.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: new.bytesPerRow,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return }
        context.setFillColor(isWhite ? CGColor(red: 1, green: 1, blue: 1, alpha: 1) : CGColor(red: 0.16, green: 0.24, blue: 0.42, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        let text = "Made-up screen\n\(name)\n\nInput received: \(inputs.count)\n\(inputs.last.map { "\($0)" } ?? "")"
        (text as NSString).draw(in: CGRect(x: 30, y: 300, width: width - 60, height: 300),
                                withAttributes: [.font: NSFont.systemFont(ofSize: 24, weight: .medium), .foregroundColor: NSColor.white])
        NSGraphicsContext.restoreGraphicsState()
        context.setFillColor(CGColor(red: 1, green: 0.4, blue: 0.3, alpha: 1))
        for case .touch(.down, let x, let y) in inputs {
            context.fillEllipse(in: CGRect(x: x * Double(width) - 12, y: (1 - y) * Double(height) - 12, width: 24, height: 24))
        }
    }
}

/// A picture as large as an iPhone's, new 60 times a second. Its stripes say when it was made, so a test can read from
/// the glass of a phone how old the picture there really is. The rest slides by, which is hard work for a slow phone.
@MainActor final class MovingPicture {
    static let shared = MovingPicture()
    /// A pink stripe, 20 for the time, 16 to check them, and a green one.
    nonisolated static let stripes = 38
    nonisolated static func check(_ gray: Int) -> Int { (gray &* 0x9E37_79B1) >> 16 & 0xFFFF }
    private static let width = 1206, height = 2622
    private var surfaces: [IOSurface] = [], next = 0, made = -1
    private let scene: [UInt32]

    nonisolated static func time() -> Int { Int(ProcessInfo.processInfo.systemUptime * 1000) & 0xFFFFF }

    private init() {
        var seed = UInt32(7)
        scene = (0..<Self.height * 2).flatMap { y in
            (0..<Self.width).map { x -> UInt32 in
                seed = seed &* 1_664_525 &+ 1_013_904_223
                let block = UInt32(truncatingIfNeeded: (x / 40 &* 73) ^ (y % Self.height / 40 &* 151)) & 127
                return 0xFF00_0000 | (block + seed >> 26) << 16 | (200 - block) << 8 | UInt32(y % Self.height * 255 / Self.height)
            }
        }
        surfaces = (0..<8).compactMap { _ in IOSurface(properties: [.width: Self.width, .height: Self.height, .bytesPerElement: 4, .pixelFormat: kCVPixelFormatType_32BGRA]) }
    }

    /// Everyone who asks within the same few milliseconds gets the same one.
    var now: IOSurface {
        let time = Self.time()
        guard made < 0 || abs(time - made) >= 12 else { return surfaces[next] }
        made = time; next = (next + 1) % surfaces.count
        let surface = surfaces[next], gray = time ^ (time >> 1)
        let check = Self.check(gray)
        surface.lock(options: [], seed: nil)
        defer { surface.unlock(options: [], seed: nil) }
        let left = Self.width * 2 / 5, shift = (time * 2) % Self.height
        for y in 0..<Self.height {
            let stripe = y * Self.stripes / Self.height
            let isOn = stripe <= 20 ? gray >> (20 - stripe) & 1 : check >> (36 - stripe) & 1
            var color: UInt32 = stripe == 0 ? 0xFFFF_00FF : stripe == Self.stripes - 1 ? 0xFF00_FF00 : isOn == 1 ? 0xFFFF_FFFF : 0xFF00_0000
            let row = surface.baseAddress + y * surface.bytesPerRow
            memset_pattern4(row, &color, left * 4)
            scene.withUnsafeBytes { memcpy(row + left * 4, $0.baseAddress! + ((y + shift) * Self.width + left) * 4, (Self.width - left) * 4) }
        }
        return surface
    }
}
#endif
