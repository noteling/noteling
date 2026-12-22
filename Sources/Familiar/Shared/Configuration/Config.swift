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
    var secretsSource: String = ""            // a home set by $NOTELING_HOME only: "fixture" reads its own secrets.json; anything else resolves no secret (`Secrets.chooseSource`)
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
    static var dir: URL { overrideDir(ProcessInfo.processInfo.environment) ?? defaultDir }

    /// The folder `$NOTELING_HOME` or `$FAMILIAR_HOME` names, or nil when neither is set and the default home is in use.
    static func overrideDir(_ env: [String: String]) -> URL? {
        for key in ["NOTELING_HOME", "FAMILIAR_HOME"] {
            if let h = env[key], !h.isEmpty { return URL(fileURLWithPath: (h as NSString).expandingTildeInPath) }
        }
        return nil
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

    /// An explicit key in config.json wins (a deliberate dev override), then the Keychain (what Settings saves), then the
    /// environment. A home set by the environment that withholds secrets has no key at all, not even config.json's (#395).
    var resolvedApiKey: String? { resolvedApiKey(secret: { Secrets.resolve($0, for: "the Anthropic key") }) }

    func resolvedApiKey(source: Secrets.Source = Secrets.currentSource, environment: [String: String] = ProcessInfo.processInfo.environment,
                        secret: (String) -> String?) -> String? {
        guard source != .withheld else { return nil }
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        // config.json's key and the environment's are scrubbed like a resolved one (ruling g).
        if !trimmed.isEmpty { SecretScrub.remember("ANTHROPIC_API_KEY", trimmed); return trimmed }
        if let k = secret("ANTHROPIC_API_KEY") { return k }
        // The environment's key counts only in the default home: a home set by the environment doesn't pass it on (#395).
        if source == .store, let env = environment["ANTHROPIC_API_KEY"], !env.isEmpty { SecretScrub.remember("ANTHROPIC_API_KEY", env); return env }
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
        let skipped = decoder.userInfo[Config.skippedKeys] as? SkippedKeys
        // A value of the wrong kind costs only its own key: that key keeps its default, the rest are read.
        func value<T: Decodable>(_ type: T.Type, _ key: CodingKeys) -> T? {
            do { return try c.decodeIfPresent(type, forKey: key) } catch {
                skipped?.names.append(key.stringValue)
                return nil
            }
        }
        connectionMode = value(String.self, .connectionMode) ?? d.connectionMode
        claudePath = value(String.self, .claudePath) ?? d.claudePath
        claudeModel = value(String.self, .claudeModel) ?? d.claudeModel
        apiKey = value(String.self, .apiKey) ?? d.apiKey
        apiBaseURL = value(String.self, .apiBaseURL) ?? d.apiBaseURL
        apiHeaders = value([String: String].self, .apiHeaders) ?? d.apiHeaders
        apiSecretScripts = value([String: String].self, .apiSecretScripts) ?? d.apiSecretScripts
        model = value(String.self, .model) ?? d.model
        effort = value(String.self, .effort) ?? d.effort
        maxTokens = value(Int.self, .maxTokens) ?? d.maxTokens
        penModel = value(String.self, .penModel) ?? d.penModel
        penEffort = value(String.self, .penEffort) ?? d.penEffort
        watcherEnabled = value(Bool.self, .watcherEnabled) ?? d.watcherEnabled
        watcherIntervalSeconds = value(Double.self, .watcherIntervalSeconds) ?? d.watcherIntervalSeconds
        maxImageLongEdge = value(Int.self, .maxImageLongEdge) ?? d.maxImageLongEdge
        attachScreenshotOnText = value(Bool.self, .attachScreenshotOnText) ?? d.attachScreenshotOnText
        screenshotMode = value(String.self, .screenshotMode) ?? (attachScreenshotOnText ? d.screenshotMode : "never")
        screenshotReuseSeconds = value(Double.self, .screenshotReuseSeconds) ?? d.screenshotReuseSeconds
        hideFromScreenShare = value(Bool.self, .hideFromScreenShare) ?? d.hideFromScreenShare
        notesShortcut = value(Bool.self, .notesShortcut) ?? d.notesShortcut
        autoHints = value(Bool.self, .autoHints) ?? d.autoHints
        toolsDir = value(String.self, .toolsDir) ?? d.toolsDir
        toolsRepo = value(String.self, .toolsRepo) ?? d.toolsRepo
        toolsRepoBranch = value(String.self, .toolsRepoBranch) ?? d.toolsRepoBranch
        docsStuffLimitChars = value(Int.self, .docsStuffLimitChars) ?? d.docsStuffLimitChars
        uvPath = value(String.self, .uvPath) ?? d.uvPath
        wandHoldSeconds = value(Double.self, .wandHoldSeconds) ?? d.wandHoldSeconds
        mascotStyle = value(String.self, .mascotStyle) ?? d.mascotStyle
        hotkey = value(String.self, .hotkey) ?? d.hotkey
        allowControl = value(Bool.self, .allowControl) ?? d.allowControl
        controlInBackground = value(Bool.self, .controlInBackground) ?? d.controlInBackground
        backgroundDirectClicks = value(Bool.self, .backgroundDirectClicks) ?? d.backgroundDirectClicks
        backgroundAsksFirst = value(Bool.self, .backgroundAsksFirst) ?? d.backgroundAsksFirst
        backgroundHintsShown = value(Int.self, .backgroundHintsShown) ?? d.backgroundHintsShown
        env = value([String: String].self, .env) ?? d.env
        bubbleX = value(Double.self, .bubbleX)
        bubbleY = value(Double.self, .bubbleY)
        cardWidth = value(Double.self, .cardWidth)
        cardHeight = value(Double.self, .cardHeight)
        stickersX = value(Double.self, .stickersX)
        stickersY = value(Double.self, .stickersY)
        stickerScale = value(Double.self, .stickerScale) ?? d.stickerScale
        memoScale = value(Double.self, .memoScale) ?? d.memoScale
        lampHidden = value(Bool.self, .lampHidden) ?? d.lampHidden
        memosHidden = value(Bool.self, .memosHidden) ?? d.memosHidden
        pokeHintsShown = value(Int.self, .pokeHintsShown) ?? 0
        secretsStore = value(String.self, .secretsStore) ?? d.secretsStore
        secretsSource = value(String.self, .secretsSource) ?? d.secretsSource
        watchMaxImages = value(Int.self, .watchMaxImages) ?? d.watchMaxImages
        watchCropWidth = value(Int.self, .watchCropWidth) ?? d.watchCropWidth
        watchCropHeight = value(Int.self, .watchCropHeight) ?? d.watchCropHeight
        recordingsDir = value(String.self, .recordingsDir) ?? d.recordingsDir
        noteAuthor = value(String.self, .noteAuthor) ?? d.noteAuthor
    }

    static func load() -> Config { read().config }

    /// The keys `init(from:)` had to leave at their defaults, collected through the decoder.
    final class SkippedKeys { var names: [String] = [] }
    static let skippedKeys = CodingUserInfoKey(rawValue: "noteling.config.skippedKeys")!

    /// Reads config.json. Noteling never destroys a settings file it can't read. A value of the wrong kind costs only
    /// that key: the original file is copied to config.json.bad (owner-only: it may hold a key) and then written back
    /// with the readable values and defaults for the rest. A file that can't be read at all is left as it is, copied the
    /// same way, and defaults are used for this run. If the copy fails nothing is written here. A clean read is written
    /// back so new keys show up with their defaults. The log gets key names and the kind of error, never a value.
    static func read(file: URL = Config.file, log: (String) -> Void = { Log.info($0) },
                     keep: (Data, URL) -> Bool = { Config.keepCopy($0, at: $1) }) -> ConfigRead {
        let fm = FileManager.default
        try? fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let data = try? Data(contentsOf: file), !data.isEmpty else {
            // Nothing there to lose: start from defaults and write them.
            let cfg = Config()
            cfg.save(to: file)
            return ConfigRead(config: cfg, problem: nil)
        }
        let decoder = JSONDecoder()
        let skipped = SkippedKeys()
        decoder.userInfo[skippedKeys] = skipped
        do {
            let cfg = try decoder.decode(Config.self, from: data)
            guard skipped.names.isEmpty else {
                // Ordinary use saves the settings (a bubble drag, a pad resize), so the file can't just be left alone:
                // keep what the person had first, then write the file back so a later save has nothing left to lose.
                let bad = file.appendingPathExtension("bad")
                let kept = keep(data, bad)
                if kept { cfg.save(to: file) }
                log("config: \(file.lastPathComponent) has values of the wrong kind for \(skipped.names.joined(separator: ", ")); those use their defaults" + (kept ? ", the file was copied to \(bad.lastPathComponent) and written again" : "; copying it to \(bad.lastPathComponent) failed, so it was not written"))
                return ConfigRead(config: cfg, problem: .keysSkipped(skipped.names, kept: kept))
            }
            cfg.save(to: file)   // rewrite so new keys show up with defaults
            return ConfigRead(config: cfg, problem: nil)
        } catch {
            let bad = file.appendingPathExtension("bad")
            let kept = keep(data, bad)
            log("config: \(file.lastPathComponent) couldn't be read (\(describe(error))); using defaults, the file was left as it is" + (kept ? " and copied to \(bad.lastPathComponent)" : "; copying it to \(bad.lastPathComponent) failed"))
            return ConfigRead(config: Config(), problem: .unreadable(kept: kept))
        }
    }

    /// config.json as `read` would decode it, without writing or copying anything, or creating its folder: for a step
    /// that only needs to know the settings, before any command runs (#395). Defaults when it's missing or unreadable.
    static func peek(file: URL = Config.file) -> Config {
        guard let data = try? Data(contentsOf: file), !data.isEmpty else { return Config() }
        let decoder = JSONDecoder()
        decoder.userInfo[skippedKeys] = SkippedKeys()
        return (try? decoder.decode(Config.self, from: data)) ?? Config()
    }

    /// Puts the original bytes at `bad`, owner-only (they may hold a key), replacing any older copy. False if it couldn't.
    static func keepCopy(_ data: Data, at bad: URL) -> Bool {
        let fm = FileManager.default
        try? fm.removeItem(at: bad)
        return fm.createFile(atPath: bad.path, contents: data, attributes: [.posixPermissions: 0o600])
    }

    /// The kind of decoding error and where, never the text around it: the file may hold a key.
    static func describe(_ error: Error) -> String {
        guard let error = error as? DecodingError else { return "not settings" }
        switch error {
        case .dataCorrupted: return "not valid JSON"
        case .typeMismatch, .valueNotFound, .keyNotFound: return "not a settings object"
        @unknown default: return "not settings"
        }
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
    /// These keys held a value of the wrong kind and use their defaults; the rest of the file was used. `kept`: the
    /// original went to config.json.bad and the file was written again; if not, the file wasn't written.
    case keysSkipped([String], kept: Bool)
    /// The file couldn't be read at all: defaults are in use and the file was left alone; `kept`: copied to config.json.bad.
    case unreadable(kept: Bool)

    /// What the person is told, once per launch.
    var message: String {
        switch self {
        case .unreadable(true):
            return "Your settings file couldn't be read, so Noteling is using defaults. Your file was kept as config.json.bad."
        case .unreadable(false):
            return "Your settings file couldn't be read, so Noteling is using defaults. Noteling couldn't keep a copy of it."
        case .keysSkipped(let keys, true):
            return "Some of your settings couldn't be read (\(keys.joined(separator: ", "))), so those use their defaults. Your old file was kept as config.json.bad."
        case .keysSkipped(let keys, false):
            return "Some of your settings couldn't be read (\(keys.joined(separator: ", "))), so those use their defaults. Noteling couldn't keep a copy of your file."
        }
    }
}
