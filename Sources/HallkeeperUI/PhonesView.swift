import CoreImage.CIFilterBuiltins
import HallkeeperCore
import HallkeeperPhone
import SwiftUI

/// Settings for the phone page: whether it is there, the code to scan, and who is paired.
struct PhonesView: View {
    let phones: Phones
    let clock: HallClock

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Heading("Phones and iPads")
            Toggle(isOn: Binding { phones.isOn } set: { phones.turn(on: $0) }) {
                Text("Let paired devices see and control simulators").frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch)
            switch phones.network {
            case .missing: words("Tailscale isn’t installed on this Mac. The phone page works only through Tailscale, at home too.")
            case .off: words("Tailscale is off, so the phone page isn’t there. Open Tailscale on this Mac and connect.")
            case .on: if phones.isOn { connected }
            }
            ForEach(phones.devices) { device in
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(device.name)
                        Text("Last seen \(device.lastSeen.formatted(date: .abbreviated, time: .shortened))").font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
                    Button("Remove") { phones.remove(device.id) }.accessibilityLabel("Remove \(device.name)")
                }
            }
        }
    }

    @ViewBuilder private var connected: some View {
        if let problem = phones.problem {
            words(problem)
        } else {
            HStack {
                words(phones.address.map { "On through Tailscale, at \($0)" } ?? "")
                Button("Pair a Device") { phones.newCode() }
            }
        }
    }

    private func words(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
    }
}

/// The code to scan, as large as the panel has room for.
struct PairingView: View {
    let code: Phones.Code
    let cancel: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Text("Pair a Device").font(.headline).accessibilityAddTraits(.isHeader)
            if let picture = Self.picture(of: code.link) {
                Image(decorative: picture, scale: 1).interpolation(.none).resizable().aspectRatio(1, contentMode: .fit)
                    .padding(12).background(.white, in: RoundedRectangle(cornerRadius: 10)).frame(maxWidth: 260, maxHeight: 260)
                    .accessibilityElement().accessibilityLabel("Code to scan")
            }
            Text("Scan this with your iPhone or iPad’s Camera, with Tailscale on there too. It works once, until \(code.expires.formatted(date: .omitted, time: .shortened)).")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            Button("Cancel", action: cancel).accessibilityLabel("Cancel the code")
        }
        .padding(16).frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { Rectangle().fill(.windowBackground) }
    }
    private static func picture(of text: String) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        return filter.outputImage.flatMap { CIContext().createCGImage($0, from: $0.extent) }
    }
}
