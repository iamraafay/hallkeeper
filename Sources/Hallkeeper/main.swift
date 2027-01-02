import AppKit
import HallkeeperAgents
import HallkeeperCore
import HallkeeperPhone
import HallkeeperSimulators
import HallkeeperUI

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    private var hall: Hall?
    private var menuBar: MenuBar?
    private var timer: Timer?
    private var door: AgentDoor?

    func applicationDidFinishLaunching(_ notification: Notification) {
        do { try begin() } catch {
            let alert = NSAlert()
            alert.messageText = "Hallkeeper couldn’t open."
            alert.informativeText = error.localizedDescription
            alert.runModal()
            NSApp.terminate(nil)
        }
    }

    private func begin() throws {
        let files = FileManager.default
        var folder = files.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Hallkeeper")
        var screenshots = files.urls(for: .desktopDirectory, in: .userDomainMask)[0]
        var host: SimulatorHost = XcodeHost()
        var clock: HallClock = MacClock()
        var eachSecond: (Hall) -> Void = { _ in }
        var look = Tailscale.now
        var reports = ReportFolder.mac
        var popups: PopupSetting = MacPopups()
        var notifier: Notifier = MacNotifications()
        #if TEST_BUILD
        let options = TestOptions(CommandLine.arguments)
        // Never the same saved data as the version people use.
        folder = options.data ?? folder.deletingLastPathComponent().appendingPathComponent("Hallkeeper Test")
        screenshots = options.screenshots ?? screenshots
        if let file = options.clock { clock = TestClock(file: file) }
        host = XcodeHost(only: options.only)
        staysBehind = options.behind
        reports = ReportFolder([options.reports ?? folder.appendingPathComponent("Reports")])
        popups = SamplePopups(file: folder.appendingPathComponent("crash-setting.plist"))
        notifier = SampleNotifications(file: folder.appendingPathComponent("notifications.txt"))
        if let phone = options.phone { look = { phone } }
        if let file = options.sample {
            if try Sample(file: file).simulators != nil { host = SampleHost() }
            let sample = SampleFile(file: file)
            eachSecond = { sample.check($0) }
        }
        #endif
        let storage = try Storage(folder: folder)
        guard storage.claim() else { NSApp.terminate(nil); return } // Already open.
        let hall = try Hall(host: host, clock: clock, processes: MacProcesses(), storage: storage)
        self.hall = hall
        hall.popups = popups; hall.notifier = notifier
        Task { await hall.applyPopups() }
        let phones = Phones(hall: hall, folder: folder, screenshotFolder: screenshots, look: look)
        #if TEST_BUILD
        if let file = options.link {
            let others = eachSecond
            eachSecond = { others($0); try? Data((phones.code?.link ?? "").utf8).write(to: file) }
        }
        #endif
        // Without it the rest still works, so this only says what is wrong.
        do { door = try AgentDoor(folder: folder, hall: hall) } catch { hall.notice = error.localizedDescription }
        menuBar = MenuBar(hall: hall, phones: phones, screenshotFolder: screenshots)
        var isRefreshing = false
        let tick = {
            guard !isRefreshing else { return }
            isRefreshing = true
            Task { @MainActor in
                await hall.refresh()
                await hall.lookForCrashes(in: reports)
                phones.refresh()
                eachSecond(hall)
                hall.saveIfNeeded()
                isRefreshing = false
            }
        }
        tick()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in MainActor.assumeIsolated { tick() } }
        // Keep counting while a menu is open or a window is being moved.
        timer.map { RunLoop.main.add($0, forMode: .common) }
    }

    /// Puts macOS's crash setting back first, if it was changed. Quitting never waits long for it.
    func applicationShouldTerminate(_ app: NSApplication) -> NSApplication.TerminateReply {
        guard let hall, hall.state.popups != nil || hall.isChangingPopups else { return .terminateNow }
        var isAnswered = false
        let answer = { if !isAnswered { isAnswered = true; app.reply(toApplicationShouldTerminate: true) } }
        Task { @MainActor in await hall.leavePopups(); answer() }
        Task { @MainActor in try? await Task.sleep(for: .seconds(4)); answer() }
        return .terminateLater
    }
    func applicationWillTerminate(_ notification: Notification) { door?.close(); hall?.saveIfNeeded() }
    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { false }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let delegate = AppDelegate()
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
}
