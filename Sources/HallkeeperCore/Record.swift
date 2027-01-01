import Foundation

/// One thing that happened. `kind` is free text, so later steps add new kinds without changing this
/// or the saved file. `text` is the plain sentence History shows.
public struct Event: Identifiable, Equatable, Sendable, Codable {
    public var id: String
    public var time: Date
    public var kind: String
    public var text: String
    public var agent: Agent?
    public var simulators: [String]
    /// "passed" or "failed", where that applies.
    public var result: String?

    public init(id: String = UUID().uuidString, time: Date, kind: String, text: String,
                agent: Agent? = nil, simulators: [String] = [], result: String? = nil) {
        self.id = id; self.time = time; self.kind = kind; self.text = text
        self.agent = agent; self.simulators = simulators; self.result = result
    }
}

/// Saves the state and the record in one folder on this Mac.
public final class Storage {
    private let folder: URL
    private var stateFile: URL { folder.appendingPathComponent("state.json") }
    private var recordFile: URL { folder.appendingPathComponent("record.jsonl") }
    private var lock: Int32 = -1

    public init(folder: URL) throws {
        self.folder = folder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    /// False when another copy of the app already uses this folder.
    public func claim() -> Bool {
        lock = open(folder.appendingPathComponent("lock").path, O_CREAT | O_RDWR, 0o600)
        return lock >= 0 && flock(lock, LOCK_EX | LOCK_NB) == 0
    }
    deinit { if lock >= 0 { close(lock) } }

    public func loadState() throws -> HallState {
        guard FileManager.default.fileExists(atPath: stateFile.path) else { return HallState() }
        do { return try decoder.decode(HallState.self, from: Data(contentsOf: stateFile)) } catch {
            // Keep the unreadable file for a person to look at, instead of writing over it.
            let aside = folder.appendingPathComponent("state-unreadable-\(Int(Date().timeIntervalSince1970)).json")
            try FileManager.default.moveItem(at: stateFile, to: aside)
            return HallState()
        }
    }

    /// Dates are written as "2027-01-04T09:00:00Z", so a person or another program can read them.
    private var encoder: JSONEncoder { let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601; return encoder }
    private var decoder: JSONDecoder { let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601; return decoder }

    public func save(_ state: HallState) throws {
        let encoder = encoder
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(state).write(to: stateFile, options: .atomic)
    }

    /// Oldest first. A line that can't be read is skipped and stays in the file.
    public func loadRecord() -> [Event] {
        guard let data = try? Data(contentsOf: recordFile) else { return [] }
        let decoder = decoder
        return data.split(separator: UInt8(ascii: "\n")).compactMap { try? decoder.decode(Event.self, from: $0) }
    }

    public func append(_ event: Event) throws {
        let line = try encoder.encode(event) + Data("\n".utf8)
        if !FileManager.default.fileExists(atPath: recordFile.path) {
            try Data().write(to: recordFile)
        }
        let file = try FileHandle(forWritingTo: recordFile)
        defer { try? file.close() }
        try file.seekToEnd()
        try file.write(contentsOf: line)
    }
}
