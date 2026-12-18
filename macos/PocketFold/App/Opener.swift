import AppKit

/// Everything the app opens outside itself.
@MainActor
enum Opener {
    static func open(_ url: URL) { NSWorkspace.shared.open(url) }

    /// The Tailscale app: the one whose program the backend found, else by its identifier (the
    /// standalone and the App Store version). Without an app, its download page.
    static func tailscale(cli: String?) {
        let bundled = cli.flatMap { cli in
            cli.range(of: ".app/").map { URL(filePath: String(cli[..<$0.lowerBound]) + ".app") }
        }
        let known = ["io.tailscale.ipn.macsys", "io.tailscale.ipn.macos"].lazy
            .compactMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
        open(bundled ?? known.first ?? Links.tailscaleDownload)
    }

    static func chooseFolders() -> [URL] {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Choose"
        return panel.runModal() == .OK ? panel.urls : []
    }
}
