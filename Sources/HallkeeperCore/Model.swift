import Foundation

/// A simulator as Xcode sees it.
public struct Simulator: Identifiable, Equatable, Sendable, Codable {
    public enum State: String, Sendable, Codable { case shutDown, starting, running, shuttingDown }

    public var id: String
    public var name: String
    /// Such as "iOS 27.2".
    public var system: String
    public var state: State

    public init(id: String, name: String, system: String, state: State) {
        self.id = id; self.name = name; self.system = system; self.state = state
    }
}

/// A simulator on the app's list.
public struct ListedSimulator: Identifiable, Equatable, Sendable, Codable {
    public var id: String
    public var name: String
    /// The project whose CI it is kept for, or nil for any agent.
    public var ciProject: String?
    /// It went away together with every other simulator, so Raafay didn't delete this one in particular.
    /// It stays on the list until Raafay removes it, or adds a new one with the same name.
    public var isLost: Bool?

    public init(id: String, name: String, ciProject: String? = nil) {
        self.id = id; self.name = name; self.ciProject = ciProject
    }
}

public enum Role: String, Sendable, Codable, CaseIterable {
    case builder, ci, qa, product
    public var title: String {
        switch self { case .builder: "Builder"; case .ci: "CI"; case .qa: "QA"; case .product: "Product" }
    }
    /// How long a turn may take, unless Raafay changed it.
    public var usualMinutes: Int {
        switch self { case .ci: 15; case .builder, .product: 30; case .qa: 60 }
    }
}

/// Who an agent is: shown as "QA, Example".
public struct Agent: Equatable, Sendable, Codable {
    public var role: Role
    public var project: String
    public var story: String?

    public init(role: Role, project: String, story: String? = nil) {
        self.role = role; self.project = project; self.story = story
    }
    public var title: String { "\(role.title), \(project)" }
    /// One agent is one role, project and story, whichever session it runs in.
    public func isSame(as other: Agent) -> Bool {
        role == other.role && Hall.same(project, other.project) && Hall.same(story ?? "", other.story ?? "")
    }
}

/// One process on this Mac. Numbers are used again after a while, so the time it began belongs to it.
public struct MacProcess: Hashable, Sendable, Codable {
    public var pid: Int32
    /// Seconds since 1970.
    public var began: TimeInterval
    public init(pid: Int32, began: TimeInterval) { self.pid = pid; self.began = began }
}

/// The program an agent runs in, such as Claude Code in a Terminal tab. A turn lasts no longer than it does.
public typealias Session = MacProcess

/// An agent's turn. It may have no simulator, when it only builds.
public struct Turn: Identifiable, Equatable, Sendable, Codable {
    public var id: String
    public var agent: Agent
    public var simulators: [String]
    /// When its time runs out, on the clock that stops while the Mac sleeps.
    public var endsAwake: TimeInterval
    /// Who asked. Only made-up turns have none.
    public var session: Session?
    /// When it began, in seconds since 1970, to compare with when a build began.
    public var began: TimeInterval?
    /// Xcode builds and tests seen running in this turn. Once the session is gone, nothing else says whose they were.
    public var builds: Set<MacProcess>?
    /// The agent has been told that it began.
    public var isTold: Bool?

    public init(id: String = UUID().uuidString, agent: Agent, simulators: [String], endsAwake: TimeInterval, session: Session? = nil, began: TimeInterval? = nil) {
        self.id = id; self.agent = agent; self.simulators = simulators; self.endsAwake = endsAwake
        self.session = session; self.began = began
    }
}

/// An agent's place in the line.
public struct Request: Identifiable, Equatable, Sendable, Codable {
    public var id: String
    public var agent: Agent
    public var simulators: [String]
    public var session: Session?
    /// Raafay moved it to the front, so a CI run that joins later doesn't pass it.
    public var isMoved: Bool?

    public init(id: String = UUID().uuidString, agent: Agent, simulators: [String], session: Session? = nil) {
        self.id = id; self.agent = agent; self.simulators = simulators; self.session = session
    }
}

/// Something an agent should hear the next time it uses the command.
public struct Message: Identifiable, Equatable, Sendable, Codable {
    public var id: String
    public var agent: Agent
    public var session: Session?
    public var time: Date
    public var text: String
    /// Only for a crash: the same for the same one, or empty.
    public var crash: String?
    /// How often it happened since the agent last read about it.
    public var times: Int?
}

/// A simulator that is Raafay's.
public struct Hold: Equatable, Sendable, Codable {
    /// On the clock that stops while the Mac sleeps.
    public var lastInputAwake: TimeInterval
    public init(lastInputAwake: TimeInterval) { self.lastInputAwake = lastInputAwake }
}

/// Everything the app has to remember besides the record. One file, one owner: `Hall`.
public struct HallState: Equatable, Sendable, Codable {
    public var list: [ListedSimulator] = []
    public var turns: [Turn] = []
    /// In order: the first goes next.
    public var waiting: [Request] = []
    public var holds: [String: Hold] = [:]
    /// Nobody has these any more, and the app still has to shut them down.
    public var leaving: Set<String> = []
    /// Which start of the Mac this was saved in. Awake times mean nothing after a restart.
    public var bootID = ""
    /// Turns that are over, while the app still stops their builds and shuts down their simulators.
    public var ending: [Turn] = []
    /// Oldest first.
    public var messages: [Message] = []
    /// Minutes for each role, where Raafay changed them.
    public var limits: [String: Int] = [:]
    /// The collection of simulators the list was made from. See `SimulatorHost.collection`.
    public var collection: String?
    /// Who had which simulator lately, for crash reports.
    public var holdings: [Holding] = []
    /// The lines in the menu. Oldest first.
    public var crashes: [CrashLine] = []
    var repeats: [Repeat] = []
    /// Crash reports up to then are done with, and so are these newer ones, by name. In seconds since 1970.
    var reportsSince: TimeInterval?
    var reports: [String: TimeInterval] = [:]
    /// What Raafay last asked for. `popups` is there only while macOS's setting is really changed.
    public var hidesPopups = false
    public var popups: HiddenPopups?

    public init() {}

    /// A file from an earlier version has fewer parts.
    public init(from decoder: Decoder) throws {
        let file = try decoder.container(keyedBy: CodingKeys.self)
        func part<T: Decodable>(_ key: CodingKeys, _ missing: T) throws -> T { try file.decodeIfPresent(T.self, forKey: key) ?? missing }
        list = try part(.list, []); turns = try part(.turns, []); waiting = try part(.waiting, [])
        holds = try part(.holds, [:]); leaving = try part(.leaving, []); bootID = try part(.bootID, "")
        ending = try part(.ending, []); messages = try part(.messages, []); limits = try part(.limits, [:])
        collection = try file.decodeIfPresent(String.self, forKey: .collection)
        holdings = try part(.holdings, []); crashes = try part(.crashes, []); repeats = try part(.repeats, [])
        reportsSince = try file.decodeIfPresent(TimeInterval.self, forKey: .reportsSince); reports = try part(.reports, [:])
        hidesPopups = try part(.hidesPopups, false); popups = try file.decodeIfPresent(HiddenPopups.self, forKey: .popups)
    }
}

/// The one status a simulator has.
public enum Status: Equatable, Sendable {
    case free
    case freeForCI(project: String)
    case yours
    case inUse(Turn)
    case outside

    public var title: String {
        switch self {
        case .free: "Free"
        case .freeForCI: "Free, kept for CI"
        case .yours: "Yours"
        case .inUse: "In use"
        case .outside: "Outside the line"
        }
    }
}
