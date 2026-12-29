import CoreGraphics
import Foundation
import FamiliarContracts
import FamiliarRuntime

/// Shared ownership of the app's desktop controller. Independent conversations can
/// coexist, but only one request may prepare or use this controller at a time.
@MainActor
final class DesktopExecutionService {
    struct Receipt {
        let steps: Int
        let appName: String
        let stopped: Bool
        /// The first step a guard refused or the person declined, in their words (#306).
        var refusedBy: String? = nil
        /// The window it worked in (#306: Keep going carries on there).
        var window: CGWindowID? = nil
        /// What the model reported it leaves undone (#428).
        var left: TaskEnding? = nil
        /// The card's line when it was finished by another route after a refusal (#428).
        var otherWay: String? = nil
    }

    let peek: PeekFeed
    let tasks: BackgroundTaskStore
    let control: ComputerController
    lazy var executor = TaskExecutor(desktop: self)
    private var owner: UUID?
    private var requestTitle = "Background task"
    private let activities: NativeActivityGate
    private var lease: NativeActivityGate.Lease?

    var isBusy: Bool { owner != nil }

    init(control: ComputerController, activities: NativeActivityGate, enablesPeek: Bool = true) {
        self.activities = activities
        self.control = control
        let feed = PeekFeed()
        peek = feed
        tasks = BackgroundTaskStore(feed: feed)
        control.peek = enablesPeek ? peek : nil
    }

    func prepare(id: UUID, registry: ToolRegistry, context: ScreenContext?, background: Bool,
                 target: TargetWindow? = nil,
                 title: String = "Background task",
                 systemExtra: String = "",
                 resolveFrontmost: Bool = true,
                 keepGoing: Bool = false,
                 keepGoingWindow: CGWindowID? = nil,
                 facts: String? = nil,
                 additionalRoutes: [ToolRoute] = [],
                 recall: Recall? = nil,
                 lookAtScreen: @escaping () async -> ToolResult,
                 readScreen: (() async -> ToolResult)? = nil) async throws -> PreparedExecution {
        guard owner == nil, tasks.activeTask == nil || tasks.activeTask?.id == id else {
            throw ClaudeError(message: "Another request is using desktop control.")
        }
        lease = try activities.acquire(.desktop)
        owner = id
        requestTitle = title
        control.reset()
        control.pressRefusal = nil
        // Snapshot all request capabilities and guard labels before target resolution suspends.
        let router = try ExecutionTools.make(registry: registry, context: context, control: control,
                                             background: background, facts: facts, additionalRoutes: additionalRoutes,
                                             recall: recall, lookAtScreen: lookAtScreen, readScreen: readScreen)
        control.lane = background ? .background : .foreground
        control.target = target
        control.declaredIrreversible = registry.select(for: context).active.flatMap(\.irreversible)
        control.warningNoteLabels = registry.notes(for: context).filter(\.isWarning).compactMap(\.anchor.label)
        var laneNote = ""
        if background, target == nil, keepGoing {
            // Keep going (#306) carries on in the task's own window, never whichever is in front when the person taps.
            if let keepGoingWindow, case .success(let target) = await TargetWindow.resolve(windowID: keepGoingWindow) {
                control.target = target
            } else {
                laneNote = Self.keepGoingWindowGone
            }
        } else if background, target == nil, resolveFrontmost {
            switch await TargetWindow.resolveFrontmost() {
            case .success(let target): control.target = target
            case .failure(let error):
                laneNote = "\n\nNo target window right now: \(error.localizedDescription) Call target_window to pick one before acting."
            }
        } else if background, target == nil {
            laneNote = "\n\nThis is a queued task. No window has been selected. Call target_window to list windows and explicitly choose the application/window required by the accepted task. Never infer the task target from the person's current foreground window. If the intended target is ambiguous, stop and explain what is missing."
        }
        // Smooth: the background lane finishes the job without stopping for a yes (Settings: ask first, off).
        let smooth = background && !control.asksFirst
        return PreparedExecution(system: Prompt.system + systemExtra + Prompt.control(smooth: smooth) + (background ? Prompt.background(smooth: smooth) + laneNote : ""),
                                 router: router, maxToolRounds: 40, shouldStop: { [weak control] in control?.stopped ?? true })
    }

    /// A chat request only becomes a task when the native controller attempts its first action.
    /// Ordinary questions keep their answers in chat even when background control is enabled.
    func backgroundDidBegin() {
        guard let owner, control.lane == .background else { return }
        tasks.start(id: owner, title: requestTitle)
    }

    static let keepGoingWindowGone = "\n\nThis continues an earlier task, but the window it worked in is gone. No window has been selected. Call target_window to list windows and choose the one the task needs. Never infer it from the person's current foreground window. If it is unclear, stop and explain what is missing."

    func stop(id: UUID) {
        guard owner == id else { return }
        control.stop(reason: "you asked")
    }

    /// Capture the receipt before `end` releases the ladder, and release ownership only after cleanup.
    func finish(id: UUID) -> Receipt? {
        guard owner == id else { return nil }
        let receipt = control.summary.map { Receipt(steps: $0.steps, appName: $0.appName, stopped: control.stopped, refusedBy: control.refusedBy,
                                                         window: control.ladder?.target.cgWindowID, left: control.ending, otherWay: control.otherWay) }
            // Given up before it had a window to work in: the report still counts.
            ?? control.ending.map { Receipt(steps: 0, appName: "", stopped: control.stopped, refusedBy: control.refusedBy, left: $0) }
        control.end()
        control.pressRefusal = nil
        if let lease { activities.release(lease) }
        lease = nil
        owner = nil
        return receipt
    }
}
