import WebKit
import XCTest

/// This Mac's own WebKit, which is Safari's. WebKit only works in an open window, so this one is fully see-through,
/// lies under everything and takes no clicks.
@MainActor final class Browser {
    let view: WKWebView
    private let window: NSWindow
    private let staysAwake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "A test that looks at a page")

    init(_ size: CGSize, dark: Bool = false) {
        let setup = WKWebViewConfiguration()
        setup.websiteDataStore = .nonPersistent()
        setup.preferences.inactiveSchedulingPolicy = .none
        // The page rests while it can't be seen, and macOS calls it hidden while the Mac's display sleeps. It also stops
        // the screen updates the page waits for. So nothing here proves what is on a screen: RealDelayTests does.
        setup.userContentController.addUserScript(WKUserScript(source: "Object.defineProperty(document, 'hidden', { get: () => window.isHiddenNow ?? false }); window.requestAnimationFrame = done => setTimeout(done, 16)", injectionTime: .atDocumentStart, forMainFrameOnly: true))
        // GitHub's Macs have no real graphics chip, and WebKit can't read back a canvas drawn with the one they pretend to have.
        if ProcessInfo.processInfo.environment["CI"] != nil, setup.preferences.responds(to: NSSelectorFromString("_setCanvasUsesAcceleratedDrawing:")) {
            setup.preferences.setValue(false, forKey: "canvasUsesAcceleratedDrawing")
        }
        view = WKWebView(frame: CGRect(origin: .zero, size: size), configuration: setup)
        view.customUserAgent = size.width < 700 ? "Mozilla/5.0 (iPhone; CPU iPhone OS 27_2 like Mac OS X)" : "Mozilla/5.0 (iPad)"
        // WebKit slows a page down for seconds once another window covers it.
        if view.responds(to: NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")) { view.setValue(false, forKey: "windowOcclusionDetectionEnabled") }
        NSApplication.shared.setActivationPolicy(.accessory)
        window = NSWindow(contentRect: CGRect(origin: CGPoint(x: 20, y: 60), size: size), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.ignoresMouseEvents = true; window.alphaValue = 0
        window.level = NSWindow.Level(Int(CGWindowLevelForKey(.desktopWindow)) - 1); window.collectionBehavior = [.transient, .ignoresCycle]
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = view
        window.orderFrontRegardless()
    }
    func close() { window.close(); ProcessInfo.processInfo.endActivity(staysAwake) }
    func open(_ address: String) { view.load(URLRequest(url: URL(string: address)!)) }
    private func pause(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }

    @discardableResult func run(_ script: String) async -> Any? { try? await view.evaluateJavaScript(script) }
    func words() async -> String { (await run("document.body.innerText") as? String ?? "").replacingOccurrences(of: "\u{A0}", with: " ") }
    func sees(_ text: String, seconds: Double = 8, line: UInt = #line) async {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end { if await words().contains(text) { return }; await pause(0.05) }
        let now = await words()
        XCTFail("Never saw “\(text)”. There is: \(now)", line: line)
    }
    /// Presses a button by the name VoiceOver reads.
    func press(_ name: String, line: UInt = #line) async {
        let found = await run("""
        (() => { const b = [...document.querySelectorAll('button')].find(b => b.checkVisibility() && !b.disabled && (b.ariaLabel || b.innerText).trim().startsWith(\(quoted(name))));
          if (b) b.click(); return !!b })()
        """) as? Bool
        XCTAssertEqual(found, true, "No button \(name)", line: line)
        await pause(0.1)
    }
    func quoted(_ text: String) -> String { String(decoding: try! JSONEncoder().encode(text), as: UTF8.self) }
    func finger(_ kind: String, _ x: Double, _ y: Double) async {
        await run("(() => { const c = document.getElementById('screen'), b = c.getBoundingClientRect(); c.dispatchEvent(new PointerEvent('pointer\(kind)', { pointerId: 7, bubbles: true, clientX: b.left + b.width * \(x), clientY: b.top + b.height * \(y) })) })()")
    }
    func picture(_ name: String) async {
        guard let folder = ProcessInfo.processInfo.environment["HALLKEEPER_PICTURES"], let image = try? await view.takeSnapshot(configuration: nil),
              let data = image.tiffRepresentation.flatMap(NSBitmapImageRep.init)?.representation(using: .png, properties: [:]) else { return }
        try? data.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(name).png"))
    }
}
