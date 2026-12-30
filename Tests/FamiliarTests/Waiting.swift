import Foundation

/// Waits for what a test is about, not for a time. Every @MainActor suite shares the main actor, and in a full run on
/// a busy Mac an answer that is ready at once has come more than 30 s late. So nothing here gives up by the clock: a
/// suite that uses it has a `.timeLimit`, which ends a wait for something that never comes and fails that test.
@MainActor
enum Waiting {
    static func until(_ condition: () -> Bool) async {
        while !condition(), !Task.isCancelled { try? await Task.sleep(for: .milliseconds(20)) }
    }
}
