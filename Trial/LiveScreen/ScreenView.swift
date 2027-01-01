import AppKit

/// Draws the simulator's surface and turns Mac mouse and key events into simulator input.
final class ScreenView: NSView {
    let simulator: Simulator
    private let picture = CALayer()
    private(set) var framesShown = 0

    init(simulator: Simulator) {
        self.simulator = simulator
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        picture.contentsGravity = .resize
        picture.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "transform": NSNull()]
        layer?.addSublayer(picture)
        simulator.onSurface = { [weak self] surface in
            self?.picture.contents = surface
            self?.needsLayout = true
        }
        simulator.onFrame = { [weak self] in
            self?.picture.setContentsChanged()
            self?.framesShown += 1
        }
        simulator.onOrientation = { [weak self] _ in self?.fitWindow() }
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Clockwise quarter turns that make the simulator's picture upright.
    /// The surface always stays portrait, so the window does the turning.
    var quarterTurns: Int {
        switch simulator.orientation { case 2: 2; case 3: 1; case 4: 3; default: 0 }
    }

    private func fitWindow() {
        guard let window, let surface = simulator.surface else { needsLayout = true; return }
        let scale = 760 / CGFloat(surface.height)
        var size = CGSize(width: CGFloat(surface.width) * scale, height: CGFloat(surface.height) * scale)
        if quarterTurns % 2 == 1 { size = CGSize(width: size.height, height: size.width) }
        window.setContentSize(size)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let sideways = quarterTurns % 2 == 1
        picture.bounds = CGRect(origin: .zero, size: sideways
            ? CGSize(width: bounds.height, height: bounds.width) : bounds.size)
        picture.position = CGPoint(x: bounds.midX, y: bounds.midY)
        picture.setAffineTransform(CGAffineTransform(rotationAngle: CGFloat(quarterTurns) * .pi / 2))
    }

    private func devicePoint(_ event: NSEvent) -> CGPoint {
        let place = convert(event.locationInWindow, from: nil)
        let x = min(max(place.x / bounds.width, 0), 1), y = min(max(place.y / bounds.height, 0), 1)
        switch quarterTurns {
        case 1: return CGPoint(x: y, y: 1 - x)
        case 2: return CGPoint(x: 1 - x, y: 1 - y)
        case 3: return CGPoint(x: 1 - y, y: x)
        default: return CGPoint(x: x, y: y)
        }
    }
    override func mouseDown(with event: NSEvent) { simulator.touch(.down, at: devicePoint(event)) }
    override func mouseDragged(with event: NSEvent) { simulator.touch(.moved, at: devicePoint(event)) }
    override func mouseUp(with event: NSEvent) { simulator.touch(.up, at: devicePoint(event)) }

    override func keyDown(with event: NSEvent) { key(event, down: true) }
    override func keyUp(with event: NSEvent) { key(event, down: false) }
    private func key(_ event: NSEvent, down: Bool) {
        guard let usage = keyUsages[event.keyCode] else { return }
        let shift = event.modifierFlags.contains(.shift)
        if shift && down { simulator.key(0xE1, down: true) }
        simulator.key(usage, down: down)
        if shift && !down { simulator.key(0xE1, down: false) }
    }
}

/// Mac key code to USB HID keyboard usage (US layout).
let keyUsages: [UInt16: UInt32] = [
    0: 0x04, 11: 0x05, 8: 0x06, 2: 0x07, 14: 0x08, 3: 0x09, 5: 0x0A, 4: 0x0B, 34: 0x0C, 38: 0x0D, 40: 0x0E,
    37: 0x0F, 46: 0x10, 45: 0x11, 31: 0x12, 35: 0x13, 12: 0x14, 15: 0x15, 1: 0x16, 17: 0x17, 32: 0x18,
    9: 0x19, 13: 0x1A, 7: 0x1B, 16: 0x1C, 6: 0x1D,
    18: 0x1E, 19: 0x1F, 20: 0x20, 21: 0x21, 23: 0x22, 22: 0x23, 26: 0x24, 28: 0x25, 25: 0x26, 29: 0x27,
    36: 0x28, 53: 0x29, 51: 0x2A, 48: 0x2B, 49: 0x2C, 27: 0x2D, 24: 0x2E, 33: 0x2F, 30: 0x30, 42: 0x31,
    41: 0x33, 39: 0x34, 50: 0x35, 43: 0x36, 47: 0x37, 44: 0x38, 124: 0x4F, 123: 0x50, 125: 0x51, 126: 0x52,
]
