import Foundation

/// macOS's setting for the window it shows when an app crashes. It covers every app of this user.
public protocol PopupSetting: AnyObject, Sendable {
    /// The value as it is, or nil when there is none, which is how a Mac comes.
    func read() -> Data?
    /// Puts a value there, or takes it away, and makes macOS use it from now on.
    func write(_ value: Data?) async throws
}

/// What to put back.
public struct HiddenPopups: Equatable, Sendable, Codable {
    /// Exactly what was there before, or nil when nothing was.
    var before: Data?
    /// In seconds since 1970. Before that, macOS showed its own windows.
    var since: TimeInterval
}

public final class MacPopups: PopupSetting, @unchecked Sendable {
    public init() {}
    private let key = "DialogType" as CFString, place = "com.apple.CrashReporter" as CFString

    /// What stops the windows. Reports are still written.
    public static let hidden = data("none")
    public static func data(_ value: Any) -> Data? { try? PropertyListSerialization.data(fromPropertyList: value, format: .xml, options: 0) }

    public func read() -> Data? {
        CFPreferencesSynchronize(place, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        return CFPreferencesCopyValue(key, place, kCFPreferencesCurrentUser, kCFPreferencesAnyHost).flatMap { Self.data($0) }
    }
    public func write(_ value: Data?) async throws {
        let new = try value.map { try PropertyListSerialization.propertyList(from: $0, format: nil) }
        CFPreferencesSetValue(key, new as CFPropertyList?, place, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        guard CFPreferencesSynchronize(place, kCFPreferencesCurrentUser, kCFPreferencesAnyHost), read() == value else { throw HallError("macOS didn’t take the change.") }
        // The crash reporter reads it only when it starts. This needs no password and touches nothing else.
        let restart = Process()
        restart.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        restart.arguments = ["kickstart", "-k", "gui/\(getuid())/com.apple.ReportCrash"]
        restart.standardOutput = FileHandle.nullDevice; restart.standardError = FileHandle.nullDevice
        let status: Int32 = try await withCheckedThrowingContinuation { next in
            restart.terminationHandler = { next.resume(returning: $0.terminationStatus) }
            do { try restart.run() } catch { restart.terminationHandler = nil; next.resume(throwing: error) }
        }
        guard status == 0 else { throw LateChange() }
    }
}
/// The value is right, and macOS uses it from the next login.
struct LateChange: LocalizedError { var errorDescription: String? { "It counts from the next time you log in, because macOS’s crash reporter didn’t start again." } }

extension Hall {
    public var hidesPopups: Bool { state.hidesPopups }

    /// Raafay's switch in Settings. Nothing else calls this.
    public func setPopups(hidden: Bool) async throws {
        guard !isChangingPopups, hidden != state.hidesPopups else { return }
        isChangingPopups = true
        defer { isChangingPopups = false }
        if hidden {
            try await hidePopups()
            state.hidesPopups = true
            save()
        } else {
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
        let now = popups.read()
        // Still hidden from last time, such as after a crash of this app. What is remembered then is right.
        if state.popups != nil && now == MacPopups.hidden { return }
        state.popups = HiddenPopups(before: now, since: clock.now.timeIntervalSince1970)
        // Without a place to keep the old value, nothing is changed.
        do { try saveNow() } catch { state.popups = nil; throw error }
        do { try await popups.write(MacPopups.hidden) } catch let late as LateChange { notice = late.localizedDescription } catch {
            try? await popups.write(now)
            state.popups = nil
            save()
            throw error
        }
    }
    private func bringPopupsBack() async throws {
        guard let hidden = state.popups, let popups else { return }
        // Somebody may have chosen something else meanwhile, and that stays.
        if popups.read() == MacPopups.hidden { do { try await popups.write(hidden.before) } catch let late as LateChange { notice = late.localizedDescription } }
        state.popups = nil
        save()
        if !state.hidesPopups && hidden.before == MacPopups.hidden { notice = "Crash pop-ups were already off before Hallkeeper turned them off, so they stay off." }
    }
}
