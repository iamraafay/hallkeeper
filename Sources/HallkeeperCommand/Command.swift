import Foundation

/// The command agents use.
public struct Command {
    let path: String
    /// How to call this command again, in words an agent can copy.
    let me: String
    let print: (String) -> Void
    let sleep: () -> Void

    public init(path: String, me: String, print: @escaping (String) -> Void, sleep: @escaping () -> Void) {
        self.path = path; self.me = me; self.print = print; self.sleep = sleep
    }

    public static func help(_ me: String) -> String {
        """
        Hallkeeper gives agents turns with this Mac's simulators and Xcode builds.

          \(me) ask --role builder|ci|qa|product --project NAME [--story ID] [SIMULATOR ...]

        Name the simulators you need, or none if you only build. You get all of them or wait in line.

          wait               Ends when your turn begins. Run it in the background and do something else.
          done               Give your turn back, as soon as you don't need it. Add --passed or --failed.
          leave              Leave the line.
          list               The simulators, who has them, and the line.
          restart SIMULATOR  Start one of yours again.
          reset SIMULATOR    QA only: erase every app and all data on one of yours.
          add SIMULATOR      Put one that is already on this Mac on the list. Use its name or ID.
          remove SIMULATOR   Take one off the list. It isn't deleted.

        Never create, copy, delete, rename or erase a simulator yourself. Hallkeeper starts yours and shuts them down. Use them by the ID you are given.
        A turn ends when you give it back, when its time is up, or when your session closes.
        If an app crashes in one of your simulators, your next answer brings its report.
        With more than one turn in a session, say which with --role, --project and --story.

        Ends with 0: done. 1: refused. 2: not understood. 3: still in line. 4: Hallkeeper is closed.
        """
    }

    public func run(_ arguments: [String]) -> Exit {
        guard let first = arguments.first, !["help", "--help", "-h"].contains(first), !arguments.contains("--help") else { print(Self.help(me)); return .done }
        let question: Question
        switch Self.parse(arguments) {
        case .success(let parsed): question = parsed
        case .failure(let problem): print("\(problem.text) See “\(me) help”."); return .misused
        }
        do {
            var answer = try Line.ask(question, at: path)
            while answer.isPending {
                sleep()
                answer = try Line.ask(Question(.wait, role: question.role, project: question.project, story: question.story), at: path)
            }
            print(answer.text.replacingOccurrences(of: "{me}", with: me))
            // Only now: if this was stopped before the agent could read it, it is said again next time.
            if !answer.told.isEmpty { _ = try? Line.ask(Question(.told, names: answer.told), at: path) }
            return answer.exit
        } catch {
            print(Self.explain(error))
            return (error as? Line.Trouble) == .closed ? .closed : .refused
        }
    }

    static func explain(_ error: Error) -> String {
        switch error as? Line.Trouble {
        case .closed: "Hallkeeper is closed, so nothing was started. Turns that are running keep their simulators and their time. Ask a person to open it."
        case .notAllowed: "This program isn't allowed to reach Hallkeeper. If it runs in a sandbox, a person can allow it. See Hallkeeper's README."
        default: "Hallkeeper didn't answer, so this may not have been done. Use “list” to see."
        }
    }

    struct Problem: Error, Equatable { var text: String }
    static func parse(_ arguments: [String]) -> Result<Question, Problem> {
        guard let action = Question.Action(rawValue: arguments[0]), action != .told, action != .holding else { return .failure(Problem(text: "There is no “\(arguments[0])”.")) }
        var question = Question(action), rest = arguments.dropFirst()
        while let next = rest.popFirst() {
            switch next {
            case "--role", "--project", "--story":
                guard let value = rest.popFirst()?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty, !value.hasPrefix("--") else { return .failure(Problem(text: "\(next) needs a value.")) }
                switch next { case "--role": question.role = value.lowercased(); case "--project": question.project = value; default: question.story = value }
            case "--passed" where action == .done: question.result = "passed"
            case "--failed" where action == .done: question.result = "failed"
            case _ where next.hasPrefix("-"): return .failure(Problem(text: "“\(action.rawValue)” doesn't know \(next)."))
            default: question.names.append(next)
            }
        }
        if let role = question.role, !["builder", "ci", "qa", "product"].contains(role) { return .failure(Problem(text: "The role is builder, ci, qa or product.")) }
        if question.story != nil || question.role != nil || question.project != nil || action == .ask, question.role == nil || question.project == nil {
            return .failure(Problem(text: "Say who you are with --role and --project."))
        }
        switch action {
        case .restart, .reset, .add, .remove:
            if question.names.count != 1 { return .failure(Problem(text: "Name one simulator. Put quotes around a name with spaces.")) }
        case .ask: break
        default: if !question.names.isEmpty { return .failure(Problem(text: "“\(action.rawValue)” takes no name.")) }
        }
        return .success(question)
    }
}
