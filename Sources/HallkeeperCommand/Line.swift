import Foundation

/// What the command asks the app. One question for each connection, in JSON.
public struct Question: Codable, Equatable, Sendable {
    public enum Action: String, Codable, Sendable, CaseIterable {
        case ask, wait, done, leave, restart, reset, list, add, remove
        /// The agent has read these.
        case told
        /// For the check before each command of an agent: what may this session use?
        case holding
    }
    public var action: Action
    public var role: String?, project: String?, story: String?
    public var names: [String] = []
    public var result: String?

    public init(_ action: Action, role: String? = nil, project: String? = nil, story: String? = nil, names: [String] = [], result: String? = nil) {
        self.action = action; self.role = role; self.project = project; self.story = story; self.names = names; self.result = result
    }
}

public struct Answer: Codable, Equatable, Sendable {
    public struct Device: Codable, Equatable, Sendable {
        public var id: String, name: String
        public init(id: String, name: String) { self.id = id; self.name = name }
    }
    /// For the agent to read.
    public var text: String
    public var exit: Exit
    /// Ask again in a second: nothing has happened yet.
    public var isPending = false
    /// What to confirm once the agent has read this.
    public var told: [String] = []
    /// For `holding`: nil without a turn.
    public var simulators: [Device]?

    public init(_ text: String, exit: Exit = .done, isPending: Bool = false, told: [String] = [], simulators: [Device]? = nil) {
        self.text = text; self.exit = exit; self.isPending = isPending; self.told = told; self.simulators = simulators
    }
}

public enum Exit: Int32, Codable, Sendable {
    case done = 0, refused = 1, misused = 2, waiting = 3, closed = 4
}

/// The one place where the command and the app meet: a file only this user can open, and nothing on any network.
public enum Line {
    public static let name = "agents"
    static let longest = 1_048_576

    public static func address(_ path: String) -> sockaddr_un? {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8) + [0]
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        return address
    }
    public static func with<T>(_ address: sockaddr_un, _ work: (UnsafePointer<sockaddr>, socklen_t) -> T) -> T {
        withUnsafePointer(to: address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { work($0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
    }

    /// Everything up to the end of the line, or nil.
    public static func read(_ socket: Int32) -> Data? {
        var data = Data(), bytes = [UInt8](repeating: 0, count: 65_536)
        while data.count < longest {
            let count = Darwin.read(socket, &bytes, bytes.count)
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { return nil }
            data.append(contentsOf: bytes.prefix(count))
            if data.last == UInt8(ascii: "\n") { return data.dropLast() }
        }
        return nil
    }
    @discardableResult public static func write(_ data: Data, to socket: Int32) -> Bool {
        var rest = data + Data("\n".utf8)
        while !rest.isEmpty {
            let count = rest.withUnsafeBytes { Darwin.write(socket, $0.baseAddress, $0.count) }
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { return false }
            rest = rest.dropFirst(count)
        }
        return true
    }
    /// Gives up on a stuck other side, and never dies because it hung up.
    public static func prepare(_ socket: Int32, patience seconds: Int) {
        var yes: Int32 = 1, time = timeval(tv_sec: seconds, tv_usec: 0)
        setsockopt(socket, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(socket, SOL_SOCKET, SO_RCVTIMEO, &time, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(socket, SOL_SOCKET, SO_SNDTIMEO, &time, socklen_t(MemoryLayout<timeval>.size))
    }

    public enum Trouble: Error, Equatable { case closed, notAllowed, noAnswer }

    /// Asks the app, through the file at `path`.
    public static func ask(_ question: Question, at path: String) throws -> Answer {
        let socket = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        defer { close(socket) }
        guard socket >= 0, let address = address(path) else { throw Trouble.noAnswer }
        // Starting a simulator can take minutes on a busy Mac.
        prepare(socket, patience: 300)
        guard with(address, { connect(socket, $0, $1) }) == 0 else { throw [EPERM, EACCES].contains(errno) ? Trouble.notAllowed : .closed }
        guard write(try JSONEncoder().encode(question), to: socket), let data = read(socket),
              let answer = try? JSONDecoder().decode(Answer.self, from: data) else { throw Trouble.noAnswer }
        return answer
    }
}
