import AppKit
import XCTest
@testable import HallkeeperUI

/// The key in the menu bar, drawn into a picture and never on the screen.
final class MenuBarKeyTests: XCTestCase {
    private func pixels(_ image: NSImage, scale: Int) throws -> NSBitmapImageRep {
        let side = 18 * scale
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        bitmap.size = NSSize(width: 18, height: 18)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        image.draw(in: NSRect(x: 0, y: 0, width: 18, height: 18))
        return bitmap
    }

    func testItMatchesTheDrawing() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Resources/MenuBar.svg")
        let drawing = try XCTUnwrap(NSImage(contentsOf: file))
        XCTAssertTrue(MenuBarKey.image.isTemplate)
        for scale in [1, 2] {
            let (ours, wanted) = (try pixels(MenuBarKey.image, scale: scale), try pixels(drawing, scale: scale))
            var most = 0.0, ink = 0.0
            for x in 0..<18 * scale { for y in 0..<18 * scale {
                let (a, b) = (ours.colorAt(x: x, y: y)!.alphaComponent, wanted.colorAt(x: x, y: y)!.alphaComponent)
                most = max(most, abs(a - b)); ink += b
            } }
            XCTAssertGreaterThan(ink, 20, "the drawing isn't empty")
            XCTAssertLessThan(most, 0.1, "at \(scale)x")
            if let folder = ProcessInfo.processInfo.environment["HALLKEEPER_PICTURES"] {
                for (name, bitmap) in [("key", ours), ("drawing", wanted)] { try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent("menubar-\(name)-\(scale)x.png")) }
            }
        }
    }
}
