import Foundation
import Testing
@testable import Familiar

/// The system's permission requests at launch come only on a true first run; no test here raises a real OS dialog.
@Suite
struct LaunchPermissionsTests {
    final class Asked { var ax = 0; var sr = 0 }

    private func folder() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("launch-perms-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func launch(_ dir: URL, ax: Bool = false, sr: Bool = false, _ asked: Asked) -> LaunchPermissions {
        LaunchPermissions(flag: dir.appendingPathComponent("permissions-asked"),
                          accessibilityGranted: { ax }, screenRecordingGranted: { sr },
                          askAccessibility: { asked.ax += 1 }, askScreenRecording: { asked.sr += 1 })
    }

    @Test func aFirstRunAsksForWhatIsMissing() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let asked = Asked()
        #expect(launch(dir, asked).atLaunch(configExisted: false))
        #expect(asked.ax == 1 && asked.sr == 1)
    }

    @Test func aFirstRunDoesNotAskForWhatIsAlreadyGranted() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let asked = Asked()
        launch(dir, ax: true, asked).atLaunch(configExisted: false)
        #expect(asked.ax == 0 && asked.sr == 1)
    }

    @Test func aFirstRunIsRecorded() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        launch(dir, Asked()).atLaunch(configExisted: false)
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("permissions-asked").path))
    }

    @Test func theNextLaunchDoesNotAskAgainWhenRefused() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        launch(dir, Asked()).atLaunch(configExisted: false)
        let again = Asked()
        // config.json exists by now (the first launch wrote it); the flag alone must be enough, so say it didn't.
        #expect(!launch(dir, again).atLaunch(configExisted: false))
        #expect(again.ax == 0 && again.sr == 0)
    }

    @Test func anUpdateFromBeforeTheFlagIsNotAFirstRun() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let asked = Asked()
        #expect(!launch(dir, asked).atLaunch(configExisted: true))
        #expect(asked.ax == 0 && asked.sr == 0)
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("permissions-asked").path))
    }

    @Test func afterAnUpdateLaterLaunchesStayQuiet() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        launch(dir, Asked()).atLaunch(configExisted: true)
        let later = Asked()
        launch(dir, later).atLaunch(configExisted: false)
        #expect(later.ax == 0 && later.sr == 0)
    }
}
