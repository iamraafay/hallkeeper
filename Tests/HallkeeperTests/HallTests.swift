import XCTest
@testable import HallkeeperCore
@testable import HallkeeperUI

/// The rules, by criterion number in the story.
@MainActor final class HallTests: XCTestCase {
    // 1. The list
    func testEachSimulatorHasOneStatus() async throws {
        let scene = try await Scene(), hall = scene.hall
        XCTAssertEqual(hall.rows.map(\.name), ["A", "B", "C", "D", "E", "F", "X"], "off and unlisted ones stay out")
        XCTAssertEqual(hall.rows.map(\.status.title), ["Free", "Free", "Free, kept for CI", "In use", "In use", "In use", "Outside the line"])
        XCTAssertEqual(hall.row(scene.id("D")).detail, "QA, Example · 012 · 41 min left")
        XCTAssertEqual(hall.building.map(hall.describe), ["Builder, Example · 013 · 20 min left"])
        XCTAssertEqual(hall.state.waiting.map(hall.needs), ["Needs B", "Needs no simulator"])
        scene.clock.pass(minutes: 10)
        XCTAssertEqual(hall.row(scene.id("D")).detail, "QA, Example · 012 · 31 min left")
        scene.clock.sleep(minutes: 10)
        XCTAssertEqual(hall.row(scene.id("D")).detail, "QA, Example · 012 · 31 min left", "sleep doesn't count")
    }

    // 4. Start and Done
    func testStartMakesItYoursAndDoneFreesIt() async throws {
        let scene = try await Scene(), hall = scene.hall
        try await hall.start(scene.id("A"))
        XCTAssertEqual(scene.status("A"), .yours)
        let running = try await scene.state("A")
        XCTAssertEqual(running, .running)
        await hall.done(with: scene.id("A"))
        XCTAssertEqual(scene.status("A"), .free)
        let off = try await scene.state("A")
        XCTAssertEqual(off, .shutDown)
        XCTAssertEqual(hall.record.map(\.text), ["You started A.", "You finished with A."])
    }

    func testOnlyFreeOnesCanBeStarted() async throws {
        let scene = try await Scene(), hall = scene.hall
        let ci = await text { try await hall.start(scene.id("C")) }
        XCTAssertEqual(ci, "C is kept for CI, so you can’t start it.")
        let used = await text { try await hall.start(scene.id("D")) }
        XCTAssertEqual(used, "An agent is using D.")
        let outside = await text { try await hall.start(scene.id("X")) }
        XCTAssertEqual(outside, "X was already started some other way.")
        XCTAssertTrue(hall.state.holds.isEmpty)
    }

    func testAStartThatFailsLeavesItFree() async throws {
        let scene = try await Scene(#"{"simulators": [{"name": "A", "fails": "No space left."}]}"#)
        let problem = await text { try await scene.hall.start(scene.id("A")) }
        XCTAssertEqual(problem, "Couldn’t start A. No space left.")
        XCTAssertEqual(scene.status("A"), .free)
        XCTAssertTrue(scene.hall.record.isEmpty)
    }

    func testItIsYoursWhileStartingAndStopping() async throws {
        let scene = try await Scene(), hall = scene.hall, id = scene.id("A")
        scene.host.delay = .milliseconds(150)
        let start = Task { try await hall.start(id) }
        try await Task.sleep(for: .milliseconds(50))
        await hall.refresh()
        XCTAssertEqual(hall.row(id).status, .yours); XCTAssertEqual(hall.row(id).detail, "Starting")
        try await start.value
        let done = Task { await hall.done(with: id) }
        try await Task.sleep(for: .milliseconds(50))
        await hall.refresh()
        XCTAssertEqual(hall.row(id).status, .yours); XCTAssertEqual(hall.row(id).detail, "Shutting down")
        XCTAssertFalse(hall.canControl(id))
        await done.value
        XCTAssertEqual(hall.row(id).status, .free)
    }

    func testAShutdownThatFailsKeepsItYours() async throws {
        let scene = try await Scene(#"{"simulators": [{"name": "A", "state": "running", "yours": true, "fails": "Busy."}]}"#)
        await scene.hall.done(with: scene.id("A"))
        XCTAssertEqual(scene.status("A"), .yours)
        XCTAssertEqual(scene.hall.notice, "Couldn’t shut down A, so it is still yours. Busy.")
    }

    // 3 and 5. Input
    func testInputOnlyReachesYours() async throws {
        let scene = try await Scene(), hall = scene.hall
        for name in ["D", "F", "X"] {
            let screen = try await scene.host.connect(to: scene.id(name))
            for input in [SimulatorInput.touch(.down, x: 0.5, y: 0.5), .key(4, down: true), .home, .rotate(landscape: true)] {
                XCTAssertFalse(hall.send(input, to: scene.id(name), through: screen))
            }
            XCTAssertEqual((screen as? SampleScreen)?.inputs, [], name)
        }
        try await hall.start(scene.id("A"))
        let screen = try await scene.host.connect(to: scene.id("A"))
        XCTAssertTrue(hall.send(.home, to: scene.id("A"), through: screen))
        XCTAssertEqual((screen as? SampleScreen)?.inputs, [.home])
        XCTAssertEqual(hall.state.turns.count, 3, "watching ends no turn")
    }

    func testInputThatDoesntArriveIsSaidAndNotCounted() async throws {
        let scene = try await Scene(#"{"simulators": [{"name": "A", "state": "running", "yours": true, "inputFails": "Nothing arrived."}]}"#)
        let hall = scene.hall, a = scene.id("A"), broken = try await scene.host.connect(to: a)
        scene.clock.pass(minutes: 14)
        hall.send(.home, to: a, through: broken)
        XCTAssertEqual(hall.inputProblems[a], "Nothing arrived.")
        scene.clock.pass(minutes: 1.1)
        await hall.refresh()
        await eventually("freed, as if nothing was sent") { scene.status("A") == .free }
        XCTAssertNil(hall.inputProblems[a])
        // The next one that arrives takes the words away.
        try scene.load(#"{"simulators": [{"name": "A", "state": "running", "yours": true}]}"#)
        await hall.refresh()
        hall.send(.home, to: a, through: broken)
        XCTAssertNotNil(hall.inputProblems[a])
        hall.send(.home, to: a, through: try await scene.host.connect(to: a))
        XCTAssertNil(hall.inputProblems[a])
    }

    // 6. Taking over
    func testTakingOver() async throws {
        let scene = try await Scene(), hall = scene.hall
        let question = try XCTUnwrap(hall.takeOverQuestion(for: scene.id("D")))
        XCTAssertEqual(question.title, "Take control of D?")
        XCTAssertEqual(question.message, "QA, Example, 012, is using it. Its turn will end. It will also lose E, which will be shut down.")
        XCTAssertEqual(scene.status("D").title, "In use", "asking changes nothing")
        try hall.confirm(question)
        XCTAssertEqual(scene.status("D"), .yours)
        XCTAssertEqual(hall.state.turns.map(\.id), ["ci", "build"])
        XCTAssertEqual(scene.status("E"), .free, "never looks like it is outside the line")
        try await eventually("E is off") { try await scene.state("E") == .shutDown && hall.state.leaving.isEmpty }
        let kept = try await scene.state("D")
        XCTAssertEqual(kept, .running)
        XCTAssertEqual(hall.record.last?.text, "You took over D from QA, Example, and its turn ended. E went back.")
        XCTAssertEqual(hall.record.last?.agent?.story, "012")
    }

    func testTakingOverIsRefusedForCIsOwnAndOutside() async throws {
        let scene = try await Scene()
        XCTAssertNil(scene.hall.takeOverQuestion(for: scene.id("F")))
        XCTAssertNil(scene.hall.takeOverQuestion(for: scene.id("X")))
        XCTAssertNil(scene.hall.takeOverQuestion(for: scene.id("A")))
    }

    func testALateYesEndsNobodyElsesTurn() async throws {
        let scene = try await Scene(), hall = scene.hall
        let question = try XCTUnwrap(hall.takeOverQuestion(for: scene.id("D")))
        try scene.load(Scene.standard.replacingOccurrences(of: #""id": "qa", "role": "qa""#, with: #""id": "next", "role": "builder""#))
        let problem = await text { try hall.confirm(question) }
        XCTAssertEqual(problem, "That turn has already ended, so nothing was changed.")
        XCTAssertEqual(hall.state.turns.map(\.id), ["next", "ci", "build"])
        XCTAssertTrue(hall.state.holds.isEmpty)
    }

    // 7. Raafay's turn
    func testSeveralAtOnceEachWithItsOwn15Minutes() async throws {
        let scene = try await Scene(), hall = scene.hall, a = scene.id("A"), b = scene.id("B")
        try await hall.start(a); try await hall.start(b)
        scene.clock.pass(minutes: 10)
        let screen = try await scene.host.connect(to: b)
        hall.send(.touch(.down, x: 0, y: 0), to: b, through: screen)
        scene.clock.pass(minutes: 4.9)
        await hall.refresh()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(scene.status("A"), .yours, "not yet 15 minutes")
        scene.clock.sleep(minutes: 60)
        await hall.refresh()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(scene.status("A"), .yours, "sleep doesn't count")
        scene.clock.pass(minutes: 0.2)
        await hall.refresh()
        await eventually("A is freed") { scene.status("A") == .free }
        XCTAssertEqual(scene.status("B"), .yours)
        XCTAssertEqual(hall.record.last?.text, "A was shut down after 15 minutes without input.")
        XCTAssertEqual(hall.state.turns.map(\.id), ["qa", "build"], "CI's own 9 minutes are over")
    }

    func testReopeningKeepsYoursAndTimeKeepsCounting() async throws {
        let scene = try await Scene()
        try await scene.hall.start(scene.id("A"))
        scene.clock.pass(minutes: 5)
        let again = try scene.reopen()
        await again.refresh()
        XCTAssertEqual(again.status(of: scene.id("A")), .yours)
        XCTAssertEqual(again.state.turns.count, 3)
        scene.clock.pass(minutes: 11)
        let late = try scene.reopen()
        await scene.keepsUp("freed on opening", late) { late.status(of: scene.id("A")) == .free }
    }

    func testRestartingTheMacClearsTurnsAndKeepsTheRecord() async throws {
        let scene = try await Scene()
        try await scene.hall.start(scene.id("A"))
        scene.clock.bootID = "second"; scene.clock.awake = 20
        let again = try scene.reopen()
        XCTAssertTrue(again.state.holds.isEmpty && again.state.turns.isEmpty && again.state.waiting.isEmpty)
        XCTAssertEqual(again.state.list.count, 6)
        XCTAssertEqual(again.record.filter { $0.agent == nil }.map(\.text), ["You started A.", "The Mac restarted, so A is no longer yours."])
        XCTAssertEqual(again.record.compactMap(\.agent?.title), ["QA, Example", "CI, Notes", "Builder, Example", "QA, Notes", "Builder, Notes"])
    }

    func testOneShutDownElsewhereStaysYoursAndCanStartAgain() async throws {
        let scene = try await Scene(), hall = scene.hall, id = scene.id("A")
        try await hall.start(id)
        scene.host.set(id, .shutDown)
        await hall.refresh()
        XCTAssertEqual(hall.row(id).status, .yours); XCTAssertEqual(hall.row(id).detail, "Shut down")
        try await hall.start(id)
        XCTAssertTrue(hall.canControl(id))
    }

    // 24. The list in Settings
    func testAddingAndRemoving() async throws {
        let scene = try await Scene(), hall = scene.hall
        XCTAssertEqual(hall.notOnList.map(\.name), ["X", "Y"])
        try hall.add(scene.id("Y")); try hall.add(scene.id("X"))
        XCTAssertEqual(scene.status("Y"), .free); XCTAssertEqual(scene.status("X"), .outside)
        let reasons = [("B", "an agent is waiting for it"), ("D", "QA, Example is using it"), ("X", "it is running outside the line")]
        for (name, reason) in reasons {
            let problem = await text { try hall.remove(scene.id(name)) }
            XCTAssertEqual(problem, "You can’t remove \(name) because \(reason).")
        }
        try await hall.start(scene.id("A"))
        let yours = await text { try hall.remove(scene.id("A")) }
        XCTAssertEqual(yours, "You can’t remove A because it is yours right now.")
        try hall.remove(scene.id("Y"))
        XCTAssertNil(hall.listed(scene.id("Y")))
        let all = try await scene.host.simulators()
        XCTAssertTrue(all.contains { $0.name == "Y" }, "removing never deletes")
    }

    func testNamesAreUnique() async throws {
        let scene = try await Scene(#"{"simulators": [{"name": "A"}, {"name": "A", "system": "iOS 26.4", "listed": false}]}"#)
        let other = try XCTUnwrap(scene.hall.notOnList.first)
        let problem = await text { try scene.hall.add(other.id) }
        XCTAssertEqual(problem, "There is already a simulator called A on the list. Rename one of them in Xcode first.")
    }

    func testDeletedInXcode() async throws {
        let gone = Scene.standard.replacingOccurrences(of: #"{"name": "D", "state": "running"}"#, with: #"{"name": "D", "state": "running", "deleted": true}"#)
        let scene = try await Scene(gone)
        XCTAssertNil(scene.hall.listed(scene.id("D")))
        XCTAssertEqual(scene.hall.state.turns.first?.simulators, [scene.id("E")], "the agent keeps its turn")
        XCTAssertEqual(scene.hall.record.map(\.text), ["D left the list because it was deleted in Xcode."])
    }

    // 25. CI's own
    func testKeepingOneForCI() async throws {
        let scene = try await Scene(), hall = scene.hall
        XCTAssertEqual(hall.projects, ["Example", "Notes"])
        try hall.keep(scene.id("A"), forCIOf: " example ")
        XCTAssertEqual(scene.status("A"), .freeForCI(project: "Example"))
        XCTAssertEqual(scene.status("C"), .free, "one for each project")
        XCTAssertEqual(hall.record.last?.text, "You kept A for Example’s CI. C is now free for any agent.")
        try hall.keep(scene.id("A"), forCIOf: nil)
        XCTAssertEqual(scene.status("A"), .free)
        let busy = await text { try hall.keep(scene.id("B"), forCIOf: "Example") }
        XCTAssertEqual(busy, "You can’t change who B is kept for because an agent is waiting for it.")
        let current = await text { try hall.keep(scene.id("A"), forCIOf: "Notes") }
        XCTAssertEqual(current, "Notes’s CI has F now. You can’t change that because CI, Notes is using it.")
        XCTAssertEqual(scene.status("A"), .free)
    }

    // 28. Outside the line
    func testOutsideTheLineComesAndGoes() async throws {
        let scene = try await Scene(), hall = scene.hall
        scene.host.set(scene.id("A"), .running)
        await hall.refresh()
        XCTAssertEqual(scene.status("A"), .outside)
        await hall.done(with: scene.id("A"))
        let still = try await scene.state("A")
        XCTAssertEqual(still, .running, "never shut down by the app")
        scene.host.set(scene.id("A"), .shutDown); scene.host.set(scene.id("X"), .shutDown)
        await hall.refresh()
        XCTAssertEqual(scene.status("A"), .free)
        XCTAssertFalse(hall.rows.contains { $0.name == "X" }, "an unlisted one disappears")
    }

    // 32 and 35. The record
    func testTheRecordTakesAnyKindAndSurvives() async throws {
        let scene = try await Scene()
        let storage = try Storage(folder: scene.folder)
        try storage.append(Event(time: scene.clock.now, kind: "something new", text: "A later kind.", agent: Agent(role: .ci, project: "Example"), result: "passed"))
        let file = scene.folder.appendingPathComponent("record.jsonl")
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd(); try handle.write(contentsOf: Data("half a li\n".utf8)); try handle.close()
        try storage.append(Event(time: scene.clock.now, kind: "x", text: "After a broken line."))
        XCTAssertEqual(try scene.reopen().record.map(\.text), ["A later kind.", "After a broken line."])
    }

    func testUnreadableStateIsKeptAside() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let storage = try Storage(folder: folder)
        try Data("nonsense".utf8).write(to: folder.appendingPathComponent("state.json"))
        XCTAssertEqual(try storage.loadState(), HallState())
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: folder.path).contains { $0.hasPrefix("state-unreadable") })
    }

    func testOnlyOneCopyUsesAFolder() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = try Storage(folder: folder), second = try Storage(folder: folder)
        XCTAssertTrue(first.claim()); XCTAssertFalse(second.claim())
    }

    func testTheTestClock() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let clock = TestClock(file: file), awake = clock.awake
        try Data(#"{"now": "2027-01-04T09:00:00Z", "advance": 900, "asleep": 3600}"#.utf8).write(to: file)
        XCTAssertEqual(clock.awake - awake, 900, accuracy: 5)
        XCTAssertEqual(clock.now.timeIntervalSince1970, 1_799_053_200 + 4500, accuracy: 5)
    }
}
