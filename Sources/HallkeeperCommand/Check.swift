import Foundation

/// Decides whether an agent may go on with something, before it happens. It looks only for what starts a simulator,
/// uses one, or builds with Xcode, and lets everything else pass without asking anyone.
public struct Check {
    let path: String, me: String
    public init(path: String, me: String) { self.path = path; self.me = me }

    /// What a command needs.
    enum Need: Equatable {
        case turn
        /// This simulator, by name or ID.
        case simulator(String)
        /// Some simulator, and the command doesn't say which.
        case unnamed
        /// Makes or copies a simulator. Nobody may, with or without a turn.
        case making
        /// Deletes or renames one, or deletes the iOS it needs. Nobody may either.
        case removing
        /// Erases one. Only QA may, and only through Hallkeeper, so that it is on record.
        case erasing
        /// What `simctl` or `xcodebuild` should do is only known when the command runs.
        case hidden
        /// Tests that Xcode may run on copies of the simulator, if the project says so.
        case copies
    }

    /// Why the agent has to stop, or nil to go on. `data` is what Claude Code says about the tool it is about to use.
    public func reason(_ data: Data) -> String? {
        guard let call = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let tool = call["tool_name"] as? String else {
            return "Hallkeeper couldn't read what you are about to do, so it is blocked."
        }
        let needs = Self.needs(tool: tool, input: call["tool_input"] as? [String: Any] ?? [:])
        guard !needs.isEmpty else { return nil }
        let how = """
        Ask for a turn first, with the simulators you need or none:
          \(me) ask --role builder|ci|qa|product --project NAME [--story ID] [SIMULATOR ...]
        “\(me) help” says more.
        """
        // These don't depend on a turn, so Hallkeeper isn't asked.
        if needs.contains(.making) {
            return """
            Blocked: agents never create or copy a simulator, with or without a turn. Use one from Hallkeeper's list.
            “\(me) list” shows them. Then ask for a turn with the one you need:
              \(me) ask --role builder|ci|qa|product --project NAME [--story ID] SIMULATOR
            If none of them fits, tell the person you work for.
            """
        }
        if needs.contains(.removing) {
            return "Blocked: agents never delete or rename a simulator, or delete the iOS it needs, with or without a turn. “\(me) done” gives yours back. If one really has to go, tell the person you work for."
        }
        if needs.contains(.erasing) {
            return "Blocked: nobody erases a simulator directly, with or without a turn. QA can erase one that is part of its turn with “\(me) reset SIMULATOR”. Nobody else can."
        }
        if needs.contains(.hidden) { return "Blocked: write out in the command itself what simctl or xcodebuild should do, without variables for it." }
        let answer: Answer
        do { answer = try Line.ask(Question(.holding), at: path) } catch {
            return "Blocked: simulators and Xcode builds need a turn from Hallkeeper. \(Command.explain(error))\n\(how)"
        }
        guard let mine = answer.simulators else {
            return "Blocked: simulators and Xcode builds need a turn from Hallkeeper, and you have none." + (answer.text.isEmpty ? "" : " \(answer.text)") + "\n" + how
        }
        let names = mine.isEmpty ? "Your turn has no simulator." : "Your turn has " + mine.map { "\($0.name) (\($0.id))" }.joined(separator: " and ") + "."
        for need in needs {
            switch need {
            case .turn, .making, .removing, .erasing, .hidden: continue
            case .copies: return "Blocked: Xcode may run these tests on copies of the simulator, and nobody makes those. Add this to the command: -parallel-testing-enabled NO"
            case .unnamed: return "Blocked: say which simulator, with its ID written out in the command. \(names)"
            case .simulator(let wanted):
                if mine.contains(where: { [$0.id, $0.name].contains { $0.caseInsensitiveCompare(wanted) == .orderedSame } }) { continue }
                return "Blocked: “\(wanted)” isn't part of your turn. \(names) For another one, give this turn back with “\(me) done” and ask again."
            }
        }
        return nil
    }

    static func needs(tool: String, input: [String: Any]) -> [Need] {
        if let command = input["command"] as? String, ["Bash", "Monitor"].contains(tool) || tool.hasPrefix("mcp__terminal__") {
            let commands = Shell.commands(in: command)
            // Such as $(xcrun --find simctl) create.
            let found = command.contains("simctl") ? commands.compactMap { $0.count > 1 && $0[0].isOpen ? never(Array($0.dropFirst())) : nil } : []
            return found + commands.flatMap(needs)
        }
        if tool.hasPrefix("mcp__Claude_Code_iOS_Simulator__") {
            if tool.hasSuffix("build") { return [.turn] }
            if input["action"] as? String == "detach" { return [] }
            return [((input["device"] ?? input["udid"]) as? String).map(Need.simulator) ?? .unnamed]
        }
        if tool.hasPrefix("mcp__xcode__") {
            let builds = ["Build", "RunProject", "RunAllTests", "RunSomeTests", "RunCodeSnippet", "RenderPreview", "DeviceInteraction"]
            // Reading the log of an earlier build starts nothing.
            return !tool.contains("GetBuildLog") && !tool.contains("BuildSetting") && builds.contains(where: tool.contains) ? [.turn] : []
        }
        if tool.hasPrefix("mcp__computer-use__") {
            // Only apps are named here, so a turn with a simulator is the most it can check.
            let text = (try? JSONSerialization.data(withJSONObject: input)).map { String(decoding: $0, as: UTF8.self).lowercased() } ?? ""
            return text.contains("simulator") || text.contains("device hub") ? [.turn] : []
        }
        return []
    }

    // MARK: Programs

    /// These only read, or aren't about one simulator.
    private static let harmless: Set = ["", "help", "list", "runtime", "logverbose", "diagnose", "getenv", "get_app_container", "listapps", "appinfo"]
    /// Xcode builds nothing when it is asked one of these.
    private static let questions: Set = ["-version", "-list", "-showsdks", "-showdestinations", "-showBuildSettings", "-showTestPlans", "-help", "-usage", "-license",
                                         "-checkFirstLaunchStatus", "-runFirstLaunch", "-downloadPlatform", "-resolvePackageDependencies"]

    /// What no agent may ask `simctl` for, whatever its turn.
    private static func never(_ words: [Shell.Word]) -> Need? {
        switch words.first?.text {
        case "create", "clone": .making
        case "delete", "rename", "delete-all": .removing
        case "runtime": words.contains { $0.text == "delete" } ? .removing : nil
        case "erase": .erasing
        default: nil
        }
    }
    /// Programs that take files away, and the place where every simulator is kept.
    private static let removers: Set = ["rm", "rmdir", "mv", "unlink", "trash"], home = "CoreSimulator/Devices"
    /// Languages that can start a program from a line of their own.
    private static let languages = ["python", "node", "ruby", "perl", "osascript", "swift", "php", "deno", "bun"]
    /// The same things, written in another language, such as ["simctl", "create", …].
    private static func never(in text: String) -> [Need] {
        func has(_ pattern: String) -> Bool { text.range(of: pattern, options: .regularExpression) != nil }
        let simctl = #"simctl\b[\s"'`,\[\]()\\]+"#
        return (has(simctl + #"(create|clone)\b"#) || has(copies) ? [.making] : [])
            + (has(simctl + #"(delete|rename|runtime[\s"'`,\\]+delete)\b"#) ? [.removing] : []) + (has(simctl + #"erase\b"#) ? [.erasing] : [])
    }
    private static let copies = #"-parallel-testing-enabled[\s"'`,\\]+YES\b|-(parallel-testing-worker-count|maximum-parallel-testing-workers)\b"#

    private static func needs(_ command: [Shell.Word]) -> [Need] {
        guard let first = command.first else { return [] }
        let rest = Array(command.dropFirst()), program = Shell.program(first)
        if languages.contains(where: program.hasPrefix) {
            return rest.flatMap { never(in: $0.text) }
        }
        switch program {
        case "idb":
            // Its own options may come first, some with a value.
            return rest.prefix(4).compactMap { ["runtime", "rename"].contains($0.text) ? nil : never([$0]) }
        case "fastlane", "snapshot":
            // Deletes every simulator and makes new ones.
            return rest.contains { $0.text == "reset_simulators" } ? [.making, .removing] : program == "fastlane" ? fastlane(rest) : []
        case _ where builders.contains(program): return builder(program, rest)
        case _ where removers.contains(program), "find":
            return rest.contains { $0.text.contains(home) } && (program != "find" || rest.contains { $0.text == "-delete" }) ? [.removing] : []
        case "maestro": return rest.contains { $0.text == "start-device" } ? [.making] : []
        case "simctl": return simctl(rest)
        case "xcodebuild": return xcodebuild(rest)
        case "open":
            let isSimulator = rest.contains { ["Simulator", "Simulator.app", "com.apple.iphonesimulator", "Device Hub", "Device Hub.app"].contains(Shell.program($0)) }
            guard isSimulator else { return [] }
            // Opened by itself, it starts the one used last.
            guard let index = rest.firstIndex(where: { $0.text == "-CurrentDeviceUDID" }), index + 1 < rest.count else { return [.unnamed] }
            return [named(rest[index + 1])]
        default: return []
        }
    }

    // MARK: Tools that build with Xcode themselves

    private static let builders: Set = ["flutter", "tuist", "carthage", "xctool", "react-native", "expo", "cap", "capacitor", "cordova", "detox", "eas", "pod"]

    /// A lane can do anything, so only its name says what. `fastlane beta` may build too, and nobody can tell.
    private static func fastlane(_ words: [Shell.Word]) -> [Need] {
        var rest = words.map(\.text)[...]
        while let option = rest.first, option.hasPrefix("-") { rest = rest.dropFirst(option == "--env" ? 2 : 1) }
        let names = rest.prefix { !$0.hasPrefix("-") }
        guard !names.contains("android") else { return [] }
        let others: Set = ["lanes", "list", "docs", "init", "env", "action", "actions", "add_plugin", "search_plugins"]
        guard let first = names.first, !others.contains(first) else { return [] }
        return names.contains { name in ["test", "build", "gym", "scan", "snapshot", "screenshot", "archive"].contains(where: name.lowercased().contains) } ? [.turn] : []
    }

    private static func builder(_ program: String, _ words: [Shell.Word]) -> [Need] {
        /// The value of the first of these options, as in "--target X" and "--target=X".
        func value(_ names: String...) -> Shell.Word? {
            for (index, word) in words.enumerated() {
                if names.contains(word.text) { return index + 1 < words.count && !words[index + 1].text.hasPrefix("-") ? words[index + 1] : nil }
                if let name = names.first(where: { word.text.hasPrefix($0 + "=") }) { return Shell.Word(text: String(word.text.dropFirst(name.count + 1)), isOpen: word.isOpen) }
            }
            return nil
        }
        func has(_ names: String...) -> Bool { words.contains { names.contains($0.text) } }
        /// Without a name, these pick a simulator themselves.
        func on(_ device: Shell.Word?) -> [Need] { [.turn, device.map(named) ?? .unnamed] }

        switch program {
        case "flutter":
            if has("build") { return has("ios", "ipa", "macos", "ios-framework", "macos-framework") ? [.turn] : [] }
            guard has("run", "drive") || has("test") && words.contains(where: { $0.text.contains("integration_test") }) else { return [] }
            guard let device = value("-d", "--device-id"), !device.isOpen else { return on(nil) }
            let id = device.text
            if id == "macos" { return [.turn] }
            // Browsers, other systems, and what Android calls its devices.
            let isOther = ["chrome", "edge", "web-server", "web", "linux", "windows", "android"].contains(id) || id.hasPrefix("emulator-") || id.contains(":") || id.range(of: "^[0-9A-Z]{6,20}$", options: .regularExpression) != nil
            // A real iPhone.
            let isReal = id.range(of: "^([0-9A-Fa-f]{8}-[0-9A-Fa-f]{16}|[0-9a-f]{40})$", options: .regularExpression) != nil
            return isOther ? [] : isReal ? [.turn] : on(device)
        case "react-native":
            if has("run-ios") { return has("--device") && value("--udid", "--simulator") == nil ? [.turn] : on(value("--udid", "--simulator")) }
            return has("build-ios", "run-macos", "build-macos") ? [.turn] : []
        case "expo":
            if has("run:ios") { return on(value("--device", "-d")) }
            return has("start") && has("--ios", "-i") ? [.unnamed] : []
        case "cap", "capacitor", "cordova":
            guard has("ios"), !has("--list") else { return [] }
            if has("run", "emulate") { return has("--device") ? [.turn] : on(value("--target")) }
            return has("build", "compile") ? [.turn] : []
        case "eas": return has("build") && has("--local") && !has("android") ? [.turn] : []
        case "detox": return has("build", "test") && words.contains { $0.text.contains("ios") } ? [.turn] : []
        case "tuist": return ["build", "test", "run", "xcodebuild", "cache"].contains(words.first?.text) ? [.turn] : []
        case "carthage": return ["build", "update", "bootstrap"].contains(words.first?.text) && !has("--no-build") ? [.turn] : []
        case "pod": return has("lint") || has("push") && has("repo", "trunk") ? [.turn] : []
        default: return [.turn]
        }
    }
    private static func named(_ word: Shell.Word) -> Need { word.isOpen || ["booted", "all", "unavailable"].contains(word.text) ? .unnamed : .simulator(word.text) }

    private static func simctl(_ words: [Shell.Word]) -> [Need] {
        var rest = words[...]
        while let option = rest.first, option.text.hasPrefix("-") { rest = rest.dropFirst(["--set", "--profiles"].contains(option.text) ? 2 : 1) }
        guard let action = rest.popFirst() else { return [] }
        if action.isOpen { return [.hidden] }
        if let never = never([action] + rest) { return [never] }
        if harmless.contains(action.text) { return [] }
        // The first thing after the action that isn't an option.
        while let option = rest.first, option.text.hasPrefix("-") { rest = rest.dropFirst(["-a", "--arch"].contains(option.text) ? 2 : 1) }
        return [rest.first.map(named) ?? .unnamed]
    }

    /// Options without a value after them.
    private static let switches: Set = ["-quiet", "-verbose", "-hideShellScriptEnvironment", "-allowProvisioningUpdates", "-allowProvisioningDeviceRegistration", "-skipPackagePluginValidation",
                                        "-skipMacroValidation", "-skipUnavailableActions", "-disableAutomaticPackageResolution", "-onlyUsePackageVersionsFromResolvedFile", "-skipPackageUpdates", "-alltargets", "-json",
                                        "-parallelizeTargets", "-disable-concurrent-destination-testing", "-run-tests-until-failure", "-retry-tests-on-failure"]

    private static func xcodebuild(_ words: [Shell.Word]) -> [Need] {
        if words.contains(where: { questions.contains($0.text) }) { return [] }
        var needs = [Need.turn], isTest = false, staysOnOne = false
        /// Whether anything it runs on is, or may be, a simulator.
        var others = 0, destinations = 0
        var index = 0
        while index < words.count {
            let word = words[index]
            index += 1
            guard word.text.hasPrefix("-") else {
                if word.isOpen, word.text.hasPrefix("$") || word.text == "…" { return [.hidden] }
                if ["test", "test-without-building"].contains(word.text) { isTest = true }
                continue
            }
            if switches.contains(word.text) { continue }
            guard index < words.count else { break }
            let value = words[index]
            index += 1
            switch word.text {
            case "-parallel-testing-worker-count", "-maximum-parallel-testing-workers": return [.making]
            case "-parallel-testing-enabled":
                guard !value.isOpen, value.text.uppercased() == "NO" else { return [.making] }
                staysOnOne = true
            case "-destination":
                destinations += 1
                let found = destination(value)
                if let found { needs.append(found) } else { others += 1 }
            default: break
            }
        }
        if isTest, !staysOnOne, destinations == 0 || others < destinations { needs.append(.copies) }
        return needs
    }

    /// The simulator it names, or nil when it is for something else, such as the Mac or a real device.
    private static func destination(_ word: Shell.Word) -> Need? {
        if word.isOpen { return .unnamed }
        var parts: [String: String] = [:]
        for part in word.text.split(separator: ",") {
            let pair = part.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if pair.count == 2 { parts[pair[0].lowercased()] = pair[1] }
        }
        let platform = parts["platform"] ?? ""
        if parts["generic/platform"] != nil || (!platform.isEmpty && !platform.contains("Simulator")) { return nil }
        guard let id = parts["id"] else { return parts["name"].map(Need.simulator) ?? .unnamed }
        // A real device has another kind of ID, and isn't Hallkeeper's business.
        return platform.contains("Simulator") || UUID(uuidString: id) != nil ? .simulator(id) : nil
    }
}
