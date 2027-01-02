import Foundation
import HallkeeperCommand
import HallkeeperCore

/// Answers agents in words. The rules are in `Hall`.
@MainActor struct Desk {
    let hall: Hall

    func answer(_ question: Question, session: Session) async -> Answer {
        if question.action == .told { hall.told(question.names, session: session); return Answer("") }
        let named = question.role.flatMap(Role.init).flatMap { role in question.project.map { Agent(role: role, project: $0, story: question.story) } }
        var answer: Answer
        do { answer = try await act(question, named, session) } catch { answer = Answer(error.localizedDescription, exit: .refused) }
        if question.action == .holding {
            // Only the command tells the agent for good. This is a first hint of why it is stopped, and a crash isn't a reason.
            answer.text = hall.messages(for: session, []).filter { $0.crash == nil }.map(\.text).joined(separator: "\n")
            return answer
        }
        guard !answer.isPending else { return answer }
        // Whatever the agent missed comes first.
        let own = (hall.state.turns.filter { $0.session == session }.map(\.agent) + hall.state.waiting.filter { $0.session == session }.map(\.agent))
        let missed = hall.messages(for: session, own + [named].compactMap { $0 })
        answer.text = (missed.map(\.text) + [answer.text]).joined(separator: "\n")
        answer.told += missed.map(\.id)
        return answer
    }

    private func act(_ question: Question, _ named: Agent?, _ session: Session) async throws -> Answer {
        func mine<T>(_ all: [T], _ who: (T) -> (agent: Agent, session: Session?)) throws -> T? {
            let found = all.filter { who($0).session == session && named?.isSame(as: who($0).agent) != false }
            guard found.count < 2 else { throw HallError("This session has more than one. Say which with --role, --project and --story.") }
            return found.first
        }
        func turn() throws -> Turn? { try mine(hall.state.turns) { ($0.agent, $0.session) } }
        func place() throws -> Request? { try mine(hall.state.waiting) { ($0.agent, $0.session) } }
        func needTurn() throws -> Turn {
            if let turn = try turn() { return turn }
            throw HallError(try place() == nil ? "You have no turn." : "Your turn hasn’t begun yet.")
        }

        switch question.action {
        case .ask:
            guard let agent = named else { throw HallError("Say who you are with --role and --project.") }
            try hall.ask(agent, for: question.names, session: session)
            if let turn = hall.state.turns.first(where: { $0.session == session && $0.agent.isSame(as: agent) }) { return begun(turn) }
            guard let place = hall.state.waiting.first(where: { $0.session == session && $0.agent.isSame(as: agent) }) else { return Answer("You have no turn.", exit: .refused) }
            return Answer("You are number \(number(place)) in line. \(why(place))\nRun “{me} wait” in the background. It ends when your turn begins.", exit: .waiting)
        case .wait:
            // A turn first: with a turn and a place, the turn that just began is the news.
            let turns = hall.state.turns.filter { $0.session == session && named?.isSame(as: $0.agent) != false }
            if let new = turns.first(where: { $0.isTold != true }) { return begun(new) }
            if let place = hall.state.waiting.first(where: { $0.session == session && named?.isSame(as: $0.agent) != false }) {
                return Answer("You are number \(number(place)) in line. \(why(place))", exit: .waiting, isPending: true)
            }
            if let turn = turns.first { return begun(turn) }
            return Answer("You have no turn and no place in line.", exit: .refused)
        case .done:
            let turn = try needTurn()
            hall.finish(turn, result: question.result)
            return Answer("You gave your turn back.\(turn.simulators.isEmpty ? "" : " Its simulators are being shut down.")")
        case .leave:
            guard let place = try place() else { throw HallError(try turn() == nil ? "You have no place in line." : "Your turn has already begun. Use “done” to give it back.") }
            hall.leave(place)
            return Answer("You left the line.")
        case .restart:
            let turn = try needTurn()
            try await hall.restart(question.names[0], in: turn)
            return Answer("\(name(question, turn)) is running.")
        case .reset:
            let turn = try needTurn()
            try await hall.reset(question.names[0], in: turn)
            return Answer("\(name(question, turn)) was erased and is running again.")
        case .add, .remove:
            guard let agent = try named ?? turn()?.agent ?? place()?.agent else { throw HallError("Say who you are with --role and --project, because this goes into the history.") }
            return try change(question, agent)
        case .list: return Answer(list(session))
        case .holding:
            let held = hall.state.turns.filter { $0.session == session }
            return Answer("", simulators: held.isEmpty ? nil : held.flatMap(\.simulators).map { .init(id: $0, name: hall.name(of: $0)) })
        case .told: return Answer("")
        }
    }

    private func name(_ question: Question, _ turn: Turn) -> String {
        turn.simulators.map(hall.name(of:)).first { $0.caseInsensitiveCompare(question.names[0]) == .orderedSame } ?? hall.name(of: question.names[0].uppercased())
    }
    private func number(_ request: Request) -> Int { (hall.state.waiting.firstIndex { $0.id == request.id } ?? 0) + 1 }
    private func why(_ request: Request) -> String { "You are waiting because \(hall.whyWaiting(request.id) ?? "your turn is about to begin")." }

    /// Waits a moment for the simulators, but the agent hears of its turn within 10 seconds of its beginning.
    private func begun(_ turn: Turn) -> Answer {
        let isStarting = hall.isStarting(turn)
        if isStarting && (turn.isTold == true || hall.processes.now - (turn.began ?? 0) < 6) { return Answer("", isPending: true) }
        let minutes = max(0, Int((turn.endsAwake - hall.clock.awake) / 60))
        var lines = ["It is your turn, for \(minutes) more \(minutes == 1 ? "minute" : "minutes"). Use “{me} done” as soon as you are finished."]
        lines += turn.simulators.map { id in
            let simulator = hall.simulator(id)
            let state = simulator?.state == .running ? "running" : isStarting ? "still starting" : "not running"
            return "\(hall.name(of: id)), \(simulator?.system ?? "iOS"), ID \(id), \(state)"
        }
        if isStarting { lines.append("Run “{me} wait” again to know when everything is running.") }
        return Answer(lines.joined(separator: "\n"), told: [turn.id])
    }

    private func change(_ question: Question, _ agent: Agent) throws -> Answer {
        let wanted = question.names[0]
        func isIt(_ id: String, _ name: String) -> Bool { [id, name].contains { $0.caseInsensitiveCompare(wanted) == .orderedSame } }
        let listed = hall.state.list.first { isIt($0.id, $0.name) }
        if question.action == .remove {
            guard let listed else { throw HallError("There is no simulator called “\(wanted)” on the list.") }
            try hall.remove(listed.id, by: agent)
            return Answer("\(listed.name) is off the list. It wasn’t deleted.")
        }
        let found = hall.simulators.filter { isIt($0.id, $0.name) }
        if let listed, found.allSatisfy({ $0.id == listed.id }) { return Answer("\(listed.name) is already on the list.") }
        guard let simulator = found.first else { throw HallError("There is no simulator called “\(wanted)” on this Mac. Hallkeeper never creates one.") }
        guard found.count == 1 || listed != nil else {
            throw HallError("There are \(found.count) called “\(wanted)”. Use an ID instead: " + found.map { "\($0.id) (\($0.system))" }.joined(separator: ", "))
        }
        try hall.add(found.first { $0.id != listed?.id }?.id ?? simulator.id, by: agent)
        return Answer("\(simulator.name) is on the list.")
    }

    private func list(_ session: Session) -> String {
        var lines = ["Simulators:"]
        lines += hall.rows.map { row in
            // To an agent, “yours” would mean its own.
            let status = row.status == .yours ? "In use by a person" : row.status.title
            let own = hall.state.turns.contains { $0.session == session && $0.simulators.contains(row.id) } ? "yours" : nil
            return "  \(row.name), \(hall.simulator(row.id)?.system ?? "iOS version not found"): " + [status, row.detail, own].compactMap { $0 }.joined(separator: " · ")
        }
        if hall.rows.isEmpty { lines.append("  None yet.") }
        if !hall.building.isEmpty { lines += ["Turns without a simulator:"] + hall.building.map { "  \(hall.describe($0))" + ($0.session == session ? " · yours" : "") } }
        if !hall.state.waiting.isEmpty {
            lines.append("In line:")
            for (index, place) in hall.state.waiting.enumerated() {
                lines.append("  \(index + 1). \(hall.full(place.agent))\(place.session == session ? " (you)" : ""). \(hall.needs(place)). Waiting because \(hall.whyWaiting(place.id) ?? "its turn is about to begin").")
            }
        }
        if let problem = hall.problem { lines.append("Xcode’s simulators can’t be read right now. \(problem)") }
        return lines.joined(separator: "\n")
    }
}
