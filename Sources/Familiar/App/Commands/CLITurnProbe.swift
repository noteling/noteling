#if DEBUG
import FamiliarRuntime
import Foundation

/// Runs one Claude Code turn in a process of its own, so a test can kill a whole Noteling in the middle of it (#481).
/// `--probe-cli-turn EXECUTABLE [WORDS]`: no window, no page, no picture. Its only tool, `wait_here`, never answers, so
/// a turn that calls it stays in an open tool call. SIGTERM quits it the way the app quits.
enum CLITurnProbe {
    static func run() -> Never {
        let words = Array(CommandLine.arguments.drop { $0 != "--probe-cli-turn" }.dropFirst())
        guard let executable = words.first else { exit(2) }
        var config = Config()
        config.connectionMode = "claudeCode"
        config.claudePath = executable
        let client = ClaudeCodeClient(config: config)
        let quit = AppSignals.quitOn {
            CLIChildren.stopAll()
            exit(0)
        }
        Task.detached {
            var messages: [[String: Any]] = [["role": "user", "content": words.dropFirst().first ?? "Hello"]]
            let tool: [String: Any] = ["name": "wait_here", "description": "Waits.",
                                       "input_schema": ["type": "object", "properties": [String: Any]()] as [String: Any]]
            // As long as a real one, so finding the turn by its arguments is tried on long arguments.
            let system = String(repeating: "You are a test. ", count: 4_000)
            let reply = try? await client.converse(system: system, tools: [tool], messages: &messages, executor: { _, _, _ in
                print("tool open")
                fflush(stdout)
                try? await Task.sleep(for: .seconds(600))
                return .text("done")
            }, onStatus: { _ in })
            print(reply == nil ? "failed" : "answered")
            exit(reply == nil ? 1 : 0)
        }
        RunLoop.main.run()
        withExtendedLifetime(quit) {}
        exit(1)
    }
}
#endif
