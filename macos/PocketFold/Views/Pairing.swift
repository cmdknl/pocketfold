import CoreImage.CIFilterBuiltins
import SwiftUI

/// The pairing link as a QR code, drawn by macOS. Dark on light with a quiet zone, which every
/// scanner reads.
struct PairingCode: View {
    @Environment(\.palette) private var p
    let link: String
    var side: CGFloat = 200

    var body: some View {
        Group {
            if let image = Self.image(link) {
                Image(decorative: image, scale: 1).interpolation(.none).resizable()
            }
        }
        .frame(width: side, height: side)
        .padding(10)
        .doubleBorder()
        .accessibilityElement()
        .accessibilityLabel("The pairing code")
    }

    /// One pixel per module, in the theme's two colours.
    static func image(_ link: String) -> CGImage? {
        let code = CIFilter.qrCodeGenerator()
        code.message = Data(link.utf8)
        code.correctionLevel = "M"
        let colors = CIFilter.falseColor()
        colors.inputImage = code.outputImage
        colors.color0 = CIColor(red: 0x14 / 255, green: 0x15 / 255, blue: 0x17 / 255)
        colors.color1 = CIColor(red: 0xE4 / 255, green: 0xE2 / 255, blue: 0xD8 / 255)
        guard let image = colors.outputImage else { return nil }
        // The generator leaves one light module around the code; scanners want more.
        let wide = image.extent.insetBy(dx: -2, dy: -2)
        let ground = CIImage(color: colors.color1).cropped(to: wide)
        return CIContext().createCGImage(image.composited(over: ground), from: wide)
    }
}

/// Whether a phone that scans now gets through: the server and the host, or what's in the way in
/// the backend's words.
struct PairingState: View {
    @Environment(\.palette) private var p
    let pairing: PairAnswer?
    let error: BackendError?

    var body: some View {
        let problems = error.map { [$0.message] } ?? pairing?.warnings?.compactMap(\.message) ?? []
        if error != nil || pairing != nil {
            VStack(alignment: .leading, spacing: 6) {
                if problems.isEmpty {
                    Text("✓ The server is running").font(.dot(15))
                    if let host = pairing?.host {
                        Text(host).font(.mono(13)).foregroundStyle(p.muted).textSelection(.enabled)
                    }
                } else {
                    ForEach(problems, id: \.self) { problem in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("!")
                            Text(problem).wrapping().textSelection(.enabled)
                        }
                        .font(.dot(14))
                    }
                }
            }
            .box()
        }
    }
}

/// The menu's "Pairing code…" window: the code and the host.
struct PairingView: View {
    @Environment(\.palette) private var p
    let backend: Backend
    @State private var pairing: PairAnswer?
    @State private var error: BackendError?

    var body: some View {
        VStack(spacing: 16) {
            if error == nil, let link = pairing?.link { PairingCode(link: link, side: 240) }
            PairingState(pairing: pairing, error: error)
        }
        .padding(24)
        .frame(width: 360)
        .frame(minHeight: 120)
        .foregroundStyle(p.fg)
        .background(p.bg)
        .task {
            while !Task.isCancelled {
                do throws(BackendError) { (pairing, error) = (try await backend.pair(), nil) } catch { self.error = error }
                try? await Task.sleep(for: SetupModel.checkEvery)
            }
        }
    }
}
