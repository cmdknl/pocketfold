import AVFoundation
import SwiftUI
import VisionKit

/// SCAN QR CODE on the guide's step 4: reads the code `pocketfold setup` or `pair` shows and
/// hands it to the same confirmation as a link from the Camera app. Only where the device can
/// scan (`DataScannerViewController.isSupported`); the Camera app opens the link everywhere else.
struct ScanButton: View {
    @Environment(AppModel.self) private var app
    @Environment(\.palette) private var p
    @State private var scanning = false
    @State private var denied = false

    var body: some View {
        if DataScannerViewController.isSupported {
            VStack(alignment: .leading, spacing: 6) {
                Button(action: start) {
                    PrimaryLabel(text: "SCAN QR CODE ▶\u{FE0E}")
                }
                .buttonStyle(PressStyle())
                .accessibilityHint("Reads the pairing code your computer shows")
                if denied {
                    Text("Pocket can't use the camera. Allow it in Settings ▸ Pocket, or point the Camera app at the code.")
                        .font(.dot(13)).foregroundStyle(p.muted)
                }
            }
            .fullScreenCover(isPresented: $scanning) {
                ScannerScreen { url in
                    scanning = false
                    app.openPairingLink(url)
                } cancel: {
                    scanning = false
                }
            }
        }
    }

    private func start() {
        Task {
            let granted = await AVCaptureDevice.requestAccess(for: .video)
            denied = !granted
            scanning = granted && DataScannerViewController.isAvailable
        }
    }
}

/// The camera, full screen, with a line on what to point it at and CANCEL.
private struct ScannerScreen: View {
    @Environment(\.palette) private var p
    let found: (URL) -> Void
    let cancel: () -> Void
    @State private var other = false

    var body: some View {
        ZStack(alignment: .top) {
            QRScanner { payload in
                guard let url = URL(string: payload), url.scheme?.lowercased() == PairingLink.scheme else {
                    other = true
                    return false
                }
                found(url)
                return true
            }
            .ignoresSafeArea()
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("SCAN QR CODE").font(.dot(17))
                    Spacer()
                    Button("CANCEL", action: cancel)
                        .font(.dot(15))
                        .frame(minWidth: 64, minHeight: 44)
                        .buttonStyle(PressStyle())
                }
                Text(other ? "That code isn't a Pocket pairing code." : "Point it at the pairing code on your computer.")
                    .font(.dot(13)).foregroundStyle(p.muted)
            }
            .foregroundStyle(p.fg)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(p.bg)
        }
        .background(Color.black)
    }
}

/// VisionKit's data scanner, QR codes only. `handle` returns true when it took the code; the
/// scanner then stops reporting.
private struct QRScanner: UIViewControllerRepresentable {
    let handle: (String) -> Bool

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])],
            qualityLevel: .balanced,
            recognizesMultipleItems: false,
            isHighFrameRateTrackingEnabled: false,
            isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {
        context.coordinator.handle = handle
        if !scanner.isScanning { try? scanner.startScanning() }
    }

    static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) {
        scanner.stopScanning()
    }

    func makeCoordinator() -> Coordinator { Coordinator(handle: handle) }

    @MainActor
    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var handle: (String) -> Bool
        private var done = false

        init(handle: @escaping (String) -> Bool) { self.handle = handle }

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem],
                         allItems: [RecognizedItem]) {
            guard !done else { return }
            for item in addedItems {
                if case .barcode(let code) = item, let payload = code.payloadStringValue, handle(payload) {
                    done = true
                    return
                }
            }
        }
    }
}
