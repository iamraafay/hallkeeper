import AppKit
import CoreImage
import HallkeeperCore
import SwiftUI
import UniformTypeIdentifiers

/// What one live window knows, apart from who has the simulator: that is `Hall`'s.
@MainActor @Observable final class LiveModel {
    let id: String
    let hall: Hall
    private let screenshotFolder: URL
    private(set) var screen: ScreenConnection?
    private(set) var hasPicture = false
    private(set) var quarterTurns = 0
    /// A short answer to the last button, such as "Saved to the Desktop."
    var note: String?
    var question: Hall.TakeOver?

    @ObservationIgnored weak var view: ScreenView?
    @ObservationIgnored var onShape: ((CGSize) -> Void)?
    @ObservationIgnored var close: (() -> Void)?
    @ObservationIgnored private var following: Task<Void, Never>?
    @ObservationIgnored private var landscape: Bool?
    @ObservationIgnored private var shape = CGSize.zero

    init(id: String, hall: Hall, screenshotFolder: URL) {
        self.id = id; self.hall = hall; self.screenshotFolder = screenshotFolder
    }

    /// Connects when the simulator runs and lets go when it stops, until the window closes.
    func follow() {
        following = Task { [weak self] in
            while !Task.isCancelled {
                await self?.keepUp()
                try? await Task.sleep(for: .milliseconds(300))
            }
        }
    }

    private func keepUp() async {
        let isRunning = hall.row(id).isRunning
        if !isRunning, let old = screen {
            old.close()
            screen = nil; hasPicture = false; quarterTurns = 0; landscape = nil; note = nil
        } else if isRunning, screen == nil, let new = try? await hall.host.connect(to: id) {
            guard !Task.isCancelled else { new.close(); return }
            new.onChange = { [weak self] in self?.pictureChanged() }
            screen = new
            pictureChanged()
        }
        if let question, hall.takeOverQuestion(for: id)?.id != question.id {
            self.question = nil
            note = "That turn has already ended, so nothing was changed."
        }
    }

    private func pictureChanged() {
        guard let screen else { return }
        view?.refreshPicture()
        if hasPicture != (screen.surface != nil) { hasPicture = screen.surface != nil }
        if quarterTurns != screen.quarterTurns { quarterTurns = screen.quarterTurns }
        guard let surface = screen.surface else { return }
        let size = quarterTurns % 2 == 1 ? CGSize(width: surface.height, height: surface.width) : CGSize(width: surface.width, height: surface.height)
        if size != shape { shape = size; onShape?(size) }
    }

    func end() {
        view?.letGo()
        following?.cancel()
        screen?.close()
        screen = nil
    }

    // MARK: Buttons

    func start() { note = nil; Task { do { try await hall.start(id) } catch { note = error.localizedDescription } } }
    func home() { note = nil; press(.home) }
    func rotate() {
        note = nil
        // What was asked for last, because an app that stays upright doesn't report the turn.
        let next = !(landscape ?? (quarterTurns % 2 == 1))
        if press(.rotate(landscape: next)) { landscape = next }
    }
    @discardableResult private func press(_ input: SimulatorInput) -> Bool {
        guard let screen else { return false }
        return hall.send(input, to: id, through: screen)
    }
    func done() {
        note = nil
        Task {
            await hall.done(with: id)
            if hall.status(of: id) != .yours { close?() } else { note = hall.notice; hall.notice = nil }
        }
    }
    func ask() { note = nil; question = hall.takeOverQuestion(for: id) }
    func confirm(_ question: Hall.TakeOver) {
        self.question = nil
        do { try hall.confirm(question) } catch { note = error.localizedDescription }
    }

    func screenshot() {
        note = nil
        guard hall.canControl(id), let image = screen?.uprightImage() else { return }
        let time = hall.clock.now.formatted(.verbatim("\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) at \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)).\(minute: .twoDigits).\(second: .twoDigits)", timeZone: .current, calendar: Calendar(identifier: .gregorian)))
        let base = "\(hall.name(of: id)) \(time)".replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        var file = screenshotFolder.appendingPathComponent("\(base).png"), copy = 2
        while FileManager.default.fileExists(atPath: file.path) {
            file = screenshotFolder.appendingPathComponent("\(base) (\(copy)).png"); copy += 1
        }
        guard let target = CGImageDestinationCreateWithURL(file as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            note = "Couldn’t save the screenshot to the Desktop."; return
        }
        CGImageDestinationAddImage(target, image, nil)
        note = CGImageDestinationFinalize(target) ? "Saved to the Desktop." : "Couldn’t save the screenshot to the Desktop."
    }

    /// The one sentence that says whose it is.
    var sentence: String {
        let row = hall.row(id)
        switch row.status {
        case .yours:
            if row.isBusy { return hall.simulator(id)?.state == .running ? "Shutting down." : "Starting. This one is yours." }
            return row.isRunning ? "This one is yours. It shuts down after 15 minutes without input."
                : "This one is yours, but it was shut down some other way. Start it again, or press Done to free it."
        case .inUse:
            return row.isRunning ? "You are watching. Nothing you tap here reaches the agent." : "An agent has it, but it is shut down right now."
        case .outside: return "You are watching. It was started some other way, so you can’t control it."
        case .freeForCI(let project): return "It is shut down and kept for \(project)’s CI."
        case .free: return "It is shut down and free."
        }
    }
}

extension ScreenConnection {
    func uprightImage(maxHeight: CGFloat? = nil) -> CGImage? {
        guard let surface else { return nil }
        let upright: [CGImagePropertyOrientation] = [.up, .right, .down, .left]
        // The picture doesn't say which colors it uses, and a guess makes them slightly wrong.
        var image = CIImage(ioSurface: unsafeBitCast(surface, to: IOSurfaceRef.self), options: [.colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!]).oriented(upright[quarterTurns])
        if let maxHeight, image.extent.height > maxHeight {
            let scale = maxHeight / image.extent.height
            image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        }
        return sharedImageContext.createCGImage(image, from: image.extent)
    }
}
private let sharedImageContext = CIContext()

struct ScreenArea: NSViewRepresentable {
    let model: LiveModel
    func makeNSView(context: Context) -> ScreenView {
        let view = ScreenView(id: model.id, hall: model.hall)
        model.view = view
        return view
    }
    func updateNSView(_ view: ScreenView, context: Context) { view.show(model.screen, name: model.hall.name(of: model.id)) }
}

struct LiveWindowView: View {
    @Bindable var model: LiveModel

    var body: some View {
        let row = model.hall.row(model.id)
        VStack(spacing: 12) {
            VStack(spacing: 2) {
                Text(row.name).font(.headline)
                StatusLine(row: row)
            }
            ZStack {
                ScreenArea(model: model)
                if !model.hasPicture {
                    RoundedRectangle(cornerRadius: 28, style: .continuous).fill(.quaternary)
                        .aspectRatio(0.46, contentMode: .fit)
                        .overlay { if row.isRunning || row.isBusy { ProgressView().controlSize(.small) } else { Image(systemName: "power").foregroundStyle(.secondary) } }
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Text(model.sentence).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if let note = model.hall.inputProblems[model.id] ?? model.note { Text(note).font(.callout).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true) }
            buttons(row)
        }
        .padding(16)
        .alert(model.question?.title ?? "", isPresented: Binding { model.question != nil } set: { if !$0 { model.question = nil } }, presenting: model.question) { question in
            Button("Take Control", role: .destructive) { model.confirm(question) }
            Button("Cancel", role: .cancel) {}
        } message: { Text($0.message) }
    }

    @ViewBuilder private func buttons(_ row: Hall.Row) -> some View {
        switch row.status {
        case .yours:
            HStack {
                if row.isRunning || row.isBusy {
                    Group {
                        Button("Home", action: model.home)
                        Button("Rotate", action: model.rotate)
                        Button("Screenshot", action: model.screenshot)
                    }.disabled(row.isBusy || !model.hasPicture)
                } else {
                    Button("Start", action: model.start)
                }
                Button("Done", action: model.done).disabled(row.isBusy).buttonStyle(.borderedProminent)
            }
        case .inUse where model.hall.takeOverQuestion(for: model.id) != nil:
            Button("Take Control", action: model.ask)
        default: EmptyView()
        }
    }
}

/// Opens, finds and closes live windows: one for each simulator.
@MainActor public final class LiveWindows: NSObject, NSWindowDelegate {
    private let hall: Hall
    private let screenshotFolder: URL
    private(set) var open: [String: (window: NSWindow, model: LiveModel)] = [:]

    public init(hall: Hall, screenshotFolder: URL) { self.hall = hall; self.screenshotFolder = screenshotFolder }

    public func show(_ id: String, start: Bool = false) {
        defer { if start { open[id]?.model.start() } }
        if let window = open[id]?.window {
            comeForward(); window.makeKeyAndOrderFront(nil); return
        }
        let model = LiveModel(id: id, hall: hall, screenshotFolder: screenshotFolder)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 380, height: 800),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = hall.name(of: id)
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentMinSize = CGSize(width: 340, height: 420)
        let hosting = NSHostingView(rootView: LiveWindowView(model: model))
        hosting.sizingOptions = []
        window.contentView = hosting
        model.close = { [weak window] in window?.close() }
        model.onShape = { [weak window] size in window.map { Self.fit($0, to: size) } }
        open[id] = (window, model)
        Self.fit(window, to: CGSize(width: 46, height: 100))
        window.center()
        // Side by side rather than on top of each other.
        if open.count > 1, let space = window.screen?.visibleFrame ?? NSScreen.main?.visibleFrame {
            window.setFrameOrigin(Self.inside(space, window.frame.offsetBy(dx: CGFloat(open.count - 1) * 40, dy: 0)))
        }
        model.follow()
        comeForward()
        window.makeKeyAndOrderFront(nil)
    }

    /// Gives the window the simulator's shape, with room for the words and buttons, and keeps all of it on the Mac's screen.
    static func fit(_ window: NSWindow, to shape: CGSize) {
        let space = (window.screen ?? NSScreen.main)?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1200, height: 800)
        let around = CGSize(width: 32, height: 170)
        let titleBar = window.frameRect(forContentRect: .zero).height
        let longest = min(700, space.height - around.height - titleBar)
        let scale = min(longest / max(shape.width, shape.height), (space.width - around.width) / shape.width)
        let size = CGSize(width: max(340, shape.width * scale + around.width), height: max(420, shape.height * scale + around.height))
        let middle = CGPoint(x: window.frame.midX, y: window.frame.maxY)
        window.setContentSize(size)
        window.setFrameOrigin(inside(space, CGRect(x: middle.x - window.frame.width / 2, y: middle.y - window.frame.height, width: window.frame.width, height: window.frame.height)))
    }
    /// The nearest place where all of `frame` is inside `space`. If it can't be, its top left corner is.
    static func inside(_ space: CGRect, _ frame: CGRect) -> CGPoint {
        CGPoint(x: max(space.minX, min(frame.minX, space.maxX - frame.width)),
                y: min(space.maxY - frame.height, max(frame.minY, space.minY)))
    }

    /// Closing a window never ends Raafay's turn with the simulator.
    public func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, let id = open.first(where: { $0.value.window === window })?.key else { return }
        open[id]?.model.end()
        open[id] = nil
    }
}
