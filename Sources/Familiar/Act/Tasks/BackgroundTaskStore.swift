import AppKit
import Combine

enum BackgroundTaskOutcome: Equatable {
    /// handedBack (#306): it stopped partway for a reason Keep going can carry on from (`TaskHandback`).
    case completed, stopped, failed, handedBack

    var label: String {
        switch self {
        case .completed: return "Result ready"
        case .stopped: return "Stopped"
        case .failed: return "Couldn’t finish"
        case .handedBack: return "Stopped partway"
        }
    }
}

struct ActiveBackgroundTask: Identifiable {
    let id: UUID
    let title: String
    let startedAt: Date
}

/// A completed task owns its last view of the target. Resetting the live feed for a new run must not erase it.
struct BackgroundTaskRecord: Identifiable {
    let id: UUID
    let title: String
    let outcome: BackgroundTaskOutcome
    let text: String
    let startedAt: Date
    let finishedAt: Date
    let elapsed: TimeInterval
    let frame: CGImage?
    let appName: String
    let windowTitle: String
    let step: Int
    let caption: String
    /// Where it stopped and whether Keep going is offered, when it didn't finish (#306).
    var handback: TaskHandback? = nil
    /// The window it worked in, for Keep going.
    var window: CGWindowID? = nil

    var metaLine: String {
        var parts = [appName, windowTitle].filter { !$0.isEmpty }
        if step > 0 { parts.append(step == 1 ? "1 step" : "\(step) steps") }
        return parts.joined(separator: " · ")
    }

    /// The line under the result in the chat: how it ended, where it worked, how many steps, how long.
    var chatLine: String {
        let how: String
        switch outcome {
        case .completed: how = "Done in the background"
        case .stopped: how = "Stopped in the background"
        case .failed: how = "Couldn't finish in the background"
        case .handedBack: how = "Stopped partway in the background"
        }
        let seconds = Int(elapsed.rounded())
        let took = seconds < 60 ? "\(seconds) s" : "\(seconds / 60) min \(seconds % 60) s"
        return [how, metaLine, took].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// For the chat (`TaskReport`, the door between the task window and the pad).
    var report: TaskReport {
        TaskReport(id: id, title: title, text: text.isEmpty ? outcome.label : text, line: chatLine, image: frame,
                   canKeepGoing: handback?.canKeepGoing == true, window: window)
    }
}

/// Presentation and results for execution are independent of the conversation that started the task.
/// History is intentionally session-only; a bounded number of screenshots is retained in memory.
@MainActor final class BackgroundTaskStore: ObservableObject {
    let feed: PeekFeed
    @Published private(set) var activeTask: ActiveBackgroundTask?
    @Published private(set) var history: [BackgroundTaskRecord] = []
    @Published private(set) var selectedTaskID: UUID?
    @Published private(set) var isVisible = false
    @Published private(set) var isExpanded = false

    private let historyLimit = 20
    private var phaseObservation: AnyCancellable?
    private let explicitOpen = PassthroughSubject<Void, Never>()

    /// Chat about it: the chat opens on this task's result, to follow up there.
    var onChatAbout: ((TaskReport) -> Void)?
    /// Keep going (#306): continue a handed-back task in its conversation. False when that conversation is gone.
    var onKeepGoing: ((TaskReport) -> Bool)?

    /// A transient user intent, separate from visibility. Automatic progress and approvals never emit it.
    var explicitOpenRequests: AnyPublisher<Void, Never> { explicitOpen.eraseToAnyPublisher() }

    init(feed: PeekFeed) {
        self.feed = feed
        phaseObservation = feed.$phase.removeDuplicates().sink { [weak self] phase in
            guard let self, let task = self.activeTask else { return }
            switch phase {
            case .asking, .confirming:
                // A new decision deserves a visible affordance, but does not force open the preview.
                // Repeated frames/captions cannot reopen it after the user dismisses the same request.
                self.selectedTaskID = task.id
                self.isVisible = true
            default: break
            }
        }
    }

    var selectedRecord: BackgroundTaskRecord? {
        history.first { $0.id == selectedTaskID }
    }

    var isShowingActiveTask: Bool {
        activeTask != nil && selectedTaskID == activeTask?.id
    }

    var hasTasks: Bool { activeTask != nil || !history.isEmpty }

    func isTracking(id: UUID) -> Bool { activeTask?.id == id }

    /// Called when native background execution actually begins, not when a prompt is merely submitted.
    func start(id: UUID, title: String) {
        guard activeTask == nil, !history.contains(where: { $0.id == id }) else { return }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        activeTask = ActiveBackgroundTask(id: id, title: trimmed.isEmpty ? "Background task" : trimmed,
                                          startedAt: feed.startedAt ?? Date())
        selectedTaskID = id
        isExpanded = false
        isVisible = true
    }

    func finish(id: UUID, outcome: BackgroundTaskOutcome, text: String, elapsed: TimeInterval, handback: TaskHandback? = nil,
                window: CGWindowID? = nil) {
        guard let task = activeTask, task.id == id else { return }
        let record = BackgroundTaskRecord(
            id: task.id, title: task.title, outcome: outcome, text: text,
            startedAt: task.startedAt, finishedAt: Date(), elapsed: max(0, elapsed),
            frame: thumbnail(feed.frame), appName: feed.appName, windowTitle: feed.windowTitle,
            step: feed.step, caption: feed.caption, handback: handback, window: window
        )
        history.insert(record, at: 0)
        if history.count > historyLimit { history.removeLast(history.count - historyLimit) }
        activeTask = nil
        if selectedTaskID == nil || (selectedTaskID != id && selectedRecord == nil) {
            selectedTaskID = id
        }
        // Finishing does not undo the user's collapse or dismissal.
    }

    func show() {
        guard hasTasks else { return }
        if selectedTaskID == nil { selectedTaskID = activeTask?.id ?? history.first?.id }
        isVisible = true
        explicitOpen.send()
    }

    func showLatest() {
        selectedTaskID = activeTask?.id ?? history.first?.id
        show()
    }

    func dismiss() { isVisible = false }

    func toggleExpanded() {
        guard hasTasks else { return }
        isExpanded.toggle()
        if isExpanded { explicitOpen.send() }
    }

    func selectTask(id: UUID) {
        guard activeTask?.id == id || history.contains(where: { $0.id == id }) else { return }
        selectedTaskID = id
        isExpanded = true
        isVisible = true
        explicitOpen.send()
    }

    /// A dock preview never needs to retain twenty full-resolution desktop captures.
    private func thumbnail(_ image: CGImage?) -> CGImage? {
        guard let image else { return nil }
        let longestEdge = max(image.width, image.height)
        guard longestEdge > 720 else { return image }
        let scale = 720.0 / Double(longestEdge)
        let width = max(1, Int(Double(image.width) * scale))
        let height = max(1, Int(Double(image.height) * scale))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }
}
