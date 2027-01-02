import Foundation
import HallkeeperCore

/// Where Xcode and the simulators really are on this Mac. Apple's simulator service remembers both for a while
/// after they are gone, so what it says is always held against the disk.
final class XcodePlace: @unchecked Sendable {
    private let chosen: () -> String?
    private let devices: URL
    private let awake: () -> TimeInterval
    private let lock = NSLock()
    /// Since when each missing simulator has been missing.
    private var goneSince: [String: TimeInterval] = [:]
    /// Long enough for folders that are being moved or put back.
    static let patience: TimeInterval = 10

    init(chosen: @escaping () -> String? = XcodePlace.chosenOnThisMac,
         devices: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Developer/CoreSimulator/Devices"),
         awake: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.chosen = chosen; self.devices = devices; self.awake = awake
    }

    /// What `xcode-select` points to now. It can change while the app is open.
    static func chosenOnThisMac() -> String? {
        ProcessInfo.processInfo.environment["DEVELOPER_DIR"] ?? (try? FileManager.default.destinationOfSymbolicLink(atPath: "/var/db/xcode_select_link"))
    }

    /// The chosen Xcode's developer folder. Apple's separate command line tools don't count, because they have no simulators.
    func developerDir() throws -> String {
        let folder = chosen() ?? "/Applications/Xcode.app/Contents/Developer"
        guard FileManager.default.isExecutableFile(atPath: folder + "/usr/bin/simctl") else { throw XcodeMissing() }
        return folder
    }

    private func folder(_ id: String) -> URL { devices.appendingPathComponent(id) }
    private func has(_ id: String) -> Bool { FileManager.default.fileExists(atPath: folder(id).appendingPathComponent("device.plist").path) }

    /// Only the ones that are really on the disk.
    func real(_ found: [Simulator]) -> [Simulator] { found.filter { has($0.id) } }

    /// Names the whole collection of simulators on this Mac, or nil while it isn't there as a whole.
    /// A new one in the same place, such as after everything was cleared away, has another name.
    func collection() -> String? {
        var info = stat()
        guard FileManager.default.fileExists(atPath: devices.appendingPathComponent("device_set.plist").path), stat(devices.path, &info) == 0 else { return nil }
        return "\(info.st_ino)-\(info.st_birthtimespec.tv_sec)"
    }

    /// True once this one's folder has been gone for a while and the collection around it is still there.
    /// A missing collection, or a disk that isn't there, says nothing about any one of them.
    func isDeleted(_ id: String) -> Bool {
        let isGone = collection() != nil && !FileManager.default.fileExists(atPath: folder(id).path)
        return lock.withLock {
            guard isGone else { goneSince[id] = nil; return false }
            let since = goneSince[id] ?? awake()
            goneSince[id] = since
            return awake() - since >= Self.patience
        }
    }
}
