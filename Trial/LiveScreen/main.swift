import AppKit
import UniformTypeIdentifiers

// LiveScreen <simulator identifier>
//
// Shows one running simulator in a window. Besides the mouse and keyboard, it takes
// commands on standard input so a test can drive it. Those go through the window as
// ordinary Mac mouse and key events, the same path a person's clicks take:
//   tap x y | swipe x1 y1 x2 y2 | type text | home | rotate n | shot file | window file | latency n | quit
// x and y run 0...1 across the window, from the top left.

setbuf(stdout, nil)
guard CommandLine.arguments.count == 2 else { print("usage: LiveScreen <simulator identifier>"); exit(2) }

final class Controller: NSObject, NSApplicationDelegate {
    let simulator: Simulator
    let view: ScreenView
    let window: NSWindow
    let shared = CGWindowCapture()

    init(udid: String) throws {
        simulator = try Simulator(udid: udid)
        view = ScreenView(simulator: simulator)
        window = NSWindow(contentRect: CGRect(x: 80, y: 80, width: 350, height: 760),
                          styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        super.init()
        window.title = "Live screen"
        window.contentView = view
        window.isReleasedWhenClosed = false
        func button(_ title: String, _ action: Selector) -> NSButton {
            let button = NSButton(title: title, target: self, action: action)
            button.controlSize = .small
            button.refusesFirstResponder = true
            return button
        }
        let bar = NSStackView(views: [button("Home", #selector(pressHome)), button("Rotate", #selector(pressRotate)),
                                      button("Shot", #selector(pressShot))])
        bar.frame.size = bar.fittingSize
        let accessory = NSTitlebarAccessoryViewController()
        accessory.view = bar
        accessory.layoutAttribute = .right
        window.addTitlebarAccessoryViewController(accessory)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        window.orderFrontRegardless()
        window.makeFirstResponder(view)
        simulator.start()
        print("ready")
        Thread.detachNewThread { [self] in
            while let line = readLine() {
                let done = DispatchSemaphore(value: 0)
                DispatchQueue.main.async { Task { @MainActor in await self.run(line); done.signal() } }
                done.wait()
            }
            DispatchQueue.main.async { self.quit() }
        }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }
    func quit() { simulator.stop(); exit(0) }

    @objc func pressHome() { simulator.home() }
    @objc func pressRotate() { try? simulator.rotate(to: simulator.orientation == 1 ? 3 : 1) }
    @objc func pressShot() {
        let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0]
        try? screenshot(to: desktop.appendingPathComponent("Simulator \(Int(Date().timeIntervalSince1970)).png"))
    }

    // MARK: Commands

    @MainActor func run(_ line: String) async {
        let parts = line.split(separator: " ").map(String.init)
        let numbers = parts.dropFirst().compactMap(Double.init)
        do {
            switch parts.first {
            case "tap" where numbers.count == 2:
                mouse(.leftMouseDown, numbers[0], numbers[1])
                try await Task.sleep(for: .milliseconds(70))
                mouse(.leftMouseUp, numbers[0], numbers[1])
            case "swipe" where numbers.count == 4:
                mouse(.leftMouseDown, numbers[0], numbers[1])
                for step in 1...15 {
                    try await Task.sleep(for: .milliseconds(18))
                    let part = Double(step) / 15
                    mouse(.leftMouseDragged, numbers[0] + (numbers[2] - numbers[0]) * part,
                          numbers[1] + (numbers[3] - numbers[1]) * part)
                }
                try await Task.sleep(for: .milliseconds(18))
                mouse(.leftMouseUp, numbers[2], numbers[3])
            case "type":
                for character in line.dropFirst(5) { try await press(character) }
            case "home": pressHome()
            case "rotate" where numbers.count == 1: try simulator.rotate(to: UInt32(numbers[0]))
            case "shot" where parts.count == 2: try screenshot(to: URL(fileURLWithPath: parts[1]))
            case "window" where parts.count == 2:
                guard let image = shared.image(of: window) else { throw TrialError("can't capture the window") }
                try write(image, to: URL(fileURLWithPath: parts[1]))
            case "latency" where numbers.count == 1: try await measureDelay(samples: Int(numbers[0]))
            case "state":
                print("orientation \(simulator.orientation) frames \(view.framesShown) surface \(simulator.surface?.width ?? 0)x\(simulator.surface?.height ?? 0)")
            case "quit": quit()
            default: throw TrialError("unknown command")
            }
            print("ok \(line)")
        } catch { print("failed \(line): \(error)") }
    }

    private func mouse(_ type: NSEvent.EventType, _ x: Double, _ y: Double) {
        let place = view.convert(CGPoint(x: x * view.bounds.width, y: y * view.bounds.height), to: nil)
        guard let event = NSEvent.mouseEvent(with: type, location: place, modifierFlags: [],
                                             timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                             context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { return }
        window.sendEvent(event)
    }

    @MainActor private func press(_ character: Character) async throws {
        let shifted = "ABCDEFGHIJKLMNOPQRSTUVWXYZ".contains(character)
        let plain = "abcdefghijklmnopqrstuvwxyz1234567890"
        let codes: [UInt16] = [0, 11, 8, 2, 14, 3, 5, 4, 34, 38, 40, 37, 46, 45, 31, 35, 12, 15, 1, 17, 32, 9, 13, 7, 16, 6,
                               18, 19, 20, 21, 23, 22, 26, 28, 25, 29]
        let table = Dictionary(uniqueKeysWithValues: zip(plain, codes)).merging([" ": 49, ".": 47, "\\": 36]) { first, _ in first }
        guard let code = table[Character(character.lowercased())] else { throw TrialError("no key for \(character)") }
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: shifted ? .shift : [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: String(character), charactersIgnoringModifiers: String(character),
                isARepeat: false, keyCode: code) else { continue }
            window.sendEvent(event)
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    // MARK: Pictures

    private func screenshot(to url: URL) throws {
        guard let surface = simulator.surface else { throw TrialError("no picture yet") }
        let upright: [CGImagePropertyOrientation] = [.up, .right, .down, .left]
        let image = CIImage(ioSurface: unsafeBitCast(surface, to: IOSurfaceRef.self)).oriented(upright[view.quarterTurns])
        guard let picture = CIContext().createCGImage(image, from: image.extent) else { throw TrialError("can't read the picture") }
        try write(picture, to: url)
    }
    private func write(_ image: CGImage, to url: URL) throws {
        guard let file = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { throw TrialError("can't write there") }
        CGImageDestinationAddImage(file, image, nil)
        guard CGImageDestinationFinalize(file) else { throw TrialError("can't write there") }
    }

    // MARK: Delay

    /// Needs clock.html open in the simulator. It draws the time in milliseconds as 20 black or
    /// white columns, with the opposite below as a check. The Mac and the simulator share one clock.
    /// "arrived": read from the surface when its frame callback runs.
    /// "on screen": read from a picture of this window as macOS composites it.
    @MainActor private func measureDelay(samples: Int) async throws {
        var arrived: [Int] = [], shown: [Int] = [], unreadable = 0, intervals: [Double] = []
        let draw = simulator.onFrame
        var last = CACurrentMediaTime()
        simulator.onFrame = { [self] in
            draw?()
            let now = CACurrentMediaTime(); intervals.append((now - last) * 1000); last = now
            guard let surface = simulator.surface else { return }
            surface.lock(options: .readOnly, seed: nil)
            defer { surface.unlock(options: .readOnly, seed: nil) }
            let delay = clockDelay { x, y in
                let offset = Int(y * Double(surface.height)) * surface.bytesPerRow + Int(x * Double(surface.width)) * surface.bytesPerElement
                return surface.baseAddress.load(fromByteOffset: offset + 1, as: UInt8.self)
            }
            if let delay { arrived.append(delay) }
        }
        defer { simulator.onFrame = draw }
        while shown.count < samples && unreadable < samples * 3 {
            try await Task.sleep(for: .milliseconds(Int.random(in: 15...45)))
            guard let image = shared.image(of: window) else { throw TrialError("can't capture the window") }
            let bitmap = NSBitmapImageRep(cgImage: image)
            let top = image.height - Int(CGFloat(image.height) * view.bounds.height / window.frame.height)
            let delay = clockDelay { x, y in
                let color = bitmap.colorAt(x: Int(x * Double(image.width)), y: top + Int(y * Double(image.height - top)))
                return UInt8((color?.greenComponent ?? 0) * 255)
            }
            if let delay { shown.append(delay) } else { unreadable += 1 }
        }
        report("arrived in the app", arrived)
        report("on screen in the window (includes taking the picture)", shown)
        let sorted = intervals.dropFirst().sorted()
        if !sorted.isEmpty { print("  frames \(sorted.count), middle gap \(String(format: "%.1f", sorted[sorted.count / 2])) ms, unreadable pictures \(unreadable)") }
    }
    private func report(_ name: String, _ values: [Int]) {
        guard !values.isEmpty else { print("  \(name): nothing readable"); return }
        let sorted = values.sorted()
        print("  \(name): \(sorted.count) samples, lowest \(sorted[0]) ms, middle \(sorted[sorted.count / 2]) ms, 95% under \(sorted[sorted.count * 95 / 100]) ms, highest \(sorted.last!) ms")
    }
    private func clockDelay(_ green: (Double, Double) -> UInt8) -> Int? {
        let now = Int(Date().timeIntervalSince1970 * 1000) & 0xFFFFF
        var value = 0
        for bit in 0..<20 {
            let x = (Double(bit) + 0.5) / 20
            let up = green(x, 0.30) > 127, down = green(x, 0.60) > 127
            guard up != down else { return nil }
            value = value << 1 | (up ? 1 : 0)
        }
        let delay = (now - value) & 0xFFFFF
        return delay < 20_000 ? delay : nil
    }
}

/// macOS lets an app take a picture of its own window without the Screen Recording permission.
/// The call is gone from the current SDK but still in the system, so look it up by name. Test use only.
struct CGWindowCapture {
    private typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
    private let capture: Capture?
    init() {
        capture = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage").map { unsafeBitCast($0, to: Capture.self) }
    }
    func image(of window: NSWindow) -> CGImage? {
        capture?(.null, 1 << 3, UInt32(window.windowNumber), 1 << 0)?.takeRetainedValue()
    }
}

do {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let controller = try Controller(udid: CommandLine.arguments[1])
    app.delegate = controller
    app.run()
} catch { print("failed: \(error)"); exit(1) }
