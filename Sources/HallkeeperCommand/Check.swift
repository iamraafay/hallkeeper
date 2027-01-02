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
          \(me) ask --role builder|ci|qa --project NAME [--story ID] [SIMULATOR ...]
        “\(me) help” says more.
        """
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
            case .turn: continue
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
            return Shell.commands(in: command).flatMap(needs)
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
    private static let harmless: Set = ["", "help", "list", "runtime", "create", "logverbose", "diagnose", "getenv", "get_app_container", "listapps", "appinfo"]
    /// Xcode builds nothing when it is asked one of these.
    private static let questions: Set = ["-version", "-list", "-showsdks", "-showdestinations", "-showBuildSettings", "-showTestPlans", "-help", "-usage", "-license",
                                         "-checkFirstLaunchStatus", "-runFirstLaunch", "-downloadPlatform", "-resolvePackageDependencies"]

    private static func needs(_ command: [Shell.Word]) -> [Need] {
        guard let first = command.first else { return [] }
        let rest = Array(command.dropFirst())
        switch Shell.program(first) {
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
    private static func named(_ word: Shell.Word) -> Need { word.isOpen || ["booted", "all", "unavailable"].contains(word.text) ? .unnamed : .simulator(word.text) }

    private static func simctl(_ words: [Shell.Word]) -> [Need] {
        var rest = words[...]
        while let option = rest.first, option.text.hasPrefix("-") { rest = rest.dropFirst(["--set", "--profiles"].contains(option.text) ? 2 : 1) }
        guard let action = rest.popFirst() else { return [] }
        if !action.isOpen && harmless.contains(action.text) { return [] }
        // The first thing after the action that isn't an option.
        while let option = rest.first, option.text.hasPrefix("-") { rest = rest.dropFirst(["-a", "--arch"].contains(option.text) ? 2 : 1) }
        return [rest.first.map(named) ?? .unnamed]
    }

    private static func xcodebuild(_ words: [Shell.Word]) -> [Need] {
        if words.contains(where: { questions.contains($0.text) }) { return [] }
        var needs = [Need.turn]
        for (index, word) in words.enumerated() where word.text == "-destination" && index + 1 < words.count {
            let destination = words[index + 1]
            var parts: [String: String] = [:]
            for part in destination.text.split(separator: ",") {
                let pair = part.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                if pair.count == 2 { parts[pair[0].lowercased()] = pair[1] }
            }
            let platform = parts["platform"] ?? parts["generic/platform"] ?? ""
            if destination.isOpen { needs.append(.unnamed); continue }
            if parts["generic/platform"] != nil || (!platform.isEmpty && !platform.contains("Simulator")) { continue }
            if let id = parts["id"] {
                // A real device has another kind of ID, and isn't Hallkeeper's business.
                if platform.contains("Simulator") || UUID(uuidString: id) != nil { needs.append(.simulator(id)) }
            } else { needs.append(parts["name"].map(Need.simulator) ?? .unnamed) }
        }
        return needs
    }
}
