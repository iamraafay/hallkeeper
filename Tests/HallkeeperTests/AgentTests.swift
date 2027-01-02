import XCTest
@testable import HallkeeperCore
@testable import HallkeeperUI

/// Agents taking turns, by criterion number in the story.
@MainActor final class AgentTests: XCTestCase {
    private let free = #"{"simulators": [{"name": "A"}, {"name": "B"}, {"name": "C", "ciProject": "Example"}, {"name": "D"}]}"#
    private func session(_ number: Int32) -> Session { Session(pid: number, began: 1) }
    private func agent(_ role: Role, _ project: String = "Example", _ story: String? = nil) -> Agent { Agent(role: role, project: project, story: story) }
    private func running(_ hall: Hall) -> [String] { hall.state.turns.map(\.agent.title) }
    private func line(_ hall: Hall) -> [String] { hall.state.waiting.map(\.agent.title) }
    private func said(_ hall: Hall, _ number: Int32, _ agents: [Agent] = []) -> [String] { hall.messages(for: session(number), agents).map(\.text) }
    private func build(_ pid: Int32, _ began: TimeInterval = 1001) -> MacProcess { MacProcess(pid: pid, began: began) }

    // 13, 14 and 18
    func testATurnStartsItsSimulatorsAndNobodyElseGetsThem() async throws {
        let scene = try await Scene(free), hall = scene.hall
        try hall.ask(agent(.qa, "Example", "012"), for: ["a", "B"], session: session(1))
        XCTAssertEqual(running(hall), ["QA, Example"]); XCTAssertEqual(hall.state.turns[0].simulators, [scene.id("A"), scene.id("B")])
        XCTAssertEqual(scene.status("A").title, "In use")
        try await eventually("both run") { let (a, b) = (try await scene.state("A"), try await scene.state("B")); return a == .running && b == .running }
        try hall.ask(agent(.builder, "Notes"), for: ["A"], session: session(2))
        XCTAssertEqual(line(hall), ["Builder, Notes"])
        XCTAssertEqual(hall.whyWaiting(hall.state.waiting[0].id), "QA, Example is using A")
        let refused = await text { try await hall.start(scene.id("A")) }
        XCTAssertEqual(refused, "An agent is using A.")
        // Given back: shut down first, and then started again for the next one.
        hall.finish(hall.state.turns[0], result: "passed")
        XCTAssertEqual(line(hall), ["Builder, Notes"], "not before it is off")
        await eventually("the next turn") { running(hall) == ["Builder, Notes"] && hall.simulator(scene.id("A"))?.state == .running }
        try await eventually("B is off") { try await scene.state("B") == .shutDown }
        XCTAssertEqual(hall.record.map(\.kind), ["asked", "started", "asked", "waiting", "finished", "started"])
        XCTAssertEqual(hall.record[4].result, "passed"); XCTAssertEqual(hall.record[4].agent?.story, "012"); XCTAssertEqual(hall.record[4].simulators, ["A", "B"])
    }

    func testTwoAtMostAndNeverTwoOfOneRole() async throws {
        let scene = try await Scene(free), hall = scene.hall
        try hall.ask(agent(.qa), for: [], session: session(1))
        try hall.ask(agent(.qa, "Notes"), for: ["A"], session: session(2))
        XCTAssertEqual(hall.whyWaiting(hall.state.waiting[0].id), "another QA turn is running, for Example")
        try hall.ask(agent(.ci), for: ["C"], session: session(3))
        XCTAssertEqual(running(hall), ["QA, Example", "CI, Example"])
        try hall.ask(agent(.builder), for: ["B"], session: session(4))
        XCTAssertEqual(hall.whyWaiting(hall.state.waiting.last!.id), "two turns are running, and that is the most at once")
        hall.finish(hall.state.turns[1], result: nil)
        await eventually("the Builder passes the second QA") { running(hall) == ["QA, Example", "Builder, Example"] }
        XCTAssertEqual(line(hall), ["QA, Notes"])
    }

    /// Raafay's own simulators don't use up a place, and wait for nobody.
    func testRaafayTakesNoAgentsPlace() async throws {
        let scene = try await Scene(free), hall = scene.hall
        try await hall.start(scene.id("A")); try await hall.start(scene.id("B"))
        try hall.ask(agent(.qa), for: [], session: session(1)); try hall.ask(agent(.builder), for: ["A"], session: session(2)); try hall.ask(agent(.ci), for: [], session: session(3))
        XCTAssertEqual(running(hall), ["QA, Example", "CI, Example"])
        XCTAssertEqual(hall.whyWaiting(hall.state.waiting[0].id), "a person is using A")
        try await hall.start(scene.id("D"))
        XCTAssertEqual(scene.status("D"), .yours)
    }

    /// Product tries builds like a Builder does, and is a role of its own.
    func testProduct() async throws {
        let scene = try await Scene(free), hall = scene.hall
        try hall.ask(agent(.product), for: ["A"], session: session(1)); try hall.ask(agent(.builder), for: [], session: session(2))
        try hall.ask(agent(.product, "Notes"), for: [], session: session(3)); try hall.ask(agent(.ci), for: [], session: session(4))
        XCTAssertEqual(running(hall), ["Product, Example", "Builder, Example"])
        XCTAssertEqual(line(hall), ["CI, Example", "Product, Notes"])
        hall.finish(hall.state.turns[1], result: nil)
        await eventually("CI") { running(hall) == ["Product, Example", "CI, Example"] }
        hall.finish(hall.state.turns[1], result: nil)
        await eventually("over") { hall.state.ending.isEmpty }
        await hall.refresh()
        XCTAssertEqual(running(hall), ["Product, Example"], "never two at once")
        XCTAssertEqual(line(hall), ["Product, Notes"])
        do { try await hall.reset("A", in: hall.state.turns[0]); XCTFail("only QA can") } catch { XCTAssertEqual(error.localizedDescription, "Only QA can reset a simulator.") }
    }

    // 15
    func testWhoGoesFirst() async throws {
        let scene = try await Scene(free), hall = scene.hall
        try hall.ask(agent(.builder, "First"), for: [], session: session(1)); try hall.ask(agent(.qa, "First"), for: [], session: session(2))
        try hall.ask(agent(.builder, "B1"), for: [], session: session(3))
        try hall.ask(agent(.qa, "Q1"), for: [], session: session(4))
        try hall.ask(agent(.ci, "C1"), for: [], session: session(5))
        try hall.ask(agent(.ci, "C2"), for: [], session: session(6))
        XCTAssertEqual(line(hall), ["CI, C1", "CI, C2", "Builder, B1", "QA, Q1"])
        hall.moveToFront(hall.state.waiting[3].id)
        hall.moveToFront(hall.state.waiting[3].id)
        XCTAssertEqual(line(hall), ["Builder, B1", "QA, Q1", "CI, C1", "CI, C2"], "the latest move goes first")
        try hall.ask(agent(.ci, "C3"), for: [], session: session(7))
        XCTAssertEqual(line(hall), ["Builder, B1", "QA, Q1", "CI, C1", "CI, C2", "CI, C3"])
    }

    // 15 and 16
    /// One agent is at work, and another has just given A back. The first in line wants it, and somebody else wants the place.
    private func handingOver(_ scene: Scene, to first: Agent) async throws {
        let hall = scene.hall
        try hall.ask(agent(.builder), for: [], session: session(1)); try hall.ask(agent(.qa), for: ["A"], session: session(2))
        await eventually("it runs") { !hall.isStarting(hall.state.turns[1]) && hall.simulator(scene.id("A"))?.state == .running }
        try hall.ask(first, for: ["A"], session: session(3))
        scene.host.delay = .milliseconds(300)
        hall.finish(hall.state.turns[1], result: nil)
    }
    func testNobodyOvertakesWhileASimulatorIsHandedOver() async throws {
        let scene = try await Scene(free), hall = scene.hall
        try await handingOver(scene, to: agent(.qa, "First"))
        try hall.ask(agent(.product, "Later"), for: ["B"], session: session(4)); try hall.ask(agent(.ci, "Later"), for: [], session: session(5))
        await hall.refresh()
        XCTAssertEqual(running(hall), ["Builder, Example"])
        XCTAssertEqual(hall.whyWaiting(hall.state.waiting.first { $0.agent.role == .product }!.id), "QA, First is next and begins in a moment")
        await scene.keepsUp("the first in line") { running(hall).count == 2 }
        XCTAssertEqual(running(hall), ["Builder, Example", "QA, First"], "also not by CI that joined only now"); XCTAssertEqual(line(hall), ["CI, Later", "Product, Later"])
    }
    /// With a place free for both, nobody has to wait for the other.
    func testAFreePlaceIsStillUsedMeanwhile() async throws {
        let scene = try await Scene(free), hall = scene.hall
        try await handingOver(scene, to: agent(.qa, "First"))
        hall.finish(hall.state.turns[0], result: nil)
        try hall.ask(agent(.qa, "Later"), for: [], session: session(4)); try hall.ask(agent(.product, "Later"), for: ["B"], session: session(5))
        await eventually("the other place") { running(hall) == ["Product, Later"] }
        XCTAssertEqual(hall.simulator(scene.id("A"))?.state, .running, "A is still on its way")
        await scene.keepsUp("the first in line") { running(hall).count == 2 }
        XCTAssertEqual(running(hall), ["Product, Later", "QA, First"]); XCTAssertEqual(line(hall), ["QA, Later"], "its role was held too")
    }
    func testTwoInLineAndOneMovedToTheFront() async throws {
        let scene = try await Scene(free), hall = scene.hall
        try await handingOver(scene, to: agent(.qa, "First"))
        try hall.ask(agent(.product, "Moved"), for: ["A"], session: session(4))
        hall.moveToFront(hall.state.waiting[1].id)
        try hall.ask(agent(.ci, "Later"), for: [], session: session(5))
        await scene.keepsUp("the one that was moved") { running(hall).count == 2 }
        XCTAssertEqual(running(hall), ["Builder, Example", "Product, Moved"]); XCTAssertEqual(line(hall), ["CI, Later", "QA, First"])
    }
    /// CI that was there before keeps its place ahead of the others.
    func testCIThatWaitedAlreadyGoesFirst() async throws {
        let scene = try await Scene(free), hall = scene.hall
        try hall.ask(agent(.builder), for: [], session: session(1)); try hall.ask(agent(.qa), for: ["A"], session: session(2))
        try hall.ask(agent(.qa, "First"), for: ["A"], session: session(3)); try hall.ask(agent(.ci, "Notes"), for: [], session: session(4))
        hall.finish(hall.state.turns[1], result: nil)
        await scene.keepsUp("CI") { running(hall).count == 2 }
        XCTAssertEqual(running(hall), ["Builder, Example", "CI, Notes"])
    }
    func testAPlaceIsntHeldForEver() async throws {
        let scene = try await Scene(free), hall = scene.hall
        try await handingOver(scene, to: agent(.qa, "First"))
        scene.host.delay = .seconds(1000)
        hall.finish(hall.state.turns[0], result: nil)
        try hall.ask(agent(.builder), for: ["B"], session: session(1))
        await eventually("the Builder") { running(hall) == ["Builder, Example"] }
        // This one never gets off.
        let stuck = try await Scene(free), other = stuck.hall
        try other.ask(agent(.builder), for: [], session: session(1)); try other.ask(agent(.qa), for: ["A"], session: session(2))
        await eventually("it runs") { !other.isStarting(other.state.turns[1]) && other.simulator(stuck.id("A"))?.state == .running }
        try other.ask(agent(.qa, "First"), for: ["A"], session: session(3))
        stuck.host.delay = .seconds(1000)
        other.finish(other.state.turns[1], result: nil)
        try other.ask(agent(.product), for: [], session: session(4))
        await other.refresh()
        XCTAssertEqual(running(other), ["Builder, Example"])
        stuck.clock.pass(minutes: 2.1)
        await other.refresh()
        XCTAssertEqual(running(other), ["Builder, Example", "Product, Example"])
    }
    /// The same while builds are still being stopped, and when a person gives one back.
    func testAPlaceIsHeldWhileBuildsStopAndWhenAPersonIsDone() async throws {
        let scene = try await Scene(free), hall = scene.hall, me = session(2)
        try hall.ask(agent(.builder), for: [], session: session(1)); try hall.ask(agent(.qa), for: [], session: me)
        scene.processes.running[me] = [build(11)]; scene.processes.slow = .milliseconds(300)
        try hall.ask(agent(.qa, "First"), for: [], session: session(3))
        hall.finish(hall.state.turns[1], result: nil)
        try hall.ask(agent(.ci, "Later"), for: [], session: session(4))
        await scene.keepsUp("the first in line") { running(hall).count == 2 }
        XCTAssertEqual(running(hall), ["Builder, Example", "QA, First"])

        let second = try await Scene(free), other = second.hall
        try await other.start(second.id("A"))
        try other.ask(agent(.builder), for: [], session: session(1)); try other.ask(agent(.qa, "First"), for: ["A"], session: session(2))
        second.host.delay = .milliseconds(300)
        let done = Task { await other.done(with: second.id("A")) }
        try await Task.sleep(for: .milliseconds(50))
        try other.ask(agent(.product, "Later"), for: [], session: session(3)); try other.ask(agent(.ci, "Later"), for: [], session: session(4))
        await done.value
        await second.keepsUp("the first in line") { running(other).count == 2 }
        XCTAssertEqual(running(other), ["Builder, Example", "QA, First"])
    }

    // 16
    func testALaterOneMayGoUnlessItTakesWhatTheEarlierWaitsFor() async throws {
        let scene = try await Scene(free), hall = scene.hall
        try hall.ask(agent(.qa), for: ["A"], session: session(1))
        try hall.ask(agent(.builder), for: ["A", "B"], session: session(2))
        XCTAssertEqual(scene.status("B"), .free, "it holds neither while it waits")
        try hall.ask(agent(.ci, "Notes"), for: ["B"], session: session(3))
        XCTAssertEqual(line(hall), ["Builder, Example"])
        XCTAssertEqual(running(hall), ["QA, Example", "CI, Notes"], "CI goes ahead of a Builder")
        hall.finish(hall.state.turns[1], result: nil)
        await scene.keepsUp("B is free again") { scene.status("B") == .free && hall.state.leaving.isEmpty }
        // Two Builders: the later one wants B only, which the earlier one waits for.
        try hall.ask(agent(.builder, "Notes"), for: ["B"], session: session(4))
        XCTAssertEqual(hall.whyWaiting(hall.state.waiting[1].id), "Builder, Example is ahead and waits for B too")
        try hall.ask(agent(.builder, "Other"), for: ["D"], session: session(5))
        XCTAssertEqual(running(hall), ["QA, Example", "Builder, Other"])
    }

    // 17
    func testWhatIsRefusedAtOnce() async throws {
        let scene = try await Scene(free), hall = scene.hall
        func refusal(_ agent: Agent, _ names: [String], _ number: Int32 = 1) async -> String { await text { try hall.ask(agent, for: names, session: session(number)) } }
        let notes = await refusal(agent(.ci, "Notes"), ["C"])
        XCTAssertEqual(notes, "C is kept for Example’s CI, so you can never get it. You can ask for A, B, and D.")
        let qa = await refusal(agent(.qa), ["C"]), none = await refusal(agent(.qa), ["Z"]), twice = await refusal(agent(.qa), ["A", "a"])
        XCTAssertTrue(qa.hasPrefix("C is kept for Example’s CI")); XCTAssertTrue(none.hasPrefix("There is no simulator called “Z” on the list.")); XCTAssertEqual(twice, "You named A twice.")
        XCTAssertTrue(hall.state.waiting.isEmpty && hall.state.turns.isEmpty && hall.record.isEmpty)
        try hall.ask(agent(.ci, "example"), for: ["C"], session: session(1))
        XCTAssertEqual(running(hall), ["CI, Example"], "one project, however it is written")
    }

    /// An agent is its role, project and story. The same three can't be in two places.
    func testTheSameAgentTwice() async throws {
        let scene = try await Scene(free), hall = scene.hall
        try hall.ask(agent(.qa, "Example", "012"), for: ["A"], session: session(1))
        let same = await text { try hall.ask(agent(.qa, "example", "012"), for: ["B"], session: session(1)) }
        XCTAssertEqual(same, "You already have a turn.")
        let other = await text { try hall.ask(agent(.qa, "Example", "012"), for: ["B"], session: session(2)) }
        XCTAssertEqual(other, "QA, Example, 012 already has a turn, in another session that is still open.")
        try hall.ask(agent(.qa, "Example", "013"), for: ["B"], session: session(2))
        let waits = await text { try hall.ask(agent(.qa, "Example", "013"), for: [], session: session(3)) }
        XCTAssertEqual(waits, "QA, Example, 013 already has a place in line, in another session that is still open.")
        // Once that session is gone, the next one may ask at once.
        scene.processes.closed.insert(session(2))
        try hall.ask(agent(.qa, "Example", "013"), for: ["B"], session: session(3))
        XCTAssertEqual(hall.state.waiting.map(\.session), [session(3)])
        XCTAssertEqual(said(hall, 3, [agent(.qa, "Example", "013")]), ["Your earlier session closed, so it lost its place in line."])
    }

    func testLeavingTheLine() async throws {
        let scene = try await Scene(free), hall = scene.hall
        try hall.ask(agent(.qa), for: ["A"], session: session(1)); try hall.ask(agent(.qa, "Notes"), for: ["A"], session: session(2))
        hall.leave(hall.state.waiting[0])
        XCTAssertTrue(hall.state.waiting.isEmpty)
        XCTAssertEqual(hall.record.last?.text, "QA, Notes left the line.")
    }

    // 18
    func testOneThatShutsDownCanBeStartedAgain() async throws {
        let scene = try await Scene(free), hall = scene.hall
        try hall.ask(agent(.qa), for: ["A"], session: session(1))
        try await eventually("it runs") { try await scene.state("A") == .running && !hall.isStarting(hall.state.turns[0]) }
        scene.host.set(scene.id("A"), .shutDown)
        await hall.refresh()
        XCTAssertEqual(running(hall), ["QA, Example"])
        try await hall.restart("A", in: hall.state.turns[0])
        let state = try await scene.state("A")
        XCTAssertEqual(state, .running)
        let wrong = await text { try await hall.restart("B", in: hall.state.turns[0]) }
        XCTAssertEqual(wrong, "“B” isn’t part of your turn. You have A.")
    }

    func testOneThatDoesntStart() async throws {
        let scene = try await Scene(#"{"simulators": [{"name": "A", "fails": "No space left."}]}"#), hall = scene.hall
        try hall.ask(agent(.qa), for: ["A"], session: session(1))
        await eventually("it is told") { !said(hall, 1).isEmpty }
        XCTAssertEqual(said(hall, 1), ["A didn’t start. No space left. You still have it. Use “restart” to try again."])
        XCTAssertEqual(running(hall), ["QA, Example"])
    }

    /// Ended while its simulator still starts: it is shut down right after, and never handed out running.
    func testEndingWhileItStarts() async throws {
        let scene = try await Scene(free), hall = scene.hall
        scene.host.delay = .milliseconds(200)
        try hall.ask(agent(.qa), for: ["A"], session: session(1))
        try await Task.sleep(for: .milliseconds(50))
        hall.finish(hall.state.turns[0], result: nil)
        try hall.ask(agent(.builder), for: ["A"], session: session(2))
        XCTAssertEqual(line(hall), ["Builder, Example"])
        XCTAssertEqual(hall.whyWaiting(hall.state.waiting[0].id), "A is still shutting down")
        await scene.keepsUp("the next turn") { !hall.state.turns.isEmpty }
        XCTAssertEqual(running(hall), ["Builder, Example"])
        await eventually("it runs for the next one") { hall.simulator(scene.id("A"))?.state == .running }
    }

    /// The same, without the app looking again: the end of the start is enough. Also when it is started again or reset.
    func testEndingWhileItStartsNeedsNoOtherLook() async throws {
        for work in ["begin", "restart", "reset"] {
            let scene = try await Scene(free), hall = scene.hall
            if work == "begin" { scene.host.delay = .milliseconds(200) }
            try hall.ask(agent(.qa), for: ["A"], session: session(1))
            let turn = hall.state.turns[0]
            if work != "begin" {
                await eventually("it runs") { !hall.isStarting(turn) && hall.simulator(scene.id("A"))?.state == .running }
                scene.host.delay = .milliseconds(200)
                Task { work == "restart" ? try await hall.restart("A", in: turn) : try await hall.reset("A", in: turn) }
            }
            try await Task.sleep(for: .milliseconds(50))
            XCTAssertTrue(hall.isStarting(turn), work)
            hall.finish(turn, result: nil)
            try await eventually("A is off after \(work)") { try await scene.state("A") == .shutDown && hall.state.leaving.isEmpty && !hall.isStarting(turn) }
            XCTAssertEqual(scene.status("A"), .free, work); XCTAssertNil(hall.notice, work)
        }
    }

    /// Its builds are stopped first. Only ones that began in this turn, and only its own.
    func testBuildsEndWithTheTurn() async throws {
        let scene = try await Scene(free), hall = scene.hall, me = session(1)
        let early = build(10, 999), mine = build(11), others = build(12)
        scene.processes.running = [me: [early], session(2): [others]]
        try hall.ask(agent(.builder), for: ["A"], session: me)
        scene.processes.running[me]?.insert(mine)
        await hall.refresh()
        XCTAssertEqual(hall.state.turns[0].builds, [mine])
        hall.finish(hall.state.turns[0], result: nil)
        try await eventually("A is off") { try await scene.state("A") == .shutDown && hall.state.ending.isEmpty }
        XCTAssertEqual(scene.processes.stopped, [mine])
        XCTAssertNil(hall.notice)
    }

    /// While a session closes, its build still runs but no longer says whose it is. It was seen before, so it is stopped.
    func testABuildOutlivesItsSession() async throws {
        let scene = try await Scene(free), hall = scene.hall, me = session(1), mine = build(11)
        try hall.ask(agent(.builder), for: [], session: me)
        scene.processes.running[me] = [mine]
        await hall.refresh()
        scene.processes.running[me] = []
        await hall.refresh()
        scene.processes.closed.insert(me)
        await hall.refresh()
        await eventually("over") { hall.state.ending.isEmpty && hall.state.turns.isEmpty }
        XCTAssertEqual(scene.processes.stopped, [mine])
    }

    func testBuildsNobodyCanBeSureOfAreLeftAndNamed() async throws {
        let scene = try await Scene(free), hall = scene.hall, me = session(1)
        // Seen before the session went, and one that began in its last moment.
        try hall.ask(agent(.builder), for: [], session: me)
        scene.processes.running[me] = [build(11)]
        await hall.refresh()
        scene.processes.closed.insert(me); scene.processes.strays = [build(12), build(13, 500)]
        await hall.refresh()
        await eventually("over") { hall.state.ending.isEmpty && hall.state.turns.isEmpty }
        XCTAssertEqual(scene.processes.stopped, [build(11)])
        XCTAssertEqual(hall.notice, "Hallkeeper left an Xcode build running after Builder, Example’s turn, because it couldn’t be sure whose it is or couldn’t stop it. Process 12.")
    }

    /// Its own shell left it behind, and nothing says whose it is. The session is still open.
    func testABuildNobodyCanBeSureOfWhileTheSessionIsOpen() async throws {
        for why in ["done", "time", "taken"] {
            let scene = try await Scene(free), hall = scene.hall, me = session(1)
            try hall.ask(agent(.qa), for: ["A"], session: me); try hall.ask(agent(.builder), for: [], session: session(2))
            await eventually("it runs") { !hall.isStarting(hall.state.turns[0]) && hall.simulator(scene.id("A"))?.state == .running }
            scene.processes.running = [me: [build(11)], session(2): [build(14)]]; scene.processes.strays = [build(12), build(13, 500), build(14)]
            switch why {
            case "done": hall.finish(hall.state.turns[0], result: nil)
            case "time": hall.setMinutes(60, for: .builder); hall.setMinutes(5, for: .qa); scene.clock.pass(minutes: 6); await hall.refresh()
            default: try hall.confirm(try XCTUnwrap(hall.takeOverQuestion(for: scene.id("A"))))
            }
            await eventually("over") { hall.state.ending.isEmpty }
            XCTAssertEqual(scene.processes.stopped, [build(11)], why)
            XCTAssertEqual(hall.notice, "Hallkeeper left an Xcode build running after QA, Example’s turn, because it couldn’t be sure whose it is or couldn’t stop it. Process 12.", why)
            XCTAssertEqual(said(hall, 1).last, "An Xcode build may still be running after your turn: process 12. Hallkeeper couldn’t be sure whose it is, or couldn’t stop it. Check first whether it is yours, and stop it only then.", why)
            XCTAssertFalse(said(hall, 1).contains { $0.contains("builds were stopped") }, why)
        }
    }

    func testSeveralBuildsNobodyCanBeSureOf() async throws {
        let scene = try await Scene(free), hall = scene.hall
        try hall.ask(agent(.builder), for: [], session: session(1))
        scene.processes.strays = [build(12), build(13)]
        hall.finish(hall.state.turns[0], result: nil)
        await eventually("over") { hall.state.ending.isEmpty }
        XCTAssertEqual(said(hall, 1), ["2 Xcode builds may still be running after your turn: process 12 and 13. Hallkeeper couldn’t be sure whose they are, or couldn’t stop them. Check first which of them are yours, and stop only those."])
    }

    /// Such as "xcodebuild a; xcodebuild b".
    func testABuildThatBeginsWhenTheFirstIsStopped() async throws {
        let scene = try await Scene(free), hall = scene.hall, me = session(1)
        try hall.ask(agent(.builder), for: [], session: me)
        scene.processes.running[me] = [build(11)]; scene.processes.next = [build(11): build(12, 1005)]
        hall.finish(hall.state.turns[0], result: nil)
        await eventually("over") { hall.state.ending.isEmpty }
        XCTAssertEqual(scene.processes.stopped, [build(11), build(12, 1005)]); XCTAssertNil(hall.notice)
    }

    func testTwoTurnsInOneSession() async throws {
        let scene = try await Scene(free), hall = scene.hall, me = session(1)
        try hall.ask(agent(.builder), for: [], session: me); try hall.ask(agent(.qa), for: ["A"], session: me)
        scene.processes.running[me] = [build(11)]
        await hall.refresh()
        hall.finish(hall.state.turns[0], result: nil)
        await eventually("over") { hall.state.ending.isEmpty }
        XCTAssertEqual(scene.processes.stopped, [], "it may be for the other turn")
        XCTAssertTrue(hall.notice?.contains("Process 11.") == true)
        hall.finish(hall.state.turns[0], result: nil)
        await eventually("both over") { hall.state.ending.isEmpty && hall.state.turns.isEmpty }
        XCTAssertEqual(scene.processes.stopped, [build(11)])
    }

    // 19
    func testTimeRunsOutOnlyWhileAwake() async throws {
        let scene = try await Scene(free), hall = scene.hall
        XCTAssertEqual(Role.allCases.map(hall.minutes), [30, 15, 60, 30])
        try hall.ask(agent(.ci), for: ["C"], session: session(1))
        try hall.ask(agent(.builder), for: [], session: session(2))
        scene.clock.pass(minutes: 14.9); scene.clock.sleep(minutes: 600)
        await hall.refresh()
        XCTAssertEqual(running(hall), ["CI, Example", "Builder, Example"])
        scene.clock.pass(minutes: 0.2)
        await hall.refresh()
        XCTAssertEqual(running(hall), ["Builder, Example"])
        XCTAssertEqual(said(hall, 1), ["Your turn ended because its 15 minutes ran out. Hallkeeper is stopping its builds and shutting its simulators down."])
        XCTAssertEqual(hall.record.last?.text, "CI, Example’s turn was stopped because its 15 minutes ran out.")
        try await eventually("C is off") { try await scene.state("C") == .shutDown }
    }

    func testChangingATimeLimit() async throws {
        let scene = try await Scene(free), hall = scene.hall
        try hall.ask(agent(.builder), for: [], session: session(1))
        scene.clock.pass(minutes: 20)
        hall.setMinutes(35, for: .builder)
        XCTAssertEqual((hall.state.turns[0].endsAwake - scene.clock.awake) / 60, 15, accuracy: 0.01, "running turns too")
        hall.setMinutes(0, for: .ci)
        XCTAssertEqual(hall.minutes(for: .ci), 5, "never below 5")
        let again = try scene.reopen()
        XCTAssertEqual(again.minutes(for: .builder), 35)
        hall.setMinutes(15, for: .builder)
        await hall.refresh()
        XCTAssertTrue(hall.state.turns.isEmpty, "its new time is over")
        XCTAssertEqual(said(hall, 1), ["Your turn ended because its 15 minutes ran out. Hallkeeper is stopping its builds."])
    }

    // 20 and 21
    func testASessionThatCloses() async throws {
        let scene = try await Scene(free), hall = scene.hall, who = agent(.qa, "Example", "012")
        try hall.ask(who, for: ["A"], session: session(1)); try hall.ask(agent(.qa, "Notes"), for: ["B"], session: session(2))
        await hall.refresh()
        scene.processes.closed = [session(1), session(2)]
        await hall.refresh()
        XCTAssertTrue(hall.state.turns.isEmpty && hall.state.waiting.isEmpty)
        try await eventually("A is off") { try await scene.state("A") == .shutDown && hall.state.leaving.isEmpty }
        // The next session of the same agent hears it, and nobody else does.
        XCTAssertEqual(said(hall, 3, [who]), ["Your earlier session closed, so its turn ended. Hallkeeper is stopping its builds and shutting its simulators down."])
        XCTAssertEqual(said(hall, 3, [agent(.qa, "Example", "013")]), [])
        hall.told(hall.messages(for: session(3), [who]).map(\.id), session: session(3))
        XCTAssertEqual(said(hall, 3, [who]), [], "once")
        XCTAssertEqual(said(hall, 4, [agent(.qa, "Notes")]), ["Your earlier session closed, so it lost its place in line."])
    }

    // 6 and 21
    func testTakingOverTellsTheAgent() async throws {
        let scene = try await Scene(free), hall = scene.hall
        try hall.ask(agent(.qa), for: ["A", "B"], session: session(1))
        await eventually("both run") { !hall.isStarting(hall.state.turns[0]) && hall.simulator(scene.id("B"))?.state == .running }
        try hall.confirm(try XCTUnwrap(hall.takeOverQuestion(for: scene.id("A"))))
        XCTAssertEqual(scene.status("A"), .yours); XCTAssertTrue(hall.canControl(scene.id("A")))
        XCTAssertEqual(said(hall, 1), ["Your turn ended because a person took control of A. You have no simulators now."])
        try await eventually("B is off") { try await scene.state("B") == .shutDown }
        let a = try await scene.state("A")
        XCTAssertEqual(a, .running)
    }

    // 24
    func testOneDeletedInXcode() async throws {
        let scene = try await Scene(free), hall = scene.hall
        try hall.ask(agent(.qa), for: ["A", "B"], session: session(1)); try hall.ask(agent(.qa, "Notes"), for: ["A"], session: session(2))
        await eventually("both run") { !hall.isStarting(hall.state.turns[0]) }
        scene.host.load([.init(name: "B", state: .running), .init(name: "C"), .init(name: "D")])
        await hall.refresh()
        XCTAssertEqual(hall.state.turns.map(\.simulators), [[scene.id("B")]])
        XCTAssertEqual(said(hall, 1), ["A was deleted in Xcode, so you no longer have it. Your turn goes on."])
        XCTAssertTrue(hall.state.waiting.isEmpty)
        XCTAssertEqual(said(hall, 2), ["You left the line because A was deleted in Xcode. Ask again without it."])
    }

    // 23 to 25
    func testAgentsAddAndRemove() async throws {
        let scene = try await Scene(#"{"simulators": [{"name": "A"}, {"name": "C", "ciProject": "Example"}, {"name": "Y", "listed": false, "system": "iOS 26.4"}]}"#), hall = scene.hall
        try hall.add(scene.id("Y"), by: agent(.qa))
        XCTAssertEqual(hall.record.last?.text, "QA, Example added Y to the list.")
        try hall.remove(scene.id("Y"), by: agent(.qa))
        let ci = await text { try hall.remove(scene.id("C"), by: agent(.ci)) }
        XCTAssertEqual(ci, "You can’t remove C because it is kept for Example’s CI. Only a person can change that, in Hallkeeper’s Settings.")
        try await hall.start(scene.id("A"))
        let yours = await text { try hall.remove(scene.id("A"), by: agent(.qa)) }
        XCTAssertEqual(yours, "You can’t remove A because a person is using it.")
    }

    // 27
    func testOnlyQAResetsAndOnlyItsOwn() async throws {
        let scene = try await Scene(free), hall = scene.hall
        try hall.ask(agent(.builder), for: ["A"], session: session(1)); try hall.ask(agent(.qa), for: ["B"], session: session(2))
        await eventually("both run") { !hall.state.turns.contains(where: hall.isStarting) }
        let builder = await text { try await hall.reset("A", in: hall.state.turns[0]) }, other = await text { try await hall.reset("A", in: hall.state.turns[1]) }
        XCTAssertEqual(builder, "Only QA can reset a simulator."); XCTAssertEqual(other, "“A” isn’t part of your turn. You have B.")
        XCTAssertEqual(scene.host.erased, [])
        try await hall.reset("b", in: hall.state.turns[1])
        XCTAssertEqual(scene.host.erased, [scene.id("B")])
        let state = try await scene.state("B")
        XCTAssertEqual(state, .running)
        XCTAssertEqual(hall.record.last?.text, "QA, Example reset B, which erased everything on it.")
    }

    /// Raafay takes it over just while it shuts down for a reset. Then it is Raafay's data, and stays.
    func testAResetStopsWhenSomeoneTakesItOver() async throws {
        let scene = try await Scene(free), hall = scene.hall
        try hall.ask(agent(.qa), for: ["B"], session: session(1))
        await eventually("it runs") { !hall.isStarting(hall.state.turns[0]) }
        scene.host.delay = .milliseconds(150)
        let turn = hall.state.turns[0], reset = Task { try await hall.reset("B", in: turn) }
        try await Task.sleep(for: .milliseconds(50))
        try hall.confirm(try XCTUnwrap(hall.takeOverQuestion(for: scene.id("B"))))
        try? await reset.value
        XCTAssertEqual(scene.host.erased, [])
        XCTAssertEqual(scene.status("B"), .yours); XCTAssertEqual(hall.simulator(scene.id("B"))?.state, .running)
    }

    // 28
    func testWaitingForOneOutsideTheLine() async throws {
        let scene = try await Scene(#"{"simulators": [{"name": "X", "state": "running"}]}"#), hall = scene.hall
        try hall.ask(agent(.qa), for: ["X"], session: session(1))
        XCTAssertEqual(hall.whyWaiting(hall.state.waiting[0].id), "X is outside the line: it was started some other way, and has to be shut down first")
        scene.host.set(scene.id("X"), .shutDown)
        await hall.refresh()
        XCTAssertEqual(running(hall), ["QA, Example"])
    }

    // 34
    func testReopeningLosesNothing() async throws {
        let scene = try await Scene(free)
        try scene.hall.ask(agent(.qa), for: ["A"], session: session(1)); try scene.hall.ask(agent(.qa, "Notes"), for: ["A"], session: session(2))
        await eventually("it runs") { !scene.hall.isStarting(scene.hall.state.turns[0]) }
        scene.clock.pass(minutes: 59)
        let again = try scene.reopen()
        XCTAssertEqual(running(again), ["QA, Example"]); XCTAssertEqual(line(again), ["QA, Notes"])
        XCTAssertEqual(again.whyWaiting(again.state.waiting[0].id), "QA, Example is using A")
        await again.refresh()
        XCTAssertEqual(running(again), ["QA, Example"])
        scene.clock.pass(minutes: 2)
        let late = try scene.reopen()
        XCTAssertEqual(running(late), ["QA, Example"], "nothing begins or ends before the first look")
        await scene.keepsUp("the next one", late) { running(late) == ["QA, Notes"] }
        XCTAssertEqual(said(late, 1), ["Your turn ended because its 60 minutes ran out. Hallkeeper is stopping its builds and shutting its simulators down."])
    }

    /// The app went away in the middle of ending a turn.
    func testReopeningFinishesWhatWasEnding() async throws {
        let scene = try await Scene(free), me = session(1)
        try scene.hall.ask(agent(.builder), for: ["A"], session: me)
        await eventually("it runs") { !scene.hall.isStarting(scene.hall.state.turns[0]) }
        var state = scene.hall.state
        var turn = state.turns.removeFirst()
        turn.builds = [build(11)]
        state.ending = [turn]; state.leaving = [scene.id("A")]
        try Storage(folder: scene.folder).save(state)
        let again = try scene.reopen()
        await scene.keepsUp("all done", again) { again.state.leaving.isEmpty && again.state.ending.isEmpty }
        XCTAssertEqual(scene.processes.stopped, [build(11)])
        let a = try await scene.state("A")
        XCTAssertEqual(a, .shutDown); XCTAssertEqual(again.status(of: scene.id("A")), .free)
    }

    func testRestartingTheMacTellsTheAgents() async throws {
        let scene = try await Scene(free)
        try scene.hall.ask(agent(.qa), for: ["A"], session: session(1)); try scene.hall.ask(agent(.qa, "Notes"), for: ["A"], session: session(2))
        scene.hall.setMinutes(20, for: .ci)
        scene.clock.bootID = "second"; scene.clock.awake = 20
        let again = try scene.reopen()
        XCTAssertTrue(again.state.turns.isEmpty && again.state.waiting.isEmpty)
        XCTAssertEqual(again.minutes(for: .ci), 20)
        XCTAssertEqual(again.messages(for: session(8), [agent(.qa)]).count, 1); XCTAssertEqual(again.messages(for: session(9), [agent(.qa, "Notes")]).count, 1)
        XCTAssertEqual(again.messages(for: session(8), [agent(.qa)]).first?.text.hasPrefix("The Mac restarted, so your turn"), true)
    }

    /// Without Xcode no turn begins, nothing is lost, and it goes on by itself afterwards.
    func testWithoutXcode() async throws {
        let scene = try await Scene(free), hall = scene.hall
        scene.host.isXcodeMissing = true
        await hall.refresh()
        try hall.ask(agent(.qa), for: ["A"], session: session(1))
        XCTAssertEqual(line(hall), ["QA, Example"])
        XCTAssertTrue(hall.whyWaiting(hall.state.waiting[0].id)?.isEmpty == false)
        scene.host.isXcodeMissing = false
        await hall.refresh()
        XCTAssertEqual(running(hall), ["QA, Example"])
    }

    func testAnOlderFileStillOpens() async throws {
        let scene = try await Scene(free)
        let old = #"{"list": [{"id": "1", "name": "A"}], "turns": [], "waiting": [], "holds": {}, "leaving": [], "bootID": "first"}"#
        let state = try JSONDecoder().decode(HallState.self, from: Data(old.utf8))
        XCTAssertEqual(state.list.map(\.name), ["A"]); XCTAssertEqual(state.messages, [])
        _ = scene
    }

    /// Many at the same moment, in every order: never two holders, never three turns, never two of a role.
    func testManyAtOnce() async throws {
        let scene = try await Scene(free), hall = scene.hall
        scene.host.delay = .milliseconds(3)
        var number: Int32 = 1, done = 0
        for round in 0..<150 {
            let role = Role.allCases[round % 3], names = [["A"], ["A", "B"], ["D"], [], ["B", "D"]][(round * 7) % 5]
            try hall.ask(agent(role, "P\(round)"), for: names, session: session(number)); number += 1
            if round % 2 == 0, let turn = hall.state.turns.first { hall.finish(turn, result: nil); done += 1 }
            if round % 9 == 0, let last = hall.state.waiting.last { hall.moveToFront(last.id) }
            if round % 11 == 0 { try? await hall.start(scene.id("D")) }
            if round % 13 == 0 { await hall.done(with: scene.id("D")) }
            await hall.refresh()
            let turns = hall.state.turns, held = turns.flatMap(\.simulators)
            XCTAssertLessThanOrEqual(turns.count, 2)
            XCTAssertEqual(Set(turns.map(\.agent.role)).count, turns.count)
            XCTAssertEqual(Set(held).count, held.count)
            XCTAssertTrue(Set(held).isDisjoint(with: hall.state.holds.keys))
        }
        await hall.done(with: scene.id("D"))
        for _ in 0..<3000 where !(hall.state.turns.isEmpty && hall.state.waiting.isEmpty) {
            if let turn = hall.state.turns.first { hall.finish(turn, result: nil) }
            await hall.refresh()
            try await Task.sleep(for: .milliseconds(2))
        }
        XCTAssertTrue(hall.state.waiting.isEmpty, "everyone had a turn: \(line(hall))")
        XCTAssertEqual(hall.record.filter { $0.kind == "asked" }.count, 150)
    }
}
