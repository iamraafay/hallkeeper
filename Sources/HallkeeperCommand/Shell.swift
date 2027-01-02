import Foundation

/// Reads a shell command far enough to see which programs it starts directly, with what.
/// It doesn't run anything, and doesn't look inside scripts.
struct Shell {
    struct Word: Equatable {
        var text = ""
        /// Part of it is only known when the command runs.
        var isOpen = false
    }

    private(set) var commands: [[Word]] = []
    private var variables: [String: String] = [:]
    private var aliases: [String: String] = [:], expanded = 0
    private var depth = 0
    /// What goes into the next command through a pipe, as far as it is known. `isExact` is false when something
    /// in between, such as sed, may have changed it.
    private var piped: (text: String, isExact: Bool)?

    static func commands(in text: String) -> [[Word]] {
        var shell = Shell()
        shell.read(Array(text))
        return shell.commands
    }

    private mutating func read(_ text: [Character]) {
        // Deep enough for any real command, and no way to keep it busy.
        guard depth < 8 else { return }
        depth += 1
        defer { depth -= 1 }
        var words: [Word] = [], word: Word?
        var skipsNext = false // The file after > or <.
        var wantsString = false, string: String? // What comes after <<<.
        var heredocs: [String] = [], wantsHeredoc = false
        var index = 0

        func at(_ offset: Int) -> Character? { index + offset < text.count ? text[index + offset] : nil }
        func endWord() {
            guard let done = word else { return }
            word = nil
            if wantsHeredoc { heredocs.append(done.text); wantsHeredoc = false }
            else if wantsString { string = done.text; wantsString = false }
            else if skipsNext { skipsNext = false } else { words.append(done) }
        }
        func add(_ text: String) { word = Word(text: (word?.text ?? "") + text, isOpen: word?.isOpen ?? false) }
        func open(_ text: String) { word = Word(text: (word?.text ?? "") + text, isOpen: true) }
        /// The text up to the matching bracket. `index` is on the opening one, and ends on the closing one.
        func inside(_ opening: Character, _ closing: Character) -> [Character] {
            var level = 0, quote: Character?, found: [Character] = []
            while index < text.count {
                let next = text[index]
                if next == "\\", quote != "'" { found.append(next); if let after = at(1) { found.append(after) }; index += 2; continue }
                if let open = quote { if next == open { quote = nil } }
                else if next == "'" || next == "\"" { quote = next }
                else if next == opening { level += 1 }
                else if next == closing { level -= 1; if level == 0 { return Array(found.dropFirst()) } }
                found.append(next)
                index += 1
            }
            return Array(found.dropFirst())
        }

        /// Commands that wait for the text of a here-document: the one it is for, and those it is piped through.
        var waiting: [[Word]] = [], isPiped = false
        func endCommand(_ shell: inout Shell, isPipe: Bool = false) {
            endWord()
            skipsNext = false; wantsHeredoc = false; wantsString = false
            if !heredocs.isEmpty, waiting.isEmpty || isPiped { waiting.append(words) }
            isPiped = isPipe
            let given = string.map { ($0, true) } ?? shell.piped
            string = nil
            shell.piped = nil
            shell.add(words, input: given?.0, isExact: given?.1 ?? true)
            if isPipe, let first = words.first.map(Self.program) {
                // Only what these two write is known beforehand. Others may pass on what they were given.
                if ["echo", "printf"].contains(first) {
                    shell.piped = (words.dropFirst().filter { !$0.text.hasPrefix("-") }.map(\.text).joined(separator: " ").replacingOccurrences(of: "\\n", with: "\n"), true)
                } else if let given { shell.piped = (given.0, given.1 && ["cat", "tee"].contains(first)) }
            }
            words = []
        }
        func dollar(_ shell: inout Shell) {
            if at(1) == "(" {
                index += 1
                let isSum = at(1) == "("
                let inner = inside("(", ")")
                if !isSum { shell.read(inner) }
                return open("$(…)")
            }
            var name = ""
            if at(1) == "{" {
                index += 1
                name = String(inside("{", "}"))
            } else {
                while let next = at(1), next == "_" || (next.isASCII && (next.isLetter || next.isNumber)) { name.append(next); index += 1 }
                // Whatever a function or script was given.
                if name.isEmpty, let next = at(1), "@*".contains(next) { index += 1; return open("$" + String(next)) }
                if name.isEmpty { return add("$") }
            }
            if let value = shell.variables[name] { add(value) } else { open("$" + name) }
        }
        func backtick(_ shell: inout Shell) {
            var inner: [Character] = []
            index += 1
            while let next = at(0), next != "`" { inner.append(next); index += 1 }
            shell.read(inner)
            open("$(…)")
        }

        while index < text.count {
            let next = text[index]
            switch next {
            case "\\":
                if let after = at(1), after != "\n" { add(String(after)) }
                index += 1
            case "'":
                add("")
                index += 1
                while let next = at(0), next != "'" { add(String(next)); index += 1 }
            case "\"":
                add("")
                index += 1
                while let next = at(0), next != "\"" {
                    if next == "\\", let after = at(1) {
                        if after != "\n" { add("\"\\$`".contains(after) ? String(after) : "\\" + String(after)) }
                        index += 1
                    } else if next == "$" { dollar(&self) } else if next == "`" { backtick(&self) } else { add(String(next)) }
                    index += 1
                }
            case "$": dollar(&self)
            case "`": backtick(&self)
            case " ", "\t", "\r": endWord()
            case "#" where word == nil:
                while let next = at(1), next != "\n" { _ = next; index += 1 }
            case "\n":
                endCommand(&self)
                // The lines of a here-document are text, not commands.
                while !heredocs.isEmpty {
                    let end = heredocs.removeFirst()
                    var lines: [String] = []
                    defer { for (place, one) in waiting.enumerated() { self.add(one, input: lines.joined(separator: "\n"), isExact: place == 0, isHeredoc: true) } }
                    while index + 1 < text.count {
                        var line = ""
                        while let next = at(1), next != "\n" { line.append(next); index += 1 }
                        index += 1
                        if line.trimmingCharacters(in: .whitespaces) == end { break }
                        lines.append(line)
                    }
                }
                waiting = []
            case "<" where at(1) == "(", ">" where at(1) == "(":
                index += 1
                read(inside("(", ")"))
                open("$(…)")
            case "<", ">":
                endWord()
                if next == "<", at(1) == "<", at(2) != "<" {
                    index += at(2) == "-" ? 2 : 1
                    wantsHeredoc = true
                } else if next == "<", at(1) == "<" {
                    index += 2
                    wantsString = true
                } else {
                    while let after = at(1), "<>&|".contains(after) { index += 1 }
                    skipsNext = true
                }
            case "&" where at(1) == ">": break
            case "|" where at(1) != "|":
                if at(1) == "&" { index += 1 }
                endCommand(&self, isPipe: true)
            case ";", "&", "|", "(", ")": endCommand(&self)
            default: add(String(next))
            }
            index += 1
        }
        endCommand(&self)
    }

    // MARK: Looking through the programs that only start another one

    private static let keywords: Set = ["if", "then", "else", "elif", "do", "while", "until", "!", "{", "}", "time", "command", "builtin", "exec", "nohup", "export", "local", "declare", "readonly", "noglob", "function", "coproc", "fi", "done", "esac"]
    /// Each with its options that take a value.
    private static let starters: [String: Set<String>] = [
        "sudo": ["-u", "-g", "-h", "-p", "-C", "-r", "-t"], "env": ["-u", "-S", "-P", "-C"], "nice": ["-n"], "caffeinate": ["-t", "-w"],
        "arch": ["-arch", "-e", "-d"], "xcrun": ["--sdk", "-sdk", "--toolchain", "-toolchain"], "timeout": ["-s", "-k", "--signal", "--kill-after"],
        "gtimeout": ["-s", "-k", "--signal", "--kill-after"], "stdbuf": ["-i", "-o", "-e"], "setsid": [], "bundle": [], "unbuffer": [], "fvm": [], "ionic": [], "npx": ["-p", "--package"], "bunx": [], "yarn": [], "pnpm": [], "dlx": [], "script": ["-t", "-F"],
    ]
    private static let shells: Set = ["sh", "bash", "zsh", "dash", "ksh"]

    /// What is left after the options. The letters are those that take a value, as in "-s one" or "-dms one".
    private static func afterOptions(_ words: ArraySlice<Word>, _ valued: String) -> ArraySlice<Word> {
        var rest = words
        while let option = rest.first?.text, option.hasPrefix("-"), option.count > 1 {
            rest = rest.dropFirst()
            if option == "--" { break }
            if !option.hasPrefix("--"), let index = option.dropFirst().firstIndex(where: valued.contains), option.index(after: index) == option.endIndex { rest = rest.dropFirst() }
        }
        return rest
    }
    /// For a program that takes a command either as one text or word by word.
    private mutating func run(_ words: ArraySlice<Word>) {
        if words.count == 1 { read(Array(words.first!.text)) } else { add(Array(words)) }
    }

    /// The commands of tmux that start something, by both names, with their options that take a value.
    private static let tmux: [String: String] = [
        "new-session": "sntcxyeFf", "new": "sntcxyeFf", "new-window": "ceFnt", "neww": "ceFnt", "split-window": "ceFltp", "splitw": "ceFltp", "respawn-pane": "cet", "respawnp": "cet",
        "respawn-window": "cet", "respawnw": "cet", "run-shell": "dct", "run": "dct", "pipe-pane": "t", "pipep": "t", "display-popup": "bcdehsStTwxy", "popup": "bcdehsStTwxy",
        "if-shell": "t", "if": "t", "send-keys": "tNc", "send": "tNc",
    ]
    private mutating func tmux(_ words: ArraySlice<Word>) {
        for part in Self.afterOptions(words, "LSfcT").split(whereSeparator: { $0.text == ";" }) {
            guard let name = part.first?.text, let valued = Self.tmux[name] else { continue }
            let rest = Self.afterOptions(part.dropFirst(), valued)
            if name.hasPrefix("send") { typed(rest) } else if name.hasPrefix("if") { for word in rest { read(Array(word.text)) } } else { run(rest) }
        }
    }
    private mutating func screen(_ words: ArraySlice<Word>) {
        if let index = words.firstIndex(where: { $0.text == "-X" }) {
            let rest = words[(index + 1)...]
            if rest.first?.text == "stuff" { typed(rest.dropFirst()) } else if ["screen", "exec"].contains(rest.first?.text) { run(rest.dropFirst()) }
            return
        }
        // To look at one, or to go back to it.
        guard !words.prefix(while: { $0.text.hasPrefix("-") }).contains(where: { ["-ls", "-list", "-wipe"].contains($0.text) || !$0.text.hasPrefix("-S") && $0.text.contains { "rRx".contains($0) } }) else { return }
        run(Self.afterOptions(words, "SceghpstT"))
    }
    /// Typed into another shell.
    private mutating func typed(_ words: ArraySlice<Word>) {
        let text = words.map { ["Enter", "KPEnter", "C-m", "C-j"].contains($0.text) ? "\n" : $0.text }.joined(separator: " ")
        read(Array(["\\n", "\\r", "\\015", "^M"].reduce(text) { $0.replacingOccurrences(of: $1, with: "\n") }))
    }

    /// `input` is what the command reads, if that is known. Shells run it, and other languages too.
    /// The command itself was added already when its here-document comes.
    private mutating func add(_ command: [Word], input: String? = nil, isExact: Bool = true, isHeredoc: Bool = false) {
        var rest = command[...]
        while let first = rest.first {
            if let equals = first.text.firstIndex(of: "="), equals != first.text.startIndex,
               first.text[..<equals].allSatisfy({ $0 == "_" || ($0.isASCII && ($0.isLetter || $0.isNumber)) }) {
                variables[String(first.text[..<equals])] = first.isOpen ? nil : String(first.text[first.text.index(after: equals)...])
                rest = rest.dropFirst()
                continue
            }
            let name = Self.program(first)
            // Two words from one variable.
            if name.contains(" ") { rest = first.text.split(separator: " ").map { Word(text: String($0)) } + rest.dropFirst(); continue }
            if let text = aliases[name], !isHeredoc, expanded < 100 {
                expanded += 1
                // Without itself, as in alias ls='ls -l'.
                aliases[name] = nil
                defer { aliases[name] = text }
                var inner = Shell()
                inner.read(Array(text))
                for one in inner.commands.dropLast() { add(one) }
                return add((inner.commands.last ?? []) + rest.dropFirst())
            }
            if name == "alias" {
                for word in rest.dropFirst() {
                    guard let equals = word.text.firstIndex(of: "="), !isHeredoc else { continue }
                    let text = String(word.text[word.text.index(after: equals)...])
                    aliases[String(word.text[..<equals])] = text
                    read(Array(text))
                }
                return
            }
            if name == "function" || name == "coproc" && rest.dropFirst(2).first?.text == "{" { rest = rest.dropFirst(2); continue }
            if Self.keywords.contains(name) { rest = rest.dropFirst(); while name != "!", rest.first?.text.hasPrefix("-") == true { rest = rest.dropFirst() }; continue }
            if let valued = Self.starters[name] {
                rest = rest.dropFirst()
                while let option = rest.first, option.text.hasPrefix("-") { rest = rest.dropFirst(valued.contains(option.text) ? 2 : 1) }
                if name == "timeout" || name == "gtimeout" || name == "script" { rest = rest.dropFirst() }
                continue
            }
            if ["trap", "tmux", "screen", "watch"].contains(name) {
                guard !isHeredoc else { return }
                switch name {
                case "trap": if let text = rest.dropFirst().first(where: { $0.text != "--" })?.text, text != "-" { read(Array(text)) }
                case "tmux": tmux(rest.dropFirst())
                case "screen": screen(rest.dropFirst())
                default: run(Self.afterOptions(rest.dropFirst(), "nqs"))
                }
                return
            }
            if name == "eval" { return read(Array(rest.dropFirst().map(\.text).joined(separator: " "))) }
            if Self.shells.contains(name), let flag = rest.firstIndex(where: { $0.text.hasPrefix("-") && !$0.text.hasPrefix("--") && $0.text.contains("c") }) {
                if flag + 1 < rest.endIndex, !isHeredoc { read(Array(rest[flag + 1].text)) }
                return
            }
            if Self.shells.contains(name), let input, rest.dropFirst().allSatisfy({ $0.text.hasPrefix("-") }) { return read(Array(input)) }
            if let input, Self.readsText(name) { rest.append(Word(text: input)) }
            if name == "find" {
                for (index, word) in zip(rest.indices, rest) where ["-exec", "-execdir", "-ok", "-okdir"].contains(word.text) {
                    add(rest[(index + 1)...].prefix { ![";", "+"].contains($0.text) }.map { $0.text.contains("{}") ? Word(text: $0.text, isOpen: true) : $0 })
                }
                if rest.contains(where: { $0.text == "-delete" }) { commands.append(Array(rest)) }
                return
            }
            if name == "xargs" || name == "parallel" {
                // What it adds at the end comes from somewhere else.
                guard let start = rest.dropFirst().firstIndex(where: { ["xcrun", "simctl", "xcodebuild", "sh", "bash", "zsh"].contains(Self.program($0)) }) else { return }
                let given = rest[start...].map { $0.text.contains("{}") ? Word(text: $0.text, isOpen: true) : $0 }
                let added = (isExact ? input : nil).map { $0.split(whereSeparator: \.isWhitespace).map { Word(text: String($0)) } }
                return add(given + (given == Array(rest[start...]) ? added ?? [Word(text: "…", isOpen: true)] : []))
            }
            if isHeredoc, !Self.readsText(name) { return }
            commands.append(Array(rest))
            return
        }
    }
    private static func readsText(_ name: String) -> Bool { ["python", "node", "ruby", "perl", "osascript", "swift", "php", "deno", "bun"].contains(where: name.hasPrefix) }
    static func program(_ word: Word) -> String { word.text.split(separator: "/").last.map(String.init) ?? "" }
}
