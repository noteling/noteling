#if DEBUG
import Darwin
import MachO

/// #416: a test must never send a real key, click or activation record to this Mac. Each place that sends one calls
/// `beforeSending` first; under the test runner that ends the process with a message naming the send. A test replaces
/// the send (`postKey`, `dispatchEvent`, ...) instead. Debug builds only: the shipped app doesn't contain this.
enum RealInputCheck {
    static let message = "a test tried to send real input"

    static func beforeSending(_ send: StaticString) {
        guard inTestRun else { return }
        fatalError("#416: \(message) (\(send)). Replace the send in the test.")
    }

    /// This process, or the one that started it: a test that starts Noteling is covered too. Read at the first send,
    /// when the tests are long loaded.
    static let inTestRun = holdsTests(loadedImages()) || isRunner(path(of: getppid()))

    /// Pure. The test runner loads the tests as an .xctest bundle; an app started by hand has none.
    static func holdsTests(_ images: [String]) -> Bool { images.contains { $0.contains(".xctest/") } }

    /// Pure. SwiftPM's runner for Swift Testing, or Xcode's.
    static func isRunner(_ path: String) -> Bool {
        ["swiftpm-testing-helper", "xctest"].contains(path.split(separator: "/").last.map(String.init) ?? "")
    }

    private static func loadedImages() -> [String] {
        (0..<_dyld_image_count()).compactMap { _dyld_get_image_name($0).map { String(cString: $0) } }
    }

    private static func path(of pid: pid_t) -> String {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        return proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 ? String(cString: buffer) : ""
    }
}
#endif
