import Foundation
import FamiliarRuntime

struct ScriptSchema {
    let description: String
    let inputSchema: [String: Any]
    let dependencies: [String]
}

struct ScriptRunnerError: LocalizedError {
    let message: String
    /// The script ran past its time limit and was stopped.
    var timedOut = false
    /// What the script's own error said ("RuntimeError: Sign in first"), without its traceback; nil when it didn't raise.
    var raised: String? = nil
    var errorDescription: String? { message }
}

/// Runs Python scripts from tool packs. Prefers `uv` (inline PEP 723 deps work), falls back to system python3.
final class ScriptRunner {
    let uv: String?
    let python: String?
    let helpers: URL

    init(config: Config) {
        let runtime = PythonRuntime(config: config)
        uv = runtime.uv
        python = runtime.python
        helpers = runtime.helpers
    }

    var available: Bool { uv != nil || python != nil }
    var summary: String {
        if let uv { return "uv at \(uv)" }
        if let python { return "python3 at \(python) (no uv: scripts with dependencies will fail)" }
        return "no Python runtime found"
    }

    /// `function` is the one to call instead of run(): a card's button, in its job's job.py.
    private func command(helper: String, script: URL, deps: [String], function: String? = nil) -> (String, [String])? {
        let helperPath = helpers.appendingPathComponent(helper).path
        let call = [helperPath, script.path] + (function.map { [$0] } ?? [])
        if let uv {
            var args = ["run", "--no-project", "--quiet"]
            for d in deps { args += ["--with", d] }
            return (uv, args + call)
        }
        if let python { return (python, call) }
        return nil
    }

    func introspect(_ script: URL) async throws -> ScriptSchema {
        guard let (exe, args) = command(helper: "introspect.py", script: script, deps: []) else {
            throw ScriptRunnerError(message: "no Python runtime")
        }
        let r = try await Subprocess.run(exe, args, env: networkEnv, timeout: 120)
        guard let json = Self.lastJSONLine(r.stdout) else {
            throw ScriptRunnerError(message: "introspect failed for \(script.lastPathComponent): \(SecretScrub.scrub(r.stderr).suffix(300))")
        }
        if let err = json["error"] as? String { throw ScriptRunnerError(message: err) }
        return ScriptSchema(description: json["description"] as? String ?? script.lastPathComponent,
                            inputSchema: json["input_schema"] as? [String: Any] ?? ["type": "object", "properties": [:]],
                            dependencies: json["dependencies"] as? [String] ?? [])
    }

    var extraEnv: [String: String] = [:]   // non-secret config env
    /// The Mac's proxy and trusted certificates for scripts and uv (`ScriptNetwork`); Settings' `env` wins over it.
    var networkEnv: [String: String] = [:]
    /// `timeout` stops the script once it has run that long; `stopsWithCaller` stops it when the calling task is cancelled.
    /// `env` is what this run alone gets besides, such as the page's brief facts as `NOTELING_FACTS`.
    func run(_ tool: ScriptTool, args: [String: Any], context: ScreenContext?, secrets: [String] = [],
             timeout: TimeInterval = 90, stopsWithCaller: Bool = false, env: [String: String] = [:]) async throws -> String {
        let json = try await execute(tool, args: args, context: context, secrets: secrets, timeout: timeout, stopsWithCaller: stopsWithCaller, env: env)
        var out: [String: Any] = ["result": json["result"] ?? NSNull()]
        if let so = json["stdout"] { out["stdout"] = so }
        let s = JSONText.pretty(out, indent: "")   // a script's 19.99 stays 19.99 on its way to the model
        return s.count > 20_000 ? String(s.prefix(20_000)) + "\n…(truncated)" : s
    }

    /// The script's own result, for code that uses it directly (a saved job reading its source, a watch list's check),
    /// with no size cap. It stops with its caller, and at `timeout`. `toolDir` is the folder a script outside a pack
    /// (a watch's own check.py) calls home, instead of its pack's. Such a script writes no bytecode cache beside
    /// itself: its folder is a person's, or the team's copy, which Noteling never writes into.
    /// `env` is what this run alone gets besides, such as a job's input and output folders; a PYTHONPATH in it comes
    /// before one from Settings. `function` calls one the script defines instead of run(), as a finding's button does.
    /// `scrubResult: false` is for the one caller whose result is a secret it made (`ScriptedSecrets`): the value goes
    /// into a header, so it comes back as is, while what the script printed or raised is still scrubbed (#395).
    func result(_ tool: ScriptTool, args: [String: Any] = [:], function: String? = nil, context: ScreenContext? = nil, secrets: [String] = [],
                timeout: TimeInterval = 90, toolDir: URL? = nil, env: [String: String] = [:], scrubResult: Bool = true) async throws -> Any {
        try await execute(tool, args: args, function: function, context: context, secrets: secrets, timeout: timeout, stopsWithCaller: true,
                          toolDir: toolDir, env: env, scrubResult: scrubResult)["result"] ?? NSNull()
    }

    /// config.json's `env` as a script gets it: in a home set by the environment, without a secret's handle, each one
    /// dropped logged once (#395).
    static func configEnv(_ extra: [String: String], rule: LauncherEnvironment.Rule = LauncherEnvironment.current) -> [String: String] {
        for name in LauncherEnvironment.dropped(extra, rule: rule) where rule.firstReport("config env " + name) {
            Log.info("secrets: \(name) in config.json env isn't passed to scripts (this home is set by the environment)")
        }
        return LauncherEnvironment.stripped(extra, rule: rule)
    }

    /// The values a script's required secrets hand its child, by handle, each resolved as the child starts (#395).
    static func secretEnv(_ names: [String], for tool: String) -> [String: String] {
        var env: [String: String] = [:]
        for key in names { if let v = Secrets.resolve(key, for: "script \(tool)") { env[key] = v } }
        return env
    }

    /// Why a script can't start: a secret it requires is in the Keychain, but macOS needs the person's OK to hand it over
    /// (#404). A name the launcher set reaches the child anyway, so it doesn't count.
    static func blocked(_ names: [String], resolved: [String: String]) -> String? {
        let names = names.filter { resolved[$0] == nil && Secrets.needsOK($0) && !Secrets.launcherHas($0) }
        return names.isEmpty ? nil : Secrets.needsOKMessage(names)
    }

    private func execute(_ tool: ScriptTool, args: [String: Any], function: String? = nil, context: ScreenContext?, secrets: [String],
                         timeout: TimeInterval = 90, stopsWithCaller: Bool = false, toolDir home: URL? = nil,
                         env own: [String: String] = [:], scrubResult: Bool = true) async throws -> [String: Any] {
        guard let (exe, cmdArgs) = command(helper: "run_tool.py", script: tool.path, deps: tool.dependencies, function: function) else {
            throw ScriptRunnerError(message: "no Python runtime")
        }
        let stdin = try JSONSerialization.data(withJSONObject: args)
        var env = networkEnv.merging(Self.configEnv(extraEnv)) { _, configured in configured }
        let toolDir = (home ?? tool.path.deletingLastPathComponent().deletingLastPathComponent()).path
        // Python never writes its cache beside a script: a team's linked copy is replaced whole on each update, and a
        // pack folder may be shared or watched for changes.
        if env["PYTHONDONTWRITEBYTECODE"] == nil { env["PYTHONDONTWRITEBYTECODE"] = "1" }
        env["NOTELING_TOOL_DIR"] = toolDir
        env["FAMILIAR_TOOL_DIR"] = toolDir   // earlier name, kept for existing packs
        let resolved = Self.secretEnv(secrets, for: tool.id)
        if let why = Self.blocked(secrets, resolved: resolved) { throw ScriptRunnerError(message: why) }
        env.merge(resolved) { _, secret in secret }
        if let context, let d = try? JSONSerialization.data(withJSONObject: context.json), let s = String(data: d, encoding: .utf8) {
            env["NOTELING_CONTEXT"] = s
            env["FAMILIAR_CONTEXT"] = s   // earlier name, kept for existing packs
        }
        for (key, value) in own {
            env[key] = key == "PYTHONPATH" ? ([value] + [env[key]].compactMap { $0 }).joined(separator: ":") : value
        }
        let started = Date()
        let r = try await Subprocess.run(exe, cmdArgs, stdin: stdin, cwd: tool.path.deletingLastPathComponent(), env: env, timeout: timeout,
                                         stopsWithCaller: stopsWithCaller)
        Log.info("script \(tool.id) exited \(r.code) in \(String(format: "%.1f", Date().timeIntervalSince(started)))s\(r.timedOut ? " (timed out)" : "")")
        if r.timedOut { throw ScriptRunnerError(message: "\(tool.fileName) timed out after \(Int(timeout))s", timedOut: true) }
        // The choke point (#395): a value handed out by handle never leaves here as itself, in what the script printed,
        // returned or raised. The parsed result is scrubbed too, so a value JSON wrote escaped is caught as well.
        guard let parsed = Self.lastJSONLine(r.stdout) else {
            throw ScriptRunnerError(message: "\(tool.fileName) produced no result. stderr: \(SecretScrub.scrub(r.stderr).suffix(500))")
        }
        if let err = parsed["error"] as? String {
            let raised = SecretScrub.scrub(err), tb = SecretScrub.scrub(parsed["traceback"] as? String ?? "")
            throw ScriptRunnerError(message: "\(tool.fileName) failed: \(raised)\n\(tb.suffix(800))", raised: raised)
        }
        var json = SecretScrub.scrub(any: parsed) as? [String: Any] ?? parsed
        if !scrubResult { json["result"] = parsed["result"] }
        return json
    }

    static func lastJSONLine(_ s: String) -> [String: Any]? {
        for line in s.split(separator: "\n").reversed() {
            if let d = line.data(using: .utf8), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] { return j }
        }
        return nil
    }
}
