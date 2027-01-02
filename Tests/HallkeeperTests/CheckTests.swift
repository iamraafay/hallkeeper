import XCTest
@testable import HallkeeperAgents
@testable import HallkeeperCommand
@testable import HallkeeperCore

/// 22. What is blocked, and what isn't.
@MainActor final class CheckTests: XCTestCase {
    private typealias Need = Check.Need
    private let id = "0809C34B-EC60-4A64-B730-DC197697337F"
    private func bash(_ command: String) -> [Need] { Check.needs(tool: "Bash", input: ["command": command]) }

    func testCommandsThatNeedNothing() {
        for command in ["", "ls -la", "git commit -m 'xcodebuild test and simctl boot A'", "grep -r xcodebuild .", "echo \"xcrun simctl boot A\"", "cat notes # xcodebuild", "swift build", "swift test",
                        "xcodebuild -version", "xcodebuild -list -project A.xcodeproj", "xcodebuild -showsdks", "xcrun simctl list devices", "xcrun simctl help boot", "xcrun --find simctl", "xcrun --sdk iphonesimulator --show-sdk-path",
                        "cat <<EOF\nxcodebuild test\nEOF", "cat <<-'EOF' > a.sh\nxcrun simctl boot A\n\tEOF\nls", "open README.md", "open -a Xcode", "man xcodebuild", "which xcodebuild", "ls > xcodebuild", "xcode-select -p"] {
            XCTAssertEqual(bash(command), [], command)
        }
    }

    func testBuilds() {
        for command in ["xcodebuild", "xcodebuild build", "/usr/bin/xcodebuild -scheme A", "xcrun xcodebuild test", "cd a && xcodebuild", "xcodebuild | xcbeautify", "(xcodebuild)", "{ xcodebuild; }", "if true; then xcodebuild; fi",
                        "FOO=1 BAR='a b' xcodebuild", "env FOO=1 xcodebuild", "env -u FOO xcodebuild", "nohup xcodebuild &", "time xcodebuild", "nice -n 5 xcodebuild", "timeout 60 xcodebuild", "gtimeout -k 5 60 xcodebuild", "caffeinate -i xcodebuild",
                        "bash -c 'xcodebuild build'", "zsh -lc \"cd a; xcodebuild\"", "echo $(xcodebuild build)", "echo \"`xcodebuild`\"", "x=$(xcodebuild)", "eval 'xcodebuild build'", "command xcodebuild", "exec xcodebuild", "DEVELOPER_DIR=/X xcodebuild",
                        "ls\nxcodebuild", "xcode\\\nbuild", "xcode'build'", "! xcodebuild", "echo scheme | xargs xcodebuild -scheme", "ls 2>&1 >/dev/null; xcodebuild", "ls &> a; xcodebuild", "cat <(xcodebuild)", "cat <<EOF\nx\nEOF\nxcodebuild",
                        "sudo -u me xcodebuild", "xcodebuild -destination 'generic/platform=iOS'", "xcodebuild -destination 'platform=macOS'", "xcodebuild -destination 'platform=iOS,id=00008120-000A'"] {
            XCTAssertEqual(bash(command), [.turn], command)
        }
    }

    func testBuildsWithASimulator() {
        XCTAssertEqual(bash("xcodebuild test -destination 'platform=iOS Simulator,id=\(id)'"), [.turn, .simulator(id)])
        XCTAssertEqual(bash("xcodebuild test -destination id=\(id)"), [.turn, .simulator(id)])
        XCTAssertEqual(bash("xcodebuild test -destination \"platform=iOS Simulator, name=Long Name, OS=27.2\""), [.turn, .simulator("Long Name")])
        XCTAssertEqual(bash("xcodebuild test -destination 'platform=iOS Simulator'"), [.turn, .unnamed])
        XCTAssertEqual(bash("xcodebuild test -destination \"id=$ID\""), [.turn, .unnamed], "nobody knows yet which")
        XCTAssertEqual(bash("ID=\(id); xcodebuild test -destination \"id=$ID\""), [.turn, .simulator(id)])
        XCTAssertEqual(bash("xcodebuild test -destination id=\(id) -destination 'name=B'"), [.turn, .simulator(id), .simulator("B")])
    }

    func testSimulators() {
        XCTAssertEqual(bash("xcrun simctl boot \(id)"), [.simulator(id)])
        XCTAssertEqual(bash("xcrun simctl boot 'Long Name'"), [.simulator("Long Name")])
        XCTAssertEqual(bash("/Applications/Xcode.app/Contents/Developer/usr/bin/simctl launch --console A com.example.a"), [.simulator("A")])
        XCTAssertEqual(bash("xcrun simctl spawn -a arm64 A log stream"), [.simulator("A")])
        XCTAssertEqual(bash("xcrun simctl io booted screenshot a.png"), [.unnamed]); XCTAssertEqual(bash("xcrun simctl shutdown all"), [.unnamed]); XCTAssertEqual(bash("xcrun simctl delete unavailable"), [.unnamed])
        XCTAssertEqual(bash("xcrun simctl --set /tmp/x boot A"), [.simulator("A")])
        XCTAssertEqual(bash("for d in A B; do xcrun simctl boot $d; done"), [.unnamed])
        XCTAssertEqual(bash("xcrun simctl list -j | jq -r .id | xargs -n1 xcrun simctl boot"), [.unnamed])
        XCTAssertEqual(bash("xcrun simctl boot A && xcrun simctl install B a.app"), [.simulator("A"), .simulator("B")])
        XCTAssertEqual(bash("open -a Simulator"), [.unnamed]); XCTAssertEqual(bash("open -a Simulator --args -CurrentDeviceUDID \(id)"), [.simulator(id)])
    }

    func testOtherTools() {
        func tool(_ name: String, _ input: [String: Any] = [:]) -> [Need] { Check.needs(tool: name, input: input) }
        XCTAssertEqual(tool("Read", ["file_path": "xcodebuild"]), []); XCTAssertEqual(tool("Monitor", ["command": "xcodebuild"]), [.turn]); XCTAssertEqual(tool("mcp__terminal__run_in_terminal", ["command": "xcodebuild"]), [.turn])
        XCTAssertEqual(tool("mcp__Claude_Code_iOS_Simulator__control", ["action": "launch", "device": "A"]), [.simulator("A")]); XCTAssertEqual(tool("mcp__Claude_Code_iOS_Simulator__control", ["action": "attach"]), [.unnamed])
        XCTAssertEqual(tool("mcp__Claude_Code_iOS_Simulator__control", ["action": "detach"]), []); XCTAssertEqual(tool("mcp__Claude_Code_iOS_Simulator__build"), [.turn])
        XCTAssertEqual(tool("mcp__xcode__BuildProject"), [.turn]); XCTAssertEqual(tool("mcp__xcode__GetBuildLog"), []); XCTAssertEqual(tool("mcp__xcode__XcodeRead"), [])
        XCTAssertEqual(tool("mcp__computer-use__open_application", ["app": "Simulator"]), [.turn]); XCTAssertEqual(tool("mcp__computer-use__open_application", ["app": "Notes"]), [])
    }

    /// Odd and endless text never hangs or stops it.
    func testStrangeCommands() {
        for command in ["'", "\"", "$(", "`", "${", "<<", "cat <<EOF", "\\", "$(($(", String(repeating: "$(", count: 5000), String(repeating: "(", count: 5000), "a=$a; $a", "&&||;;|", ">", "-", "=", "xargs", "env", "timeout", "bash -c", "eval"] {
            _ = bash(command)
        }
        let began = Date()
        _ = bash(String(repeating: "echo \"$(date)\" 'a b' | cat; ", count: 4000))
        XCTAssertLessThan(Date().timeIntervalSince(began), 2)
    }

    private func reason(_ scene: Scene, _ command: String) async -> String? {
        let check = Check(path: scene.folder.appendingPathComponent(Line.name).path, me: "hallkeeper")
        let data = try! JSONSerialization.data(withJSONObject: ["tool_name": "Bash", "tool_input": ["command": command]])
        return await Task.detached { check.reason(data) }.value
    }

    func testWithAndWithoutATurn() async throws {
        let scene = try await Scene(#"{"simulators": [{"name": "A"}, {"name": "B"}]}"#), hall = scene.hall
        let door = try AgentDoor(folder: scene.folder, hall: hall)
        defer { door.close() }
        let a = scene.id("A"), me = Session(pid: getpid(), began: 1)
        let none = await reason(scene, "xcodebuild"), free = await reason(scene, "ls")
        XCTAssertEqual(none, "Blocked: simulators and Xcode builds need a turn from Hallkeeper, and you have none.\nAsk for a turn first, with the simulators you need or none:\n  hallkeeper ask --role builder|ci|qa --project NAME [--story ID] [SIMULATOR ...]\n“hallkeeper help” says more.")
        XCTAssertNil(free)
        try hall.ask(Agent(role: .qa, project: "Example"), for: ["A"], session: me)
        let (build, mine, named, others, unclear) = (await reason(scene, "xcodebuild build"), await reason(scene, "xcrun simctl launch '\(a)' x"), await reason(scene, "xcrun simctl launch a x"), await reason(scene, "xcrun simctl boot B"), await reason(scene, "xcrun simctl io booted screenshot x"))
        XCTAssertNil(build); XCTAssertNil(mine); XCTAssertNil(named)
        XCTAssertEqual(others, "Blocked: “B” isn't part of your turn. Your turn has A (\(a)). For another one, give this turn back with “hallkeeper done” and ask again.")
        XCTAssertEqual(unclear, "Blocked: say which simulator, with its ID written out in the command. Your turn has A (\(a)).")
        scene.clock.pass(minutes: 61)
        await hall.refresh()
        let over = await reason(scene, "xcodebuild")
        XCTAssertTrue(over?.contains("Your turn ended because its 60 minutes ran out.") == true, over ?? "")
        // Closed: still blocked, so nobody skips the line, and the rest goes on.
        door.close()
        let closed = await reason(scene, "xcodebuild"), harmless = await reason(scene, "git status")
        XCTAssertTrue(closed?.hasPrefix("Blocked: simulators and Xcode builds need a turn from Hallkeeper. Hallkeeper is closed") == true, closed ?? ""); XCTAssertNil(harmless)
        XCTAssertNotNil(Check(path: "/nowhere", me: "h").reason(Data("nonsense".utf8)), "never lets through what it can't read")
    }
}
