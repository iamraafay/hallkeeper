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
        for command in ["xcodebuild", "xcodebuild build", "/usr/bin/xcodebuild -scheme A", "xcrun xcodebuild build-for-testing", "cd a && xcodebuild", "xcodebuild | xcbeautify", "(xcodebuild)", "{ xcodebuild; }", "if true; then xcodebuild; fi",
                        "FOO=1 BAR='a b' xcodebuild", "env FOO=1 xcodebuild", "env -u FOO xcodebuild", "nohup xcodebuild &", "time xcodebuild", "nice -n 5 xcodebuild", "timeout 60 xcodebuild", "gtimeout -k 5 60 xcodebuild", "caffeinate -i xcodebuild",
                        "bash -c 'xcodebuild build'", "zsh -lc \"cd a; xcodebuild\"", "echo $(xcodebuild build)", "echo \"`xcodebuild`\"", "x=$(xcodebuild)", "eval 'xcodebuild build'", "command xcodebuild", "exec xcodebuild", "DEVELOPER_DIR=/X xcodebuild",
                        "ls\nxcodebuild", "xcode\\\nbuild", "xcode'build'", "! xcodebuild", "echo scheme | xargs xcodebuild -scheme", "ls 2>&1 >/dev/null; xcodebuild", "ls &> a; xcodebuild", "cat <(xcodebuild)", "cat <<EOF\nx\nEOF\nxcodebuild",
                        "sudo -u me xcodebuild", "xcodebuild -destination 'generic/platform=iOS'", "xcodebuild -destination 'platform=macOS'", "xcodebuild -destination 'platform=iOS,id=00008120-000A'"] {
            XCTAssertEqual(bash(command), [.turn], command)
        }
    }

    func testBuildsWithASimulator() {
        XCTAssertEqual(bash("xcodebuild test -parallel-testing-enabled NO -destination 'platform=iOS Simulator,id=\(id)'"), [.turn, .simulator(id)])
        XCTAssertEqual(bash("xcodebuild test -parallel-testing-enabled NO -destination id=\(id)"), [.turn, .simulator(id)])
        XCTAssertEqual(bash("xcodebuild test -parallel-testing-enabled NO -destination \"platform=iOS Simulator, name=Long Name, OS=27.2\""), [.turn, .simulator("Long Name")])
        XCTAssertEqual(bash("xcodebuild test -parallel-testing-enabled NO -destination 'platform=iOS Simulator'"), [.turn, .unnamed])
        XCTAssertEqual(bash("xcodebuild test -parallel-testing-enabled NO -destination \"id=$ID\""), [.turn, .unnamed], "nobody knows yet which")
        XCTAssertEqual(bash("ID=\(id); xcodebuild test -parallel-testing-enabled NO -destination \"id=$ID\""), [.turn, .simulator(id)])
        XCTAssertEqual(bash("xcodebuild test -parallel-testing-enabled NO -destination id=\(id) -destination 'name=B'"), [.turn, .simulator(id), .simulator("B")])
    }

    func testSimulators() {
        XCTAssertEqual(bash("xcrun simctl boot \(id)"), [.simulator(id)])
        XCTAssertEqual(bash("xcrun simctl boot 'Long Name'"), [.simulator("Long Name")])
        XCTAssertEqual(bash("/Applications/Xcode.app/Contents/Developer/usr/bin/simctl launch --console A com.example.a"), [.simulator("A")])
        XCTAssertEqual(bash("xcrun simctl spawn -a arm64 A log stream"), [.simulator("A")])
        XCTAssertEqual(bash("xcrun simctl io booted screenshot a.png"), [.unnamed]); XCTAssertEqual(bash("xcrun simctl shutdown all"), [.unnamed])
        XCTAssertEqual(bash("xcrun simctl --set /tmp/x boot A"), [.simulator("A")])
        XCTAssertEqual(bash("for d in A B; do xcrun simctl boot $d; done"), [.unnamed])
        XCTAssertEqual(bash("xcrun simctl list -j | jq -r .id | xargs -n1 xcrun simctl boot"), [.unnamed])
        XCTAssertEqual(bash("xcrun simctl boot A && xcrun simctl install B a.app"), [.simulator("A"), .simulator("B")])
        XCTAssertEqual(bash("open -a Simulator"), [.unnamed]); XCTAssertEqual(bash("open -a Simulator --args -CurrentDeviceUDID \(id)"), [.simulator(id)])
    }

    /// Nobody makes or copies a simulator, in whatever way it is written.
    func testMakingASimulator() {
        for command in ["xcrun simctl create A com.example.type", "simctl clone A B", "/X/usr/bin/simctl create A", "xcrun simctl --set /tmp/x create A", "cd a && xcrun simctl create A || true", "ID=$(xcrun simctl create A t r)",
                        "sh -c 'xcrun simctl create A'", "bash -lc \"cd a; xcrun simctl clone A B\"", "sh -c \"bash -c 'xcrun simctl create A'\"", "eval \"xcrun simctl create A\"", "sudo env A=1 nohup xcrun simctl create A &",
                        "bash <<EOF\nxcrun simctl create A\nEOF", "sh -s <<'EOF'\nls\nxcrun simctl clone A B\nEOF\nls", "echo 'xcrun simctl create A' | sh", "printf 'ls\\nxcrun simctl create A\\n' | bash -s",
                        "S='xcrun simctl'; $S create A", "verb=create; xcrun simctl $verb A", "cmd=(xcrun simctl create A); \"${cmd[@]}\"", "$(xcrun --find simctl) create A", "make() { xcrun simctl create \"$1\"; }; make A",
                        "echo A | xargs -I{} xcrun simctl create {} t", "echo create A | xargs xcrun simctl", "find . -name a -exec xcrun simctl create {} t \\;", "python3 -c \"import subprocess; subprocess.run(['xcrun', 'simctl', 'create', 'A'])\"",
                        "python3 - <<'EOF'\nsubprocess.run([\"xcrun\", \"simctl\", \"clone\", \"A\"])\nEOF", "osascript -e 'do shell script \"xcrun simctl create A\"'", "node -e 'x(\"xcrun simctl create A\")'",
                        "idb create 'iPhone' 'iOS'", "maestro start-device --platform ios",
                        "xcodebuild test -parallel-testing-enabled YES", "xcodebuild test -parallel-testing-enabled yes -destination 'name=A'", "xcodebuild test -parallel-testing-worker-count 2", "xcodebuild test -maximum-parallel-testing-workers 2",
                        "xcodebuild test -parallel-testing-enabled $X", "sh -c 'xcodebuild test -parallel-testing-enabled YES'"] {
            XCTAssertTrue(bash(command).contains(.making), "\(command): \(bash(command))")
        }
        for command in ["xcrun simctl $verb A", "cat a | xargs xcrun simctl", "run() { xcrun simctl \"$@\"; }; run create A", "xcodebuild $ARGS", "xcodebuild -quiet \"${args[@]}\""] {
            XCTAssertTrue(bash(command).contains(.hidden), "\(command): \(bash(command))")
        }
        // Reading, and words that only look like it.
        for command in ["xcrun simctl list", "xcrun simctl help create", "git clone https://example.com/simctl", "$GIT clone a", "echo 'xcrun simctl create A'", "echo 'xcrun simctl create A' | grep simctl", "grep -r 'simctl create' .", "echo ls | sh",
                        "cat <<EOF\nxcrun simctl create A\nEOF", "cat <<EOF | grep a\nxcrun simctl create A\nEOF", "git commit -m 'Never run simctl create'", "python3 -c 'print(1)'", "find . -name simctl", "swift test", "npm create vite"] {
            XCTAssertEqual(bash(command), [], command)
        }
    }

    /// A turn lends a simulator. It never lets an agent delete, rename or erase one.
    func testDeletingRenamingAndErasing() {
        func forms(_ action: String) -> [String] {
            let words = action.split(separator: " ").map { "'\($0)'" }.joined(separator: ", ")
            return ["xcrun simctl \(action)", "/X/usr/bin/simctl \(action)", "xcrun simctl --set /tmp/x \(action)", "sh -c 'xcrun simctl \(action)'", "eval \"xcrun simctl \(action)\"", "bash <<EOF\nxcrun simctl \(action)\nEOF",
                    "echo 'xcrun simctl \(action)' | sh", "S='xcrun simctl'; $S \(action)", "$(xcrun --find simctl) \(action)", "x=$(xcrun simctl \(action))", "xcrun simctl boot A && xcrun simctl \(action)",
                    "find . -name a -exec xcrun simctl \(action) \\;", "cat a | xargs xcrun simctl \(action)", "echo \(action) | xargs xcrun simctl", "python3 -c \"run(['xcrun', 'simctl', \(words)])\"",
                    "python3 - <<'EOF'\nrun(['xcrun', 'simctl', \(words)])\nEOF", "osascript -e 'do shell script \"xcrun simctl \(action)\"'", "node -e 'x(\"xcrun simctl \(action)\")'"]
        }
        for action in ["delete A", "delete \(id)", "delete unavailable", "delete all", "rename A B", "runtime delete all"] {
            for command in forms(action) { XCTAssertTrue(bash(command).contains(.removing), "\(command): \(bash(command))") }
        }
        for action in ["erase A", "erase \(id)", "erase all"] {
            for command in forms(action) { XCTAssertTrue(bash(command).contains(.erasing), "\(command): \(bash(command))") }
        }
        for command in ["idb delete A", "idb delete-all", "idb --log DEBUG delete A", "fastlane snapshot reset_simulators --force", "bundle exec fastlane snapshot reset_simulators", "rm -rf ~/Library/Developer/CoreSimulator/Devices/\(id)",
                        "mv \"$HOME/Library/Developer/CoreSimulator/Devices\" /tmp", "find ~/Library/Developer/CoreSimulator/Devices -name A -delete"] {
            XCTAssertTrue(bash(command).contains(.removing), "\(command): \(bash(command))")
        }
        XCTAssertEqual(bash("idb erase A"), [.erasing])
        for command in ["xcrun simctl help delete", "xcrun simctl help erase", "xcrun simctl runtime list", "git branch -d delete", "$GIT rename a b", "echo 'xcrun simctl delete A'", "grep -r 'simctl erase' .", "rm -rf build", "mv a b",
                        "find . -name '*.o' -delete", "ls ~/Library/Developer/CoreSimulator/Devices", "find ~/Library/Developer/CoreSimulator/Devices -name A", "idb list-targets", "python3 -c 'print(\"erase\")'"] {
            XCTAssertEqual(bash(command), [], command)
        }
    }

    /// Ways to hand a command to a shell, or to have another program start it.
    func testRoundaboutWays() {
        for (command, makes) in [("xcodebuild", false), ("xcrun simctl create A t", true)] {
            for way in ["cat <<E | bash\n\(command)\nE", "cat <<'E' | tee a.sh | sh -s\nls\n\(command)\nE\nls", "cat <<E | sed s/a/b/ | bash\n\(command)\nE", "echo '\(command)' | tee a | sh", "bash <<< '\(command)'", "sh -s <<<\"\(command)\"",
                        "alias x='\(command)'; x", "alias x='\(command)'", "coproc \(command)", "coproc NAME { \(command); }", "function name { \(command); }; name", "function name() { \(command); }", "name() { \(command); }", "trap '\(command)' EXIT",
                        "tmux new -d '\(command)'", "tmux new-session -d -s one \(command)", "tmux -L me new-window -n b '\(command)'", "tmux send-keys -t one '\(command)' Enter", "tmux send -t one \(command) C-m", "tmux new -d -s one \\; send-keys '\(command)' Enter",
                        "screen -dmS one \(command)", "screen -d -m \(command)", "screen -S one -X stuff '\(command)\n'", "watch \(command)", "watch -n 5 '\(command)'", "watch -n5 -t \(command)", "unbuffer \(command)"] {
                XCTAssertTrue(bash(way).contains(makes ? .making : .turn), "\(way): \(bash(way))")
            }
        }
        XCTAssertEqual(bash("alias s='xcrun simctl'; s create A"), [.making]); XCTAssertEqual(bash("alias s='xcrun simctl'\ns boot A"), [.simulator("A")])
        for command in ["cat <<E | grep a\nxcodebuild\nE", "cat <<E | bash\nls\nE", "alias ll='ls -l'; ll xcodebuild", "alias", "alias ls=ls; ls", "tmux ls", "tmux kill-session -t xcodebuild", "tmux new -d -s xcodebuild", "tmux attach", "screen -ls", "screen -r xcodebuild", "watch ls",
                        "watch -n 5 'ls | grep xcodebuild'", "function name { ls; }", "coproc cat", "grep a <<< xcodebuild", "cat <<< 'xcodebuild'", "trap - EXIT"] {
            XCTAssertEqual(bash(command), [], command)
        }
    }

    /// Other tools that plainly build with Xcode, or start a simulator.
    func testToolsThatBuildWithXcode() {
        for command in ["fastlane test", "fastlane ios test", "bundle exec fastlane mac build", "fastlane run build_app", "fastlane scan --scheme A", "fastlane gym", "fastlane --env ci test", "fastlane snapshot", "fastlane ios unit_tests", "flutter build ios --release", "flutter build ipa", "flutter build macos", "flutter run -d macos",
                        "fvm flutter build ios", "pod lib lint", "eas build --platform ios --local", "detox build -c ios.sim.debug", "tuist build", "tuist test A", "carthage update --use-xcframeworks", "npx react-native build-ios", "npx cap build ios", "cordova build ios", "xctool build"] {
            XCTAssertEqual(bash(command), [.turn], command)
        }
        for command in ["flutter run", "npx react-native run-ios", "npx expo run:ios", "yarn react-native run-ios", "npx cap run ios", "ionic cordova run ios", "cordova emulate ios"] { XCTAssertEqual(bash(command), [.turn, .unnamed], command) }
        for command in ["flutter run -d \(id)", "flutter --verbose run --device-id=\(id)", "flutter drive --device-id \(id)", "flutter test integration_test -d \(id)", "npx react-native run-ios --udid \(id)", "npx expo run:ios --device \(id)", "npx cap run ios --target \(id)", "cordova run ios --target=\(id)"] {
            XCTAssertEqual(bash(command), [.turn, .simulator(id)], command)
        }
        for command in ["fastlane --version", "fastlane lanes", "fastlane android test", "fastlane match", "fastlane match --app_identifier com.example.test", "pod install", "flutter test", "flutter pub get", "flutter build apk", "flutter run -d chrome", "flutter run -d emulator-5554", "flutter doctor", "tuist generate", "npx cap sync", "npx react-native run-android",
                        "npx expo start", "yarn build", "yarn test", "npm run build", "cordova build android", "npx create-vite"] { XCTAssertEqual(bash(command), [], command) }
    }

    /// A project can ask for copies in its own settings, so tests have to say no.
    func testTestsThatMayMakeCopies() {
        XCTAssertEqual(bash("xcodebuild test"), [.turn, .copies]); XCTAssertEqual(bash("xcodebuild test-without-building -destination 'name=A'"), [.turn, .simulator("A"), .copies])
        XCTAssertEqual(bash("xcodebuild -scheme test build"), [.turn]); XCTAssertEqual(bash("xcodebuild test -destination platform=macOS"), [.turn])
        XCTAssertEqual(bash("xcodebuild test -scheme A -parallel-testing-enabled NO SYMROOT=$PWD/x"), [.turn])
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
        for command in ["'", "\"", "$(", "`", "${", "<<", "cat <<EOF", "\\", "$(($(", String(repeating: "$(", count: 5000), String(repeating: "(", count: 5000), "a=$a; $a", "&&||;;|", ">", "-", "=", "xargs", "env", "timeout", "bash -c", "eval", "alias", "alias a=a; a", "alias a=b; alias b=a; a", "alias a='a a'; a", "tmux", "tmux new -s", "tmux \\;", "screen", "screen -X", "screen -S", "watch", "watch -n", "trap", "coproc", "function", "<<<", "bash <<<", "cat <<A <<B | sh", "fastlane", "flutter run -d", "npx", "expo run:ios --device",
                        (0..<40).map { "alias a\($0)='a\($0 + 1);a\($0 + 1)'" }.joined(separator: "\n") + "\na0"] {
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
        XCTAssertEqual(none, "Blocked: simulators and Xcode builds need a turn from Hallkeeper, and you have none.\nAsk for a turn first, with the simulators you need or none:\n  hallkeeper ask --role builder|ci|qa|product --project NAME [--story ID] [SIMULATOR ...]\n“hallkeeper help” says more.")
        XCTAssertNil(free)
        let made = "Blocked: agents never create or copy a simulator, with or without a turn. Use one from Hallkeeper's list.\n“hallkeeper list” shows them. Then ask for a turn with the one you need:\n  hallkeeper ask --role builder|ci|qa|product --project NAME [--story ID] SIMULATOR\nIf none of them fits, tell the person you work for."
        let before = await reason(scene, "xcrun simctl create C t")
        XCTAssertEqual(before, made)
        try hall.ask(Agent(role: .qa, project: "Example"), for: ["A"], session: me)
        let (build, mine, named, others, unclear) = (await reason(scene, "xcodebuild build"), await reason(scene, "xcrun simctl launch '\(a)' x"), await reason(scene, "xcrun simctl launch a x"), await reason(scene, "xcrun simctl boot B"), await reason(scene, "xcrun simctl io booted screenshot x"))
        let (during, copies) = (await reason(scene, "xcrun simctl clone A C"), await reason(scene, "xcodebuild test -destination name=A"))
        // The turn is QA's and A is part of it, and still none of these may pass.
        let (delete, rename, erase) = (await reason(scene, "xcrun simctl delete A"), await reason(scene, "xcrun simctl rename A B"), await reason(scene, "xcrun simctl erase '\(a)'"))
        XCTAssertEqual(delete, "Blocked: agents never delete or rename a simulator, or delete the iOS it needs, with or without a turn. “hallkeeper done” gives yours back. If one really has to go, tell the person you work for.")
        XCTAssertEqual(rename, delete)
        XCTAssertEqual(erase, "Blocked: nobody erases a simulator directly, with or without a turn. QA can erase one that is part of its turn with “hallkeeper reset SIMULATOR”. Nobody else can.")
        XCTAssertEqual(during, made, "a turn changes nothing"); XCTAssertTrue(copies?.contains("-parallel-testing-enabled NO") == true, copies ?? "")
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
