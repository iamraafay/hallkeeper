import AppKit

/// The app icon's key, with an iPhone as its handle, in one colour for the menu bar. Resources/MenuBar.svg is the same drawing.
enum MenuBarKey {
    static let image: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            let place = NSAffineTransform()
            place.translateX(by: 9, yBy: 9)
            place.rotate(byDegrees: 40)
            place.scale(by: 0.97)
            place.concat()
            NSColor.black.setFill()
            let phone = rounded(-4.1, -8.9, 8.2, 10.3, 2)
            phone.append(rounded(-2.7, -7.5, 5.4, 7.5, 0.8))
            phone.windingRule = .evenOdd
            phone.fill()
            // The speaker, the key's stem and its two teeth.
            for part in [rounded(-1.35, -7.6, 2.7, 1.25, 0.6), rounded(-0.85, 1, 1.7, 8.4, 0.85), rounded(0, 4.4, 3.3, 1.5, 0.4), rounded(0, 7, 2.7, 1.5, 0.4)] { part.fill() }
            return true
        }
        // macOS colours it for a light or dark menu bar.
        image.isTemplate = true
        return image
    }()

    private static func rounded(_ x: Double, _ y: Double, _ width: Double, _ height: Double, _ corner: Double) -> NSBezierPath {
        NSBezierPath(roundedRect: NSRect(x: x, y: y, width: width, height: height), xRadius: corner, yRadius: corner)
    }
}
