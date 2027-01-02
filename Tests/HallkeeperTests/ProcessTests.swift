import XCTest
@testable import HallkeeperCore

/// Finding and stopping real programs on this Mac. These are all started here: small copies of `sleep` and `sh` in a
/// folder of their own, called xcodebuild and claude. No other program is ever stopped.
final class ProcessTests: XCTestCase {
    private var folder: URL!, started: [Process] = []
    private let processes = MacProcesses()

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("hallkeeper-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    override func tearDown() async throws {
        // Whatever still runs from this test's own folder, also when the test failed halfway.
        let clean = Process()
        clean.executableURL = URL(fileURLWithPath: "/usr/bin/pkill"); clean.arguments = ["-9", "-f", folder.path + "/"]
        try clean.run(); clean.waitUntilExit()
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }
    /// A program that does nothing but carry a name. Copies of Apple's own may not run from elsewhere, so it is built here.
    private func program(_ name: String) throws -> String {
        let source = folder.appendingPathComponent("source.c"), file = folder.appendingPathComponent(name)
        // With words it starts them as a program of its own and waits. Without, it sleeps. "stubborn" ignores a polite stop.
        try Data("""
        #include <signal.h>
        #include <spawn.h>
        #include <string.h>
        #include <unistd.h>
        #include <sys/wait.h>
        extern char **environ;
        int main(int n, char **a) { int i = 1; if (i < n && !strcmp(a[i], "stubborn")) { signal(SIGTERM, SIG_IGN); i++; }
          while (i < n) { int e = i; while (e < n && strcmp(a[e], ",")) e++; if (e < n) a[e] = 0; pid_t p; posix_spawn(&p, a[i], 0, 0, a + i, environ); i = e + 1; if (i < n && !strcmp(a[i], "leave")) { sleep(3); return 0; } }
          for (;;) sleep(60); }
        """.utf8).write(to: source)
        let compile = Process()
        compile.executableURL = URL(fileURLWithPath: "/usr/bin/cc"); compile.arguments = ["-o", file.path, source.path]
        try compile.run(); compile.waitUntilExit()
        guard compile.terminationStatus == 0 else { throw XCTSkip("There is no C compiler.") }
        return file.path
    }
    private func start(_ words: [String]) throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: words[0]); process.arguments = Array(words.dropFirst())
        process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
        try process.run(); started.append(process)
        return process
    }
    /// macOS looks at a new program before its first start, which takes a moment.
    private func wait(for count: Int, buildsOf process: Process) async throws -> Set<MacProcess> {
        for _ in 0..<200 {
            if let session = try? session(process), case let found = processes.builds(of: session), found.count == count { return found }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw HallError("The programs for this test didn't start within 10 seconds.")
    }
    private func session(_ process: Process) throws -> Session { try XCTUnwrap(processes.children(of: getpid()).first { $0.pid == process.processIdentifier }) }

    func testBuildsOfASessionAndNobodyElses() async throws {
        let claude = try program("claude"), xcodebuild = try program("xcodebuild"), other = try program("other")
        // One session with a build below another program, and a build under a second session that the first one started.
        let first = try start([claude, other, xcodebuild, ",", claude, xcodebuild]), second = try start([claude, xcodebuild])
        let mine = try await wait(for: 1, buildsOf: first), theirs = try await wait(for: 1, buildsOf: second)
        let (one, two) = (try session(first), try session(second))
        // The second session's own build runs too by now, and isn't counted.
        for _ in 0..<200 where processes.allBuilds().filter({ $0.path.hasPrefix(folder.resolvingSymlinksInPath().path) || $0.path.contains(folder.lastPathComponent) }).count < 3 { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(processes.builds(of: one), mine); XCTAssertTrue(mine.isDisjoint(with: theirs))
        XCTAssertEqual(processes.session(of: try XCTUnwrap(theirs.first).pid), two)
        XCTAssertEqual(processes.session(of: try XCTUnwrap(mine.first).pid), one, "through the program in between")
        let left = await processes.stop(mine)
        XCTAssertEqual(left, [])
        XCTAssertFalse(processes.isOpen(try XCTUnwrap(mine.first)))
        XCTAssertTrue(processes.isOpen(try XCTUnwrap(theirs.first)) && processes.isOpen(one) && processes.isOpen(two))
    }

    func testAStubbornOneAndWhatItStarted() async throws {
        let claude = try program("claude"), xcodebuild = try program("xcodebuild"), other = try program("other")
        let first = try start([claude, xcodebuild, "stubborn", other])
        let build = try await wait(for: 1, buildsOf: first).first!
        for _ in 0..<200 where processes.children(of: build.pid).isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        let child = try XCTUnwrap(processes.children(of: build.pid).first)
        let left = await processes.stop([build])
        XCTAssertEqual(left, []); XCTAssertFalse(processes.isOpen(build)); XCTAssertFalse(processes.isOpen(child))
        XCTAssertTrue(first.isRunning)
    }

    /// A number that is used again belongs to someone else.
    func testAnotherProcessWithTheSameNumberIsLeftAlone() async throws {
        let first = try start([try program("xcodebuild")])
        let earlier = MacProcess(pid: first.processIdentifier, began: 1000)
        XCTAssertFalse(processes.isOpen(earlier))
        let left = await processes.stop([earlier])
        XCTAssertEqual(left, [])
        XCTAssertTrue(first.isRunning)
    }

    func testAClosedSessionAndItsStray() async throws {
        let claude = try program("claude"), xcodebuild = try program("xcodebuild")
        let first = try start([claude, xcodebuild, ",", "leave"])
        let build = try await wait(for: 1, buildsOf: first).first!, one = try session(first)
        XCTAssertTrue(processes.isOpen(one))
        first.waitUntilExit()
        XCTAssertFalse(processes.isOpen(one)); XCTAssertEqual(processes.builds(of: one), [])
        XCTAssertTrue(processes.strayBuilds().contains(build))
        let left = await processes.stop([build])
        XCTAssertEqual(left, [])
    }

    /// Installed with npm, it is a script that Node runs.
    func testClaudeCodeInNode() async throws {
        let node = try program("node"), xcodebuild = try program("xcodebuild")
        try FileManager.default.linkItem(atPath: try program("other"), toPath: folder.appendingPathComponent("claude").path)
        // The first word is the script's name, and this made-up Node starts it as a program.
        let first = try start([node, folder.appendingPathComponent("claude").path, ",", xcodebuild]), second = try start([node, xcodebuild])
        let build = try await wait(for: 1, buildsOf: first).first!, other = try await wait(for: 1, buildsOf: second).first!
        XCTAssertEqual(processes.session(of: build.pid), try session(first))
        // Anything else that runs in Node isn't one, so a session above it counts, if there is one.
        let above = processes.session(of: getpid()), isInClaude = processes.session(of: second.processIdentifier) == above
        XCTAssertEqual(processes.session(of: other.pid), isInClaude ? above : try session(second))
    }

    func testWhatCountsAsClaudeCode() {
        for path in ["/Users/me/.local/bin/claude", "/Users/me/.local/share/claude/versions/2.1.357", "/usr/local/lib/node_modules/@anthropic-ai/claude-code/cli.js"] { XCTAssertTrue(MacProcesses.isClaudeCode(path), path) }
        for path in ["/Applications/Claude.app/Contents/MacOS/Claude", "/bin/zsh", "/Users/me/claude/notes/run"] { XCTAssertFalse(MacProcesses.isClaudeCode(path), path) }
    }
}
