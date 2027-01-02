import Foundation

/// What the app may know about other programs on this Mac, and the only way it stops any.
public protocol ProcessHost: AnyObject, Sendable {
    /// Seconds since 1970, on the clock that says when a process began.
    var now: TimeInterval { get }
    /// The session a process belongs to.
    func session(of pid: Int32) -> Session?
    func isOpen(_ session: Session) -> Bool
    /// Every Xcode build or test running now that the session certainly started, also when what ran it is gone.
    func builds(of session: Session) -> Set<MacProcess>
    /// Xcode builds begun since then, when nothing says whose they are.
    func strayBuilds(since: TimeInterval) async -> Set<MacProcess>
    /// Stops exactly these, and what they started. Returns the ones that wouldn't stop.
    func stop(_ builds: Set<MacProcess>) async -> Set<MacProcess>
}

public final class MacProcesses: ProcessHost, @unchecked Sendable {
    public init() {}
    public var now: TimeInterval { Date().timeIntervalSince1970 }

    private struct Entry { var process: MacProcess, parent: Int32, group: Int32 }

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
        return Entry(process: MacProcess(pid: info.kp_proc.p_pid, began: Double(time.tv_sec) + Double(time.tv_usec) / 1e6), parent: info.kp_eproc.e_ppid, group: info.kp_eproc.e_pgid)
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
        var next = first, found = entry(first)?.process
        while let entry = entry(next) {
            if isClaudeCode(next) { found = entry.process; break }
            next = entry.parent
        }
        if let found { watch(found) }
        return found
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
        watch(session)
        let known = { [self] in lock.withLock { last[session.pid].flatMap { $0.session == session ? $0.builds : nil } ?? [] } }
        guard lock.withLock({ defer { isLooking = true }; return !isLooking }) else { return known() }
        let done = DispatchSemaphore(value: 0)
        looking.async { [self] in
            let found = look(for: session)
            lock.withLock { last = last.filter { $0.value.session == session || isOpen($0.value.session) }; last[session.pid] = (session, found); isLooking = false }
            done.signal()
        }
        _ = done.wait(timeout: .now() + Self.patience)
        return known()
    }

    private func look(for session: Session) -> Set<MacProcess> {
        watching.sync { follow(session) }
        let all = all()
        guard let seen = lock.withLock({ watches[session]?.seen }) else { return [] }
        return Set(allBuilds(all).filter { build in
            // What ran it may be gone, but macOS still knows by whom it was started, and in which group.
            var next = build, isSeen = false
            while true {
                if let one = identity(next.process.pid), seen.identities.contains(one.parent) { isSeen = true }
                if seen.groups.contains(next.group), !seen.shared.contains(next.group) { isSeen = true }
                guard next.parent > 1, let parent = all[next.parent] else { return isSeen && next.parent <= 1 }
                if parent.process == session { return true }
                // Another session, started by this one, has turns of its own. And anyone can start something in these.
                if isClaudeCode(parent.process.pid) || Self.isShared(path(parent.process.pid)) { return false }
                next = parent
            }
        }.map(\.process))
    }

    // MARK: Remembering what a session started

    /// Everything seen below a session. A shell that leaves a build behind is gone in a moment, so macOS says when
    /// the session starts something, and it is looked up right then.
    private struct Seen {
        /// The numbers macOS gives each process only once. A build keeps the one of whoever started it.
        var identities: Set<UInt64> = []
        /// Process groups, by the process that made them. Claude Code runs each command in a group of its own.
        /// The number isn't used again while anything is still in it.
        var groups: Set<Int32> = []
        /// Groups with another session in them, so they don't say whose something is.
        var shared: Set<Int32> = []
        var last: TimeInterval = 0
    }
    private struct Watch { var source: DispatchSourceProcess, seen = Seen() }
    private var watches: [Session: Watch] = [:]
    private let watching = DispatchQueue(label: "sessions", qos: .userInteractive)

    private func watch(_ session: Session) {
        lock.withLock {
            guard watches[session] == nil, isOpen(session) else { return }
            // Long gone, and nobody asked since.
            for (old, watch) in watches where !isOpen(old) && ProcessInfo.processInfo.systemUptime - watch.seen.last > 60 { watch.source.cancel(); watches[old] = nil }
            let source = DispatchSource.makeProcessSource(identifier: session.pid, eventMask: .fork, queue: watching)
            source.setEventHandler { [weak self] in self?.follow(session) }
            watches[session] = Watch(source: source)
            source.resume()
        }
        watching.async { [self] in follow(session) }
    }

    /// Only one at a time, so an older look never undoes a newer one.
    private func follow(_ session: Session) {
        let all = all()
        var children: [Int32: [Entry]] = [:]
        for entry in all.values { children[entry.parent, default: []].append(entry) }
        var found: [Entry] = [], others: [Entry] = []
        var next = all[session.pid]?.process == session ? children[session.pid] ?? [] : []
        while let entry = next.popLast() {
            if isClaudeCode(entry.process.pid) { others.append(entry); continue }
            found.append(entry)
            next += children[entry.process.pid] ?? []
        }
        let identities = Set(found.compactMap { identity($0.process.pid)?.own }), own = all[session.pid]?.process == session ? identity(session.pid)?.own : nil
        // One that had only just begun when it was first seen may have turned into another session.
        let theirs = Set(others.compactMap { identity($0.process.pid)?.own }), now = ProcessInfo.processInfo.systemUptime
        let used = Set(all.values.map(\.group))
        lock.withLock {
            guard var seen = watches[session]?.seen else { return }
            // After a while without a look, a number may have been used again.
            seen.groups = now - seen.last > 5 ? seen.groups.filter { all[$0] != nil && found.map(\.process.pid).contains($0) } : seen.groups.intersection(used)
            seen.shared.formIntersection(used)
            seen.groups.formUnion(found.map(\.process.pid)); seen.shared.formUnion(others.map(\.group))
            seen.groups.subtract(others.map(\.process.pid))
            seen.identities.formUnion(identities); seen.identities.subtract(theirs)
            if let own { seen.identities.insert(own) }
            seen.last = max(seen.last, now)
            watches[session]?.seen = seen
        }
    }

    /// The number macOS gives this process, and that of whoever started it. Neither is ever used again before a restart.
    private func identity(_ pid: Int32) -> (own: UInt64, parent: UInt64)? {
        // PROC_PIDUNIQIDENTIFIERINFO: 16 bytes of the program's own ID, and then these two.
        var bytes = [UInt64](repeating: 0, count: 7)
        guard proc_pidinfo(pid, 17, 0, &bytes, 56) == 56, bytes[2] > 0 else { return nil }
        return (bytes[2], bytes[3])
    }
    /// One of these serves many, whoever started it.
    private static func isShared(_ path: String) -> Bool { ["/tmux", "/screen", "/zellij"].contains(where: path.hasSuffix) }

    func allBuilds() -> [(process: MacProcess, path: String)] { allBuilds(all()).map { ($0.process, path($0.process.pid)) } }
    func children(of pid: Int32) -> Set<MacProcess> { Set(all().values.filter { $0.parent == pid }.map(\.process)) }

    public func strayBuilds(since: TimeInterval) async -> Set<MacProcess> {
        final class Found: @unchecked Sendable { var builds: Set<MacProcess> = [] }
        let found = Found(), done = DispatchSemaphore(value: 0)
        looking.async { [self] in found.builds = strays(since); done.signal() }
        return await withCheckedContinuation { next in
            DispatchQueue.global().async { next.resume(returning: done.wait(timeout: .now() + 10) == .success ? found.builds : []) }
        }
    }
    private func strays(_ since: TimeInterval) -> Set<MacProcess> {
        let all = all()
        return Set(allBuilds(all).filter { build in
            guard build.process.began >= since else { return false }
            var top = build
            while top.parent > 1 {
                // One of another user, such as the login of a Terminal window.
                guard let parent = all[top.parent] else { return false }
                let path = path(parent.process.pid)
                // A session's, or an app's, such as Terminal or Xcode itself.
                if isClaudeCode(parent.process.pid) || path.contains(".app/Contents/") && !path.contains(".app/Contents/Developer/") { return false }
                top = parent
            }
            // Something that was there long before, such as a CI runner, has builds of its own.
            let path = path(top.process.pid)
            return top.process.began >= since || Self.isShared(path) || ["/sh", "/bash", "/zsh"].contains(where: path.hasSuffix)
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
