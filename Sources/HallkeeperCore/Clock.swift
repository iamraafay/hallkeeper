import Foundation

public protocol HallClock: Sendable {
    /// The time of day, for the record.
    var now: Date { get }
    /// Seconds that only pass while the Mac is awake, for every time limit.
    var awake: TimeInterval { get }
    /// Changes each time the Mac restarts.
    var bootID: String { get }
}

public struct MacClock: HallClock {
    public init() {}
    public var now: Date { Date() }
    public var awake: TimeInterval { ProcessInfo.processInfo.systemUptime }
    public var bootID: String {
        var size = 0
        sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0)
        guard size > 0 else { return "unknown" }
        var bytes = [UInt8](repeating: 0, count: size)
        sysctlbyname("kern.bootsessionuuid", &bytes, &size, nil, 0)
        return String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
    }
}
