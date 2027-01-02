import Vision
import XCTest
@testable import HallkeeperCore
@testable import HallkeeperPhone

/// A real simulator used the way a person uses a phone: read the words on its glass, and touch it.
@MainActor final class Glass {
    let screen: ScreenConnection
    init(_ screen: ScreenConnection) { self.screen = screen }
    private func settle(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }

    /// The words, and where their middle is on the upright picture. Read away from the main thread, where the page's
    /// server works. Otherwise the page would call the Mac lost.
    func read() async -> [(String, CGPoint)] {
        await Task.detached { [picture = Picture(screen)] in
            guard let image = picture?.image() else { return [] }
            let request = VNRecognizeTextRequest()
            request.recognitionLanguages = ["en-US"]
            do { try VNImageRequestHandler(cgImage: image).perform([request]) } catch { print("Reading the glass failed: \(error)") }
            return (request.results ?? []).map { ($0.topCandidates(1).first?.string ?? "", CGPoint(x: $0.boundingBox.midX, y: 1 - $0.boundingBox.midY)) }
        }.value
    }
    func find(_ words: String) async -> CGPoint? { await read().first { $0.0.contains(words) }?.1 }

    func send(_ input: SimulatorInput) { screen.send(input) { _ in } }
    private func finger(_ phase: SimulatorInput.Phase, _ point: CGPoint) {
        let place = devicePoint(x: point.x, y: point.y, quarterTurns: screen.quarterTurns)
        send(.touch(phase, x: place.x, y: place.y))
    }
    func touch(_ points: [CGPoint]) async {
        finger(.down, points[0])
        for point in points.dropFirst() { await settle(0.016); finger(.moved, point) }
        await settle(0.06)
        finger(.up, points.last!)
    }
    func tap(_ words: String, wait: Double = 1.5, line: UInt = #line) async {
        for _ in 1...20 { if await find(words) != nil { break }; await settle(0.5) }
        guard let place = await find(words) else { return XCTFail("No “\(words)” on the glass. There is: \(await read().map(\.0))", line: line) }
        await touch([place]); await settle(wait)
    }
    func type(_ text: String) async {
        for press in text.compactMap(Keys.presses) {
            if press.shift { send(.key(0xE1, down: true)) }
            send(.key(press.usage, down: true)); await settle(0.012); send(.key(press.usage, down: false))
            if press.shift { send(.key(0xE1, down: false)) }
            await settle(0.012)
        }
    }
    func sees(_ words: String, seconds: Double = 10, line: UInt = #line) async {
        let began = Date()
        while await find(words) == nil {
            guard Date().timeIntervalSince(began) < seconds else { return XCTFail("No “\(words)” on the glass. There is: \(await read().map(\.0))", line: line) }
            await settle(0.2)
        }
        print("“\(words)” on the glass after \(String(format: "%.1f", Date().timeIntervalSince(began))) s")
    }
    func picture(_ name: String) {
        guard let folder = ProcessInfo.processInfo.environment["HALLKEEPER_PICTURES"], let image = Picture(screen)?.image() else { return }
        try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(name).png"))
    }
}
