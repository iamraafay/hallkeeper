import Foundation

/// A small web server on one address of this Mac. It knows nothing about simulators or who may see them.
///
/// It understands only what Safari sends to our own page, and hangs up on anything else. Each connection
/// has its own thread, because there are only ever a few.
final class WebServer: @unchecked Sendable {
    struct Request: Sendable {
        var method: String, path: String
        /// Names in small letters.
        var headers: [String: String]
        var body: Data
        /// The other device's address.
        var from: String
    }
    struct Answer: Sendable {
        var status = 200
        var type = "application/json"
        var headers: [String: String] = [:]
        var body = Data()
    }
    typealias Handler = @Sendable (Request) async -> Answer

    let port: UInt16
    private let socket: Int32
    private let source: DispatchSourceRead
    private let handler: Handler
    private let lock = NSLock()
    /// Open connections, and whose they are.
    private var open: [Int32: String] = [:]
    private static let mostOpen = 64, mostEach = 16, longestHead = 16_384, longestBody = 65_536

    /// Takes connections only to `address`, and only when they arrive on `interface`. Without the second
    /// part, macOS would also answer a device on the home network that sends to the first address directly.
    /// Port 0 picks a free one.
    init(address: String, interface: String, port: UInt16, handler: @escaping Handler) throws {
        self.handler = handler
        let socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        var place = sockaddr_in()
        place.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        place.sin_family = sa_family_t(AF_INET)
        place.sin_port = port.bigEndian
        var index = if_nametoindex(interface), yes: Int32 = 1, size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let isReady = socket >= 0 && index != 0 && inet_pton(AF_INET, address, &place.sin_addr) == 1
            && setsockopt(socket, IPPROTO_IP, IP_BOUND_IF, &index, 4) == 0
            && setsockopt(socket, SOL_SOCKET, SO_REUSEADDR, &yes, 4) == 0
            && fcntl(socket, F_SETFL, O_NONBLOCK) == 0
            && withUnsafeMutablePointer(to: &place) { place in
                place.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(socket, $0, size) == 0 && listen(socket, 64) == 0 && getsockname(socket, $0, &size) == 0 }
            }
        guard isReady else {
            let error = errno
            if socket >= 0 { Darwin.close(socket) }
            throw POSIXError(POSIXErrorCode(rawValue: error) ?? .EIO)
        }
        self.socket = socket
        self.port = UInt16(bigEndian: place.sin_port)
        source = DispatchSource.makeReadSource(fileDescriptor: socket, queue: DispatchQueue(label: "phone page"))
        source.setEventHandler { [weak self] in self?.takeIn() }
        source.setCancelHandler { Darwin.close(socket) }
        source.resume()
    }

    /// Hangs up on everyone.
    func stop() {
        source.cancel()
        lock.withLock { for one in open.keys { shutdown(one, SHUT_RDWR) } }
    }

    private func takeIn() {
        var from = sockaddr_in(), size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let connection = withUnsafeMutablePointer(to: &from) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { accept(socket, $0, &size) } }
        guard connection >= 0 else { return }
        var text = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        inet_ntop(AF_INET, &from.sin_addr, &text, socklen_t(text.count))
        let who = String(cString: text)
        let hasRoom = lock.withLock { () -> Bool in
            guard open.count < Self.mostOpen, open.values.filter({ $0 == who }).count < Self.mostEach else { return false }
            open[connection] = who
            return true
        }
        guard hasRoom else { Darwin.close(connection); return }
        var yes: Int32 = 1, patience = timeval(tv_sec: 10, tv_usec: 0)
        setsockopt(connection, SOL_SOCKET, SO_NOSIGPIPE, &yes, 4)
        setsockopt(connection, IPPROTO_TCP, TCP_NODELAY, &yes, 4)
        setsockopt(connection, SOL_SOCKET, SO_SNDTIMEO, &patience, socklen_t(MemoryLayout<timeval>.size))
        _ = fcntl(connection, F_SETFL, 0) // It copies "don't wait" from the listening one.
        Thread.detachNewThread { [self] in
            serve(connection, who)
            lock.withLock { open[connection] = nil; _ = Darwin.close(connection) }
        }
    }

    private func serve(_ connection: Int32, _ who: String) {
        var left = Data()
        while let request = read(connection, &left, who) {
            let wait = DispatchSemaphore(value: 0), box = Box()
            Task { [handler] in box.answer = await handler(request); wait.signal() }
            wait.wait()
            guard write(box.answer, to: connection) else { return }
        }
    }
    private final class Box: @unchecked Sendable { var answer = Answer() }

    private func write(_ answer: Answer, to connection: Int32) -> Bool {
        var head = "HTTP/1.1 \(answer.status) \(HTTPURLResponse.localizedString(forStatusCode: answer.status))\r\n"
        for (name, value) in answer.headers { head += "\(name): \(value)\r\n" }
        if answer.status != 204 { head += "Content-Type: \(answer.type)\r\nContent-Length: \(answer.body.count)\r\n" }
        return (Data((head + "\r\n").utf8) + answer.body).withUnsafeBytes { bytes in
            var sent = 0
            while sent < bytes.count {
                let count = send(connection, bytes.baseAddress! + sent, bytes.count - sent, 0)
                guard count > 0 else { return false }
                sent += count
            }
            return true
        }
    }

    /// The next request, or nil when the other side is gone, too slow, or sends something we don't understand.
    private func read(_ connection: Int32, _ left: inout Data, _ who: String) -> Request? {
        // Safari keeps a connection for the next request. Once one begins, all of it has to come soon.
        var end = Date().addingTimeInterval(left.isEmpty ? 60 : 10)
        func more(_ left: inout Data) -> Bool {
            var waiting = pollfd(fd: connection, events: Int16(POLLIN), revents: 0)
            guard poll(&waiting, 1, Int32(max(0, end.timeIntervalSinceNow) * 1000)) > 0 else { return false }
            var bytes = [UInt8](repeating: 0, count: 16_384)
            let count = recv(connection, &bytes, bytes.count, 0)
            guard count > 0 else { return false }
            if left.isEmpty { end = Date().addingTimeInterval(10) }
            left.append(contentsOf: bytes[0..<count])
            return true
        }
        let gap = Data("\r\n\r\n".utf8)
        var headEnd = left.range(of: gap)
        while headEnd == nil {
            guard left.count <= Self.longestHead, more(&left) else { return nil }
            headEnd = left.range(of: gap)
        }
        guard let headEnd, headEnd.lowerBound - left.startIndex <= Self.longestHead,
              var request = Self.parse(left[left.startIndex..<headEnd.lowerBound], from: who),
              request.headers["transfer-encoding"] == nil,
              let length = Int(request.headers["content-length"] ?? "0"), (0...Self.longestBody).contains(length) else { return nil }
        left = Data(left[headEnd.upperBound...])
        while left.count < length { guard more(&left) else { return nil } }
        request.body = Data(left.prefix(length))
        left = Data(left.dropFirst(length))
        return request
    }

    static func parse(_ head: Data, from who: String) -> Request? {
        guard let text = String(data: head, encoding: .utf8) else { return nil }
        let lines = text.components(separatedBy: "\r\n"), first = lines[0].split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        guard first.count == 3, first[2] == "HTTP/1.1" else { return nil }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":"), colon > line.startIndex, !line.contains("\n"), !line.contains("\r") else { return nil }
            let name = line[..<colon].lowercased()
            // The same header twice can mean one thing to us and another to someone else.
            guard headers[name] == nil, name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }) else { return nil }
            headers[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        return Request(method: first[0], path: first[1], headers: headers, body: Data(), from: who)
    }
}
