import Foundation

/// What the app may know about other programs on this Mac, and the only way it stops any.
public protocol ProcessHost: AnyObject, Sendable {
    /// Seconds since 1970, on the clock that says when a process began.
    var now: TimeInterval { get }
    /// The session a process belongs to.
    func session(of pid: Int32) -> Session?
    func isOpen(_ session: Session) -> Bool
    /// Every Xcode build or test running now that the session started itself.
    func builds(of session: Session) -> Set<MacProcess>
    /// Xcode builds whose starter is gone, so nothing says any more whose they are.
    func strayBuilds() -> Set<MacProcess>
    /// Stops exactly these, and what they started. Returns the ones that wouldn't stop.
    func stop(_ builds: Set<MacProcess>) async -> Set<MacProcess>
}

public final class MacProcesses: ProcessHost, @unchecked Sendable {
    public init() {}
    public var now: TimeInterval { Date().timeIntervalSince1970 }

    private struct Entry { var process: MacProcess, parent: Int32 }

    /// Every process, by number.
    private func all() -> [Int32: Entry] {
        var name = [CTL_KERN, KERN_PROC, KERN_PROC_UID, Int32(getuid())], size = 0
        guard sysctl(&name, 4, nil, &size, nil, 0) == 0 else { return [:] }
        // Room for a few that begin in between.
        var list = [kinfo_proc](repeating: kinfo_proc(), count: size / MemoryLayout<kinfo_proc>.stride + 32)
        size = list.count * MemoryLayout<kinfo_proc>.stride
        guard sysctl(&name, 4, &list, &size, nil, 0) == 0 else { return [:] }
        var found: [Int32: Entry] = [:]
        for info in list.prefix(size / MemoryLayout<kinfo_proc>.stride) { found[info.kp_proc.p_pid] = Self.entry(info) }
        return found
    }
    private func entry(_ pid: Int32) -> Entry? {
        var name = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid], info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
        guard pid > 1, sysctl(&name, 4, &info, &size, nil, 0) == 0, size > 0, info.kp_proc.p_pid == pid else { return nil }
        // One that ended but that nobody has cleared away is gone.
        return Int32(info.kp_proc.p_stat) == SZOMB ? nil : Self.entry(info)
    }
    private static func entry(_ info: kinfo_proc) -> Entry {
        let time = info.kp_proc.p_un.__p_starttime
        return Entry(process: MacProcess(pid: info.kp_proc.p_pid, began: Double(time.tv_sec) + Double(time.tv_usec) / 1e6), parent: info.kp_eproc.e_ppid)
    }
    private func path(_ pid: Int32) -> String {
        var bytes = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let count = proc_pidpath(pid, &bytes, UInt32(bytes.count))
        return String(decoding: bytes.prefix(Int(max(0, count))), as: UTF8.self)
    }

    /// Claude Code runs each command in a shell of its own, so the session is Claude Code itself.
    /// For anything else it is the program that ran the command, such as a script.
    public func session(of pid: Int32) -> Session? {
        guard let first = entry(pid)?.parent else { return nil }
        var next = first
        while let entry = entry(next) {
            if isClaudeCode(next) { return entry.process }
            next = entry.parent
        }
        return entry(first)?.process
    }
    private func isClaudeCode(_ pid: Int32) -> Bool {
        let path = path(pid)
        return Self.isClaudeCode(path) || path.hasSuffix("/node") && Self.isClaudeCode(script(pid))
    }
    /// An older one, installed with npm, is a script that runs in Node.
    static func isClaudeCode(_ path: String) -> Bool { path.hasSuffix("/claude") || path.contains("/claude/versions/") || path.hasSuffix("/claude-code/cli.js") }
    /// The first word after the program's own name.
    private func script(_ pid: Int32) -> String {
        var name = [CTL_KERN, KERN_PROCARGS2, pid], size = 0
        guard sysctl(&name, 3, nil, &size, nil, 0) == 0, size > 4 else { return "" }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctl(&name, 3, &bytes, &size, nil, 0) == 0, size > 4 else { return "" }
        // A count, the program's path, zeros, and then the words.
        let words = bytes[4..<size].split(separator: 0, maxSplits: 3).prefix(3)
        return words.count == 3 ? String(decoding: words.last!, as: UTF8.self) : ""
    }

    public func isOpen(_ session: Session) -> Bool { entry(session.pid)?.process == session }

    private func allBuilds(_ all: [Int32: Entry]) -> [Entry] { all.values.filter { path($0.process.pid).hasSuffix("/xcodebuild") } }

    /// macOS can take minutes to say what a stuck program is. Nothing waits for that: meanwhile this is what was last known.
    private let looking = DispatchQueue(label: "builds"), lock = NSLock()
    private var last: [Int32: (session: Session, builds: Set<MacProcess>)] = [:], isLooking = false
    static let patience = 0.5

    public func builds(of session: Session) -> Set<MacProcess> {
        let known = { [self] in lock.withLock { last[session.pid].flatMap { $0.session == session ? $0.builds : nil } ?? [] } }
        guard lock.withLock({ defer { isLooking = true }; return !isLooking }) else { return known() }
        let done = DispatchSemaphore(value: 0)
        looking.async { [self] in
            let found = look(for: session)
            lock.withLock { last = last.filter { isOpen($0.value.session) }; last[session.pid] = (session, found); isLooking = false }
            done.signal()
        }
        _ = done.wait(timeout: .now() + Self.patience)
        return known()
    }

    private func look(for session: Session) -> Set<MacProcess> {
        let all = all()
        return Set(allBuilds(all).filter { build in
            var next = build.parent
            while let entry = all[next], next > 1 {
                if entry.process == session { return true }
                // Another session, started by this one, has turns of its own.
                if isClaudeCode(next) { return false }
                next = entry.parent
            }
            return false
        }.map(\.process))
    }

    func allBuilds() -> [(process: MacProcess, path: String)] { allBuilds(all()).map { ($0.process, path($0.process.pid)) } }
    func children(of pid: Int32) -> Set<MacProcess> { Set(all().values.filter { $0.parent == pid }.map(\.process)) }

    public func strayBuilds() -> Set<MacProcess> { 
        let all = all()
        return Set(allBuilds(all).filter { build in
            var next = build.parent
            // The shell that ran it may still be there, without the session above it.
            while next > 1, ["/sh", "/bash", "/zsh"].contains(where: path(next).hasSuffix) { next = all[next]?.parent ?? 1 }
            return next == 1
        }.map(\.process))
    }

    public func stop(_ builds: Set<MacProcess>) async -> Set<MacProcess> {
        // Looked up again right before each signal, so a number that was used again is never hit.
        func signal(_ processes: Set<MacProcess>, _ number: Int32) { for process in processes where isOpen(process) { kill(process.pid, number) } }
        let all = all()
        var tree = builds.filter(isOpen), last = 0
        while tree.count != last {
            last = tree.count
            for entry in all.values where tree.contains(where: { $0.pid == entry.parent }) { tree.insert(entry.process) }
        }
        signal(tree, SIGTERM)
        for _ in 0..<50 where tree.contains(where: isOpen) { try? await Task.sleep(for: .milliseconds(100)) }
        signal(tree, SIGKILL)
        for _ in 0..<20 where tree.contains(where: isOpen) { try? await Task.sleep(for: .milliseconds(100)) }
        return tree.filter(isOpen)
    }
}
