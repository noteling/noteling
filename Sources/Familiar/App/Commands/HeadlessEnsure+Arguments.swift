import AppKit
import ApplicationServices
import FamiliarRuntime
import Foundation
import IOKit

extension HeadlessEnsure {
    // MARK: - Arguments

    struct Ask: Equatable {
        var baseline = false
        var recover = false
        var state: State = .muted
        var key = ""
        var baselineToken: String?
        var numberStdin = false
        var deadline: TimeInterval = 2
        /// `--mic-only`: strict mic press on an already bound session only (Quill 12-17 M1-M6).
        var micOnly = false
    }

    static func ask(_ args: [String]) -> Result<Ask, HeadlessClick.Usage> {
        func bad(_ m: String) -> Result<Ask, HeadlessClick.Usage> { .failure(HeadlessClick.Usage(message: m)) }
        if args.contains("--number") { return bad("The meeting number comes on stdin (--number-stdin), never as a flag.") }
        if args.contains("--bind") { return bad("There is no --bind: pass the same --baseline B on every call.") }
        let state = HeadlessRead.value(after: "--ensure", in: args), profile = HeadlessRead.value(after: "--profile", in: args)
        let token = HeadlessRead.value(after: "--token", in: args)
        let base = HeadlessRead.value(after: "--baseline", in: args), deadline = HeadlessRead.value(after: "--deadline", in: args)
        for case .some(nil) in [state, profile, token, base, deadline] { return bad("A flag is missing its value.") }
        guard profile == "zoom" else { return bad("--profile takes zoom.") }
        guard args.contains("--json") else { return bad("--ensure needs --json.") }
        var a = Ask()
        a.micOnly = args.contains("--mic-only")
        let micOnlyMisused = HeadlessClick.Usage(message: "--mic-only goes only with --ensure muted or unmuted.")
        if a.micOnly && (state == "baseline" || state == "recover") { return .failure(micOnlyMisused) }
        if state == "baseline" { a.baseline = true; return .success(a) }
        if state == "recover" {
            // Recovery works from Noteling's records alone: no baseline, no number, only a fresh one-use token.
            guard base == nil, !args.contains("--number-stdin") else { return bad("--ensure recover takes no --baseline and no number.") }
            guard let key = token ?? nil, HeadlessClick.isToken(key) else { return bad("--token takes 64 lowercase hex characters.") }
            a.recover = true; a.key = key; a.deadline = 8
            if let d = deadline ?? nil {
                guard let v = Double(d), v > 0, v <= 30 else { return bad("--deadline takes seconds, more than 0 and at most 30.") }
                a.deadline = v
            }
            return .success(a)
        }
        guard let s = (state ?? nil).flatMap(State.init(rawValue:)) else {
            return bad("--ensure takes baseline, muted, unmuted, left, audio, audio_joined, video or recover.")
        }
        a.state = s
        guard !a.micOnly || s == .muted || s == .unmuted else { return .failure(micOnlyMisused) }
        // `audio` and `video` only read, so they spend nothing and need no token; one given is checked but never spent.
        if !s.readOnly || token != nil {
            guard let key = token ?? nil, HeadlessClick.isToken(key) else { return bad("--token takes 64 lowercase hex characters.") }
            a.key = key
        }
        a.baselineToken = base ?? nil
        a.numberStdin = args.contains("--number-stdin")
        a.deadline = s == .left ? 8 : s == .audio_joined ? 5 : 2
        if let d = deadline ?? nil {
            guard let v = Double(d), v > 0, v <= 30 else { return bad("--deadline takes seconds, more than 0 and at most 30.") }
            a.deadline = v
        }
        return .success(a)
    }
}
