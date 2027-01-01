import CryptoKit
import Foundation
import HallkeeperCore
import Observation

/// An iPhone or iPad that may use the phone page.
public struct PairedDevice: Identifiable, Equatable, Codable, Sendable {
    public var id: String
    public var name: String
    /// Of its secret. The secret itself is only on the device.
    var hash: String
    public var lastSeen: Date
}

/// Which phones and iPads may come in, and the page they get. Off until Raafay turns it on.
@MainActor @Observable public final class Phones {
    private struct Saved: Codable { var isOn = false; var devices: [PairedDevice] = [] }
    public struct Code: Equatable {
        /// What the QR code says. The part after # never leaves the phone by itself, so it is in no address or log.
        public let link: String
        public let expires: Date
        let hash: String
    }

    static let codeLife: TimeInterval = 5 * 60, mostWrong = 10

    public private(set) var network = Tailscale.off
    /// Why the page can't be served, if Tailscale isn't the reason.
    public private(set) var problem: String?
    public private(set) var code: Code?
    private var saved = Saved()

    @ObservationIgnored let hall: Hall
    @ObservationIgnored let screenshotFolder: URL
    @ObservationIgnored private let file: URL
    @ObservationIgnored private let port: UInt16
    @ObservationIgnored private let look: () -> Tailscale
    @ObservationIgnored private var server: WebServer?
    @ObservationIgnored private var serving: Tailscale?
    @ObservationIgnored private var page: PhonePage?
    @ObservationIgnored private var staysAwake: NSObjectProtocol?
    /// Wrong codes and secrets, for each address they came from.
    @ObservationIgnored private var wrong: [String: [Date]] = [:]

    public init(hall: Hall, folder: URL, screenshotFolder: URL, port: UInt16 = 4255, look: @escaping () -> Tailscale = Tailscale.now) {
        self.hall = hall; self.screenshotFolder = screenshotFolder; self.port = port; self.look = look
        file = folder.appendingPathComponent("phones.json")
        if let data = try? Data(contentsOf: file) {
            do { saved = try JSONDecoder().decode(Saved.self, from: data) } catch {
                hall.notice = "The paired phones couldn’t be read, so they have to be paired again."
            }
        }
        refresh()
    }

    public var isOn: Bool { saved.isOn }
    public var devices: [PairedDevice] { saved.devices }
    /// The page's address, while it is there.
    public var address: String? {
        _ = network; _ = problem
        guard let server, case .on(let address, _) = network else { return nil }
        return "http://\(address):\(server.port)"
    }

    public func turn(on: Bool) {
        saved.isOn = on
        save()
        refresh()
    }

    /// Runs every second. Starts and stops the page as Tailscale comes and goes.
    public func refresh() {
        let found = look()
        if found != network { network = found }
        if let code, hall.clock.now >= code.expires { self.code = nil }
        let wanted: Tailscale? = if isOn, case .on = network { network } else { nil }
        if wanted != serving || (wanted != nil && server == nil) {
            server?.stop(); server = nil
            page?.close(); page = nil
            code = nil
            serving = wanted
            problem = nil
            if case .on(let address, let interface) = wanted { serve(address, interface) }
            // Otherwise macOS slows down an app without windows, and the page with it.
            if server != nil, staysAwake == nil {
                staysAwake = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Serving the phone page")
            } else if server == nil, let old = staysAwake { ProcessInfo.processInfo.endActivity(old); staysAwake = nil }
        }
        page?.sweep()
    }

    private func serve(_ address: String, _ interface: String) {
        do {
            let page = PhonePage(phones: self)
            server = try WebServer(address: address, interface: interface, port: port) { [weak page] request in
                await page?.answer(request) ?? WebServer.Answer(status: 503)
            }
            page.host = "\(address):\(server!.port)"
            self.page = page
        } catch {
            let isTaken = (error as? POSIXError)?.code == .EADDRINUSE
            problem = isTaken ? "Another app uses port \(port), so the phone page can’t open." : "The phone page couldn’t open. \(error.localizedDescription)"
        }
    }

    // MARK: Pairing

    /// Any older code stops working.
    public func newCode() {
        guard let address else { return }
        let secret = Self.secret(bytes: 16)
        code = Code(link: "\(address)/#\(secret)", expires: hall.clock.now.addingTimeInterval(Self.codeLife), hash: Self.hash(secret))
    }
    public func cancelCode() { code = nil }

    /// The new device's secret, or nil when the code is wrong, used or too old.
    func pair(with typed: String, kind: String, from: String) -> String? {
        guard !isBlocked(from), let code, hall.clock.now < code.expires, Self.hash(typed) == code.hash else { addWrong(from); return nil }
        self.code = nil
        let secret = Self.secret(bytes: 32), names = saved.devices.map(\.name)
        let name = (1...).lazy.map { $0 == 1 ? kind : "\(kind) \($0)" }.first { !names.contains($0) }!
        saved.devices.append(PairedDevice(id: UUID().uuidString, name: name, hash: Self.hash(secret), lastSeen: hall.clock.now))
        save()
        hall.note("paired", "You paired \(name).")
        return secret
    }

    public func remove(_ id: String) {
        guard let device = saved.devices.first(where: { $0.id == id }) else { return }
        saved.devices.removeAll { $0.id == id }
        save()
        page?.forget(id)
        hall.note("unpaired", "You removed \(device.name).")
    }

    /// The paired device with this secret. Wrong ones count towards being blocked.
    func device(with secret: String, from: String) -> PairedDevice? {
        let hash = Self.hash(secret)
        guard let index = saved.devices.firstIndex(where: { $0.hash == hash }) else { addWrong(from); return nil }
        let now = hall.clock.now
        if now.timeIntervalSince(saved.devices[index].lastSeen) >= 60 { saved.devices[index].lastSeen = now; save() }
        return saved.devices[index]
    }
    func isPaired(_ id: String) -> Bool { saved.devices.contains { $0.id == id } }

    func isBlocked(_ from: String) -> Bool {
        let now = hall.clock.now
        wrong = wrong.compactMapValues { times in let new = times.filter { now.timeIntervalSince($0) < Self.codeLife }; return new.isEmpty ? nil : new }
        return wrong[from, default: []].count >= Self.mostWrong
    }
    private func addWrong(_ from: String) { if !isBlocked(from) { wrong[from, default: []].append(hall.clock.now) } }

    static func hash(_ text: String) -> String { SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined() }
    private static func secret(bytes: Int) -> String {
        SymmetricKey(size: .init(bitCount: bytes * 8)).withUnsafeBytes { Data($0) }.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    private func save() {
        do {
            try JSONEncoder().encode(saved).write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        } catch { hall.notice = "Couldn’t save the paired phones. \(error.localizedDescription)" }
    }
}
