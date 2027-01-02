import XCTest
@testable import HallkeeperAgents
@testable import HallkeeperCommand
@testable import HallkeeperCore
@testable import HallkeeperUI

/// What an agent types and reads, through the same file the real command uses.
@MainActor final class CommandTests: XCTestCase {
    private let free = #"{"simulators": [{"name": "A"}, {"name": "Long Name"}, {"name": "C", "ciProject": "Example"}, {"name": "Y", "listed": false, "system": "iOS 26.4"}]}"#
    private var scene: Scene!, door: AgentDoor!, refreshing: Task<Void, Never>!
    private var path: String { scene.folder.appendingPathComponent(Line.name).path }

    private func open(_ json: String? = nil) async throws {
        scene = try await Scene(json ?? free)
        door = try AgentDoor(folder: scene.folder, hall: scene.hall)
        let hall = scene.hall
        refreshing = Task { while !Task.isCancelled { await hall.refresh(); try? await Task.sleep(for: .milliseconds(20)) } }
    }
    override func tearDown() async throws { refreshing?.cancel(); door?.close(); door = nil; scene = nil }

    /// As if typed in a shell. All of them come from this program, so they are one session.
    private func type(_ arguments: String...) async -> (text: String, exit: Exit) {
        let path = path
        return await Task.detached {
            final class Lines: @unchecked Sendable { var all: [String] = [] }
            let lines = Lines()
            let exit = Command(path: path, me: "hallkeeper", print: { lines.all.append($0) }, sleep: { usleep(20_000) }).run(arguments)
            return (lines.all.joined(separator: "\n"), exit)
        }.value
    }
    /// The same from another session.
    private func other(_ number: Int32, _ action: Question.Action, _ role: String? = nil, _ project: String? = nil, _ names: [String] = []) async -> Answer {
        await Desk(hall: scene.hall).answer(Question(action, role: role, project: project, names: names), session: Session(pid: number, began: 1))
    }

    func testAWholeTurn() async throws {
        try await open()
        let asked = await type("ask", "--role", "qa", "--project", "Example", "--story", "012", "long name")
        XCTAssertEqual(asked.exit, .done)
        XCTAssertEqual(asked.text, "It is your turn, for 60 more minutes. Use “hallkeeper done” as soon as you are finished.\nLong Name, iOS 27.2, ID \(scene.id("Long Name")), running")
        let list = await type("list")
        XCTAssertEqual(list.text, """
        Simulators:
          A, iOS 27.2: Free
          Long Name, iOS 27.2: In use · QA, Example · 012 · 60 min left · yours
          C, iOS 27.2: Free, kept for CI · Example
        """)
        let restart = await type("restart", "Long Name"), reset = await type("reset", "Long Name")
        XCTAssertEqual(restart.text, "Long Name is running."); XCTAssertEqual(reset.text, "Long Name was erased and is running again.")
        let done = await type("done", "--passed")
        XCTAssertEqual(done.text, "You gave your turn back. Its simulators are being shut down."); XCTAssertEqual(done.exit, .done)
        XCTAssertEqual(scene.hall.record.last { $0.kind == "finished" }?.result, "passed")
        let again = await type("done")
        XCTAssertEqual(again.text, "You have no turn."); XCTAssertEqual(again.exit, .refused)
    }

    func testWaiting() async throws {
        try await open()
        _ = await other(99, .ask, "qa", "Notes", ["A"])
        let asked = await type("ask", "--role", "qa", "--project", "Example", "A")
        XCTAssertEqual(asked.exit, .waiting)
        XCTAssertEqual(asked.text, "You are number 1 in line. You are waiting because QA, Notes is using A.\nRun “hallkeeper wait” in the background. It ends when your turn begins.")
        let list = await type("list")
        XCTAssertTrue(list.text.contains("  1. QA, Example (you). Needs A. Waiting because QA, Notes is using A."), list.text)
        let early = await type("restart", "A")
        XCTAssertEqual(early.text, "Your turn hasn’t begun yet.")
        let wait = Task { await type("wait") }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(scene.hall.state.waiting.count, 1)
        _ = await other(99, .done)
        let told = await wait.value
        XCTAssertEqual(told.exit, .done)
        XCTAssertTrue(told.text.hasPrefix("It is your turn, for 60 more minutes.") || told.text.hasPrefix("It is your turn, for 59 more minutes."), told.text)
        XCTAssertTrue(told.text.hasSuffix("running"), told.text)
    }

    func testLeaving() async throws {
        try await open()
        _ = await other(99, .ask, "qa", "Notes")
        _ = await type("ask", "--role", "qa", "--project", "Example")
        let left = await type("leave"), again = await type("leave"), wait = await type("wait")
        XCTAssertEqual(left.text, "You left the line."); XCTAssertEqual(again.text, "You have no place in line.")
        XCTAssertEqual(wait.text, "You have no turn and no place in line."); XCTAssertEqual(wait.exit, .refused)
    }

    /// Whatever ended a turn is said once, and only after the agent could read it.
    func testBadNewsComesFirst() async throws {
        try await open()
        _ = await type("ask", "--role", "builder", "--project", "Example")
        scene.clock.pass(minutes: 31)
        await eventually("over") { scene.hall.state.turns.isEmpty }
        let wait = await type("wait"), again = await type("wait")
        XCTAssertEqual(wait.text, "Your turn ended because its 30 minutes ran out. Hallkeeper is stopping its builds.\nYou have no turn and no place in line.")
        XCTAssertEqual(again.text, "You have no turn and no place in line.")
    }

    func testTwoTurnsInOneSession() async throws {
        try await open()
        _ = await type("ask", "--role", "builder", "--project", "Example"); _ = await type("ask", "--role", "qa", "--project", "Example", "A")
        let unclear = await type("done")
        XCTAssertEqual(unclear.text, "This session has more than one. Say which with --role, --project and --story.")
        let clear = await type("done", "--role", "builder", "--project", "example")
        XCTAssertEqual(clear.exit, .done)
        XCTAssertEqual(scene.hall.state.turns.map(\.agent.role), [.qa])
    }

    func testAddingAndRemoving() async throws {
        try await open()
        let who = ["--role", "qa", "--project", "Example"]
        let nobody = await type("add", "Y"), added = await type("add", "Y", who[0], who[1], who[2], who[3]), twice = await type("add", "y", who[0], who[1], who[2], who[3])
        XCTAssertTrue(nobody.text.hasPrefix("Say who you are"))
        XCTAssertEqual(added.text, "Y is on the list."); XCTAssertEqual(twice.text, "Y is already on the list.")
        let gone = await type("remove", "Y", who[0], who[1], who[2], who[3]), none = await type("add", "Z", who[0], who[1], who[2], who[3])
        XCTAssertEqual(gone.text, "Y is off the list. It wasn’t deleted."); XCTAssertEqual(none.text, "There is no simulator called “Z” on this Mac. Hallkeeper never creates one.")
        XCTAssertEqual(none.exit, .refused)
    }

    func testWhatItDoesntUnderstand() async throws {
        try await open()
        for (words, says) in [(["jump"], "There is no “jump”."), (["told", "1"], "There is no “told”."), (["holding"], "There is no “holding”."), (["ask"], "Say who you are with --role and --project."),
                              (["ask", "--role", "boss", "--project", "P"], "The role is builder, ci, qa or product."), (["ask", "--role"], "--role needs a value."), (["ask", "--role", "--project", "P"], "--role needs a value."),
                              (["restart"], "Name one simulator."), (["restart", "Long", "Name"], "Name one simulator."), (["done", "now"], "“done” takes no name."), (["leave", "--passed"], "“leave” doesn't know --passed.")] {
            guard case .failure(let problem) = Command.parse(words) else { XCTFail("\(words)"); continue }
            XCTAssertTrue(problem.text.hasPrefix(says), "\(words): \(problem.text)")
        }
        let help = await type("help"), nothing = await type(), wrong = await type("jump")
        XCTAssertEqual(help.exit, .done); XCTAssertEqual(nothing.text, help.text); XCTAssertEqual(wrong.exit, .misused)
        XCTAssertTrue(help.text.contains("hallkeeper ask --role builder|ci|qa|product --project NAME"))
    }

    // 34
    func testWhenHallkeeperIsClosed() async throws {
        try await open()
        door.close()
        let asked = await type("ask", "--role", "qa", "--project", "Example", "A")
        XCTAssertEqual(asked.exit, .closed); XCTAssertTrue(asked.text.hasPrefix("Hallkeeper is closed, so nothing was started."), asked.text)
        // One left behind by a crash answers nobody, and doesn't keep the next one out.
        FileManager.default.createFile(atPath: path, contents: nil)
        let crashed = await type("list")
        XCTAssertNotEqual(crashed.exit, .done)
        door = try AgentDoor(folder: scene.folder, hall: scene.hall)
        let back = await type("list")
        XCTAssertEqual(back.exit, .done)
    }

    func testOnlyThisUserAndNoNonsense() async throws {
        try await open()
        let permissions = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int
        XCTAssertEqual(permissions, 0o600)
        for bytes in ["\n", "{}\n", "GET / HTTP/1.1\n", #"{"action": "erase", "names": []}"# + "\n"] {
            let socket = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
            Line.prepare(socket, patience: 3)
            XCTAssertEqual(Line.with(Line.address(path)!) { connect(socket, $0, $1) }, 0)
            Line.write(Data(bytes.utf8), to: socket)
            let answer = await Task.detached { Line.read(socket) }.value
            XCTAssertNil(answer, bytes)
            close(socket)
        }
        XCTAssertTrue(scene.hall.record.isEmpty)
        let fine = await type("list")
        XCTAssertEqual(fine.exit, .done)
    }

    // 13. Many commands at the same moment
    func testManyAtOnce() async throws {
        try await open()
        let answers = await withTaskGroup(of: Answer.self) { group in
            for number in 1...60 { group.addTask { await self.other(Int32(number), .ask, ["qa", "builder", "ci"][number % 3], "P\(number)", ["A"]) } }
            return await group.reduce(into: []) { $0.append($1) }
        }
        XCTAssertEqual(answers.filter { $0.exit == .done || $0.isPending }.count, 1, "one simulator, one holder")
        XCTAssertEqual(scene.hall.state.turns.count, 1); XCTAssertEqual(scene.hall.state.waiting.count, 59)
    }

    /// The command as its own program, as an agent runs it.
    func testTheRealCommand() async throws {
        try await open()
        let file = Bundle(for: CommandTests.self).bundleURL.deletingLastPathComponent().appendingPathComponent("hallkeeper-command")
        let program = [file, Bundle.main.bundleURL.appendingPathComponent("hallkeeper-command")].first { FileManager.default.isExecutableFile(atPath: $0.path) }
        guard let program else { return XCTFail("hallkeeper-command isn't built") }
        func run(_ arguments: [String], input: String? = nil) async throws -> (text: String, error: String, exit: Int32) {
            let process = Process(), out = Pipe(), wrong = Pipe(), pipe = Pipe()
            process.executableURL = program; process.arguments = arguments; process.standardOutput = out; process.standardError = wrong; process.standardInput = pipe
            process.environment = ["HALLKEEPER_TEST_DATA": scene.folder.path]
            try process.run()
            pipe.fileHandleForWriting.write(Data((input ?? "").utf8)); try pipe.fileHandleForWriting.close()
            return await Task.detached {
                let (text, error) = (out.fileHandleForReading.readDataToEndOfFile(), wrong.fileHandleForReading.readDataToEndOfFile())
                process.waitUntilExit()
                return (String(decoding: text, as: UTF8.self), String(decoding: error, as: UTF8.self), process.terminationStatus)
            }.value
        }
        let asked = try await run(["ask", "--role", "qa", "--project", "Example", "A"])
        XCTAssertEqual(asked.exit, 0, asked.text + asked.error); XCTAssertTrue(asked.text.contains("hallkeeper-command done"), asked.text)
        let build = #"{"tool_name": "Bash", "tool_input": {"command": "xcodebuild build"}}"#
        // These fakes give every program its own session, so this one has no turn.
        let blocked = try await run(["check"], input: build), fine = try await run(["check"], input: #"{"tool_name": "Bash", "tool_input": {"command": "ls"}}"#)
        XCTAssertEqual(blocked.exit, 2); XCTAssertTrue(blocked.error.hasPrefix("Blocked: simulators and Xcode builds need a turn from Hallkeeper, and you have none."), blocked.error); XCTAssertEqual(blocked.text, "")
        XCTAssertEqual(fine.exit, 0); XCTAssertEqual(fine.error, "")
        door.close()
        let closed = try await run(["check"], input: build)
        XCTAssertEqual(closed.exit, 2); XCTAssertTrue(closed.error.contains("Hallkeeper is closed"))
    }
}
