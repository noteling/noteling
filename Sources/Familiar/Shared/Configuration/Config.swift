import Foundation

struct Config: Codable {
    var connectionMode: String = "api"       // "api" or "claudeCode" (the user's installed, signed-in CLI)
    var claudePath: String = ""               // empty = find the installed Claude Code executable
    var claudeModel: String = ""              // empty = Claude Code's default model
    var apiKey: String = ""
    var apiBaseURL: String = ""              // e.g. a corporate gateway; empty = api.anthropic.com
    var apiHeaders: [String: String] = [:]   // extra headers for the gateway
    var apiSecretScripts: [String: String] = [:]   // secrets a pack script makes, e.g. "GATEWAY_TOKEN": "gateway-auth/token" (`SecretScripts`)
    var model: String = "claude-opus-5"
    var effort: String = "medium"
    var maxTokens: Int = 4096
    var penModel: String = ""                // the pen's questions on another model, e.g. a faster one; empty = the model above
    var penEffort: String = "low"            // how hard the pen's questions think: a pen answer is a short glance
    var watcherEnabled: Bool = true
    var watcherIntervalSeconds: Double = 2
    var maxImageLongEdge: Int = 1568
    var attachScreenshotOnText: Bool = true   // legacy; false maps to screenshotMode "never"
    var screenshotMode: String = "auto"      // "auto": attach when the question sounds screen-related, else the model may look; "always"; "never"
    var screenshotReuseSeconds: Double = 0   // >0: reuse the last screenshot for follow-ups on the same screen within this window
    var hideFromScreenShare: Bool = false    // true = bubble invisible in screenshots, screen shares and recordings
    var notesShortcut: Bool = true           // press Option twice to show or hide the hints on the page in front
    var autoHints: Bool = true               // hints people left on a page show on it as you arrive, and follow it
    var toolsDir: String = ""                // empty = ~/.noteling/tools
    var toolsRepo: String = ""               // the team's tools repository on GitHub; empty = not linked (its token is kept with the secrets)
    var toolsRepoBranch: String = "main"     // the branch of it Noteling keeps a copy of
    var docsStuffLimitChars: Int = 24000
    var uvPath: String = ""                  // empty = bundled uv, then ~/.local/bin, homebrew
    var wandHoldSeconds: Double = 0.8        // hold the bubble this long to charge the wand
    var mascotStyle: String = "innocent"     // "innocent" (v2, default), "innocentV1", "innocentV3", "innocentV4" (bashful), or "sharp"
    var hotkey: String = "control+option+space"
    var allowControl: Bool = false           // let Noteling move the mouse and type when asked to do something
    var controlInBackground: Bool = true     // do things in the window you asked from, keeping your mouse and keyboard yours
    var backgroundDirectClicks: Bool = true  // click exact spots in a background window through the SkyLight path (proven on Calculator and Chrome 2026-10-26); a new key, because every Settings save wrote the old `backgroundPreciseClicks` as false while it was experimental, which would have kept the proven path off
    var backgroundAsksFirst: Bool = false    // stop for a yes before sending, submitting, deleting or paying, and before borrowing the mouse
    var backgroundHintsShown: Int = 0        // the "working behind you" callout shows on the first background jobs
    var env: [String: String] = [:]          // non-secret variables handed to every script (secrets go to the Keychain)
    var bubbleX: Double? = nil               // remembered bubble position (bottom-left, screen points)
    var bubbleY: Double? = nil
    var cardWidth: Double? = nil              // remembered chat card size
    var cardHeight: Double? = nil
    var stickersX: Double? = nil              // where the person put the stickers (bottom-left, screen points); nil = beside the bubble
    var stickersY: Double? = nil
    var stickerScale: Double = 1              // how big the stickers are drawn, 1 = as designed (`StickersLook.steps`)
    var memoScale: Double = 1                 // how big your own notes are drawn, 1 = as designed (`PaperLook.steps`)
    var lampHidden: Bool = false              // the lamp on the bubble, hidden from its own menu
    var memosHidden: Bool = false             // your notes, off the screen from Noteling's menu until shown again
    var pokeHintsShown: Int = 0               // the "double-click to chat" callout shows on the first few pokes
    var secretsStore: String = "auto"         // "auto": Keychain for Developer ID builds, file for dev builds; or "file" / "keychain"
    var watchMaxImages: Int = 60              // Watch me: most images sent to Claude when writing a recording up
    var watchCropWidth: Int = 900             // Watch me: crop around each click, in screen points
    var watchCropHeight: Int = 560
    var recordingsDir: String = ""            // empty = ~/.noteling/recordings
    var noteAuthor: String = ""               // name written on the notes you leave with the pen; empty = your macOS full name
    /// What the team's tools set for Claude, on the configuration in effect only (`applying`); never read or written.
    var teamClaude: TeamSettings.Claude? = nil
    /// The words for Explain, Teach me and Do it for me, the team's when its tools set them (`verbs`); on the
    /// configuration in effect only, never written.
    var intentWords = IntentWords.standard

    /// `$NOTELING_HOME`, else `$FAMILIAR_HOME` (the earlier name), else `~/.noteling`.
    static var dir: URL {
        let env = ProcessInfo.processInfo.environment
        for key in ["NOTELING_HOME", "FAMILIAR_HOME"] {
            if let h = env[key], !h.isEmpty { return URL(fileURLWithPath: (h as NSString).expandingTildeInPath) }
        }
        return defaultDir
    }
    static var file: URL { dir.appendingPathComponent("config.json") }
    static var logFile: URL { dir.appendingPathComponent("noteling.log") }

    /// Resolved once, before anything writes to the folder.
    private static let defaultDir = adoptDefaultDir(home: FileManager.default.homeDirectoryForCurrentUser)

    /// `<home>/.noteling`. The first time, the folder of an earlier name (`.familiar`, before that `.sidekick`) is
    /// moved there and its log renamed. If that move fails, the old folder stays in use rather than starting empty.
    static func adoptDefaultDir(home: URL) -> URL {
        let fm = FileManager.default
        let target = home.appendingPathComponent(".noteling")
        guard !fm.fileExists(atPath: target.path) else { return target }
        for (folder, log) in [(".familiar", "familiar.log"), (".sidekick", "sidekick.log")] {
            let legacy = home.appendingPathComponent(folder)
            guard fm.fileExists(atPath: legacy.path) else { continue }
            do { try fm.moveItem(at: legacy, to: target) } catch { return legacy }
            let oldLog = target.appendingPathComponent(log)
            if fm.fileExists(atPath: oldLog.path) { try? fm.moveItem(at: oldLog, to: target.appendingPathComponent("noteling.log")) }
            return target
        }
        return target
    }

    /// An explicit key in config.json wins (a deliberate dev override), then the Keychain (what Settings saves), then the environment.
    var resolvedApiKey: String? { resolvedApiKey(secret: { Secrets.get($0) }) }

    func resolvedApiKey(secret: (String) -> String?) -> String? {
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        if let k = secret("ANTHROPIC_API_KEY") { return k }
        if let env = ProcessInfo.processInfo.environment["ANTHROPIC_API_KEY"], !env.isEmpty { return env }
        return nil
    }

    /// The secrets a script makes, by name → `pack/script`: the team's, then your own for the names the team leaves out.
    /// Your own entries that can't be used are left out.
    var secretScripts: [String: String] {
        SecretScripts.valid(apiSecretScripts).merging(teamClaude?.secretScripts ?? [:]) { _, team in team }
    }

    var resolvedToolsDir: URL {
        toolsDir.isEmpty ? Config.dir.appendingPathComponent("tools") : URL(fileURLWithPath: (toolsDir as NSString).expandingTildeInPath)
    }

    var resolvedRecordingsDir: URL {
        recordingsDir.isEmpty ? Config.dir.appendingPathComponent("recordings") : URL(fileURLWithPath: (recordingsDir as NSString).expandingTildeInPath)
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Config()
        connectionMode = try c.decodeIfPresent(String.self, forKey: .connectionMode) ?? d.connectionMode
        claudePath = try c.decodeIfPresent(String.self, forKey: .claudePath) ?? d.claudePath
        claudeModel = try c.decodeIfPresent(String.self, forKey: .claudeModel) ?? d.claudeModel
        apiKey = try c.decodeIfPresent(String.self, forKey: .apiKey) ?? d.apiKey
        apiBaseURL = try c.decodeIfPresent(String.self, forKey: .apiBaseURL) ?? d.apiBaseURL
        apiHeaders = try c.decodeIfPresent([String: String].self, forKey: .apiHeaders) ?? d.apiHeaders
        apiSecretScripts = (try? c.decodeIfPresent([String: String].self, forKey: .apiSecretScripts)) ?? d.apiSecretScripts
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? d.model
        effort = try c.decodeIfPresent(String.self, forKey: .effort) ?? d.effort
        maxTokens = try c.decodeIfPresent(Int.self, forKey: .maxTokens) ?? d.maxTokens
        penModel = try c.decodeIfPresent(String.self, forKey: .penModel) ?? d.penModel
        penEffort = try c.decodeIfPresent(String.self, forKey: .penEffort) ?? d.penEffort
        watcherEnabled = try c.decodeIfPresent(Bool.self, forKey: .watcherEnabled) ?? d.watcherEnabled
        watcherIntervalSeconds = try c.decodeIfPresent(Double.self, forKey: .watcherIntervalSeconds) ?? d.watcherIntervalSeconds
        maxImageLongEdge = try c.decodeIfPresent(Int.self, forKey: .maxImageLongEdge) ?? d.maxImageLongEdge
        attachScreenshotOnText = try c.decodeIfPresent(Bool.self, forKey: .attachScreenshotOnText) ?? d.attachScreenshotOnText
        screenshotMode = try c.decodeIfPresent(String.self, forKey: .screenshotMode) ?? (attachScreenshotOnText ? d.screenshotMode : "never")
        screenshotReuseSeconds = try c.decodeIfPresent(Double.self, forKey: .screenshotReuseSeconds) ?? d.screenshotReuseSeconds
        hideFromScreenShare = try c.decodeIfPresent(Bool.self, forKey: .hideFromScreenShare) ?? d.hideFromScreenShare
        notesShortcut = try c.decodeIfPresent(Bool.self, forKey: .notesShortcut) ?? d.notesShortcut
        autoHints = try c.decodeIfPresent(Bool.self, forKey: .autoHints) ?? d.autoHints
        toolsDir = try c.decodeIfPresent(String.self, forKey: .toolsDir) ?? d.toolsDir
        toolsRepo = try c.decodeIfPresent(String.self, forKey: .toolsRepo) ?? d.toolsRepo
        toolsRepoBranch = try c.decodeIfPresent(String.self, forKey: .toolsRepoBranch) ?? d.toolsRepoBranch
        docsStuffLimitChars = try c.decodeIfPresent(Int.self, forKey: .docsStuffLimitChars) ?? d.docsStuffLimitChars
        uvPath = try c.decodeIfPresent(String.self, forKey: .uvPath) ?? d.uvPath
        wandHoldSeconds = try c.decodeIfPresent(Double.self, forKey: .wandHoldSeconds) ?? d.wandHoldSeconds
        mascotStyle = try c.decodeIfPresent(String.self, forKey: .mascotStyle) ?? d.mascotStyle
        hotkey = try c.decodeIfPresent(String.self, forKey: .hotkey) ?? d.hotkey
        allowControl = try c.decodeIfPresent(Bool.self, forKey: .allowControl) ?? d.allowControl
        controlInBackground = try c.decodeIfPresent(Bool.self, forKey: .controlInBackground) ?? d.controlInBackground
        backgroundDirectClicks = try c.decodeIfPresent(Bool.self, forKey: .backgroundDirectClicks) ?? d.backgroundDirectClicks
        backgroundAsksFirst = try c.decodeIfPresent(Bool.self, forKey: .backgroundAsksFirst) ?? d.backgroundAsksFirst
        backgroundHintsShown = try c.decodeIfPresent(Int.self, forKey: .backgroundHintsShown) ?? d.backgroundHintsShown
        env = try c.decodeIfPresent([String: String].self, forKey: .env) ?? d.env
        bubbleX = try c.decodeIfPresent(Double.self, forKey: .bubbleX)
        bubbleY = try c.decodeIfPresent(Double.self, forKey: .bubbleY)
        cardWidth = try c.decodeIfPresent(Double.self, forKey: .cardWidth)
        cardHeight = try c.decodeIfPresent(Double.self, forKey: .cardHeight)
        stickersX = try c.decodeIfPresent(Double.self, forKey: .stickersX)
        stickersY = try c.decodeIfPresent(Double.self, forKey: .stickersY)
        stickerScale = try c.decodeIfPresent(Double.self, forKey: .stickerScale) ?? d.stickerScale
        memoScale = try c.decodeIfPresent(Double.self, forKey: .memoScale) ?? d.memoScale
        lampHidden = try c.decodeIfPresent(Bool.self, forKey: .lampHidden) ?? d.lampHidden
        memosHidden = try c.decodeIfPresent(Bool.self, forKey: .memosHidden) ?? d.memosHidden
        pokeHintsShown = try c.decodeIfPresent(Int.self, forKey: .pokeHintsShown) ?? 0
        secretsStore = try c.decodeIfPresent(String.self, forKey: .secretsStore) ?? d.secretsStore
        watchMaxImages = try c.decodeIfPresent(Int.self, forKey: .watchMaxImages) ?? d.watchMaxImages
        watchCropWidth = try c.decodeIfPresent(Int.self, forKey: .watchCropWidth) ?? d.watchCropWidth
        watchCropHeight = try c.decodeIfPresent(Int.self, forKey: .watchCropHeight) ?? d.watchCropHeight
        recordingsDir = try c.decodeIfPresent(String.self, forKey: .recordingsDir) ?? d.recordingsDir
        noteAuthor = try c.decodeIfPresent(String.self, forKey: .noteAuthor) ?? d.noteAuthor
    }

    static func load() -> Config { read().config }

    /// Reads config.json (today: falls back to defaults and writes them when it can't be decoded).
    static func read(file: URL = Config.file, log: (String) -> Void = { Log.info($0) }) -> ConfigRead {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: file), let cfg = try? JSONDecoder().decode(Config.self, from: data) {
            cfg.save(to: file)   // rewrite so new keys show up with defaults
            return ConfigRead(config: cfg, problem: nil)
        }
        let cfg = Config()
        cfg.save(to: file)
        return ConfigRead(config: cfg, problem: nil)
    }

    /// The configuration in effect holds the team's values (`applying`), so it is never written: only your own is.
    func save(to file: URL = Config.file) {
        guard teamClaude == nil else { return }
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(self) {
            try? data.write(to: file)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        }
    }
}

/// What reading config.json gave: the settings to use, and what was wrong with the file, if anything.
struct ConfigRead {
    var config: Config
    var problem: ConfigReadProblem?
}

/// What was wrong with config.json. Key names only: a value may be a secret.
enum ConfigReadProblem: Equatable {
    /// These keys held a value of the wrong kind and use their defaults; the rest of the file was used.
    case keysSkipped([String])
    /// The file couldn't be read at all: defaults are in use, the file was left alone and copied to config.json.bad.
    case unreadable

    /// What the person is told, once per launch.
    var message: String {
        switch self {
        case .unreadable:
            return "Your settings file couldn't be read, so Noteling is using defaults. Your file was kept as config.json.bad."
        case .keysSkipped(let keys):
            return "Some of your settings couldn't be read (\(keys.joined(separator: ", "))), so those use their defaults. Your settings file was left as it is."
        }
    }
}
