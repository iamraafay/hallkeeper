import AppKit
import XCTest
@testable import HallkeeperCore
@testable import HallkeeperUI

/// Finds and presses things the way VoiceOver does, so a button without a label fails its test.
/// SwiftUI's elements answer the accessibility questions without declaring that they do, so ask by name.
@MainActor struct Element {
    let object: NSObject
    private func ask(_ key: String) -> Any? { object.responds(to: NSSelectorFromString(key)) ? object.value(forKey: key) : nil }
    var children: [Element] { (ask("accessibilityChildren") as? [NSObject] ?? []).map(Element.init) }
    var role: String { ask("accessibilityRole") as? String ?? "" }
    var isEnabled: Bool { object.responds(to: NSSelectorFromString("isAccessibilityEnabled")) ? object.value(forKey: "isAccessibilityEnabled") as? Bool ?? true : true }
    var label: String {
        ["accessibilityLabel", "accessibilityTitle", "accessibilityValue"].lazy
            .compactMap { ask($0) as? String ?? (ask($0) as? NSAttributedString)?.string }.first { !$0.isEmpty }
            // A switch is named by the text beside it.
            ?? (ask("accessibilityTitleUIElement") as? NSObject).map { Element(object: $0).label } ?? ""
    }
    func press() { object.perform(NSSelectorFromString("accessibilityPerformPress")) }
}

@MainActor enum Reader {
    /// SwiftUI only builds its elements once an assistive app asks for them.
    static func turnOn() { NSApp.accessibilitySetValue(true, forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")) }
    static func all(in window: NSWindow?) -> [Element] {
        func below(_ element: Element) -> [Element] { [element] + element.children.flatMap(below) }
        return (window?.contentView).map { below(Element(object: $0)) } ?? []
    }
    static func words(in window: NSWindow?) -> [String] { all(in: window).map(\.label).filter { !$0.isEmpty } }
    static func button(_ name: String, in window: NSWindow?) -> Element? {
        all(in: window).first { ["AXButton", "AXMenuButton", "AXPopUpButton", "AXRadioButton"].contains($0.role) && $0.label == name }
    }
}

extension XCTestCase {
    /// Lets the run loop draw and answer.
    @MainActor func settle(_ seconds: Double = 0.25) async { try? await Task.sleep(for: .seconds(seconds)) }

    @MainActor func press(_ name: String, in window: NSWindow?, file: StaticString = #filePath, line: UInt = #line) async {
        guard var button = Reader.button(name, in: window) else {
            return XCTFail("No button called \(name). There is: \(Reader.words(in: window))", file: file, line: line)
        }
        // SwiftUI draws a change a moment after it happened, and later on a slow Mac.
        let end = Date().addingTimeInterval(2)
        while !button.isEnabled && Date() < end { await settle(0.05); button = Reader.button(name, in: window) ?? button }
        XCTAssertTrue(button.isEnabled, "\(name) is off", file: file, line: line)
        button.press()
        await settle()
    }

    /// One of our own windows, and nothing else on the screen.
    @MainActor func capture(_ window: NSWindow?) -> CGImage? {
        if let window, !window.isVisible, let view = window.contentView, let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: image)
            return image.cgImage
        }
        typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let window, let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return nil }
        return unsafeBitCast(symbol, to: Capture.self)(.null, 8, UInt32(window.windowNumber), 1)?.takeRetainedValue()
    }
    /// Saves a picture of one of our own windows when HALLKEEPER_PICTURES names a folder.
    @MainActor func picture(_ window: NSWindow?, _ name: String) {
        guard let folder = ProcessInfo.processInfo.environment["HALLKEEPER_PICTURES"], let image = capture(window) else { return }
        try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?
            .write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(name).png"))
    }

    @MainActor func mouse(_ type: NSEvent.EventType, at place: CGPoint, in view: NSView) {
        let event = NSEvent.mouseEvent(with: type, location: view.convert(place, to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: view.window!.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        // macOS brings no mouse events to a window that isn't shown, so find the view under it the same way.
        guard let window = view.window, !window.isVisible, let content = window.contentView else { view.window!.sendEvent(event); return }
        let found = content.hitTest(content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow)
        // A drag and its end go to where it began, as on the screen.
        if type == .leftMouseDown { Self.pressed = found; window.makeFirstResponder(found) }
        switch type {
        case .leftMouseDown: found?.mouseDown(with: event)
        case .leftMouseDragged: Self.pressed?.mouseDragged(with: event)
        default: Self.pressed?.mouseUp(with: event)
        }
    }
    @MainActor private static weak var pressed: NSView?
    @MainActor func key(_ type: NSEvent.EventType, _ code: UInt16, _ characters: String = "", _ flags: NSEvent.ModifierFlags = [], in view: NSView) {
        let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                     windowNumber: view.window!.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
        view.window!.sendEvent(event)
    }
}
