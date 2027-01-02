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
    case builder, ci, qa
    public var title: String {
        switch self { case .builder: "Builder"; case .ci: "CI"; case .qa: "QA" }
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
}

/// An agent's turn. It may have no simulator, when it only builds.
public struct Turn: Identifiable, Equatable, Sendable, Codable {
    public var id: String
    public var agent: Agent
    public var simulators: [String]
    /// When its time runs out, on the clock that stops while the Mac sleeps.
    public var endsAwake: TimeInterval

    public init(id: String = UUID().uuidString, agent: Agent, simulators: [String], endsAwake: TimeInterval) {
        self.id = id; self.agent = agent; self.simulators = simulators; self.endsAwake = endsAwake
    }
}

/// An agent's place in the line.
public struct Request: Identifiable, Equatable, Sendable, Codable {
    public var id: String
    public var agent: Agent
    public var simulators: [String]

    public init(id: String = UUID().uuidString, agent: Agent, simulators: [String]) {
        self.id = id; self.agent = agent; self.simulators = simulators
    }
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
    /// The collection of simulators the list was made from. See `SimulatorHost.collection`.
    public var collection: String?

    public init() {}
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
