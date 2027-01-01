import AppKit
import HallkeeperCore
import SwiftUI
import XcodeBridge

/// Draws a simulator's picture, and offers Mac mouse and key events to `Hall`, which passes them on
/// only when the simulator is Raafay's.
final class ScreenView: NSView {
    private let id: String
    private let hall: Hall
    private let picture = CALayer()
    private var screen: ScreenConnection?
    private var isTouching = false
    private var lastTouch = CGPoint.zero
    private var keysDown: Set<UInt32> = []
    private var focusWatch: NSObjectProtocol?

    init(id: String, hall: Hall) {
        self.id = id; self.hall = hall
        super.init(frame: .zero)
        wantsLayer = true
        picture.contentsGravity = .resize
        picture.cornerCurve = .continuous
        picture.masksToBounds = true
        picture.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "transform": NSNull(), "cornerRadius": NSNull()]
        layer?.addSublayer(picture)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    func show(_ screen: ScreenConnection?, name: String) {
        setAccessibilityLabel("Live screen of \(name)")
        guard screen !== self.screen else { return }
        self.screen = screen
        isTouching = false; keysDown = []
        refreshPicture()
    }

    /// Called for every new frame.
    func refreshPicture() {
        guard let surface = screen?.surface else { picture.contents = nil; return }
        if (picture.contents as AnyObject?) === surface { HKContentsChanged(picture) } else { picture.contents = surface }
        needsLayout = true
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var turns: Int { screen?.quarterTurns ?? 0 }

    /// Where the upright picture goes, as large as fits.
    var pictureFrame: CGRect {
        guard let surface = screen?.surface, surface.width > 0, surface.height > 0 else { return bounds }
        var size = CGSize(width: surface.width, height: surface.height)
        if turns % 2 == 1 { size = CGSize(width: size.height, height: size.width) }
        let scale = min(bounds.width / size.width, bounds.height / size.height)
        size = CGSize(width: size.width * scale, height: size.height * scale)
        return CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2, width: size.width, height: size.height)
    }

    override func layout() {
        super.layout()
        let frame = pictureFrame
        picture.bounds = CGRect(origin: .zero, size: turns % 2 == 1 ? CGSize(width: frame.height, height: frame.width) : frame.size)
        picture.position = CGPoint(x: frame.midX, y: frame.midY)
        picture.setAffineTransform(CGAffineTransform(rotationAngle: CGFloat(turns) * .pi / 2))
        picture.cornerRadius = picture.bounds.width * (screen?.corner ?? 0)
    }

    // MARK: Touch

    /// From a place in this view to 0...1 across the simulator's own upright screen.
    func devicePoint(_ place: CGPoint) -> CGPoint {
        let frame = pictureFrame
        let x = min(max((place.x - frame.minX) / frame.width, 0), 1), y = min(max((place.y - frame.minY) / frame.height, 0), 1)
        switch turns {
        case 1: return CGPoint(x: y, y: 1 - x)
        case 2: return CGPoint(x: 1 - x, y: 1 - y)
        case 3: return CGPoint(x: 1 - y, y: x)
        default: return CGPoint(x: x, y: y)
        }
    }

    private func touch(_ phase: SimulatorInput.Phase, _ point: CGPoint) {
        lastTouch = point
        send(.touch(phase, x: point.x, y: point.y))
    }
    @discardableResult private func send(_ input: SimulatorInput) -> Bool {
        guard let screen else { return false }
        return hall.send(input, to: id, through: screen)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let place = convert(event.locationInWindow, from: nil)
        guard pictureFrame.contains(place) else { return }
        isTouching = true
        touch(.down, devicePoint(place))
    }
    override func mouseDragged(with event: NSEvent) {
        if isTouching { touch(.moved, devicePoint(convert(event.locationInWindow, from: nil))) }
    }
    override func mouseUp(with event: NSEvent) {
        if isTouching { isTouching = false; touch(.up, devicePoint(convert(event.locationInWindow, from: nil))) }
    }

    // MARK: Keys

    override func keyDown(with event: NSEvent) {
        // The simulator repeats held keys by itself.
        guard !event.isARepeat, let usage = keyUsages[event.keyCode] else { return }
        if send(.key(usage, down: true)) { keysDown.insert(usage) }
    }
    override func keyUp(with event: NSEvent) {
        if let usage = keyUsages[event.keyCode], keysDown.remove(usage) != nil { send(.key(usage, down: false)) }
    }
    override func flagsChanged(with event: NSEvent) {
        if event.keyCode == 57 { // Caps Lock reports one change for each press.
            send(.key(0x39, down: true)); send(.key(0x39, down: false)); return
        }
        guard let (usage, flag) = modifierUsages[event.keyCode] else { return }
        if keysDown.remove(usage) != nil { send(.key(usage, down: false)) }
        else if event.modifierFlags.contains(flag), send(.key(usage, down: true)) { keysDown.insert(usage) }
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, event.modifierFlags.contains(.command) else { return false }
        if event.charactersIgnoringModifiers == "w" { window?.performClose(nil); return true }
        // macOS doesn't report letting go of a key while Command is down, so send both now.
        guard let usage = keyUsages[event.keyCode], send(.key(usage, down: true)) else { return false }
        send(.key(usage, down: false))
        return true
    }

    /// Lets go of everything, so nothing stays pressed in the simulator.
    func letGo() {
        if isTouching { isTouching = false; touch(.up, lastTouch) }
        for usage in keysDown { send(.key(usage, down: false)) }
        keysDown = []
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let focusWatch { NotificationCenter.default.removeObserver(focusWatch) }
        focusWatch = window.map { window in
            NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.letGo() }
            }
        }
        window?.makeFirstResponder(self)
    }
    override func resignFirstResponder() -> Bool { letGo(); return super.resignFirstResponder() }
}

/// Mac key code to USB keyboard usage. These are places on the keyboard, so the simulator's own
/// keyboard setting decides which letter each one types.
let keyUsages: [UInt16: UInt32] = [
    0: 0x04, 11: 0x05, 8: 0x06, 2: 0x07, 14: 0x08, 3: 0x09, 5: 0x0A, 4: 0x0B, 34: 0x0C, 38: 0x0D, 40: 0x0E,
    37: 0x0F, 46: 0x10, 45: 0x11, 31: 0x12, 35: 0x13, 12: 0x14, 15: 0x15, 1: 0x16, 17: 0x17, 32: 0x18,
    9: 0x19, 13: 0x1A, 7: 0x1B, 16: 0x1C, 6: 0x1D,
    18: 0x1E, 19: 0x1F, 20: 0x20, 21: 0x21, 23: 0x22, 22: 0x23, 26: 0x24, 28: 0x25, 25: 0x26, 29: 0x27,
    36: 0x28, 53: 0x29, 51: 0x2A, 48: 0x2B, 49: 0x2C, 27: 0x2D, 24: 0x2E, 33: 0x2F, 30: 0x30, 42: 0x31,
    41: 0x33, 39: 0x34, 50: 0x35, 43: 0x36, 47: 0x37, 44: 0x38, 10: 0x64, 117: 0x4C, 115: 0x4A, 119: 0x4D, 116: 0x4B, 121: 0x4E,
    124: 0x4F, 123: 0x50, 125: 0x51, 126: 0x52,
    82: 0x62, 83: 0x59, 84: 0x5A, 85: 0x5B, 86: 0x5C, 87: 0x5D, 88: 0x5E, 89: 0x5F, 91: 0x60, 92: 0x61,
    65: 0x63, 67: 0x55, 69: 0x57, 75: 0x54, 76: 0x58, 78: 0x56,
]
let modifierUsages: [UInt16: (UInt32, NSEvent.ModifierFlags)] = [
    59: (0xE0, .control), 56: (0xE1, .shift), 58: (0xE2, .option), 55: (0xE3, .command),
    62: (0xE4, .control), 60: (0xE5, .shift), 61: (0xE6, .option), 54: (0xE7, .command),
]
