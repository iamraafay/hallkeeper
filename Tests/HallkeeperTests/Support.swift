import AppKit
import XCTest
@testable import HallkeeperCore
@testable import HallkeeperPhone
@testable import HallkeeperUI

final class FakeClock: HallClock, @unchecked Sendable {
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    var awake: TimeInterval = 5000
    var bootID = "first"
    func pass(minutes: Double) { now += minutes * 60; awake += minutes * 60 }
    func sleep(minutes: Double) { now += minutes * 60 }
}

/// Programs that only exist in a test. Nothing is ever stopped for real.
final class FakeProcesses: ProcessHost, @unchecked Sendable {
    var now: TimeInterval = 1000
    var closed: Set<Session> = []
    var running: [Session: Set<MacProcess>] = [:]
    var strays: Set<MacProcess> = [], stubborn: Set<MacProcess> = []
    private(set) var stopped: Set<MacProcess> = []
    var slow = Duration.zero
    /// What begins as soon as another one is stopped.
    var next: [MacProcess: MacProcess] = [:]
    func session(of pid: Int32) -> Session? { Session(pid: pid, began: 1) }
    func isOpen(_ session: Session) -> Bool { !closed.contains(session) }
    /// Once a session is gone, nothing leads from it to its builds.
    func builds(of session: Session) -> Set<MacProcess> { isOpen(session) ? (running[session] ?? []).subtracting(closed) : [] }
    func strayBuilds(since: TimeInterval) async -> Set<MacProcess> { strays }
    func stop(_ builds: Set<MacProcess>) async -> Set<MacProcess> {
        try? await Task.sleep(for: slow)
        stopped.formUnion(builds)
        closed.formUnion(builds.subtracting(stubborn))
        for (session, all) in running { running[session] = all.union(builds.compactMap { all.contains($0) ? next[$0] : nil }) }
        return builds.intersection(stubborn)
    }
}

/// A hall with made-up simulators: A and B free, C kept for Example's CI, D and E held by one QA turn,
/// F held by a CI turn on its own simulator, X running but not on the list, Y off and not on the list.
@MainActor final class Scene {
    let host = SampleHost(), clock = FakeClock(), processes = FakeProcesses()
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("hallkeeper-\(UUID().uuidString.prefix(8))")
    let hall: Hall

    nonisolated static let standard = """
    {"simulators": [
      {"name": "A"}, {"name": "B"}, {"name": "C", "ciProject": "Example"},
      {"name": "D", "state": "running"}, {"name": "E", "state": "running"},
      {"name": "F", "state": "running", "ciProject": "Notes"},
      {"name": "X", "state": "running", "listed": false}, {"name": "Y", "listed": false, "system": "iOS 26.4"}],
     "turns": [
      {"id": "qa", "role": "qa", "project": "Example", "story": "012", "simulators": ["D", "E"], "minutesLeft": 41},
      {"id": "ci", "role": "ci", "project": "Notes", "simulators": ["F"], "minutesLeft": 9},
      {"id": "build", "role": "builder", "project": "Example", "story": "013", "minutesLeft": 20}],
     "waiting": [{"role": "qa", "project": "Notes", "simulators": ["B"]}, {"role": "builder", "project": "Notes"}]}
    """

    init(_ json: String = Scene.standard) async throws {
        host.delay = .zero
        OnScreen.forbid()
        hall = try Hall(host: host, clock: clock, processes: processes, storage: Storage(folder: folder))
        try load(json)
        await hall.refresh()
    }
    func load(_ json: String) throws {
        let file = folder.appendingPathComponent("sample.json")
        try Data(json.utf8).write(to: file)
        try Sample(file: file).load(into: hall)
    }
    /// What the phone page thinks of this Mac's Tailscale.
    var tailscale = Tailscale.on(address: "127.0.0.1", interface: "lo0")
    /// 0 picks a free one. A page finds the Mac again only on the same one.
    var port: UInt16 = 0
    lazy var phones = openPhones()
    func openPhones() -> Phones { Phones(hall: hall, folder: folder, screenshotFolder: folder, port: port) { [weak self] in self?.tailscale ?? .off } }

    /// Waits while the app looks again and again, as it does every second.
    func keepsUp(_ what: String, _ other: Hall? = nil, file: StaticString = #filePath, line: UInt = #line, _ check: () async throws -> Bool) async rethrows {
        try await eventually(what, file: file, line: line) { await (other ?? hall).refresh(); return try await check() }
    }

    /// The app closing and opening again.
    func reopen() throws -> Hall { try Hall(host: host, clock: clock, processes: processes, storage: Storage(folder: folder)) }
    func id(_ name: String) -> String { "sample-\(name)-\(name == "Y" ? "iOS 26.4" : "iOS 27.2")" }
    func status(_ name: String) -> Status { hall.status(of: id(name)) }
    func state(_ name: String) async throws -> Simulator.State? { try await host.simulators().first { $0.id == id(name) }?.state }
    deinit { try? FileManager.default.removeItem(at: folder) }
}

@MainActor func eventually(_ what: String, seconds: Double = 5, file: StaticString = #filePath, line: UInt = #line, _ check: () async throws -> Bool) async rethrows {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end {
        if try await check() { return }
        try? await Task.sleep(for: .milliseconds(20))
    }
    XCTFail("Never happened: \(what)", file: file, line: line)
}
func text(_ work: () async throws -> Void) async -> String {
    do { try await work(); return "no error" } catch { return error.localizedDescription }
}
