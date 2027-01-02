import Foundation

/// macOS's setting for the window it shows when an app crashes. It covers every app of this user.
public protocol PopupSetting: AnyObject, Sendable {
    /// The value as it is, or nil when there is none, which is how a Mac comes.
    func read() async throws -> Data?
    /// Puts a value there, or takes it away, and makes macOS use it from now on.
    func write(_ value: Data?) async throws
}

/// What to put back.
public struct HiddenPopups: Equatable, Sendable, Codable {
    /// Exactly what was there before, or nil when nothing was.
    var before: Data?
    /// In seconds since 1970. Before that, macOS showed its own windows.
    var since: TimeInterval
    /// The old value is there again, but macOS hasn't noticed yet.
    var isBack: Bool?
}

/// Uses macOS's own `defaults`. A change from inside an app reaches the rest of macOS a little later,
/// so the crash reporter often started again with the old value. With `defaults` it never did.
public final class MacPopups: PopupSetting, Sendable {
    private let place: String
    /// `place` is another one only in tests.
    public init(place: String = MacPopups.real) { self.place = place }
    public static let real = "com.apple.CrashReporter"
    private static let key = "DialogType"

    /// What stops the windows. Reports are still written.
    public static let hidden = data("none")
    public static func data(_ value: Any) -> Data? { try? PropertyListSerialization.data(fromPropertyList: value, format: .xml, options: 0) }

    /// Fails rather than guess that there is no value, because then the real one would be lost.
    public func read() async throws -> Data? {
        let (status, output) = try await Self.run("/usr/bin/defaults", ["export", place, "-"])
        guard status == 0, let all = try? PropertyListSerialization.propertyList(from: output, format: nil) as? [String: Any] else { throw HallError("macOS’s crash setting couldn’t be read.") }
        guard let value = all[Self.key] else { return nil }
        guard let data = Self.data(value) else { throw HallError("macOS’s crash setting couldn’t be read.") }
        return data
    }
    public func write(_ value: Data?) async throws {
        if let value { _ = try await Self.run("/usr/bin/defaults", ["write", place, Self.key, String(decoding: value, as: UTF8.self)]) }
        else if try await read() != nil { _ = try await Self.run("/usr/bin/defaults", ["delete", place, Self.key]) }
        guard try await read() == value else { throw HallError("macOS didn’t take the change.") }
        guard place == Self.real else { return }
        // The crash reporter reads it only when it starts. This needs no password and touches nothing else.
        guard try await Self.run("/bin/launchctl", ["kickstart", "-k", "gui/\(getuid())/com.apple.ReportCrash"]).status == 0 else { throw LateChange() }
    }

    private static func run(_ tool: String, _ words: [String]) async throws -> (status: Int32, output: Data) {
        try await withCheckedThrowingContinuation { next in
            DispatchQueue.global().async {
                let process = Process(), pipe = Pipe()
                process.executableURL = URL(fileURLWithPath: tool); process.arguments = words
                process.standardInput = FileHandle.nullDevice; process.standardOutput = pipe; process.standardError = FileHandle.nullDevice
                do { try process.run() } catch { return next.resume(throwing: error) }
                let output = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                next.resume(returning: (process.terminationStatus, output))
            }
        }
    }
}
/// The value is right, but macOS goes on with the old one.
public struct LateChange: LocalizedError {
    public init() {}
    public var errorDescription: String? { "macOS’s crash reporter didn’t start again, so it hasn’t noticed the change." }
}

extension Hall {
    /// What macOS really does now, which is what the switch shows. `state.hidesPopups` is what Raafay last asked for.
    public var hidesPopups: Bool { state.popups != nil }

    /// Raafay's switch in Settings. Nothing else calls this. When it fails, the switch stays where it was and another press tries again.
    public func setPopups(hidden: Bool) async throws {
        guard !isChangingPopups, hidden != hidesPopups else { return }
        isChangingPopups = true
        defer { isChangingPopups = false }
        if hidden {
            try await hidePopups()
            state.hidesPopups = true
            save()
        } else {
            // Kept also when it fails, so the app tries again when it opens.
            state.hidesPopups = false
            save()
            try await bringPopupsBack()
        }
    }

    /// When the app opens: does what the switch says, whatever happened meanwhile.
    public func applyPopups() async {
        guard !isChangingPopups else { return }
        isChangingPopups = true
        defer { isChangingPopups = false }
        do { if state.hidesPopups { try await hidePopups() } else { try await bringPopupsBack() } } catch { notice = "Crash pop-ups: \(error.localizedDescription)" }
    }
    /// When the app quits, so macOS's own windows come back while nobody shows a line instead. The switch stays as it is.
    public func leavePopups() async {
        // A change that is under way first gets to its end, so it can't come after this.
        while isChangingPopups { try? await Task.sleep(for: .milliseconds(50)) }
        guard state.popups != nil else { return }
        isChangingPopups = true
        defer { isChangingPopups = false }
        try? await bringPopupsBack()
    }

    private func hidePopups() async throws {
        guard let popups else { throw HallError("This can’t be changed here.") }
        let now = try await popups.read()
        // Still hidden from last time, such as after a crash of this app. What is remembered then is right.
        if let old = state.popups, old.isBack != true, now == MacPopups.hidden { return }
        state.popups = HiddenPopups(before: now, since: clock.now.timeIntervalSince1970)
        // Without a place to keep the old value, nothing is changed.
        do { try saveNow() } catch { state.popups = nil; throw error }
        do { try await popups.write(MacPopups.hidden) } catch {
            do { try await popups.write(now) } catch {
                // If the new value is there after all, the old one is still needed.
                if now != MacPopups.hidden, (try? await popups.read()) == MacPopups.hidden { save(); throw error }
            }
            state.popups = nil
            save()
            throw error
        }
    }
    private func bringPopupsBack() async throws {
        guard let hidden = state.popups, let popups else { return }
        let now = try await popups.read()
        // Somebody may have chosen something else meanwhile, and that stays.
        let wanted = now == MacPopups.hidden ? hidden.before : now
        if now == MacPopups.hidden || hidden.isBack == true {
            do { try await popups.write(wanted) } catch let late as LateChange {
                // The windows stay hidden until macOS notices, so this isn't over.
                state.popups?.isBack = true
                save()
                throw late
            }
        }
        state.popups = nil
        save()
        if !state.hidesPopups && hidden.before == MacPopups.hidden { notice = "Crash pop-ups were already off before Hallkeeper turned them off, so they stay off." }
    }
}
