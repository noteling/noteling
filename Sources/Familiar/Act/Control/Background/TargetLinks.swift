import AppKit

/// The background lane's open_url: a link opens in the app the task is working in, never in whichever browser is the
/// default. A pack's own open_url only knows the default browser, so in background control this built-in takes its place.
struct TargetLinkOpener {
    /// The app bundle of the target's process.
    var appURL: (pid_t) -> URL?
    /// Whether that app opens this kind of link (a browser opens web pages; a text editor doesn't).
    var canOpen: (_ app: URL, _ link: URL) -> Bool
    /// Opens the link in that app without bringing it forward; nil on success.
    var open: (_ link: URL, _ app: URL) async -> Error?

    static let live = TargetLinkOpener(
        appURL: { NSRunningApplication(processIdentifier: $0)?.bundleURL },
        canOpen: { app, link in
            NSWorkspace.shared.urlsForApplications(toOpen: link).contains { $0.standardizedFileURL == app.standardizedFileURL }
        },
        open: { link, app in
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false
            do {
                _ = try await NSWorkspace.shared.open([link], withApplicationAt: app, configuration: configuration)
                return nil
            } catch {
                return error
            }
        })
}
