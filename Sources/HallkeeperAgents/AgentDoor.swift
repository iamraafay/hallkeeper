import Foundation
import HallkeeperCommand
import HallkeeperCore

/// Where the agents' command comes in. Only programs of this user on this Mac can reach it, and who is asking
/// is found out here, never taken from what the other side says.
public final class AgentDoor: @unchecked Sendable {
    private let path: String
    private let processes: ProcessHost
    private let socket: Int32
    private let source: DispatchSourceRead
    private let slots = DispatchSemaphore(value: 64)

    @MainActor public init(folder: URL, hall: Hall) throws {
        processes = hall.processes
        path = folder.appendingPathComponent(Line.name).path
        let socket = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        self.socket = socket
        // Only one copy of the app uses a folder, so one that is still there was left by a crash.
        unlink(path)
        guard socket >= 0, let address = Line.address(path), Line.with(address, { bind(socket, $0, $1) }) == 0,
              chmod(path, 0o600) == 0, listen(socket, 64) == 0 else {
            let reason = String(cString: strerror(errno))
            Darwin.close(socket)
            throw HallError("Agents can’t reach Hallkeeper. \(reason)")
        }
        _ = fcntl(socket, F_SETFL, O_NONBLOCK)
        source = DispatchSource.makeReadSource(fileDescriptor: socket, queue: DispatchQueue(label: "agents"))
        source.setEventHandler { [weak self, weak hall] in
            while let self, let hall {
                let one = accept(socket, nil, nil)
                guard one >= 0 else { return }
                self.welcome(one, hall)
            }
        }
        source.setCancelHandler { Darwin.close(socket) }
        source.resume()
    }
    public func close() { if !source.isCancelled { source.cancel(); unlink(path) } }
    deinit { close() }

    private func welcome(_ one: Int32, _ hall: Hall) {
        var user = uid_t(), group = gid_t(), pid = pid_t(), size = socklen_t(MemoryLayout<pid_t>.size)
        guard getpeereid(one, &user, &group) == 0, user == geteuid(), getsockopt(one, SOL_LOCAL, LOCAL_PEERPID, &pid, &size) == 0,
              slots.wait(timeout: .now()) == .success else { Darwin.close(one); return }
        _ = fcntl(one, F_SETFL, 0)
        Line.prepare(one, patience: 10)
        Thread.detachNewThread { [slots, processes] in
            func end() { Darwin.close(one); slots.signal() }
            guard let data = Line.read(one), let question = try? JSONDecoder().decode(Question.self, from: data),
                  let session = processes.session(of: pid) else { return end() }
            Task {
                let answer = await Desk(hall: hall).answer(question, session: session)
                DispatchQueue.global().async {
                    if let data = try? JSONEncoder().encode(answer) { Line.write(data, to: one) }
                    end()
                }
            }
        }
    }
}
