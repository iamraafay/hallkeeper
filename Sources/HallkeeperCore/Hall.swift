import Foundation
import Observation

/// The one owner of who has which simulator. Every window reads from it, and every change goes through it.
@MainActor @Observable public final class Hall {
    public static let idleLimit: TimeInterval = 15 * 60

    public internal(set) var state: HallState
    /// Oldest first.
    public private(set) var record: [Event]
    /// What Xcode last reported.
    public private(set) var simulators: [Simulator] = []
    /// Why the simulators can't be read, if they can't.
    public private(set) var problem: String?
    /// The latest thing that went wrong with something Raafay asked for.
    public var notice: String?
    /// Why the latest input didn't arrive, for each simulator where it didn't.
    public private(set) var inputProblems: [String: String] = [:]
    /// Simulators that are turning right now. iOS ignores every touch meanwhile, so none is taken.
    public private(set) var turning: Set<String> = []
    /// Goes up each second, so that minutes left stay right on screen.
    public private(set) var ticks = 0

    var starting: Set<String> = []
    var stopping: Set<String> = []
    /// Since when each of those that are shutting down is on its way to the next one, on the awake clock.
    var handedOver: [String: TimeInterval] = [:]
    /// Goes up with each change the app makes, so an older reading can't undo it.
    var changes = 0
    /// Xcode was asked at least once since the app opened.
    private(set) var hasRead = false

    @ObservationIgnored public let clock: HallClock
    @ObservationIgnored public let host: SimulatorHost
    @ObservationIgnored public let processes: ProcessHost
    @ObservationIgnored private let storage: Storage
    /// macOS's crash windows. Without it, the switch can't be turned on.
    @ObservationIgnored public var popups: PopupSetting?
    @ObservationIgnored public var notifier: Notifier?
    public internal(set) var isChangingPopups = false
    /// Turns whose builds are being stopped right now.
    @ObservationIgnored var cleaning: Set<String> = []

    public init(host: SimulatorHost, clock: HallClock, processes: ProcessHost, storage: Storage) throws {
        self.host = host; self.clock = clock; self.processes = processes; self.storage = storage
        state = try storage.loadState()
        record = storage.loadRecord()
        if state.bootID != clock.bootID {
            // The Mac restarted, so every simulator was shut down.
            let names = state.holds.keys.map { name(of: $0) }.sorted()
            for turn in state.turns { forget(turn.agent, turn.session, "turn ended") }
            for request in state.waiting { forget(request.agent, request.session, "place in line is gone") }
            state.holds = [:]; state.turns = []; state.waiting = []; state.leaving = []; state.ending = []
            // Nothing ran in them any more by the time the Mac was on again.
            for id in Set(state.holdings.map(\.simulator)) { release(id, at: clock.now.timeIntervalSince1970 - clock.awake) }
            state.bootID = clock.bootID
            if !names.isEmpty { log("freed", "The Mac restarted, so \(Self.join(names)) \(names.count == 1 ? "is" : "are") no longer yours.", names) }
            save()
        }
        rememberHoldings()
        dropOldReports()
    }

    // MARK: What the windows show

    public struct Row: Identifiable, Equatable {
        public var id: String
        public var name: String
        public var status: Status
        public var isRunning: Bool
        /// It is starting or shutting down, so its button waits.
        public var isBusy: Bool
        /// It is Raafay's to start, and there is an Xcode to start it with.
        public var canStart: Bool
        /// More about the status, such as the agent and its minutes left.
        public var detail: String?
    }

    /// The list, then anything else that is running on this Mac.
    public var rows: [Row] {
        _ = ticks
        let listed = state.list.map(\.id)
        let others = simulators.filter { !listed.contains($0.id) && ($0.state != .shutDown || state.holds[$0.id] != nil || state.leaving.contains($0.id)) }
        return (listed + others.map(\.id)).map(row)
    }

    public func row(_ id: String) -> Row {
        _ = ticks
        let status = status(of: id), now = simulator(id)?.state ?? .shutDown
        let isStarting = starting.contains(id) || now == .starting
        let isStopping = stopping.contains(id) || state.leaving.contains(id) || now == .shuttingDown
        var detail: String?
        switch status {
        case .inUse(let turn): detail = describe(turn)
        case .freeForCI(let project): detail = project
        default: break
        }
        if isStopping { detail = "Shutting down" } else if isStarting { detail = "Starting" }
        else if isMissing(id) { detail = [detail, Self.missingText].compactMap { $0 }.joined(separator: " · ") }
        else if status == .yours && now == .shutDown { detail = "Shut down" }
        return Row(id: id, name: name(of: id), status: status, isRunning: now == .running, isBusy: isStarting || isStopping,
                   canStart: problem == nil && simulator(id) != nil && (status == .free || status == .yours && now == .shutDown), detail: detail)
    }

    public static let missingText = "Not on this Mac right now"

    /// What to do when there is nothing to show, or nil. `settings` says where Settings is.
    public func emptyText(settings: String) -> String? {
        guard hasRead, problem == nil, rows.isEmpty, building.isEmpty else { return nil }
        return simulators.isEmpty ? "\(noSimulators) Then add it in \(settings)." : "No simulators yet. Add the ones to share in \(settings)."
    }
    private func isMissing(_ id: String) -> Bool { hasRead && simulator(id) == nil }

    /// The same for the part of Settings with the other simulators.
    public var noOthersText: String { simulators.isEmpty ? noSimulators : "Nothing else. New simulators are made in Xcode." }
    private var noSimulators: String { "There are no simulators on this Mac. Make one in Xcode." }

    public func status(of id: String) -> Status {
        if state.holds[id] != nil { return .yours }
        if let turn = state.turns.first(where: { $0.simulators.contains(id) }) { return .inUse(turn) }
        let isShutDown = (simulator(id)?.state ?? .shutDown) == .shutDown
        if !isShutDown && !state.leaving.contains(id) { return .outside }
        if let project = listed(id)?.ciProject { return .freeForCI(project: project) }
        return .free
    }

    /// Turns that use no simulator. Each has a line of its own.
    public var building: [Turn] { state.turns.filter(\.simulators.isEmpty) }

    public func describe(_ turn: Turn) -> String {
        _ = ticks
        let minutes = max(0, Int(((turn.endsAwake - clock.awake) / 60).rounded(.up)))
        return [turn.agent.title, turn.agent.story, "\(minutes) min left"].compactMap { $0 }.joined(separator: " · ")
    }

    public func needs(_ request: Request) -> String {
        request.simulators.isEmpty ? "Needs no simulator" : "Needs " + Self.join(request.simulators.map(name(of:)))
    }

    /// The one sentence that says whose it is.
    public func sentence(for id: String) -> String {
        let row = row(id)
        if isMissing(id) && !row.isBusy { return "It isn’t on this Mac right now, so it can’t be shown or started." }
        switch row.status {
        case .yours:
            if row.isBusy { return simulator(id)?.state == .running ? "Shutting down." : "Starting. This one is yours." }
            return row.isRunning ? "This one is yours. It shuts down after 15 minutes without input."
                : "This one is yours, but it was shut down some other way. Start it again, or press Done to free it."
        case .inUse:
            return row.isRunning ? "You are watching. Nothing you tap here reaches the agent." : "An agent has it, but it is shut down right now."
        case .outside: return "You are watching. It was started some other way, so you can’t control it."
        case .freeForCI(let project): return "It is shut down and kept for \(project)’s CI."
        case .free: return "It is shut down and free."
        }
    }

    public func simulator(_ id: String) -> Simulator? { simulators.first { $0.id == id } }
    public func listed(_ id: String) -> ListedSimulator? { state.list.first { $0.id == id } }
    public func name(of id: String) -> String { listed(id)?.name ?? simulator(id)?.name ?? "A deleted simulator" }

    // MARK: Keeping up with Xcode

    /// Runs every second.
    public func refresh() async {
        ticks += 1
        dropOldReports()
        endTurns()
        let before = changes
        do {
            let found = try await host.simulators()
            hasRead = true
            problem = nil
            guard before == changes else { return }
            if found != simulators { simulators = found }
            await noticeNewCollection(found)
            await dropDeleted(found)
            followNames(found)
        } catch {
            hasRead = true
            problem = error.localizedDescription
            // Without Xcode none can be shown or started, whatever was there a second ago. The list is kept.
            if error is XcodeMissing, before == changes { simulators = [] }
            return // Never guess from a reading that failed.
        }
        for id in state.leaving { Task { await finishLeaving(id) } }
        for (id, hold) in state.holds where clock.awake - hold.lastInputAwake >= Self.idleLimit && !stopping.contains(id) && !starting.contains(id) {
            Task { await giveBack(id, because: .idle) }
        }
        beginTurns()
    }

    /// After everything was cleared away, Xcode begins again with other simulators. Raafay's list and CI choices stay,
    /// because that says nothing about what Raafay wants.
    private func noticeNewCollection(_ found: [Simulator]) async {
        guard let collection = await host.collection() else { return }
        let present = Set(found.map(\.id)), isNew = state.collection != nil && state.collection != collection
        var list = state.list
        for index in list.indices {
            if present.contains(list[index].id) { list[index].isLost = nil } else if isNew { list[index].isLost = true }
        }
        guard list != state.list || state.collection != collection else { return }
        state.list = list; state.collection = collection
        save()
    }

    private func dropDeleted(_ found: [Simulator]) async {
        let present = Set(found.map(\.id))
        let known = Set(state.list.map(\.id)).union(state.holds.keys).union(state.leaving).union(state.turns.flatMap(\.simulators))
        for id in known.subtracting(present) where listed(id)?.isLost != true {
            guard await host.isDeleted(id) else { continue }
            let name = name(of: id)
            state.holds[id] = nil
            state.leaving.remove(id)
            release(id)
            for index in state.turns.indices where state.turns[index].simulators.contains(id) {
                state.turns[index].simulators.removeAll { $0 == id }
                tell(state.turns[index].agent, state.turns[index].session, "\(name) was deleted in Xcode, so you no longer have it. Your turn goes on.")
            }
            for index in state.ending.indices { state.ending[index].simulators.removeAll { $0 == id } }
            for request in state.waiting where request.simulators.contains(id) {
                state.waiting.removeAll { $0.id == request.id }
                let why = "\(name) was deleted in Xcode"
                tell(request.agent, request.session, "You left the line because \(why). Ask again without it.")
                log("left", "\(request.agent.title) left the line because \(why).", request.simulators.map { $0 == id ? name : self.name(of: $0) }, agent: request.agent)
            }
            if listed(id) != nil {
                state.list.removeAll { $0.id == id }
                log("removed", "\(name) left the list because it was deleted in Xcode.", [name])
            }
            save()
        }
    }

    /// Follows a rename in Xcode, unless the new name is taken: names on the list stay unique.
    private func followNames(_ found: [Simulator]) {
        for simulator in found {
            guard let index = state.list.firstIndex(where: { $0.id == simulator.id }), state.list[index].name != simulator.name,
                  !state.list.contains(where: { $0.id != simulator.id && Self.same($0.name, simulator.name) }) else { continue }
            state.list[index].name = simulator.name
            save()
        }
    }

    // MARK: Raafay's simulators

    /// Starts a free simulator and makes it Raafay's. Also restarts one of Raafay's that was shut down some other way.
    public func start(_ id: String) async throws {
        let name = name(of: id), wasYours = state.holds[id] != nil
        if let problem { throw HallError("Couldn’t start \(name). \(problem)") }
        if isMissing(id) { throw HallError("\(name) isn’t on this Mac right now, so it can’t be started.") }
        switch status(of: id) {
        case .yours: guard simulator(id)?.state == .shutDown else { return }
        case .free: guard !state.leaving.contains(id), listed(id) != nil else { throw HallError("\(name) isn’t ready to start yet.") }
        case .freeForCI: throw HallError("\(name) is kept for CI, so you can’t start it.")
        case .inUse: throw HallError("An agent is using \(name).")
        case .outside: throw HallError("\(name) was already started some other way.")
        }
        guard !starting.contains(id) else { return }
        // Taken before anything else can happen, so nobody can slip in between.
        starting.insert(id)
        state.holds[id] = Hold(lastInputAwake: clock.awake)
        changed()
        defer { starting.remove(id) }
        do {
            try await host.start(id)
        } catch {
            if !wasYours { state.holds[id] = nil }
            changed()
            throw HallError("Couldn’t start \(name). \(error.localizedDescription)")
        }
        set(id, .running)
        state.holds[id]?.lastInputAwake = clock.awake
        log("started", "You started \(name).", [name])
        changed()
    }

    public func done(with id: String) async { await giveBack(id, because: .done) }

    private enum Reason { case done, idle }

    private func giveBack(_ id: String, because reason: Reason) async {
        guard state.holds[id] != nil, !stopping.contains(id), !starting.contains(id) else { return }
        let name = name(of: id)
        // It stays Raafay's until it is really off, so it never looks like someone else's.
        stopping.insert(id)
        defer { stopping.remove(id); beginTurns() }
        changes += 1
        do {
            if simulator(id)?.state != .shutDown { try await host.shutDown(id) }
        } catch {
            notice = "Couldn’t shut down \(name), so it is still yours. \(error.localizedDescription)"
            // Without this, an idle one would be tried again every second.
            state.holds[id]?.lastInputAwake = clock.awake
            changed()
            return
        }
        set(id, .shutDown)
        state.holds[id] = nil
        inputProblems[id] = nil
        switch reason {
        case .done: log("finished", "You finished with \(name).", [name])
        case .idle: log("finished", "\(name) was shut down after 15 minutes without input.", [name])
        }
        changed()
    }

    // MARK: The line

    /// Ahead of everyone. The latest move goes first.
    public func moveToFront(_ id: String) {
        guard let index = state.waiting.firstIndex(where: { $0.id == id }), index > 0 else { return }
        var request = state.waiting.remove(at: index)
        request.isMoved = true
        state.waiting.insert(request, at: 0)
        log("moved", "You moved \(request.agent.title) to the front of the line.", request.simulators.map(name(of:)), agent: request.agent)
        changed()
        beginTurns()
    }

    // MARK: Taking over

    public struct TakeOver: Identifiable, Equatable {
        public var id: String { simulator + turn.id }
        public var simulator: String
        public var turn: Turn
        public var title: String
        public var message: String
    }

    /// The question to confirm, or nil when this simulator can't be taken over.
    public func takeOverQuestion(for id: String) -> TakeOver? {
        guard case .inUse(let turn) = status(of: id), listed(id)?.ciProject == nil else { return nil }
        let others = turn.simulators.filter { $0 != id }.map(name(of:))
        let who = [turn.agent.title, turn.agent.story].compactMap { $0 }.joined(separator: ", ")
        var message = "\(who), is using it. Its turn will end."
        if !others.isEmpty { message += " It will also lose \(Self.join(others)), which will be shut down." }
        return TakeOver(simulator: id, turn: turn, title: "Take control of \(name(of: id))?", message: message)
    }

    /// Ends exactly the turn the question was about. If that turn is over, nobody else's ends.
    public func confirm(_ question: TakeOver) throws {
        let id = question.simulator, name = name(of: id)
        // Raafay already took it, from the Mac or the phone.
        if status(of: id) == .yours { return }
        guard case .inUse(let turn) = status(of: id), turn.id == question.turn.id else {
            throw HallError("That turn has already ended, so nothing was changed.")
        }
        guard listed(id)?.ciProject == nil else { throw HallError("\(name) is kept for CI, so you can only watch it.") }
        let others = turn.simulators.filter { $0 != id }
        state.holds[id] = Hold(lastInputAwake: clock.awake)
        var text = "You took over \(name) from \(turn.agent.title), and its turn ended."
        if !others.isEmpty { text += " \(Self.join(others.map(self.name(of:)))) went back." }
        log("took over", text, [name] + others.map(self.name(of:)), agent: turn.agent)
        tell(turn.agent, turn.session, "Your turn ended because a person took control of \(name). You have no simulators now.")
        end(turn, keeping: id)
    }

    func finishLeaving(_ id: String) async {
        // Builds go first, because one that is still testing would start its simulator again.
        guard state.leaving.contains(id), !stopping.contains(id), !starting.contains(id),
              !state.ending.contains(where: { $0.simulators.contains(id) }) else { return }
        stopping.insert(id)
        defer { stopping.remove(id) }
        changes += 1
        do {
            if simulator(id)?.state != .shutDown { try await host.shutDown(id) }
            set(id, .shutDown)
        } catch {
            notice = "Couldn’t shut down \(name(of: id)). \(error.localizedDescription)"
        }
        state.leaving.remove(id)
        release(id)
        changed()
        beginTurns()
    }

    // MARK: Input

    public func canControl(_ id: String) -> Bool {
        state.holds[id] != nil && !stopping.contains(id) && simulator(id)?.state == .running
    }

    /// The only way input reaches a simulator. Returns false, and sends nothing, when it isn't Raafay's.
    /// It counts as input only once the simulator took it.
    /// `hand` is the window or the phone it comes from. A simulator has one finger, and the newest touch gets it.
    @discardableResult
    public func send(_ input: SimulatorInput, to id: String, through screen: ScreenConnection, from hand: AnyObject? = nil) -> Bool {
        guard canControl(id) else { return false }
        if case .touch(let phase, let x, let y) = input {
            let hand = ObjectIdentifier(hand ?? screen)
            if phase == .down {
                guard !turning.contains(id) else { inputProblems[id] = Self.wasTurning; return false }
                if let old = fingers[id] { pass(.touch(.up, x: old.x, y: old.y), to: id, through: screen) }
            } else if fingers[id]?.hand != hand { return false }
            fingers[id] = phase == .up ? nil : (hand, x, y)
        }
        pass(input, to: id, through: screen)
        return true
    }
    @ObservationIgnored private var fingers: [String: (hand: ObjectIdentifier, x: Double, y: Double)] = [:]

    private func pass(_ input: SimulatorInput, to id: String, through screen: ScreenConnection) {
        let sent = clock.awake
        screen.send(input) { [weak self] problem in
            guard let self, let hold = state.holds[id] else { return }
            if inputProblems[id] != problem?.text { inputProblems[id] = problem?.text }
            guard problem == nil else { return }
            state.holds[id]?.lastInputAwake = max(hold.lastInputAwake, sent)
            needsSave = true
        }
    }

    // MARK: Turning

    public static let wasTurning = "It was still turning, so that tap did nothing. Tap again."
    /// iOS takes touches again about half a second after the picture turned.
    private static let settles = Duration.milliseconds(700)

    /// Turns it from how it stands now, whoever turned it last. The simulator itself is asked each time, because
    /// another window, a phone, or something outside the app may have turned it, and an app may stay upright.
    @discardableResult
    public func rotate(_ id: String, through screen: ScreenConnection) -> Bool {
        guard canControl(id) else { return false }
        let before = rotations[id]?.task
        let number = (rotations[id]?.number ?? 0) + 1
        rotations[id] = (number, Task { [weak self] in
            // One after the other, so two quick presses turn it there and back.
            await before?.value
            await self?.turn(id, through: screen)
            guard let self, rotations[id]?.number == number else { return }
            rotations[id] = nil
        })
        settle(id, .zero)
        return true
    }
    @ObservationIgnored private var rotations: [String: (number: Int, task: Task<Void, Never>)] = [:]

    private func turn(_ id: String, through screen: ScreenConnection) async {
        let wanted = !(await screen.isOnItsSide() ?? (screen.quarterTurns % 2 == 1))
        // Just after starting, iOS can miss it. Asking for the same again does no harm.
        for _ in 1...3 {
            guard canControl(id) else { return }
            pass(.rotate(landscape: wanted), to: id, through: screen)
            settle(id, .milliseconds(400)) // Long enough to see whether the picture turns too.
            let end = ContinuousClock.now + .seconds(1)
            while .now < end {
                if await screen.isOnItsSide() == wanted { return }
                try? await Task.sleep(for: .milliseconds(20))
            }
        }
        if await screen.isOnItsSide() != nil, canControl(id) { inputProblems[id] = "It didn’t turn. Try again." }
    }

    /// Whoever shows a simulator says how its picture is turned. This also notices a turn made outside the app.
    public func sees(_ id: String, quarterTurns: Int) {
        defer { lastTurns[id] = quarterTurns }
        if let last = lastTurns[id], last != quarterTurns { settle(id, Self.settles) }
    }
    @ObservationIgnored private var lastTurns: [String: Int] = [:]
    @ObservationIgnored private var settledAt: [String: ContinuousClock.Instant] = [:]

    private func settle(_ id: String, _ time: Duration) {
        settledAt[id] = max(settledAt[id] ?? .now, .now + time)
        guard turning.insert(id).inserted else { return }
        Task {
            while let end = settledAt[id], .now < end || rotations[id] != nil { try? await Task.sleep(for: .milliseconds(10)) }
            turning.remove(id)
        }
    }

    /// Input comes many times a second, so its time is saved at most once a second.
    @ObservationIgnored private var needsSave = false
    public func saveIfNeeded() { if needsSave { needsSave = false; save() } }

    // MARK: The list

    public var notOnList: [Simulator] {
        simulators.filter { listed($0.id) == nil }
            .sorted { ($0.name.localizedLowercase, $0.system) < ($1.name.localizedLowercase, $1.system) }
    }

    /// `agent` is who asks, or nil for Raafay.
    public func add(_ id: String, by agent: Agent? = nil) throws {
        guard let simulator = simulator(id) else { throw HallError("That simulator is no longer on this Mac.") }
        guard listed(id) == nil else { return }
        // It takes the place of one that went away with all the others, and is kept for the same CI.
        if let lost = state.list.firstIndex(where: { $0.isLost == true && Self.same($0.name, simulator.name) }) {
            if let reason = whyBusy(state.list[lost].id) { throw HallError("The earlier \(simulator.name) is still on the list, and \(reason).") }
            state.list[lost] = ListedSimulator(id: id, name: simulator.name, ciProject: state.list[lost].ciProject)
            log("added", "\(agent?.title ?? "You") added the new \(simulator.name) to the list, in place of the earlier one.", [simulator.name], agent: agent)
            return changed()
        }
        guard !state.list.contains(where: { Self.same($0.name, simulator.name) }) else {
            throw HallError("There is already a simulator called \(simulator.name) on the list. Rename one of them in Xcode first.")
        }
        state.list.append(ListedSimulator(id: id, name: simulator.name))
        log("added", "\(agent?.title ?? "You") added \(simulator.name) to the list.", [simulator.name], agent: agent)
        changed()
    }

    public func remove(_ id: String, by agent: Agent? = nil) throws {
        if let reason = whyBusy(id, by: agent) { throw HallError("You can’t remove \(name(of: id)) because \(reason).") }
        guard let listed = listed(id) else { return }
        if agent != nil, let project = listed.ciProject {
            throw HallError("You can’t remove \(listed.name) because it is kept for \(project)’s CI. Only a person can change that, in Hallkeeper’s Settings.")
        }
        state.list.removeAll { $0.id == id }
        log("removed", "\(agent?.title ?? "You") removed \(listed.name) from the list.", [listed.name], agent: agent)
        changed()
    }

    /// Why a simulator can't be removed or kept for someone else right now.
    public func whyBusy(_ id: String, by agent: Agent? = nil) -> String? {
        switch status(of: id) {
        case .inUse(let turn): return "\(turn.agent.title) is using it"
        case .yours: return agent == nil ? "it is yours right now" : "a person is using it"
        case .outside: return "it is running outside the line"
        case .free, .freeForCI:
            if state.leaving.contains(id) { return "it is shutting down" }
            return state.waiting.contains { $0.simulators.contains(id) } ? "an agent is waiting for it" : nil
        }
    }

    /// Projects the app has heard of.
    public var projects: [String] {
        var names: [String] = []
        let all = state.list.compactMap(\.ciProject) + state.turns.map(\.agent.project) + state.waiting.map(\.agent.project) + record.compactMap(\.agent?.project)
        for name in all where !names.contains(where: { Self.same($0, name) }) { names.append(name) }
        return names.sorted { $0.localizedLowercase < $1.localizedLowercase }
    }

    /// Keeps a simulator for a project's CI, or for any agent with nil. Each project has at most one.
    public func keep(_ id: String, forCIOf project: String?) throws {
        guard let index = state.list.firstIndex(where: { $0.id == id }) else { return }
        let name = state.list[index].name
        var project = project?.trimmingCharacters(in: .whitespacesAndNewlines)
        if project?.isEmpty == true { throw HallError("Type the project’s name first.") }
        if let known = project.flatMap({ typed in projects.first { Self.same($0, typed) } }) { project = known }
        guard state.list[index].ciProject != project else { return }
        if let reason = whyBusy(id) { throw HallError("You can’t change who \(name) is kept for because \(reason).") }
        var text = "You made \(name) free for any agent."
        if let project {
            text = "You kept \(name) for \(project)’s CI."
            if let old = state.list.firstIndex(where: { $0.ciProject.map { Self.same($0, project) } ?? false }) {
                if let reason = whyBusy(state.list[old].id) {
                    throw HallError("\(project)’s CI has \(state.list[old].name) now. You can’t change that because \(reason).")
                }
                state.list[old].ciProject = nil
                text += " \(state.list[old].name) is now free for any agent."
            }
        }
        state.list[index].ciProject = project
        log("kept for", text, [name])
        changed()
    }

    // MARK: Helpers

    func set(_ id: String, _ new: Simulator.State) {
        if let index = simulators.firstIndex(where: { $0.id == id }) { simulators[index].state = new }
        lastTurns[id] = nil; fingers[id] = nil
    }
    func changed() { changes += 1; save() }
    func saveNow() throws { try storage.save(state) }
    func save() {
        do { try saveNow() } catch { notice = "Couldn’t save. \(error.localizedDescription)" }
    }
    /// Keeps something in the record that isn't about one simulator, such as pairing a phone.
    public func note(_ kind: String, _ text: String) { log(kind, text) }
    func log(_ kind: String, _ text: String, _ simulators: [String] = [], agent: Agent? = nil, result: String? = nil) {
        let event = Event(time: clock.now, kind: kind, text: text, agent: agent, simulators: simulators, result: result)
        record.append(event)
        do { try storage.append(event) } catch { notice = "Couldn’t save the history. \(error.localizedDescription)" }
    }
    nonisolated static func same(_ a: String, _ b: String) -> Bool { a.compare(b, options: .caseInsensitive) == .orderedSame }
    static func join(_ names: [String]) -> String { names.formatted(.list(type: .and).locale(Locale(identifier: "en_US"))) }

    #if TEST_BUILD
    /// Puts made-up turns, places and list entries in, from a file outside the app.
    public func load(list: [ListedSimulator], turns: [Turn], waiting: [Request], holds: [String: Hold], events: [Event]?) {
        state.list = list; state.turns = turns; state.waiting = waiting; state.holds = holds; state.leaving = []; state.ending = []
        if let events { record = events }
        rememberHoldings()
        changed()
    }
    #endif
}
