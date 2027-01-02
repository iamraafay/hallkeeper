import CryptoKit
import Foundation

/// What a crash report says, as far as Hallkeeper needs it.
public struct CrashReport: Equatable, Sendable {
    public var app: String
    public var time: Date
    /// The simulator it happened in, or nil for a program of the Mac itself.
    public var simulator: String?
    /// The same for the same app at the same place in its code. Nil when the report doesn't say where.
    public var place: String?
    /// The report in words, for the agent.
    public var text: String
}

/// Reads the reports macOS writes, also for what crashes in a simulator. Changes and deletes nothing.
///
/// Each is a file with two parts in JSON: a line that says what it is, and the report.
enum ReportReader {
    enum Reading: Equatable {
        case crash(CrashReport)
        /// Something else, such as a hang, or one of Apple's own background programs.
        case other
        /// Nothing useful yet. macOS may still be writing it.
        case notReady
    }
    static let largest = 16 << 20

    /// `isLast` takes what there is, because nothing more will come.
    static func read(_ file: URL, isLast: Bool) -> Reading {
        // Never follows a link, and never waits for something that isn't a plain file.
        let handle = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard handle >= 0 else { return isLast ? .other : .notReady }
        defer { close(handle) }
        var info = stat()
        guard fstat(handle, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return .other }
        let isHuge = info.st_size > largest
        guard let data = try? FileHandle(fileDescriptor: handle, closeOnDealloc: false).read(upToCount: isHuge ? 1 << 20 : largest), !data.isEmpty else { return isLast ? .other : .notReady }
        return read(data, name: file.lastPathComponent, path: file.path, written: Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec)), isLast: isLast || isHuge)
    }

    static func read(_ data: Data, name: String, path: String, written: Date, isLast: Bool) -> Reading {
        let parts = data.split(separator: UInt8(ascii: "\n"), maxSplits: 1, omittingEmptySubsequences: false)
        guard let head = json(parts[0]) else { return isLast ? .other : .notReady }
        // 309 is a crash. The app goes on after the other kind, which macOS writes down all the same.
        guard string(head["bug_type"]) == "309", !name.hasPrefix("ExcUserFault") else { return .other }
        guard parts.count == 2, let body = json(parts[1]) else {
            return isLast ? broken(head, String(decoding: parts.last ?? Data(), as: UTF8.self), path, written) : .notReady
        }
        if (body["isNonFatal"] as? NSNumber)?.boolValue == true { return .other }

        let program = string(body["procPath"]) ?? "", bundle = body["bundleInfo"] as? [String: Any] ?? [:]
        let id = string(bundle["CFBundleIdentifier"]), simulator = simulator(string(body["coalitionName"]) ?? "") ?? simulator(program)
        if isApples(program, id, inSimulator: simulator != nil) { return .other }
        var app = short(string(body["procName"]) ?? string(head["app_name"]) ?? "An app", 60)
        let time = date(string(body["captureTime"])) ?? date(string(head["timestamp"])) ?? written

        // What ran when it crashed, and for an exception where it was thrown.
        let images = body["usedImages"] as? [[String: Any]] ?? [], threads = body["threads"] as? [[String: Any]] ?? []
        let index = (body["faultingThread"] as? NSNumber)?.intValue ?? threads.firstIndex { ($0["triggered"] as? NSNumber)?.boolValue == true } ?? 0
        let thrown = body["lastExceptionBacktrace"] as? [[String: Any]] ?? []
        let frames = thrown.isEmpty ? (threads.indices.contains(index) ? threads[index]["frames"] as? [[String: Any]] ?? [] : []) : thrown
        func image(_ frame: [String: Any]) -> [String: Any]? {
            (frame["imageIndex"] as? NSNumber).flatMap { images.indices.contains($0.intValue) ? images[$0.intValue] : nil }
        }
        let home = (program as NSString).deletingLastPathComponent, inTests = isTests(program)
        func isOwn(_ frame: [String: Any]) -> Bool {
            guard let path = image(frame).flatMap({ string($0["path"]) }) else { return false }
            if inTests { return !isSystem(path) && !(path.hasPrefix("/Volumes/VOLUME/") && (path.contains(".framework/") || path.hasSuffix(".dylib") || path.hasSuffix("/dyld_sim"))) }
            return path == program || home.contains(".app") && path.hasPrefix(home + "/") || !isSystem(path) && !path.hasPrefix("/Volumes/VOLUME/")
        }
        // An app's start is below its event loop, and everything it does is inside that. In tests, what waits is a test.
        let loop = inTests ? nil : frames.lastIndex { ["UIApplicationMain", "NSApplicationMain", "-[NSApplication run]"].contains(string($0["symbol"]) ?? "") }
        // The first line of the app's own code. Above it is often only how Swift or iOS stops a program.
        let own = frames[..<(loop ?? frames.count)].first { isOwn($0) && !saysNothing(string($0["symbol"]) ?? "") }
        // When it crashed in iOS's code without any of its own, the way there counts.
        let way = own.map { [$0] } ?? Array(frames.prefix(10))
        let place = way.isEmpty ? nil : way.map { frame in
            string(frame["symbol"]) ?? "\(string(image(frame)?["name"]) ?? "?") + \((frame["imageOffset"] as? NSNumber)?.intValue ?? 0)"
        }.joined(separator: "\n")

        var test: String?
        if inTests {
            // The tests are what called everything else. macOS hides most of the path, so often only the name is left.
            let names = frames.reversed().filter(isOwn).compactMap { string(image($0)?["name"]) } + images.filter { string($0["path"])?.contains(".xctest/") == true }.compactMap { string($0["name"]) }
            if let name = names.first { app = short(name, 60) }
            let all = (frames + threads.flatMap { $0["frames"] as? [[String: Any]] ?? [] }).filter(isOwn).compactMap { string($0["symbol"]) }
            test = all.lazy.compactMap(testName).first
        }

        let exception = body["exception"] as? [String: Any] ?? [:], end = body["termination"] as? [String: Any] ?? [:]
        var lines: [String] = []
        let version = [string(bundle["CFBundleShortVersionString"]), string(bundle["CFBundleVersion"]).map { "(\($0))" }].compactMap { $0 }.joined(separator: " ")
        lines.append(([app, version, id.map { "– \($0)" } ?? ""].filter { !$0.isEmpty }).map { short($0) }.joined(separator: " "))
        if inTests { lines.append("Unit tests, run by \(short((program as NSString).lastPathComponent, 60)).") }
        if let test { lines.append("In the test: " + short(test)) }
        let kind = [string(exception["type"]), string(exception["signal"]).map { "(\($0))" }, string(exception["subtype"])].compactMap { $0 }
        if !kind.isEmpty { lines.append("Exception: " + short(kind.joined(separator: " "))) }
        let reasons = ([string(end["namespace"]), string(end["indicator"])].compactMap { $0 }) + (end["reasons"] as? [Any] ?? []).prefix(5).compactMap(string) + (end["details"] as? [Any] ?? []).prefix(5).compactMap(string)
        if !reasons.isEmpty { lines.append("Ended by: " + short(reasons.joined(separator: ", "))) }
        for (_, said) in (body["asi"] as? [String: Any] ?? [:]).sorted(by: { $0.key < $1.key }).prefix(5) {
            for one in (said as? [Any] ?? []).prefix(5).compactMap(string) { lines.append("Message: " + short(one, 1000)) }
        }
        if !frames.isEmpty {
            lines.append(thrown.isEmpty ? "Crashed thread \(index):" : "Where the exception was thrown:")
            for (number, frame) in frames.prefix(30).enumerated() {
                let name = string(image(frame)?["name"]) ?? "?", offset = (frame["symbolLocation"] as? NSNumber) ?? (frame["imageOffset"] as? NSNumber) ?? 0
                let line = string(frame["sourceFile"]).map { file in " (\(file)\((frame["sourceLine"] as? NSNumber).map { ":\($0)" } ?? ""))" } ?? ""
                lines.append("  \(number)  " + short("\(name)  \(string(frame["symbol"]) ?? "") + \(offset)\(line)"))
            }
            if frames.count > 30 { lines.append("  … and \(frames.count - 30) more") }
        }
        lines.append("The whole report: \(path)")
        return .crash(CrashReport(app: app, time: time, simulator: simulator, place: place.map { mark(app, $0) }, text: lines.joined(separator: "\n")))
    }

    /// One that stays cut off, or is far too large. What matters most can often still be found.
    private static func broken(_ head: [String: Any], _ rest: String, _ path: String, _ written: Date) -> Reading {
        func find(_ name: String) -> String? {
            guard let found = rest.range(of: "\"\(name)\"\\s*:\\s*\"[^\"\\n]{1,500}\"", options: .regularExpression) else { return nil }
            return rest[found].split(separator: "\"", omittingEmptySubsequences: false).dropLast().last.map { $0.replacingOccurrences(of: "\\/", with: "/") }
        }
        let program = find("procPath") ?? "", simulator = simulator(find("coalitionName") ?? "") ?? simulator(program)
        if isApples(program, find("CFBundleIdentifier") ?? string(head["bundleID"]), inSimulator: simulator != nil) { return .other }
        return .crash(CrashReport(app: short(string(head["app_name"]) ?? find("procName") ?? "An app", 60), time: date(find("captureTime")) ?? date(string(head["timestamp"])) ?? written,
                                  simulator: simulator, place: nil, text: "Its report couldn’t be read to the end.\nThe file: \(path)"))
    }

    // MARK: Whose program it is

    /// Apple's own apps that people open in a simulator. iOS hides its other programs, also those with windows, and so does this.
    private static let apps: Set<String> = Set([
        "AppStore", "Bridge", "DocumentsApp", "Fitness", "Health", "Home", "Maps", "MobileAddressBook", "MobileSMS", "Music", "Passbook", "Passwords", "Photo-Booth",
        "Preferences", "Preview", "SiriApp", "TVRemoteApp", "Translate", "VoiceMemos", "calculator", "camera", "compass", "facetime", "findmy", "freeform", "games", "iBooks",
        "journal", "measure", "mobilecal", "mobilemail", "mobilenotes", "mobilephone", "mobilesafari", "mobileslideshow", "mobiletimer", "news", "podcasts",
        "reminders", "shortcuts", "stocks", "tips", "tv", "weather", "webapp",
    ].map { "com.apple.\($0)".lowercased() })

    /// What runs unit tests that have no app.
    private static func isTests(_ program: String) -> Bool { ["xctest", "swiftpm-testing-helper"].contains((program as NSString).lastPathComponent) }

    /// Background programs of macOS and iOS. Dozens a day stop this way, mostly when a simulator shuts down,
    /// and nobody can do anything about them.
    private static func isApples(_ program: String, _ id: String?, inSimulator: Bool) -> Bool {
        if isTests(program) { return false }
        if inSimulator { return (isSystem(program) || program.hasPrefix("/Volumes/VOLUME/")) && id.map { $0.hasPrefix("com.apple.") && !apps.contains($0.lowercased()) } != false }
        return ["/System/", "/usr/libexec/", "/usr/sbin/", "/usr/bin/", "/Library/Apple/"].contains(where: program.hasPrefix) && !program.hasPrefix("/System/Applications/") && !program.contains(".app/Contents/MacOS/")
    }

    /// The start of an app, under each name it can have, and small functions that Swift adds. Different crashes have them in common.
    private static func saysNothing(_ symbol: String) -> Bool {
        var name = Substring(symbol)
        while let start = ["@objc ", "specialized ", "partial apply for ", "merged ", "static "].first(where: name.hasPrefix) { name = name.dropFirst(start.count) }
        return ["main", "_main", "main()", "$main()"].contains(String(name)) || [".main()", ".$main()"].contains(where: name.hasSuffix)
            || name.hasPrefix("__debug_") || name.contains("$mainyyFZ") || name.hasPrefix("thunk for ") || name.hasPrefix("outlined ")
    }
    /// From "@objc ListTests.testOpen()" or "-[ListTests testOpen]".
    private static func testName(_ symbol: String) -> String? {
        for pattern in ["[A-Za-z_][A-Za-z0-9_.]*\\.test[A-Za-z0-9_]*\\(\\)", "(?<=-\\[)[A-Za-z0-9_.]+ test[A-Za-z0-9_]*(?=\\])"] {
            if let found = symbol.range(of: pattern, options: .regularExpression) { return String(symbol[found]) }
        }
        return nil
    }
    private static func isSystem(_ path: String) -> Bool {
        ["/usr/", "/System/", "/Library/Developer/", "/Library/Apple/", "/Applications/Xcode"].contains(where: path.hasPrefix) || path.contains("/RuntimeRoot/") || path.contains(".app/Contents/Developer/")
    }
    /// From "com.apple.CoreSimulator.SimDevice.<ID>", or from a path such as …/CoreSimulator/Devices/<ID>/….
    private static func simulator(_ text: String) -> String? {
        for before in ["CoreSimulator.SimDevice.", "CoreSimulator/Devices/"] {
            if let found = text.range(of: before), let id = UUID(uuidString: String(text[found.upperBound...].prefix(36))) { return id.uuidString }
        }
        return nil
    }

    // MARK: Reading carefully

    private static func json(_ data: Data) -> [String: Any]? { try? JSONSerialization.jsonObject(with: Data(String(decoding: data, as: UTF8.self).utf8)) as? [String: Any] }
    private static func string(_ value: Any?) -> String? { (value as? String).flatMap { $0.isEmpty ? nil : $0 } ?? (value as? NSNumber)?.stringValue }
    /// One line without anything that could move a cursor or hide text.
    static func short(_ text: String, _ length: Int = 300) -> String {
        let clean = String(String.UnicodeScalarView(text.unicodeScalars.prefix(length * 4).map { [.control, .format, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory) ? " " : $0 }))
        return clean.count > length ? clean.prefix(length) + "…" : clean
    }
    /// Names of functions stay out of everything that is saved for longer.
    private static func mark(_ app: String, _ place: String) -> String { SHA256.hash(data: Data("\(app)\n\(place)".utf8)).prefix(12).map { String(format: "%02x", $0) }.joined() }

    /// "2027-01-04 09:41:10.7387 -0500"
    static func date(_ text: String?) -> Date? {
        guard let parts = text?.split(separator: " "), parts.count == 3 else { return nil }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX"); format.dateFormat = "yyyy-MM-dd HH:mm:ss Z"
        let clock = parts[1].split(separator: ".")
        guard let first = clock.first, let date = format.date(from: "\(parts[0]) \(first) \(parts[2])") else { return nil }
        return date + (clock.count > 1 ? Double("0.\(clock[1])") ?? 0 : 0)
    }
}

/// The folders where macOS keeps its reports.
public final class ReportFolder: @unchecked Sendable {
    struct Found: Sendable { var name: String, written: Date, reading: ReportReader.Reading }
    private let folders: [URL]
    private let queue = DispatchQueue(label: "reports", qos: .utility)
    private var stamps: [Date?] = [], isWaiting = true

    public init(_ folders: [URL]) { self.folders = folders }
    /// Everything of this user, the simulators too. macOS moves older ones to Retired.
    public static var mac: ReportFolder {
        let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DiagnosticReports")
        return ReportFolder([folder, folder.appendingPathComponent("Retired")])
    }

    /// How long a report may take to be written.
    static let patience: TimeInterval = 60
    /// Oldest first, and only a few at once: the rest comes at the next look.
    static let most = 20

    /// What was written since then and isn't known yet.
    func new(since: Date, known: Set<String>, now: Date) async -> [Found] {
        await withCheckedContinuation { next in queue.async { [self] in next.resume(returning: look(since, known, now)) } }
    }
    private func look(_ since: Date, _ known: Set<String>, _ now: Date) -> [Found] {
        // A folder's own date changes with every file that is added, so most looks end here.
        let dates = folders.map { (try? FileManager.default.attributesOfItem(atPath: $0.path))?[.modificationDate] as? Date }
        guard isWaiting || dates != stamps else { return [] }
        stamps = dates
        var files: [(name: String, file: URL, written: Date)] = []
        for folder in folders {
            for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where name.hasSuffix(".ips") && !known.contains(name) && !files.contains(where: { $0.name == name }) {
                let file = folder.appendingPathComponent(name)
                guard let written = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date, written > since else { continue }
                files.append((name, file, written))
            }
        }
        let found = files.sorted { ($0.written, $0.name) < ($1.written, $1.name) }.prefix(Self.most).map { one in
            autoreleasepool { Found(name: one.name, written: one.written, reading: ReportReader.read(one.file, isLast: now.timeIntervalSince(one.written) > Self.patience)) }
        }
        isWaiting = files.count > found.count || found.contains { $0.reading == .notReady }
        return found
    }
}
