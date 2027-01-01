import AppKit

struct TrialError: Error, CustomStringConvertible {
    let description: String
    init(_ text: String) { description = text }
}

/// One running simulator: its live surface, and a way to send it input.
final class Simulator {
    let device: HKDevice
    private let screen: HKScreen
    private let input: HKInputClient
    private let touchMessage: HKTouchMessage
    private let buttonMessage: HKButtonMessage
    private let keyMessage: HKKeyMessage
    private let callbackID = NSUUID()

    private(set) var surface: IOSurface?
    private(set) var orientation: UInt32 = 1
    var onSurface: ((IOSurface) -> Void)?
    var onFrame: (() -> Void)?
    var onOrientation: ((UInt32) -> Void)?

    // With Xcode 27.2 and an iOS 27.2 iPhone, Home only works on the main screen target.
    // 0x33, the hardware target used with older versions, is silently ignored.
    private static let mainScreen: UInt32 = 0x32

    init(udid: String) throws {
        let developer = ProcessInfo.processInfo.environment["DEVELOPER_DIR"]
            ?? "/Applications/Xcode.app/Contents/Developer"
        let shared = (developer as NSString).deletingLastPathComponent + "/SharedFrameworks"
        guard dlopen("/Library/Developer/PrivateFrameworks/CoreSimulator.framework/CoreSimulator", RTLD_NOW) != nil,
              let kit = dlopen(shared + "/SimulatorKit.framework/SimulatorKit", RTLD_NOW)
        else { throw TrialError("can't load Xcode's simulator frameworks: \(String(cString: dlerror()))") }

        func symbol<T>(_ name: String, as type: T.Type) throws -> T {
            guard let pointer = dlsym(kit, name) else { throw TrialError("SimulatorKit has no \(name)") }
            return unsafeBitCast(pointer, to: type)
        }
        touchMessage = try symbol("IndigoHIDMessageForMouseNSEvent", as: HKTouchMessage.self)
        buttonMessage = try symbol("IndigoHIDMessageForButton", as: HKButtonMessage.self)
        keyMessage = try symbol("IndigoHIDMessageForKeyboardArbitrary", as: HKKeyMessage.self)

        var error: NSError?
        guard let devices = HKDevices(developer, &error)
        else { throw TrialError("can't list simulators: \(error?.localizedDescription ?? "unknown")") }
        guard let device = devices.first(where: { $0.udid.uuidString == udid.uppercased() })
        else { throw TrialError("no simulator with that identifier") }
        guard device.state == 3 else { throw TrialError("\(device.name) isn't running") }
        self.device = device

        screen = try Simulator.mainScreen(of: device)
        guard let client = HKMakeInputClient(device, &error)
        else { throw TrialError("no input connection: \(error?.localizedDescription ?? "unknown")") }
        input = client
    }

    private static func mainScreen(of device: HKDevice) throws -> HKScreen {
        let ports = unsafeBitCast(device.io as AnyObject, to: HKDeviceIO.self).ioPorts()
        for port in ports {
            let descriptor = unsafeBitCast(port as AnyObject, to: HKPort.self).descriptor() as AnyObject
            guard descriptor.responds(to: #selector(HKScreenAdapter.enumerateScreens(withCompletionQueue:completionHandler:)))
            else { continue }
            let done = DispatchSemaphore(value: 0)
            var found: [AnyObject] = []
            unsafeBitCast(descriptor, to: HKScreenAdapter.self)
                .enumerateScreens(withCompletionQueue: .global()) { screens, _ in
                    found = (screens ?? []).map { $0 as AnyObject }
                    done.signal()
                }
            _ = done.wait(timeout: .now() + 5)
            let screens = found.map { unsafeBitCast($0, to: HKScreen.self) }
            if let main = screens.min(by: { $0.screenProperties().screenID() < $1.screenProperties().screenID() }) {
                return main
            }
        }
        throw TrialError("found no screen on \(device.name)")
    }

    func start() {
        screen.registerCallbacks(
            with: callbackID as UUID, callbackQueue: .main,
            frameCallback: { [weak self] in self?.onFrame?() },
            surfacesChangedCallback: { [weak self] plain, masked in
                guard let self, let surface = plain ?? masked else { return }
                self.surface = surface
                self.onSurface?(surface)
            },
            propertiesChangedCallback: { [weak self] properties in
                guard let self, let properties else { return }
                self.orientation = properties.uiOrientation()
                self.onOrientation?(self.orientation)
            })
        orientation = screen.screenProperties().uiOrientation()
        onOrientation?(orientation)
    }

    func stop() { screen.unregisterScreenCallbacks(with: callbackID as UUID) }

    private func send(_ message: UnsafeMutableRawPointer?) {
        guard let message else { return } // SimulatorKit drops moves that come too close together
        input.send(withMessage: message, freeWhenDone: true, completionQueue: nil, completion: nil)
    }

    enum TouchPhase: UInt64 { case down = 1, up = 2, moved = 6 } // NSEvent.EventType values

    /// `point` runs 0...1 across the simulator's own (portrait) screen.
    func touch(_ phase: TouchPhase, at point: CGPoint) {
        var point = point
        send(touchMessage(&point, nil, Simulator.mainScreen, phase.rawValue, CGSize(width: 1, height: 1), 0))
    }

    func key(_ usage: UInt32, down: Bool) {
        guard let message = keyMessage(usage, down ? 1 : 2) else { return }
        // SimulatorKit addresses keys to target 100, which iOS 27.2 silently ignores.
        // The target sits 0x38 bytes into the message; the main screen accepts keys.
        message.storeBytes(of: Simulator.mainScreen, toByteOffset: 0x38, as: UInt32.self)
        send(message)
    }

    func home() {
        send(buttonMessage(0, 1, Simulator.mainScreen))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [self] in
            send(buttonMessage(0, 2, Simulator.mainScreen))
        }
    }

    /// 1 portrait, 2 upside down, 3 and 4 landscape: a UIDeviceOrientation,
    /// sent as a "device orientation changed" event to the simulator's home screen process.
    func rotate(to orientation: UInt32) throws {
        var error: NSError?
        let port = device.lookup("PurpleWorkspacePort", error: &error)
        guard port != 0 else { throw TrialError("no orientation port: \(error?.localizedDescription ?? "unknown")") }
        let size = 112
        let message = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 8)
        defer { message.deallocate() }
        message.initializeMemory(as: UInt8.self, repeating: 0, count: size)
        let header = message.assumingMemoryBound(to: mach_msg_header_t.self)
        header.pointee.msgh_bits = 19 // MACH_MSG_TYPE_COPY_SEND
        header.pointee.msgh_size = mach_msg_size_t(size)
        header.pointee.msgh_remote_port = port
        header.pointee.msgh_id = 0x7B
        message.storeBytes(of: 50 | 0x20000, toByteOffset: 0x18, as: UInt32.self) // event type, sent by the host
        message.storeBytes(of: 4, toByteOffset: 0x48, as: UInt32.self)            // size of what follows
        message.storeBytes(of: orientation, toByteOffset: 0x4C, as: UInt32.self)
        let result = mach_msg_send(header)
        guard result == KERN_SUCCESS else { throw TrialError("orientation message failed: \(result)") }
    }
}
