import Foundation
import HallkeeperCore

/// Answers the phone page. Everything about simulators needs a paired device, and every change goes
/// through `Hall`, as it does from the Mac's own windows.
@MainActor final class PhonePage {
    /// The only name the page answers to. Another name means another site is being used to reach it.
    var host = ""
    /// `Phones` lets go of this page when it closes, which ends the circle.
    private let phones: Phones
    private var hall: Hall { phones.hall }
    private var feeds: [String: Feed] = [:]
    private var hands: [String: Hand] = [:]
    /// Counts pictures across every simulator, so an old number never matches a new picture.
    private var pictures = 0

    init(phones: Phones) { self.phones = phones }

    /// A simulator's screen, open while a phone looks at it.
    private final class Feed {
        let screen: ScreenConnection
        var picture = 0
        var lastUsed = ContinuousClock.now
        /// A phone is in the middle of a letter. Another one's Shift must not reach it.
        var isTyping = false
        init(_ screen: ScreenConnection) { self.screen = screen }
    }
    /// One phone's finger and buttons on one simulator.
    private final class Hand {
        var events: [PhoneEvent] = []
        var isPlaying = false
        /// Its phone was removed, so nothing it still wanted to do happens.
        var isOver = false
        /// Where the finger is, while it is down.
        var finger: (x: Double, y: Double)?
        /// When the phone last sent something. It repeats a finger that stays down.
        var lastSeen = ContinuousClock.now
    }

    struct PhoneEvent: Decodable {
        enum Kind: String, Decodable { case down, move, up, text, key, home, rotate }
        var kind: Kind
        /// 0...1 across the upright picture the finger was on, and how that picture was turned.
        var x: Double?, y: Double?, turns: Int?
        /// Milliseconds on the phone's own clock.
        var at: Double
        var text: String?
    }
    private struct Ask: Decodable {
        /// Says how old the page's last look at the Mac is.
        var beat: Double?
        var id: String?, turn: String?
        var code: String?, kind: String?
        var width: Double?, quality: Double?, after: Int?, wait: Bool?
        /// Whether the page knows that it is turning.
        var turning: Bool?
        var events: [PhoneEvent]?
    }

    // MARK: Who may ask

    private static let cookie = "hallkeeper", folder = "/hallkeeper/"
    private static let safety = [
        "Content-Security-Policy": "default-src 'none'; script-src 'self'; style-src 'self'; connect-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'",
        "X-Content-Type-Options": "nosniff", "Referrer-Policy": "no-referrer", "Cache-Control": "no-store",
        "Cross-Origin-Resource-Policy": "same-origin", "Cross-Origin-Opener-Policy": "same-origin",
    ]

    func answer(_ request: WebServer.Request) async -> WebServer.Answer {
        var answer = await route(request)
        answer.headers.merge(Self.safety) { $1 }
        return answer
    }

    private func route(_ request: WebServer.Request) async -> WebServer.Answer {
        guard request.headers["host"] == host else { return .init(status: 421) }
        if request.method == "GET" {
            switch request.path {
            case "/": return .init(type: "text/html; charset=utf-8", body: Data(PackageResources.index_html))
            case "/page.css": return .init(type: "text/css; charset=utf-8", body: Data(PackageResources.page_css))
            case "/page.js": return .init(type: "text/javascript; charset=utf-8", body: Data(PackageResources.page_js))
            default: return .init(status: 404)
            }
        }
        // Only our own page, in the same browser tab, can send all of these.
        guard request.method == "POST", request.path.hasPrefix(Self.folder), request.headers["origin"] == "http://\(host)",
              request.headers["content-type"] == "application/json", request.headers["sec-fetch-site"] ?? "same-origin" == "same-origin" else { return .init(status: 403) }
        guard let ask = try? JSONDecoder().decode(Ask.self, from: request.body) else { return .init(status: 400) }
        let what = request.path.dropFirst(Self.folder.count)
        if phones.isBlocked(request.from) && what == "pair" { return say("Too many wrong tries. Wait 5 minutes, then scan a new code.", 429) }
        if what == "pair" {
            let kind = ask.kind.flatMap { ["iPhone", "iPad"].contains($0) ? $0 : nil } ?? "Device"
            guard let secret = phones.pair(with: ask.code ?? "", kind: kind, from: request.from) else {
                return say("That code was already used, or it is older than 5 minutes. Show a new one on your Mac and scan it.", 403)
            }
            return keep(secret, in: say(nil))
        }
        guard let secret = secret(in: request) else { return .init(status: 401) }
        guard let device = phones.device(with: secret, from: request.from) else { return keep(nil, in: .init(status: 401)) }
        var answer = await work(String(what), ask, device)
        // It may have been removed while this was going on.
        guard phones.isPaired(device.id) else { return keep(nil, in: .init(status: 401)) }
        // Safari forgets cookies in time, so each visit starts that over.
        if what == "state", ask.beat == nil { answer = keep(secret, in: answer) }
        return answer
    }

    private func secret(in request: WebServer.Request) -> String? {
        (request.headers["cookie"] ?? "").components(separatedBy: "; ").first { $0.hasPrefix(Self.cookie + "=") }.map { String($0.dropFirst(Self.cookie.count + 1)) }
    }
    /// Scripts can't read the cookie, other sites can't send it, and other pages on this Mac don't get it.
    private func keep(_ secret: String?, in answer: WebServer.Answer) -> WebServer.Answer {
        var answer = answer
        answer.headers["Set-Cookie"] = "\(Self.cookie)=\(secret ?? ""); Path=\(Self.folder); HttpOnly; SameSite=Strict; Max-Age=\(secret == nil ? 0 : 400 * 24 * 3600)"
        return answer
    }

    // MARK: What a paired device can ask

    private struct Problem: Encodable { var problem: String? }
    private func say(_ problem: String?, _ status: Int = 200) -> WebServer.Answer {
        .init(status: status, body: (try? JSONEncoder().encode(Problem(problem: problem))) ?? Data())
    }
    /// Seconds that also pass while the Mac sleeps.
    private static var beat: Double { Double(clock_gettime_nsec_np(CLOCK_MONOTONIC)) / 1_000_000_000 }

    private func work(_ what: String, _ ask: Ask, _ device: PairedDevice) async -> WebServer.Answer {
        if what == "state" { return state() }
        if what == "frame" { return await frame(ask, device) }
        // A tap that got stuck on the way, such as while the Mac slept, must not land later.
        guard let beat = ask.beat, abs(Self.beat - beat) < 10 else { return say("That came too late, so nothing was done.", 409) }
        guard let id = ask.id else { return .init(status: 400) }
        do {
            switch what {
            case "input": return try await input(ask.events ?? [], id, device)
            case "start": try await hall.start(id)
            case "done":
                await hall.done(with: id)
                if hall.status(of: id) == .yours, let problem = hall.notice { hall.notice = nil; throw HallError(problem) }
            case "take":
                if hall.status(of: id) == .yours { break }
                guard let question = hall.takeOverQuestion(for: id), question.turn.id == ask.turn else {
                    throw HallError("That turn has already ended, so nothing was changed.")
                }
                try hall.confirm(question)
            case "screenshot":
                let feed = try await feed(id)
                try hall.saveScreenshot(of: id, from: feed.screen, in: phones.screenshotFolder)
            case "front": hall.moveToFront(id)
            default: return .init(status: 404)
            }
            return say(nil)
        } catch { return say(error.localizedDescription, 409) }
    }

    private struct State: Encodable {
        struct Question: Encodable { var turn, title, message: String }
        struct Row: Encodable {
            var id, name, status, title, sentence: String
            var detail, problem: String?
            var isRunning, isBusy, canStart: Bool
            var question: Question?
        }
        struct Line: Encodable { var id, title, detail: String }
        var beat: Double
        var problem, empty: String?
        var rows: [Row], building, waiting: [Line]
    }

    private func state() -> WebServer.Answer {
        let rows = hall.rows.map { row in
            let status = switch row.status { case .free: "free"; case .freeForCI: "ci"; case .yours: "yours"; case .inUse: "inUse"; case .outside: "outside" }
            return State.Row(id: row.id, name: row.name, status: status, title: row.status.title, sentence: hall.sentence(for: row.id), detail: row.detail,
                             problem: hall.inputProblems[row.id], isRunning: row.isRunning, isBusy: row.isBusy, canStart: row.canStart,
                             question: hall.takeOverQuestion(for: row.id).map { .init(turn: $0.turn.id, title: $0.title, message: $0.message) })
        }
        let state = State(beat: Self.beat, problem: hall.problem, empty: hall.emptyText(settings: "Hallkeeper’s Settings on your Mac"), rows: rows,
                          building: hall.building.map { .init(id: $0.id, title: "Building", detail: hall.describe($0)) },
                          waiting: hall.state.waiting.map { .init(id: $0.id, title: [$0.agent.title, $0.agent.story].compactMap { $0 }.joined(separator: " · "), detail: hall.needs($0)) })
        return .init(body: (try? JSONEncoder().encode(state)) ?? Data())
    }

    // MARK: Pictures

    private func feed(_ id: String) async throws -> Feed {
        if let feed = feeds[id] { feed.lastUsed = .now; return feed }
        guard hall.row(id).isRunning else { throw HallError("It isn’t running.") }
        let screen = try await hall.host.connect(to: id)
        // Another request may have opened it meanwhile.
        if let feed = feeds[id] { screen.close(); feed.lastUsed = .now; return feed }
        let feed = Feed(screen)
        feeds[id] = feed
        let changed = { [weak self, weak feed] in
            guard let self, let feed else { return }
            hall.sees(id, quarterTurns: feed.screen.quarterTurns)
            pictures += 1
            feed.picture = pictures
        }
        screen.onChange = changed
        if screen.surface != nil { changed() }
        return feed
    }

    /// The newest picture, as soon as it isn't the one the phone has. Nothing after half a second without a change.
    private func frame(_ ask: Ask, _ device: PairedDevice) async -> WebServer.Answer {
        guard let id = ask.id, let feed = try? await feed(id) else { return .init(status: 204) }
        let began = ContinuousClock.now
        // How long the phone's question was held here. It uses this to know how old its picture is.
        func waited() -> [String: String] { ["X-Waited": "\(Int((ContinuousClock.now - began) / .milliseconds(1)))", "X-Turning": hall.turning.contains(id) ? "1" : "0"] }
        while feed.picture == ask.after ?? 0 || feed.screen.surface == nil {
            guard phones.isPaired(device.id), feeds[id] === feed else { return .init(status: 204) }
            guard ask.wait == true, hall.turning.contains(id) == ask.turning ?? false, .now < began + .milliseconds(500) else { return .init(status: 204, headers: feed.screen.surface == nil ? [:] : waited()) }
            try? await Task.sleep(for: .milliseconds(8))
        }
        let width = min(max(ask.width ?? 400, 100), 1400), quality = min(max(ask.quality ?? 0.7, 0.3), 0.8), number = feed.picture, turns = feed.screen.quarterTurns
        guard let picture = Picture(feed.screen) else { return .init(status: 204) }
        let held = waited()
        let body = await Task.detached(priority: .userInitiated) { picture.jpeg(maxWidth: width, quality: quality) }.value
        guard let body else { return .init(status: 204) }
        return .init(type: "image/jpeg", headers: ["X-Picture": "\(number)", "X-Turns": "\(turns)", "X-Corner": "\(feed.screen.corner)"].merging(held) { $1 }, body: body)
    }

    // MARK: Input

    private func input(_ events: [PhoneEvent], _ id: String, _ device: PairedDevice) async throws -> WebServer.Answer {
        guard hall.canControl(id) else { throw HallError("It isn’t yours, so nothing was sent.") }
        let feed = try await feed(id), key = device.id + id, hand = hands[key] ?? Hand()
        hands[key] = hand
        hand.events += events
        hand.lastSeen = .now
        if !hand.isPlaying { hand.isPlaying = true; Task { await play(hand, id, feed) } }
        let odd = events.compactMap(\.text).joined().filter { Keys.presses(for: $0) == nil }
        return say(odd.isEmpty ? nil : "This can’t be typed from here: \(odd)")
    }

    /// Events arrive in bunches. They go on with the time between them that they had under the finger,
    /// because a swipe that arrives all at once is a different swipe.
    private func play(_ hand: Hand, _ id: String, _ feed: Feed) async {
        defer { hand.isPlaying = false }
        let began = ContinuousClock.now
        func now() -> Double { Double((ContinuousClock.now - began).components.attoseconds) / 1e15 + Double((ContinuousClock.now - began).components.seconds) * 1000 }
        /// What to add to the phone's clock to get ours.
        var shift: Double?
        @discardableResult func pass(_ input: SimulatorInput) -> Bool { hall.send(input, to: id, through: feed.screen, from: hand) }
        while true {
            // A finger that is down may still have more to say.
            while hand.events.isEmpty {
                guard hand.finger != nil else { return }
                try? await Task.sleep(for: .milliseconds(4))
            }
            let event = hand.events.removeFirst()
            if event.kind == .down { shift = nil }
            let wait = shift.map { event.at + $0 - now() } ?? 0
            if wait > 1 { try? await Task.sleep(for: .milliseconds(min(wait, 500)), tolerance: .zero) }
            else { shift = now() - event.at }
            if hand.isOver { return }
            feed.lastUsed = .now
            switch event.kind {
            case .down, .move, .up:
                guard let x = event.x, let y = event.y, x.isFinite, y.isFinite else { continue }
                let point = devicePoint(x: x, y: y, quarterTurns: event.turns ?? 0)
                if event.kind == .down {
                    if let old = hand.finger { pass(.touch(.up, x: old.x, y: old.y)) }
                    hand.finger = pass(.touch(.down, x: point.x, y: point.y)) ? point : nil
                } else if hand.finger != nil {
                    let isStillMine = pass(.touch(event.kind == .up ? .up : .moved, x: point.x, y: point.y))
                    hand.finger = event.kind == .up || !isStillMine ? nil : point
                }
            case .text, .key:
                let presses = event.kind == .key ? [Keys.named[event.text ?? ""]].compactMap { $0 } : (event.text ?? "").prefix(1000).compactMap(Keys.presses)
                for press in presses {
                    while feed.isTyping { try? await Task.sleep(for: .milliseconds(2)) }
                    if hand.isOver { return }
                    feed.lastUsed = .now
                    feed.isTyping = true
                    defer { feed.isTyping = false }
                    if press.shift { pass(.key(0xE1, down: true)) }
                    pass(.key(press.usage, down: true))
                    try? await Task.sleep(for: .milliseconds(10))
                    pass(.key(press.usage, down: false))
                    if press.shift { pass(.key(0xE1, down: false)) }
                    try? await Task.sleep(for: .milliseconds(10))
                }
            case .home: pass(.home)
            case .rotate: hall.rotate(id, through: feed.screen)
            }
        }
    }

    /// Lifts a finger whose phone went quiet, so it doesn't stay down in the simulator.
    private func letGo(_ hand: Hand, _ id: String) {
        hand.events = []
        guard let finger = hand.finger else { return }
        hand.finger = nil
        if let feed = feeds[id] { hall.send(.touch(.up, x: finger.x, y: finger.y), to: id, through: feed.screen, from: hand) }
    }

    // MARK: Keeping tidy

    /// Runs every second.
    func sweep() {
        for (key, hand) in hands where .now - hand.lastSeen > .seconds(3) { letGo(hand, String(key.dropFirst(36))) }
        for (id, feed) in feeds where !hall.row(id).isRunning || .now - feed.lastUsed > .seconds(5) { feed.screen.close(); feeds[id] = nil; hands = hands.filter { !$0.key.hasSuffix(id) } }
    }
    func forget(_ device: String) {
        for (key, hand) in hands where key.hasPrefix(device) { hand.isOver = true; letGo(hand, String(key.dropFirst(36))); hands[key] = nil }
    }
    func close() {
        for (key, hand) in hands { hand.isOver = true; letGo(hand, String(key.dropFirst(36))) }
        for feed in feeds.values { feed.screen.close() }
        hands = [:]; feeds = [:]
    }
}

/// From letters to keys on a US keyboard.
enum Keys {
    typealias Press = (usage: UInt32, shift: Bool)
    static let named: [String: Press] = [
        "Backspace": (0x2A, false), "Enter": (0x28, false), "Tab": (0x2B, false), "Escape": (0x29, false), "Delete": (0x4C, false),
        "ArrowRight": (0x4F, false), "ArrowLeft": (0x50, false), "ArrowDown": (0x51, false), "ArrowUp": (0x52, false),
    ]
    private static let letters: [Character: Press] = {
        var all: [Character: Press] = [" ": (0x2C, false), "\n": (0x28, false), "\t": (0x2B, false)]
        for (index, letter) in "abcdefghijklmnopqrstuvwxyz".enumerated() {
            all[letter] = (UInt32(0x04 + index), false)
            all[Character(letter.uppercased())] = (UInt32(0x04 + index), true)
        }
        for (row, shift) in [("1234567890", false), ("!@#$%^&*()", true)] { for (index, letter) in row.enumerated() { all[letter] = (UInt32(0x1E + index), shift) } }
        let others: [UInt32] = [0x2D, 0x2E, 0x2F, 0x30, 0x31, 0x33, 0x34, 0x35, 0x36, 0x37, 0x38]
        for (row, shift) in [("-=[]\\;'`,./", false), ("_+{}|:\"~<>?", true)] { for (letter, usage) in zip(row, others) { all[letter] = (usage, shift) } }
        // The iPhone's keyboard writes curly marks by itself.
        for (curly, plain) in ["’": "'", "‘": "'", "“": "\"", "”": "\"", "\u{A0}": " "] as [Character: Character] { all[curly] = all[plain] }
        return all
    }()
    static func presses(for letter: Character) -> Press? { letters[letter] }
}
