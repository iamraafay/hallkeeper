import Foundation
import IOSurface

/// What the app can do with the Mac's simulators. There is deliberately no way to create
/// or delete one, and real devices never appear here.
public protocol SimulatorHost: AnyObject, Sendable {
    /// Every simulator on this Mac.
    func simulators() async throws -> [Simulator]
    /// Names the collection that holds every simulator on this Mac. It changes when they were all cleared away and
    /// Xcode began a new one. Nil while it isn't there.
    func collection() async -> String?
    /// True only when the simulator is certainly gone, not just missing from one reading.
    func isDeleted(_ id: String) async -> Bool
    func start(_ id: String) async throws
    func shutDown(_ id: String) async throws
    /// Removes every app and all data. Only for one that is shut down, and only when QA asks for it.
    func erase(_ id: String) async throws
    /// A connection to a running simulator's screen.
    @MainActor func connect(to id: String) async throws -> ScreenConnection
}

public enum SimulatorInput: Equatable, Sendable {
    public enum Phase: Sendable { case down, moved, up }
    /// x and y run 0...1 across the simulator's own upright screen.
    case touch(Phase, x: Double, y: Double)
    /// A USB keyboard usage code.
    case key(UInt32, down: Bool)
    case home
    /// `Hall.rotate` decides which way.
    case rotate(landscape: Bool)
}

@MainActor public protocol ScreenConnection: AnyObject {
    var surface: IOSurface? { get }
    /// Clockwise quarter turns that make the picture upright. The surface itself never turns.
    var quarterTurns: Int { get }
    /// Whether the device itself lies on its side, which an app that stays upright doesn't show. Nil when it doesn't say.
    func isOnItsSide() async -> Bool?
    /// How round the device's own corners are, as a part of the surface's width.
    var corner: Double { get }
    /// The picture, its size or its direction changed.
    var onChange: (() -> Void)? { get set }
    /// Only `Hall.send` calls this, after checking that the simulator is Raafay's.
    /// `done` gets nil once the simulator took the input, or what went wrong. Moves may get no answer.
    func send(_ input: SimulatorInput, done: @escaping @MainActor (HallError?) -> Void)
    func close()
}

/// There is no Xcode where this Mac's setting says it is, so there are no simulators either.
public struct XcodeMissing: LocalizedError {
    public init() {}
    public var errorDescription: String? {
        "Xcode is missing, so simulators can’t be shown or started. Install Xcode and open it once. If you moved it, choose it in Xcode’s Settings, under Locations. Hallkeeper notices by itself."
    }
}

/// A problem, in a plain sentence that can be shown as is.
public struct HallError: LocalizedError, Equatable {
    public let text: String
    public init(_ text: String) { self.text = text }
    public var errorDescription: String? { text }
}
