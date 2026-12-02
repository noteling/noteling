import Foundation

/// The system's Accessibility and Screen Recording requests at launch. They come only on a true first run: after that a
/// prompt comes only from something the person does (the menu's "click to fix", starting Watch Me), so someone who
/// said no isn't asked again every time Noteling opens. A first run is recorded by a file in Noteling's folder; an
/// update from a version without that file is not a first run when config.json was already there.
struct LaunchPermissions {
    /// Written once the launch has decided, so later launches know the first run is behind them.
    var flag: URL
    var accessibilityGranted: () -> Bool = { Permissions.accessibilityGranted }
    var screenRecordingGranted: () -> Bool = { Permissions.screenRecordingGranted }
    var askAccessibility: () -> Void = { Permissions.requestAccessibility() }
    var askScreenRecording: () -> Void = { Permissions.requestScreenRecording() }

    static var defaultFlag: URL { Config.dir.appendingPathComponent("permissions-asked") }

    /// Asks for what is missing when this is a first run. `configExisted`: config.json was there before this launch
    /// read it. True if it asked for anything.
    @discardableResult
    func atLaunch(configExisted: Bool) -> Bool {
        // STUB: today's behaviour — asks for whatever is missing on every launch and records nothing.
        var asked = false
        if !accessibilityGranted() { askAccessibility(); asked = true }
        if !screenRecordingGranted() { askScreenRecording(); asked = true }
        return asked
    }
}
