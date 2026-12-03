import AppKit
import Foundation
import Testing
import FamiliarContracts
import FamiliarRuntime
@testable import Familiar

/// In background control a link opens in the browser the task works in. A pack's open_url only knows the default
/// browser, so there the built-in takes its place; everywhere else the pack's tool is offered as before.
@Suite
@MainActor
struct OpenURLTargetTests {
    static let browserApp = URL(fileURLWithPath: "/Applications/Fixture Browser.app")

    /// A background session on a fixture window in a fixture browser. The opener never opens anything real.
    @MainActor
    final class Session {
        let ladder: ActionLadder
        let control: ComputerController
        var opened: [(link: URL, app: URL)] = []
        var opensWeb = true
        var openError: Error?

        init() {
            let ax = AXUIElementCreateApplication(-23458)
            let target = TargetWindow(pid: -23458, bundleID: "test.browser", appName: "Fixture Browser", cgWindowID: 14,
                                      axApp: ax, axWindow: ax, toolkit: .chromium, backingScale: 1,
                                      scWindow: nil, frameCG: CGRect(x: 20, y: 20, width: 800, height: 600), title: "Form")
            ladder = ActionLadder(target: target, maxLongEdge: 800)
            control = ComputerController(backgroundSession: ladder, mouseGranted: false)
            control.linkOpener = TargetLinkOpener(
                appURL: { $0 == -23458 ? OpenURLTargetTests.browserApp : nil },
                canOpen: { [unowned self] _, _ in self.opensWeb },
                open: { [unowned self] link, app in
                    self.opened.append((link, app))
                    return self.openError
                })
        }
    }

    @Test
    func backgroundControlOffersExactlyOneOpenURLInPlaceOfThePacks() async throws {
        let fixture = try PackFixture()
        defer { fixture.remove() }
        let registry = try await fixture.registry()
        let session = Session()

        let router = try ExecutionTools.make(registry: registry, context: nil, control: session.control,
                                             background: true, lookAtScreen: { .text("unused") })
        let names = router.definitions.compactMap { $0["name"] as? String }

        #expect(names.filter { $0 == "open_url" || $0.hasSuffix("__open_url") } == ["open_url"])
        #expect(router.accepts(name: "open_url"))
        #expect(!router.accepts(name: "shared__open_url"))
        #expect(!router.accepts(name: "team__open_url"))
        // Only the open_url scripts give way: the packs' other tools stay.
        #expect(router.accepts(name: "shared__inspect"))
        let definition = try #require(router.definitions.first { $0["name"] as? String == "open_url" })
        #expect((definition["description"] as? String)?.contains("target window") == true)
    }

    @Test
    func outsideBackgroundControlThePacksOpenURLIsUnchanged() async throws {
        let fixture = try PackFixture()
        defer { fixture.remove() }
        let registry = try await fixture.registry()

        for (control, background) in [(ComputerController() as ComputerController?, false), (nil, true), (nil, false)] {
            let router = try ExecutionTools.make(registry: registry, context: nil, control: control,
                                                 background: background, lookAtScreen: { .text("unused") })
            let names = Set(router.definitions.compactMap { $0["name"] as? String })
            #expect(names.isSuperset(of: ["shared__open_url", "team__open_url", "shared__inspect"]))
            #expect(!names.contains("open_url"))
            #expect(!router.accepts(name: "open_url"))
            let pack = try #require(router.definitions.first { $0["name"] as? String == "shared__open_url" })
            #expect(pack["description"] as? String == "[shared/scripts/open_url.py, anywhere] Open a URL in the default browser")
        }
    }

    @Test
    func aLinkOpensInTheTargetsBrowserAndTheTargetStays() async throws {
        let fixture = try PackFixture()
        defer { fixture.remove() }
        let session = Session()
        let router = try ExecutionTools.make(registry: try await fixture.registry(), context: nil, control: session.control,
                                             background: true, lookAtScreen: { .text("unused") })

        let result = await router.execute("open_url", ["url": "https://example.test/register"])

        #expect(!result.isError)
        #expect(session.opened.count == 1)
        #expect(session.opened.first?.link == URL(string: "https://example.test/register"))
        #expect(session.opened.first?.app == Self.browserApp)
        #expect((result.content as? String)?.contains("Fixture Browser") == true)
        #expect(session.ladder.target.cgWindowID == 14)
        #expect(session.ladder.target.pid == -23458)
        #expect(session.control.ladder === session.ladder)
    }

    @Test
    func onlyWebAddressesAreOpened() async throws {
        let session = Session()
        for url in ["file:///etc/hosts", "file://localhost/etc/hosts", "ftp://example.test/file", "javascript:alert(1)", "example.test/register", "https://", "", "x-apple.systempreferences:"] {
            let result = await session.control.openURL(["url": url])
            #expect(!result.isError, "A refusal is advice, not an error: \(url)")
            #expect((result.content as? String)?.contains("https://") == true, "\(url)")
        }
        let missing = await session.control.openURL([:])
        #expect(!missing.isError)
        #expect(session.opened.isEmpty)

        let plain = await session.control.openURL(["url": "http://example.test/"])
        #expect(!plain.isError)
        #expect(session.opened.count == 1)
    }

    @Test
    func aTargetThatCantOpenWebPagesSaysSoAndOpensNothing() async throws {
        let session = Session()
        session.opensWeb = false

        let result = await session.control.openURL(["url": "https://example.test/"])

        #expect(!result.isError)
        #expect((result.content as? String)?.contains("target_window") == true)
        #expect(session.opened.isEmpty)
    }

    @Test
    func withoutATargetWindowNothingOpens() async throws {
        let control = ComputerController()
        control.lane = .background
        var opened = 0
        control.linkOpener = TargetLinkOpener(appURL: { _ in OpenURLTargetTests.browserApp }, canOpen: { _, _ in true },
                                              open: { _, _ in opened += 1; return nil })

        let result = await control.openURL(["url": "https://example.test/"])

        #expect(!result.isError)
        #expect((result.content as? String)?.contains("No target window") == true)
        #expect(opened == 0)
        #expect(!control.active)
    }

    @Test
    func aFailedOpenIsReported() async throws {
        let session = Session()
        session.openError = CocoaError(.fileNoSuchFile)

        let result = await session.control.openURL(["url": "https://example.test/"])

        #expect(result.isError)
        #expect((result.content as? String)?.contains("Couldn't open") == true)
    }

    @Test
    func aTargetAppThatIsGoneIsAnError() async throws {
        let session = Session()
        session.control.linkOpener = TargetLinkOpener(appURL: { _ in nil }, canOpen: { _, _ in true },
                                                      open: { _, _ in Issue.record("nothing may open"); return nil })

        let result = await session.control.openURL(["url": "https://example.test/"])

        #expect(result.isError)
        #expect((result.content as? String)?.contains("Couldn't find Fixture Browser") == true)
    }

    /// Two packs for anywhere that each ship an open_url, plus another script that must stay.
    @MainActor
    struct PackFixture {
        let root: URL

        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("familiar-open-url-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            for name in ["shared", "team"] {
                let dir = root.appendingPathComponent(name)
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try "---\nname: \(name)\nmatch: anywhere\n---\nFixture pack\n"
                    .write(to: dir.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
            }
        }

        func registry() async throws -> ToolRegistry {
            let registry = ToolRegistry(root: root, runner: ScriptRunner(config: Config()))
            await registry.reload()
            for pack in registry.packs {
                var scripts = [script(pack, "open_url", "Open a URL in the default browser")]
                if pack.dirName == "shared" { scripts.append(script(pack, "inspect", "Fixture inspection")) }
                pack.scripts = scripts
            }
            try #require(Set(registry.packs.map(\.dirName)) == ["shared", "team"])
            return registry
        }

        private func script(_ pack: ToolPack, _ name: String, _ about: String) -> ScriptTool {
            ScriptTool(id: "\(pack.dirName)__\(name)", packDir: pack.dirName, fileName: "\(name).py",
                       path: pack.dir.appendingPathComponent("scripts/\(name).py"),
                       description: about, inputSchema: ["type": "object", "properties": ["url": ["type": "string"]]],
                       dependencies: [])
        }

        func remove() { try? FileManager.default.removeItem(at: root) }
    }
}
