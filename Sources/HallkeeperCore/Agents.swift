import Foundation

/// Agents taking turns. Raafay never waits here: see `start` and `takeOverQuestion`.
extension Hall {
    /// At once, for the whole Mac. Never two of the same role.
    static let mostTurns = 2

    // MARK: Asking

    /// Joins the line, and begins at once if nothing is in the way. Afterwards the agent has a turn or a place.
    public func ask(_ asked: Agent, for names: [String], session asking: Session) throws {
        var agent = asked
        agent.project = projects.first { Self.same($0, asked.project) } ?? asked.project
        // One whose session has just closed shouldn't keep the next session out until the next look.
        endTurns()
        // Whoever could go already goes before this one joins.
        beginTurns()
        func refuse(_ session: Session?, _ what: String) -> HallError {
            HallError(session == asking ? "You already have \(what)." : "\(full(agent)) already has \(what), in another session that is still open.")
        }
        if let turn = state.turns.first(where: { $0.agent.isSame(as: agent) }) { throw refuse(turn.session, "a turn") }
        if let place = state.waiting.first(where: { $0.agent.isSame(as: agent) }) { throw refuse(place.session, "a place in line") }
        var ids: [String] = []
        for name in names {
            let simulator = try find(name)
            if let project = simulator.ciProject, agent.role != .ci || !Self.same(project, agent.project) {
                throw HallError("\(simulator.name) is kept for \(project)’s CI, so you can never get it. \(others(than: agent))")
            }
            if problem == nil && hasRead && self.simulator(simulator.id) == nil { throw HallError("\(simulator.name) isn’t on this Mac right now, so nobody can use it.") }
            guard !ids.contains(simulator.id) else { throw HallError("You named \(simulator.name) twice.") }
            ids.append(simulator.id)
        }
        let request = Request(agent: agent, simulators: ids, session: asking)
        // CI goes ahead of the others, but not ahead of anyone Raafay moved, or of CI runs that came first.
        let index = agent.role == .ci ? state.waiting.lastIndex { $0.isMoved == true || $0.agent.role == .ci }.map { $0 + 1 } ?? 0 : state.waiting.count
        // Whoever is only waiting for a simulator to be handed over is next, also when CI joins right then.
        let next = line().filter(\.isHeld).map(\.request), isNext = { (one: Request) in next.contains { $0.id == one.id } }
        let ahead = Array(state.waiting[..<index]), behind = Array(state.waiting[index...])
        state.waiting = ahead + behind.filter(isNext) + [request] + behind.filter { !isNext($0) }
        let listed = ids.map(name(of:))
        log("asked", "\(agent.title) asked for a turn\(ids.isEmpty ? " without a simulator" : " with \(Self.join(listed))").", listed, agent: agent)
        beginTurns()
        if state.waiting.contains(where: { $0.id == request.id }) {
            log("waiting", "\(agent.title) is waiting: \(whyWaiting(request.id) ?? "its turn is about to begin").", listed, agent: agent)
        }
        changed()
    }

    public func leave(_ request: Request) {
        guard state.waiting.contains(where: { $0.id == request.id }) else { return }
        state.waiting.removeAll { $0.id == request.id }
        log("left", "\(request.agent.title) left the line.", request.simulators.map(name(of:)), agent: request.agent)
        changed()
        beginTurns()
    }

    /// One on the list, by its name or its ID.
    private func find(_ name: String) throws -> ListedSimulator {
        if let found = state.list.first(where: { Self.same($0.name, name) || Self.same($0.id, name) }) { return found }
        throw HallError("There is no simulator called “\(name)” on the list. \(others(than: nil))")
    }
    private func others(than agent: Agent?) -> String {
        let names = state.list.filter { $0.ciProject == nil || (agent?.role == .ci && Self.same($0.ciProject!, agent!.project)) }.map(\.name)
        return names.isEmpty ? "No simulator is there for you right now." : "You can ask for \(Self.join(names))."
    }

    // MARK: Who goes next

    /// Begins every turn that can begin, in order.
    func beginTurns() {
        guard hasRead, problem == nil else { return }
        let moving = state.leaving.union(stopping)
        handedOver = handedOver.filter { moving.contains($0.key) }.merging(moving.map { ($0, clock.awake) }) { old, _ in old }
        for request in state.waiting where whyWaiting(request.id) == nil { begin(request) }
    }

    /// Why this one can't begin yet, or nil when it can.
    public func whyWaiting(_ id: String) -> String? { line().first { $0.request.id == id }?.why }

    /// Everyone in line, with why they can't begin yet. `isHeld` means that only a moment is in the way,
    /// such as a simulator that is shutting down, so nobody behind gets that place or that role.
    private func line() -> [(request: Request, why: String?, isHeld: Bool)] {
        var held: [Request] = []
        return state.waiting.indices.map { index in
            let request = state.waiting[index]
            if let why = obstacle(index, held) { return (request, why, false) }
            guard let why = moment(request) else { return (request, nil, false) }
            held.append(request)
            return (request, why, true)
        }
    }
    /// A simulator is handed over in seconds. One that takes longer than this is stuck, and nobody waits for it.
    static let handoverLimit: TimeInterval = 120
    private func isHandedOver(_ id: String) -> Bool {
        (state.leaving.contains(id) || stopping.contains(id)) && clock.awake - (handedOver[id] ?? clock.awake) < Self.handoverLimit
    }

    /// Something that lasts until somebody else is done, or longer.
    private func obstacle(_ index: Int, _ held: [Request]) -> String? {
        let request = state.waiting[index]
        for id in request.simulators {
            let name = name(of: id)
            if let ahead = state.waiting[..<index].first(where: { $0.simulators.contains(id) }) { return "\(ahead.agent.title) is ahead and waits for \(name) too" }
            if isHandedOver(id) { continue }
            switch status(of: id) {
            case .yours: return "a person is using \(name)"
            case .inUse(let turn): return "\(turn.agent.title) is using \(name)"
            case .outside: return "\(name) is outside the line: it was started some other way, and has to be shut down first"
            case .free, .freeForCI:
                if state.leaving.contains(id) || starting.contains(id) || stopping.contains(id) { return "\(name) is still shutting down" }
                if simulator(id) == nil { return "\(name) isn’t on this Mac right now" }
            }
        }
        if let same = state.turns.first(where: { $0.agent.role == request.agent.role }) { return "another \(request.agent.role.title) turn is running, for \(same.agent.project)" }
        if state.turns.count >= Self.mostTurns { return "two turns are running, and that is the most at once" }
        if let next = held.first(where: { $0.agent.role == request.agent.role }) ?? (state.turns.count + held.count >= Self.mostTurns ? held.first : nil) {
            return "\(next.agent.title) is next and begins in a moment"
        }
        if let problem { return "Xcode’s simulators can’t be read. \(problem)" }
        return hasRead ? nil : "Hallkeeper has just opened"
    }
    /// Something that is over in seconds.
    private func moment(_ request: Request) -> String? {
        if let id = request.simulators.first(where: isHandedOver) { return "\(name(of: id)) is still shutting down" }
        // A turn whose builds are still being stopped isn't quite over.
        let isFull = state.turns.count + state.ending.count >= Self.mostTurns
        guard let last = state.ending.first(where: { isFull || $0.agent.role == request.agent.role }) else { return nil }
        return "the builds of \(last.agent.title)’s turn are still being stopped"
    }

    private func begin(_ request: Request) {
        let turn = Turn(id: request.id, agent: request.agent, simulators: request.simulators,
                        endsAwake: clock.awake + Double(minutes(for: request.agent.role)) * 60, session: request.session, began: processes.now)
        state.waiting.removeAll { $0.id == request.id }
        state.turns.append(turn)
        hold(turn)
        // Taken before anything else can happen, so nobody can slip in between.
        starting.formUnion(turn.simulators)
        let names = turn.simulators.map(name(of:))
        log("started", "\(turn.agent.title) began its turn\(names.isEmpty ? "" : " with \(Self.join(names))").", names, agent: turn.agent)
        changed()
        for id in turn.simulators {
            Task {
                starting.remove(id)
                // It may be over already, or have lost this one.
                guard state.turns.contains(where: { $0.id == turn.id && $0.simulators.contains(id) }) else { return await finishLeaving(id) }
                do { try await run(id) { try await host.start(id) } } catch {
                    guard state.turns.contains(where: { $0.id == turn.id }) else { return }
                    tell(turn.agent, turn.session, error.localizedDescription + " You still have it. Use “restart” to try again.")
                    changed()
                }
            }
        }
    }

    // MARK: An agent's simulators

    /// Does something slow with a simulator of a turn. If the turn ends meanwhile, it is shut down right afterwards.
    private func run(_ id: String, _ work: () async throws -> Void) async throws {
        guard starting.insert(id).inserted else { throw HallError("\(name(of: id)) is still starting.") }
        defer {
            starting.remove(id)
            if state.leaving.contains(id) {
                // It may have got halfway, whatever was last seen. Shutting down one that is off does no harm.
                set(id, .running)
                Task { await finishLeaving(id) }
            }
        }
        changes += 1
        do {
            try await work()
            set(id, .running)
            changes += 1
        } catch {
            changes += 1
            throw HallError("\(name(of: id)) didn’t start. \(error.localizedDescription)")
        }
    }

    /// Shuts it down if it is running, and starts it.
    public func restart(_ name: String, in turn: Turn) async throws {
        let id = try held(name, in: turn)
        try await run(id) {
            if simulator(id)?.state != .shutDown { try await host.shutDown(id) }
            try await host.start(id)
        }
    }

    /// Erases every app and all data on it, and starts it again.
    public func reset(_ name: String, in turn: Turn) async throws {
        guard turn.agent.role == .qa else { throw HallError("Only QA can reset a simulator.") }
        let id = try held(name, in: turn)
        try await run(id) {
            if simulator(id)?.state != .shutDown { try await host.shutDown(id) }
            // It may have been taken over while it shut down, and its data is a person's business then.
            guard state.turns.contains(where: { $0.id == turn.id && $0.simulators.contains(id) }) else {
                if state.holds[id] != nil { try await host.start(id) }
                return
            }
            try await host.erase(id)
            log("reset", "\(turn.agent.title) reset \(self.name(of: id)), which erased everything on it.", [self.name(of: id)], agent: turn.agent)
            try await host.start(id)
        }
    }

    private func held(_ name: String, in turn: Turn) throws -> String {
        guard let id = turn.simulators.first(where: { Self.same($0, name) || Self.same(self.name(of: $0), name) }) else {
            throw HallError("“\(name)” isn’t part of your turn. " + (turn.simulators.isEmpty ? "Your turn has no simulator." : "You have \(Self.join(turn.simulators.map(self.name(of:))))."))
        }
        return id
    }
    public func isStarting(_ turn: Turn) -> Bool { turn.simulators.contains { starting.contains($0) } }

    // MARK: Ending

    /// The agent gives its turn back. `result` is "passed" or "failed", where that applies.
    public func finish(_ turn: Turn, result: String?) {
        log("finished", "\(turn.agent.title) finished its turn\(result.map { ": \($0)" } ?? "").", turn.simulators.map(name(of:)), agent: turn.agent, result: result)
        end(turn)
    }

    /// Ends the turns and places whose time is up or whose session is gone. Also remembers the builds of the others.
    func endTurns() {
        for turn in state.turns {
            if let session = turn.session, !processes.isOpen(session) {
                stop(turn, "its session closed", "Your earlier session closed, so its turn ended.")
            } else if clock.awake >= turn.endsAwake {
                let minutes = minutes(for: turn.agent.role)
                stop(turn, "its \(minutes) minutes ran out", "Your turn ended because its \(minutes) minutes ran out.")
            } else if let session = turn.session, let index = state.turns.firstIndex(where: { $0.id == turn.id }) {
                // One seen before stays until it is over. While its session closes, nothing says any more whose it is.
                let builds = builds(of: turn, session).union((turn.builds ?? []).filter(processes.isOpen))
                if builds != state.turns[index].builds ?? [] { state.turns[index].builds = builds; save() }
            }
        }
        for request in state.waiting {
            guard let session = request.session, !processes.isOpen(session) else { continue }
            state.waiting.removeAll { $0.id == request.id }
            tell(request.agent, request.session, "Your earlier session closed, so it lost its place in line.")
            log("left", "\(request.agent.title) left the line because its session closed.", request.simulators.map(name(of:)), agent: request.agent)
            changed()
        }
        for turn in state.ending where !cleaning.contains(turn.id) { Task { await clean(turn) } }
    }

    private func stop(_ turn: Turn, _ why: String, _ message: String) {
        log("stopped", "\(turn.agent.title)’s turn was stopped because \(why).", turn.simulators.map(name(of:)), agent: turn.agent)
        tell(turn.agent, turn.session, message + " Hallkeeper is stopping its builds\(turn.simulators.isEmpty ? "" : " and shutting its simulators down").")
        end(turn)
    }

    /// Takes the turn away. Its builds are stopped first and then its simulators shut down, except `keeping`.
    func end(_ turn: Turn, keeping kept: String? = nil) {
        guard var over = state.turns.first(where: { $0.id == turn.id }) else { return }
        state.turns.removeAll { $0.id == turn.id }
        over.simulators.removeAll { $0 == kept }
        // The others are the agent's until they are off.
        if let kept { release(kept) }
        state.leaving.formUnion(over.simulators)
        if over.session != nil { state.ending.append(over) }
        changed()
        Task {
            await clean(over)
            for id in over.simulators { await finishLeaving(id) }
        }
        beginTurns()
    }

    /// The Xcode builds that certainly belong to this turn: its session began them after the turn did.
    private func builds(of turn: Turn, _ session: Session) -> Set<MacProcess> {
        processes.builds(of: session).filter { $0.began >= turn.began ?? .infinity }
    }

    private func clean(_ turn: Turn) async {
        guard state.ending.contains(where: { $0.id == turn.id }), cleaning.insert(turn.id).inserted, let session = turn.session else { return }
        defer { cleaning.remove(turn.id) }
        func mine() -> Set<MacProcess> { (turn.builds ?? []).filter(processes.isOpen).union(builds(of: turn, session)) }
        func hasAnother() -> Bool { state.turns.contains { $0.session == session } }
        var left = Set<MacProcess>()
        if hasAnother() {
            // The same session has another turn, and a build doesn't say which of the two it is for.
            left = mine()
        } else {
            // What ran the builds may have another one to start, once the first is gone.
            for round in 0..<3 {
                let found = mine().subtracting(left)
                guard !found.isEmpty, round == 0 || !hasAnother() else { break }
                left.formUnion(await processes.stop(found))
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
        // Nothing says whose these are. They may be this turn's, so they are named, and nobody else's are.
        let since = turn.began ?? .infinity, strays = await processes.strayBuilds(since: since)
        let others = (state.turns + state.ending).filter { $0.id != turn.id }
        let known = others.flatMap { one in (one.builds ?? []).union(one.session.map { $0 == session ? [] : processes.builds(of: $0) } ?? []) }
        left.formUnion(strays.filter { $0.began >= since && processes.isOpen($0) }.subtracting(known))
        state.ending.removeAll { $0.id == turn.id }
        if !left.isEmpty {
            let numbers = Self.join(left.map { String($0.pid) }.sorted())
            let text = "Hallkeeper left \(left.count == 1 ? "an Xcode build" : "\(left.count) Xcode builds") running after \(turn.agent.title)’s turn, because it couldn’t be sure whose \(left.count == 1 ? "it is" : "they are") or couldn’t stop \(left.count == 1 ? "it" : "them"). Process \(numbers)."
            log("left running", text, agent: turn.agent)
            notice = text
            let one = left.count == 1
            tell(turn.agent, session, "\(one ? "An Xcode build" : "\(left.count) Xcode builds") may still be running after your turn: process \(numbers). Hallkeeper couldn’t be sure whose \(one ? "it is" : "they are"), or couldn’t stop \(one ? "it" : "them"). \(one ? "Check first whether it is yours, and stop it only then." : "Check first which of them are yours, and stop only those.")")
        }
        changed()
        // Whoever stopped the builds, its simulators can go now.
        for id in turn.simulators { await finishLeaving(id) }
        beginTurns()
    }

    // MARK: Time limits

    public func minutes(for role: Role) -> Int { state.limits[role.rawValue] ?? role.usualMinutes }

    /// Counts for running turns too.
    public func setMinutes(_ new: Int, for role: Role) {
        let new = max(5, new), change = new - minutes(for: role)
        guard change != 0 else { return }
        state.limits[role.rawValue] = new
        for index in state.turns.indices where state.turns[index].agent.role == role { state.turns[index].endsAwake += Double(change) * 60 }
        changed()
    }

    // MARK: Telling agents

    /// Kept until the agent has read it, in this session or a later one.
    func tell(_ agent: Agent, _ session: Session?, _ text: String, crash: String? = nil, times: Int? = nil) {
        state.messages.append(Message(id: UUID().uuidString, agent: agent, session: session, time: clock.now, text: text, crash: crash, times: times))
        // An agent that never comes back shouldn't fill the file, and many crashes shouldn't push out why its turn ended.
        let own = state.messages.filter { $0.agent.isSame(as: agent) }
        let old = (own.filter { $0.crash == nil }.dropLast(20) + own.filter { $0.crash != nil }.dropLast(5)).map(\.id)
        state.messages.removeAll { old.contains($0.id) }
    }
    /// After a restart of the Mac.
    func forget(_ agent: Agent, _ session: Session?, _ what: String) {
        tell(agent, session, "The Mac restarted, so your \(what).")
        log("stopped", "\(agent.title)’s \(what) because the Mac restarted.", agent: agent)
    }

    public func messages(for session: Session, _ agents: [Agent]) -> [Message] {
        state.messages.filter { message in message.session == session || agents.contains { $0.isSame(as: message.agent) } }
    }
    /// The agent has read these, so they aren't said again.
    public func told(_ ids: [String], session: Session) {
        state.messages.removeAll { ids.contains($0.id) }
        for index in state.turns.indices where ids.contains(state.turns[index].id) && state.turns[index].session == session { state.turns[index].isTold = true }
        changed()
    }

    public func full(_ agent: Agent) -> String { [agent.title, agent.story].compactMap { $0 }.joined(separator: ", ") }
}
