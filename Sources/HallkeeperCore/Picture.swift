import CoreImage
import Foundation
import IOSurface
import UniformTypeIdentifiers

/// From a place on the upright picture to the same place on the simulator's own screen. Both run 0...1.
public func devicePoint(x: Double, y: Double, quarterTurns: Int) -> (x: Double, y: Double) {
    let x = min(max(x, 0), 1), y = min(max(y, 0), 1)
    switch quarterTurns {
    case 1: return (y, 1 - x)
    case 2: return (1 - x, 1 - y)
    case 3: return (1 - y, x)
    default: return (x, y)
    }
}

private let context = CIContext()

/// One moment of a simulator's screen, turned upright.
public struct Picture: @unchecked Sendable {
    private let image: CIImage

    @MainActor public init?(_ screen: ScreenConnection) {
        guard let surface = screen.surface else { return nil }
        let upright: [CGImagePropertyOrientation] = [.up, .right, .down, .left]
        // The picture doesn't say which colors it uses, and a guess makes them slightly wrong.
        image = CIImage(ioSurface: unsafeBitCast(surface, to: IOSurfaceRef.self), options: [.colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!])
            .oriented(upright[screen.quarterTurns])
    }

    private func scaled(_ scale: CGFloat) -> CIImage {
        guard scale < 1 else { return image }
        // Whole pixels, and the edge continued past itself. Otherwise the last row comes out half empty, as a dark line.
        let size = CGSize(width: max(1, (image.extent.width * scale).rounded()), height: max(1, (image.extent.height * scale).rounded()))
        return image.clampedToExtent().transformed(by: CGAffineTransform(scaleX: size.width / image.extent.width, y: size.height / image.extent.height))
            .cropped(to: CGRect(origin: .zero, size: size))
    }
    public func image(maxHeight: CGFloat = .infinity) -> CGImage? {
        let small = scaled(maxHeight / image.extent.height)
        return context.createCGImage(small, from: small.extent)
    }
    public func jpeg(maxWidth: CGFloat, quality: Double = 0.7) -> Data? {
        context.jpegRepresentation(of: scaled(maxWidth / image.extent.width), colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                                   options: [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): quality])
    }
}

extension Hall {
    /// Saves a screenshot of one of Raafay's simulators on this Mac.
    public func saveScreenshot(of id: String, from screen: ScreenConnection, in folder: URL) throws {
        guard canControl(id), let image = Picture(screen)?.image() else { throw HallError("There is no picture to save yet.") }
        let time = clock.now.formatted(.verbatim("\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) at \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)).\(minute: .twoDigits).\(second: .twoDigits)", timeZone: .current, calendar: Calendar(identifier: .gregorian)))
        let base = "\(name(of: id)) \(time)".replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        var file = folder.appendingPathComponent("\(base).png"), copy = 2
        while FileManager.default.fileExists(atPath: file.path) {
            file = folder.appendingPathComponent("\(base) (\(copy)).png"); copy += 1
        }
        guard let target = CGImageDestinationCreateWithURL(file as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw HallError("Couldn’t save the screenshot to the Desktop.")
        }
        CGImageDestinationAddImage(target, image, nil)
        guard CGImageDestinationFinalize(target) else { throw HallError("Couldn’t save the screenshot to the Desktop.") }
    }
}
