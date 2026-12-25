import FamiliarContracts
import FamiliarRuntime
import Combine
import AppKit
import Foundation
import SwiftUI

struct ChatMessage: Identifiable {
    enum Role { case user, wand, assistant, error, draft, learned, note, receipt, check, glance, tour }   // draft/learned: a note Noteling starts itself (a watched workflow's title), before and after Keep; note: a sticky note someone left on the control; receipt: the last frame of a background job
    let id = UUID()
    let role: Role
    var text: String               // an answer's grows while it is written
    var meta: String? = nil        // note: who left it and when
    var warning = false            // note: a warning rather than a tip
    var image: CGImage? = nil      // receipt: the target window when the job ended
    var holds: Bool? = nil         // check: whether a note's check found its claim holds; nil when it only informs
    var seen: SeenScreen? = nil    // user/wand: what Claude was shown from the screen for this question
    var asked: String? = nil       // wand: what the person asked about the pick, by a tap or in their own words
    var glance: PageGlance? = nil  // glance: the page brief's own answer, shown on the pick before any model is asked
    var tour: TourProgress? = nil  // tour: the way being shown on screen (`show_me`), its steps ticked off as they're clicked
    var task: UUID? = nil          // receipt: the background task it reports, so Chat about it finds it here
}

@MainActor
final class Assistant: ObservableObject {
    @Published var question = ""
    @Published var transcript: [ChatMessage] = []
    @Published var chatBusy = false { didSet { learning.setPurposeDeliveryPaused(chatBusy) } }
    var busy: Bool { chatBusy || learning.busy }
    @Published var status = ""
    @Published var contextLine = "Watching…"
    /// What is in front: the last app and window that weren't Noteling, for the input's "Looks at" line.
    @Published var inFront: ScreenContext?
    /// The person's say on whether the next typed question takes the screen; nil follows the guess. Reset once sent.
    @Published var lookOverride: Bool?
    /// The verb the person pinned on the line over the input for the next message (Explain, Teach me, Do it for me);
    /// nil lets the model judge from their words. Cleared once sent.
    @Published var intentOverride: Intent?
    /// The words the three verbs go by here: the team's when its tools set them.
    var intentWords: IntentWords { config.intentWords }
    @Published var suggestions: [String] = []
    var watching: Bool { learning.watching }
    var pendingDraft: PackDraft? { learning.pendingDraft }
    @Published var backgroundControl = true   // mirror of config.controlInBackground for the pad's hand button
    /// The notes on the page or window in front. Set by the app on every scene change.
    @Published var notesHere: [StickyNote] = []
    /// Of those, the ones a click on the page shows, for the bubble's glance: set by the app once the page is read,
    /// so the glance never counts a hint the page then doesn't show.
    @Published var hintsShown: [StickyNote] = []

    var config: Config
    let watcher: ContextWatcher
    let registry: ToolRegistry
    var onStartWand: (() -> Void)?
    var onCancelWand: (() -> Void)?       // the app drops an active pen before a recording starts
    var onFixWatchStep: (() -> Void)?     // the pen while recording: point at what the last click meant
    var onNotesChanged: (() -> Void)?     // a note was kept or removed: the app recounts the badge
    var onShowNotes: (() -> Void)?        // the badge was clicked: the app shows the notes on the page
    /// The app shows the capture moment (`CaptureFlash`) each time a question takes the screen.
    var onCaptured: ((CaptureMoment) -> Void)?
    /// Where how notes get used is kept, on this Mac only.
    var notesUsage: NotesUsageLog?
    /// The page's own tools, run ahead when a page arrives; the pen and typed questions answer from them.
    var briefs: PageBriefs?
    var onOpenWatchDraft: ((_ title: String, _ markdown: String) -> Void)?
    var onSetControlLane: ((_ allow: Bool, _ background: Bool) -> Void)?   // the app persists both and reconfigures
    /// The Open Jobs tab: the Jobs window, every job in one list.
    var onOpenJobs: (() -> Void)?
    var onOpenSettings: (() -> Void)?
    /// The jobs kept as folders in general chat: tools to list them, run one now, turn one of the team's on or off, and
    /// read one's latest result.
    var folderJobs: FolderJobConversation? {
        didSet { folderJobs?.onChange = { [weak self] receipt in self?.jobChanged(receipt) } }
    }
    /// The four reading tools: the packs' docs, the memory log, the matters, the jobs and what they found.
    var recall: Recall?
    /// More tools for the chat, from the app: the scribe that writes your notes.
    var extraRoutes: () -> [ToolRoute] = { [] }
    /// A question was sent, with what was on the screen; and the turn ended. The app lets the scribe put a note up at
    /// once and take an unwritten draft down.
    var onQuestion: ((String, ScreenContext?) -> Void)?
    var onTurnEnd: (() -> Void)?
    /// Showing the way on screen: the show_me tool, and the list of its steps on the pad. The pad folds to its note
    /// when a way starts, so the chat isn't in the way of the screen it is taught on; the steps are on the pad when
    /// it is opened again.
    var showMe: ShowMeConversation? {
        didSet {
            showMe?.onStart = { [weak self] path, progress in
                let message = ChatMessage(role: .tour, text: path.title, tour: progress)
                self?.transcript.append(message)
                self?.shell.expanded = false
                return message.id
            }
            showMe?.onProgress = { [weak self] id, progress in
                guard let self, let i = self.transcript.firstIndex(where: { $0.id == id }) else { return }
                self.transcript[i].tour = progress
            }
            showMe?.onEnd = { [weak self] progress in
                if progress.state == .done { self?.onTourDone?() }
            }
        }
    }
    /// A way was taught to its end: the app lets the folded note say so.
    var onTourDone: (() -> Void)?
    private var pendingSourceTabs: [String] = []   // added to the reply's tabs when the turn ends

    let learning: WatchLearnSession
    let notes: ContextNotesService
    private var subscriptions = Set<AnyCancellable>()
    let shell: ShellState
    let execution: ExecutionCoordinator
    let desktop: DesktopExecutionService?
    private let idlePeek = PeekFeed()
    var peek: PeekFeed { desktop?.peek ?? idlePeek }
    var backgroundTaskRunning: Bool { desktop?.tasks.activeTask != nil }
    var chatResponding: Bool { chatBusy && !backgroundTaskRunning }
    var chatPresentationBusy: Bool { chatResponding || learning.busy }
    private var requestMessageID: UUID?
    /// What Noteling holds right now, for every turn's prompt: the person's notes, the deck, the chat's scans, what the
    /// minister was told, today's tally. The app sets it; empty where there is nothing to hold.
    var holdings: () -> String = { "" }
    /// The line in the chat saying a task is working in the background, until its result takes its place.
    private var taskNoticeID: UUID?
    static let taskNotice = "Working on it in the background. The result comes here when it's done; the task window shows the progress."
    private var diagnosticTurnID: UUID?
    /// The answer on the pad while it is being written, replaced by the finished one when the turn ends.
    private var writingID: UUID?
    /// When the answer under way first showed words, for the pen's timing line.
    private var firstWordsAt: Date?

    /// The pad's hand: on = work in the window you asked from. Clicking it while control is off turns control on
    /// (the user is flipping the gate themselves), in the background lane, which never takes the mouse unasked.
    var backgroundOn: Bool { config.allowControl && backgroundControl }
    func toggleBackgroundControl() {
        if !config.allowControl {
            onSetControlLane?(true, true)
            status = "Control is on — I'll work in the window while you carry on, and ask before I ever take the mouse."
        } else {
            onSetControlLane?(true, !backgroundControl)
            status = backgroundControl ? "I'll take the mouse when you ask me to do things." : "I'll work in the window while you carry on."
        }
    }

    private var client: (any ConversationClient)?
    private var captureGeneration = 0   // invalidates a screen capture prepared before Clear/provider change
    private var lastCapture: (at: Date, scene: ScreenContext?)?
    private var awaitingPurpose: Bool { learning.awaitingPurpose }
    private var awaitingContext: Bool { learning.awaitingContext }
    private var draftFailed: Bool { learning.draftFailed }
    private var purposeMessageID: UUID?          // the typed purpose line, folded into the draft note when it arrives
    private var contextMessageID: UUID?

    static let continueTab = "Skip the description"
    static let skipContextTab = "Skip context"
    static let keepTab = "Keep it"
    static let fullDraftTab = "Open full draft"
    static let discardTab = "Discard"
    static let retryTab = "Try again"
    /// On a draft with a way to show: Teach me runs it once, right there, before it is kept.
    static let tryTab = "Try it"
    /// A saved job changed, or a job ran, in chat: where to see it.
    static let openJobsTab = "Open Jobs"
    static let openSettingsTab = "Open Settings"
    static let reservedTabs = [continueTab, skipContextTab, keepTab, fullDraftTab, discardTab, retryTab, tryTab]

    init(config: Config, watcher: ContextWatcher, registry: ToolRegistry, shell: ShellState, learning: WatchLearnSession,
         execution: ExecutionCoordinator? = nil, desktop: DesktopExecutionService? = nil) {
        self.learning = learning
        self.notes = ContextNotesService(registry: registry)
        self.shell = shell
        self.execution = execution ?? ExecutionCoordinator()
        self.desktop = desktop
        self.config = config
        self.watcher = watcher
        self.registry = registry
        backgroundControl = config.controlInBackground
        client = ConversationBackend.make(config: config)
        inFront = watcher.current
        desktop?.tasks.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &subscriptions)
        learning.onEvent = { [weak self] in self?.presentLearning($0) }
        learning.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &subscriptions)
        learning.$phase.scan((wasWatching: false, watching: false)) { previous, phase in
            (wasWatching: previous.watching, watching: phase == .recording || phase == .stopping)
        }.sink { [weak self] change in
            guard let self, change.wasWatching, !change.watching else { return }
            self.contextLine = self.watcher.current?.summaryLine ?? (self.watcher.isRunning ? "Watching…" : "Watcher off")
        }.store(in: &subscriptions)
        learning.$phase.sink { [weak self] phase in
            if phase == .summarizing { self?.suggestions = [] }
        }.store(in: &subscriptions)
        learning.$status.dropFirst().sink { [weak self] in self?.status = $0 }.store(in: &subscriptions)
        learning.$clickCount.dropFirst().sink { [weak self] count in
            guard let self, self.watching else { return }
            self.contextLine = self.recordingLine(count)
        }.store(in: &subscriptions)
    }

    var hasConnection: Bool { client != nil }

    /// What was wrong with config.json at launch, said once on the pad as an error row, the way a refused
    /// permission is; the pad opens so it is seen.
    func tellSettingsProblem(_ problem: ConfigReadProblem) {
        guard !toldSettingsProblem else { return }
        toldSettingsProblem = true
        transcript.append(ChatMessage(role: .error, text: problem.message))
        shell.expanded = true
    }
    private var toldSettingsProblem = false

    /// The pen's key as the pad and bubble name it ("⌃⌥Space" by default), from the settings in effect.
    var hotkeyLabel: String { HotKey.label(config.hotkey) }

    /// Desktop work began on the request: the chat keeps the request and says the work is in the background, so the
    /// result has a place to land and the person knows they can follow up here. The task window shows the progress; the
    /// request continues in the coordinator, and clearing the chat does not stop it.
    func backgroundTaskDidBegin() {
        guard backgroundTaskRunning else { return }
        let notice = ChatMessage(role: .receipt, text: Self.taskNotice)
        taskNoticeID = notice.id
        transcript.append(notice)
        status = ""
        suggestions = []
        shell.expanded = false
    }

    /// Chat about it, on the task window: the chat opens on the task's result, which is put there first when the chat no
    /// longer has it (cleared meanwhile), so the person sees what they asked and what came of it, and asks on.
    func chatAbout(_ report: TaskReport) {
        if !transcript.contains(where: { $0.task == report.id }) {
            transcript.append(ChatMessage(role: .user, text: report.title))
            transcript.append(ChatMessage(role: .assistant, text: report.text))
            transcript.append(ChatMessage(role: .receipt, text: report.line, image: report.image, task: report.id))
        }
        status = "Ask about it below."
        shell.expanded = true
    }

    func showBackgroundTasks() { desktop?.tasks.show() }

    /// Keep going (#306), the handed-back task's one tap: the person's next message in the same conversation, which kept
    /// the task's request and steps, so it carries on from there with a fresh step budget. Nothing carries over:
    /// approvals are asked again. False, and nothing is sent, when the chat that held the task was cleared or is busy,
    /// or while a Watch Me draft waits for review (the chat's next words revise the draft, so the window this tap would
    /// set must not wait for the person's next question). A refused tap says why in the status line.
    /// It carries on in the task's own window, never whichever is in front when the person taps.
    @discardableResult
    func keepGoing(_ report: TaskReport) -> Bool {
        guard report.canKeepGoing else { return false }
        if busy { status = Self.keepGoingBusy; return false }
        if pendingDraft != nil || draftFailed || awaitingPurpose || awaitingContext {
            status = Self.keepGoingDraftFirst
            return false
        }
        guard pendingPick == nil else { return false }
        guard transcript.contains(where: { $0.task == report.id }) else {
            status = "This task's conversation is gone, so it can't carry on. Ask again in the chat."
            return false
        }
        continuing = Continuation(window: report.window)
        question = Self.keepGoingText
        ask()
        return true
    }

    static let keepGoingText = "Keep going."
    static let keepGoingBusy = "Wait for the current answer."
    static let keepGoingDraftFirst = "Finish the draft first."
    /// Keep going's window, taken by the request it starts (#306).
    struct Continuation { let window: CGWindowID? }
    var continuing: Continuation?

    /// The pad's Stop on a tour that is running, and Show again on one that is over.
    func tourAction(_ id: UUID, again: Bool) {
        if again { showMe?.again(id) } else { showMe?.stop() }
    }

    func clearConversation() {
        pendingPick?.ready.cancel()
        pendingPick = nil
        pendingPickID = nil
        writingID = nil
        lookOverride = nil
        intentOverride = nil
        captureGeneration += 1
        transcript.removeAll()
        execution.conversation.clear()
        suggestions.removeAll()
        status = ""
        lastCapture = nil
        learning.clear()
        purposeMessageID = nil
        contextMessageID = nil
        pendingSourceTabs = []
        showMe?.clear()
    }

    func startWand() {
        guard !busy else { return }
        guard !awaitingPurpose, !awaitingContext else { status = "Finish or discard Watch Me before using the pen."; return }
        guard !watching else {
            if let onFixWatchStep { onFixWatchStep() } else { status = "Watching — stop watching before picking up the pen." }
            return
        }
        onStartWand?()
    }

    func askSuggestion(_ s: String) {
        if s == Self.openJobsTab, let onOpenJobs { onOpenJobs(); return }
        if s == Self.openSettingsTab, let onOpenSettings { onOpenSettings(); return }
        if pendingPick != nil { answerPick(s); return }
        if awaitingPurpose {
            if s == Self.continueTab {
                if learning.submitDescription(nil) { question = "" }
                return
            }
            if s == Self.discardTab { learning.discard(); return }
        }
        if awaitingContext {
            if s == Self.skipContextTab {
                if learning.submitContext(nil) != nil { question = "" }
                return
            }
            if s == Self.discardTab { learning.discard(); return }
        }
        if pendingDraft != nil || draftFailed {
            if s == Self.fullDraftTab, let draft = pendingDraft {
                onOpenWatchDraft?(Self.reviewExcerpt(draft.parsed ? draft.workflowTitle : "Unparsed Watch Me draft", limit: 100),
                    Self.draftDocument(draft, purpose: learning.pendingRecording?.meta.purpose,
                                       context: learning.pendingRecording?.meta.context, root: registry.root))
                return
            }
            if s == Self.keepTab { Task { await learning.keep() }; return }
            if s == Self.discardTab { learning.discard(); return }
            if s == Self.retryTab { learning.retry(); return }
            if s == Self.tryTab, let path = pendingDraft?.path, !path.steps.isEmpty {
                // The way as it would be kept, taught once on the screen; the review stays until Keep it or Discard.
                showMe?.start(path, bundleID: inFront?.bundleID ?? learning.pendingRecording?.meta.bundles.first)
                return
            }
        }
        if Self.reservedTabs.contains(s) { suggestions = reviewTabs([]); return }   // a stale tab: never a question for Claude
        if let intent = intentWords.intent(ofTab: s) {   // a verb: the same thing, taken the way they chose
            intentOverride = intent
            question = intentWords.word(intent)
            ask()
            return
        }
        question = s
        ask()
    }

    /// The tabs a note should carry given what is pending, on top of Claude's own follow-ups.
    private func reviewTabs(_ sugg: [String]) -> [String] {
        if awaitingPurpose { return [Self.continueTab, Self.discardTab] }
        if awaitingContext { return [Self.skipContextTab, Self.discardTab] }
        if let draft = pendingDraft {
            let tryIt = draft.parsed && draft.path?.steps.isEmpty == false ? [Self.tryTab] : []
            return sugg + [Self.fullDraftTab] + tryIt + [draft.parsed ? Self.keepTab : Self.retryTab, Self.discardTab]
        }
        if draftFailed { return sugg + [Self.retryTab, Self.discardTab] }
        return sugg
    }

    // MARK: Watch presentation adapter

    func toggleWatching() { if watching { stopWatching() } else { startWatching() } }

    private func recordingLine(_ clicks: Int) -> String {
        let hotkey = hotkeyLabel
        return "Recording — \(clicks) click\(clicks == 1 ? "" : "s") · \(hotkey) to stop"
    }

    /// Permissions and presentation belong to the app; recording/draft lifetime belongs to learning.
    func startWatching() {
        guard !busy, !watching, !learning.stopping else { return }
        dismissPick()
        if learning.hasPendingReview {
            shell.expanded = true
            transcript.append(ChatMessage(role: .error, text: "Finish or discard the current Watch Me session first."))
            suggestions = reviewTabs([])
            return
        }
        guard Permissions.screenRecordingGranted else {
            shell.expanded = true
            transcript.append(ChatMessage(role: .error, text: ScreenCaptureError.notPermitted.localizedDescription))
            return
        }
        onCancelWand?()
        var warned = false
        if !Permissions.accessibilityGranted {
            Permissions.requestAccessibility()
            transcript.append(ChatMessage(role: .error, text: "Without Accessibility I can't see what you click or type, so this will be screenshots only. Grant it in the menu bar (Accessibility: not granted) for a useful write-up."))
            warned = true
        }
        do {
            guard try learning.start() else { return }
            shell.expanded = warned
        } catch {
            shell.expanded = true
            transcript.append(ChatMessage(role: .error, text: "Could not start recording: \(error.localizedDescription)"))
        }
    }

    func stopWatching() { learning.stop() }
    func abortWatching() { learning.abort() }

    private func presentLearning(_ event: WatchLearnSession.Event) {
        switch event {
        case .started:
            suggestions = []
            status = ""
            contextLine = recordingLine(0)
        case .stopped:
            contextLine = watcher.current?.summaryLine ?? (watcher.isRunning ? "Watching…" : "Watcher off")
        case .purposeRequested(let recording):
            shell.expanded = true
            let question = "Give this a short name or description—for example, ‘Check unread email.’ You can add context next."
            transcript.append(ChatMessage(role: .assistant, text: "Got it — \(recording.meta.clicks) click\(recording.meta.clicks == 1 ? "" : "s"). " + question))
            suggestions = reviewTabs([])
        case .contextRequested:
            shell.expanded = true
            transcript.append(ChatMessage(role: .assistant, text: "Any rules or limits I should follow? Include anything to skip, exceptions, or where to stop. Add context below, or choose Skip context."))
            suggestions = reviewTabs([])
        case .emptyRecording:
            shell.expanded = true
            transcript.append(ChatMessage(role: .assistant, text: "I didn't see you do anything, so there is nothing to write up."))
            suggestions = []
        case .draftReady(let draft, let recording, _):
            if let id = purposeMessageID { transcript.removeAll { $0.id == id } }
            if let id = contextMessageID { transcript.removeAll { $0.id == id } }
            purposeMessageID = nil
            contextMessageID = nil
            transcript.append(ChatMessage(role: .draft, text: draft.parsed ? Self.reviewExcerpt(draft.workflowTitle, limit: 100) : "Could not write this up"))
            transcript.append(ChatMessage(role: .assistant, text: Self.draftBody(draft, purpose: recording.meta.purpose,
                context: recording.meta.context, root: registry.root)))
            suggestions = reviewTabs([])
        case .kept(let draft, let files):
            let packRoot = registry.root.appendingPathComponent(draft.packDir).path + "/"
            let rel = files.map { $0.path.replacingOccurrences(of: packRoot, with: "") }
            let whereText = Self.reviewExcerpt(draft.matchURLs.first ?? draft.matchTitles.first.map { "“\($0)”" } ?? draft.matchBundles.first ?? draft.packName, limit: 100)
            if let i = transcript.lastIndex(where: { $0.role == .draft }) {
                transcript[i] = ChatMessage(role: .learned, text: transcript[i].text)
            }
            transcript.append(ChatMessage(role: .assistant, text: "Kept as \(Self.reviewExcerpt(draft.packName, limit: 80)). I'll use it whenever you're on \(whereText), and when you ask me to do it. The recording itself is deleted.\n" + rel.map { "- \($0)" }.joined(separator: "\n")))
            suggestions = []
            status = ""
        case .failed(_, let error):
            transcript.append(ChatMessage(role: .error, text: error.localizedDescription))
            suggestions = reviewTabs([])
        case .discarded(let savedFiles):
            purposeMessageID = nil
            contextMessageID = nil
            suggestions = []
            status = ""
            let receipt = savedFiles.isEmpty ? "Discarded. The recording was deleted and nothing was saved."
                : "Discarded the remaining review. The recording was deleted. These files were already saved and remain on disk:\n" + savedFiles.map { "- \($0.path)" }.joined(separator: "\n")
            transcript.append(ChatMessage(role: .assistant, text: receipt))
        }
    }

    /// Keep generated documents out of the animated chat layout. Only bounded, single-line fields go on the note.
    static func draftBody(_ d: PackDraft, purpose: String? = nil, context: String? = nil, root: URL) -> String {
        var lines: [String] = []
        if let purpose, !purpose.isEmpty { lines.append("_You said: “\(reviewExcerpt(purpose, limit: 140))”_") }
        guard d.parsed else {
            return (lines + ["I couldn't turn this into a skill. Open full draft to inspect the response, try again, or tell me what to change."]).joined(separator: "\n\n")
        }
        func field(_ label: String, _ value: String, limit: Int = 100) {
            lines.append("**\(label):** \(reviewExcerpt(value.isEmpty ? "Not established" : value, limit: limit))")
        }
        field("Skill", d.packName)
        field("Description", d.packDescription.isEmpty ? d.workflowTitle : d.packDescription, limit: 180)
        if let context, !context.isEmpty { field("Your context", context, limit: 180) }
        lines.append("The workflow instructions are ready to review.")
        if let caveat = d.caveats.first {
            field("Caution", caveat, limit: 120)
            if d.caveats.count > 1 { lines.append("\(d.caveats.count - 1) more cautions in the full draft.") }
        }
        if d.path?.steps.isEmpty == false {
            lines.append("**Try it** to be taught the way once on your screen, the way it will be kept.")
        }
        lines.append("Open full draft for complete instructions and any shortened details. To change something, just tell me, and I'll write it again.")
        return lines.joined(separator: "\n\n")
    }

    private static func reviewExcerpt(_ value: String, limit: Int) -> String {
        let line = value.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line.count > limit ? String(line.prefix(limit - 1)) + "…" : line
    }

    /// Full review is built only on demand and displayed outside the bubble, without changing the saved draft.
    static func draftDocument(_ d: PackDraft, purpose: String? = nil, context: String? = nil, root: URL) -> String {
        var s = ""
        if let purpose, !purpose.isEmpty { s += "_You said: “\(purpose)”_\n\n" }
        if let context, !context.isEmpty { s += "## Your additional context\n\(context)\n\n" }
        guard d.parsed else {
            return s + "I couldn't turn this into a pack entry. Here is what came back:\n\n" + d.raw.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        s += d.workflowMarkdown
        if !d.screensMarkdown.isEmpty { s += "\n\n## Screens\n" + d.screensMarkdown }
        if !d.glossaryMarkdown.isEmpty { s += "\n\n## Glossary\n" + d.glossaryMarkdown }
        if !d.caveats.isEmpty { s += "\n\n" + d.caveats.map { "_\($0)_" }.joined(separator: "\n") }
        if let path = d.path, !path.steps.isEmpty {
            // Each step and what Teach me will look for, so one kept by its place alone shows before it is kept.
            s += "\n\n## The way Teach me will show\n" + path.steps.enumerated().map { i, step in
                let found: String
                if let label = step.label { found = "finds “\(label)”" }
                else if step.domID != nil { found = "finds it by the page's own id for it" }
                else if let r = step.rect, r.count == 4, r[2] > 0, r[3] > 0 { found = "finds it by where it was: it may drift if the page changes" }
                else { found = "finds what is at the spot clicked: it may miss" }
                return "\(i + 1). \(step.say) (\(found))"
            }.joined(separator: "\n")
        }
        let matches = d.matchURLs + d.matchTitles.map { "“\($0)”" } + d.matchBundles
        s += "\n\nMatches: " + (matches.isEmpty ? "nothing (would not be saved)" : matches.joined(separator: ", "))
        s += "\nKeep it → \(root.lastPathComponent)/\(d.packDir)/docs/workflows/\(d.workflowSlug).md"
        return s
    }

    /// Typed question. Always attaches a fresh screenshot as context (the chat card itself is excluded from the capture),
    /// unless `screenshotReuseSeconds` allows reusing the last one for a quick follow-up on the same screen.
    func ask() {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        if pendingPick != nil, !busy, !awaitingPurpose, !awaitingContext {   // the question is about the pick on the pad
            question = ""
            answerPick(q)
            return
        }
        guard !q.isEmpty, !busy else { return }
        diagnosticTurnID = UUID()
        diagnoseChat(.chatSubmitted)
        question = ""
        let teaching = awaitingPurpose || awaitingContext
        let m = ChatMessage(role: .user, text: teaching ? Self.reviewExcerpt(q, limit: 220) : q)
        transcript.append(m)
        diagnoseChat(.transcriptUpdated)
        if awaitingPurpose {
            purposeMessageID = m.id
            suggestions = []
            if !learning.submitDescription(q) {
                question = q
                transcript.removeAll { $0.id == m.id }
                purposeMessageID = nil
            }
            return
        }
        if awaitingContext {
            contextMessageID = m.id
            suggestions = []
            if learning.submitContext(q) == nil {
                question = q
                transcript.removeAll { $0.id == m.id }
                contextMessageID = nil
            }
            return
        }
        if pendingDraft != nil || draftFailed {
            // Talking about the draft revises it: the feedback joins the recording's context and it is written again.
            suggestions = []
            if learning.revise(q) == nil {
                transcript.append(ChatMessage(role: .error, text: "Keep or discard the draft above first."))
                suggestions = reviewTabs([])
            }
            return
        }
        let ctx = askScene()
        onQuestion?(q, ctx)
        chatBusy = true
        let generation = captureGeneration
        let briefing = briefs?.source(for: ctx) != nil
        if briefing { briefs?.prefetch(ctx) }

        let evidence = evidence(for: q, ctx: ctx)
        let intent = intentOverride   // a pinned verb, or nil for the model to judge
        intentOverride = nil
        lookOverride = nil   // the choices were for this question
        Task {
            var content: [[String: Any]] = []
            var attach = evidence == .screenshot, page = ""
            // A question about the screen takes it now, for the whole answer, and shows that it did (the flash and the
            // chip): after that the person can switch away. The picture is taken beside the page read.
            let held = evidence == .none ? nil : FrozenScreen(scene: ctx)
            var seen = SeenScreen(kind: .screen, at: held?.at ?? Date(), place: SeenScreen.place(ctx))
            let maxEdge = config.maxImageLongEdge
            let capturing = Task { () -> (picture: CGImage?, failure: Error?) in
                guard let held else { return (nil, nil) }
                do {
                    let raw = try await captureDisplay(nil)
                    let picture = ScreenCapture.downscale(raw.image, maxLongEdge: maxEdge)
                    held.keep(picture: picture)
                    if generation == captureGeneration { onCaptured?(CaptureMoment(image: picture, screen: raw.screen)) }
                    return (picture, nil)
                } catch {
                    Log.info("ask: no screenshot: \(error.localizedDescription)")
                    return (nil, error)
                }
            }
            if evidence == .page, let bundle = ctx?.bundleID {
                status = "Reading the page…"
                let read = await readHeldPage(bundle)
                guard generation == captureGeneration else { finishRequest(); return }
                if let read, Self.usable(read) {
                    page = Self.pageSection(read)
                    let text = read.text()
                    held?.keep(pageText: text)
                    seen.pageText = text
                    Log.info("ask: page read attached (\(read.elements.count) things, \(Int(read.elapsed * 1_000)) ms)")
                } else {
                    attach = true   // nothing readable, such as a PDF or a canvas: a picture instead
                    Log.info("ask: page unreadable; screenshot instead")
                }
            }
            Log.info("ask: screenshot \(attach ? "attached" : "skipped") (mode \(config.screenshotMode))")
            let (picture, failure) = await capturing.value
            guard generation == captureGeneration else { finishRequest(); return }
            // Without Screen Recording the pad says so, as a pen pick's does; the question still goes.
            if let failure, case ScreenCaptureError.notPermitted? = failure as? ScreenCaptureError {
                transcript.append(ChatMessage(role: .error, text: failure.localizedDescription))
            }
            if let picture, attach, needsFreshCapture(for: ctx), let shot = ScreenCapture.encode(picture) {
                content.append(imageBlock(shot))
                lastCapture = (Date(), ctx)
                seen.pictures.append(picture)
                Log.info("ask: screenshot \(shot.width)x\(shot.height) \(shot.sizeKB)KB")
            }
            // Held only when something of the screen was kept: a picture or the page's text.
            if let held, held.picture != nil || held.pageText != nil {
                seen.held = !controlsForeground
                setSeen(seen, on: m.id)
            }
            var brief = "", facts: String?
            if briefing {
                status = "Checking this page…"
                if let b = await briefs?.brief(for: ctx, wait: 10) { brief = Prompt.brief(b); facts = b.facts }
                guard generation == captureGeneration else { finishRequest(); return }
            }
            let context = Prompt.context(ctx, recent: watcher.history, now: clock(), zone: zone) + packsSection(ctx)
            let text = context + brief + page + "\n## Question\n\(q)\n"
            content.append(["type": "text", "text": text])
            diagnoseChat(.contextReady)
            await send(content: content, ctx: ctx, title: q, messageID: m.id, facts: facts, intent: intent, held: held)
        }
    }

    /// What a pick has ready by the time its question comes: the pictures for Claude, the screen held for the answer,
    /// and the answers of the notes' checks.
    private struct PickReady {
        /// The whole screen marked where the pick was, and the crop of what was picked: blocks for Claude, and pictures.
        var full: (block: [String: Any], picture: CGImage)?
        var crop: (block: [String: Any], picture: CGImage)?
        var held: FrozenScreen?
        var seen: SeenScreen?
        var checks: [String: NoteCheckResult] = [:]
    }

    /// A pen pick waiting for its question. A circle says what, not what about it, so nothing goes to Claude until a
    /// tap or Return; meanwhile the screen is taken, the notes' checks run and the page's brief comes in.
    private struct PendingPick {
        let messageID: UUID
        let target: WandTarget
        let off: [StickyNote]
        let ctx: ScreenContext?
        let generation: Int
        let briefing: Bool
        let at: Date
        let ready: Task<PickReady?, Never>
    }
    private var pendingPick: PendingPick?
    /// The pick on the pad waiting for its question: it carries the question taps, and Return asks about it.
    @Published private(set) var pendingPickID: UUID?
    /// Bumped when the pad's input should take the keyboard, such as right after a pick.
    @Published private(set) var focusRequest = 0
    /// What is in front for a pick; tests replace it.
    lazy var sceneNow: () -> ScreenContext? = { [unowned self] in self.watcher.sample() ?? self.watcher.current }
    /// What is in front for a typed question; tests replace it.
    lazy var askScene: () -> ScreenContext? = { [unowned self] in self.watcher.current ?? self.watcher.sample() }
    /// Tells a browser someone listens while a typed question reads its page (#326 B): Chromium browsers and Firefox
    /// build a page's tree only then. The app wires the live one; the default holds nothing, so tests never touch a
    /// real browser.
    var browserHold = BrowserHold.none
    /// How long a typed question's read waits for a browser it has just held to build the page's tree, and how often
    /// it reads again meanwhile; the pen's numbers (Chrome took about 2 s on an untouched page, 12-01).
    var treeWait: TimeInterval = 3
    var treeRetry: TimeInterval = 0.25
    /// The page for a typed question, with its browser held for this read only (#326 B). A browser just told someone
    /// listens may have no tree yet: read again every `treeRetry` until the read is `usable` or `treeWait` is up. A hold
    /// that gave nothing (not a browser that needs it, or already on) reads once, as before, and lets nothing go.
    func readHeldPage(_ bundle: String) async -> PageSnapshot? {
        PageReads.shared.begin()   // for the Claude Code start line only (log-only)
        defer { PageReads.shared.end() }
        let held = browserHold.hold(bundle)
        defer { if let held { browserHold.release(held) } }
        let wait = held != nil && PageReader.treeWhenListened.contains(bundle) ? treeWait : 0
        let start = Date()
        var page = await readPage(bundle)
        var reads = 1
        while !Self.usable(page), Date().timeIntervalSince(start) + treeRetry <= wait {
            try? await Task.sleep(nanoseconds: UInt64(treeRetry * 1_000_000_000))
            page = await readPage(bundle)
            reads += 1
        }
        if held != nil { Log.info("ask: page read on a held browser (\(reads) reads, \(Int(Date().timeIntervalSince(start) * 1_000)) ms)") }
        return page
    }

    /// A read a typed question can use: something on the page, or a sheet over it (#388). The held read's retry stops on
    /// the same rule, so a sheet-only page isn't waited on.
    static func usable(_ page: PageSnapshot?) -> Bool {
        guard let page else { return false }
        return !(page.elements.isEmpty && page.sheet == nil)
    }

    /// How the page in front is read for a typed question; tests replace it so they never read a real window.
    var readPage: (_ bundleID: String) async -> PageSnapshot? = { bundle in
        await Task.detached(priority: .userInitiated) { PageReader.read(bundleID: bundle) }.value
    }
    /// What time it is, and where, for the "Now:" line of each question; tests replace them.
    var clock: () -> Date = { Date() }
    var zone: TimeZone = .current
    /// How the screen is taken; tests replace it so they never capture the real display.
    var captureDisplay: (_ containing: NSPoint?) async throws -> RawCapture = { try await ScreenCapture.captureDisplay(containing: $0) }

    /// Wand pick: the notes stuck on the target go on the pad at once, the screen is taken (a full screenshot ringed at
    /// the click, or with the ink stroke for a circled region, plus a zoomed crop), and the pad asks what about it, with
    /// the pack's questions (or general ones) as taps. A sticker asks about its note right away.
    func wandPick(_ target: WandTarget) {
        guard !busy else { status = "Still answering the last one."; return }
        guard !awaitingPurpose, !awaitingContext else { status = "Finish or discard Watch Me before using the pen."; return }
        dropPendingPick()   // a new pick replaces one still waiting for its question
        shell.expanded = true
        // Its kind from the start (the label says circled or pointed); what was seen fills in when the screen is taken.
        let pick = ChatMessage(role: .wand, text: target.shortLabel,
                               seen: SeenScreen(kind: target.isRegion ? .circled : .pointed, at: Date(), place: SeenScreen.place(nil)))
        transcript.append(pick)
        // What people wrote comes first, at once and labelled: on this control, then for things not on screen.
        let off = Array(target.notOnScreen.prefix(5))
        var rows: [String: UUID] = [:]
        for n in target.notes {
            let row = ChatMessage(role: .note, text: n.text, meta: n.peopleSay(), warning: n.isWarning)
            rows[n.id] = row.id
            transcript.append(row)
        }
        for n in off {
            let place = target.furtherDown.contains(n.id) ? "further down the page" : "not on your screen"
            transcript.append(ChatMessage(role: .note, text: n.text, meta: "For \(n.anchor.controlSummary), \(place) · " + n.peopleSay(),
                                          warning: n.isWarning))
        }
        let ctx = sceneNow()
        let generation = captureGeneration
        // Only the notes on what was pointed at run their checks; a note elsewhere is checked when its sticker is picked.
        let checked = target.notes.filter { $0.check != nil }
        notesUsage?.record("pick", counts: ["onTarget": target.notes.count, "notOnScreen": target.notOnScreen.count, "checks": checked.count],
                           tags: ["kind": target.isRegion ? "circle" : target.named != nil ? "sticker" : "point"],
                           notes: (target.notes + off).map(\.id))

        let briefing = briefs?.source(for: ctx) != nil
        if briefing { briefs?.prefetch(ctx) }

        let picked = Date()
        // A page whose brief is already in shows its own answer on the pick at once, before anything else.
        if briefing, let glance = briefs?.kept(for: ctx)?.glance { showGlance(glance, on: pick.id, pickedAt: picked) }
        let ready = Task { await self.prepare(pick: pick.id, target: target, ctx: ctx, generation: generation, rows: rows, checked: checked,
                                              briefing: briefing, pickedAt: picked) }
        pendingPick = PendingPick(messageID: pick.id, target: target, off: off, ctx: ctx, generation: generation,
                                  briefing: briefing, at: picked, ready: ready)
        if target.named != nil { answerPick(nil); return }   // a sticker: the note is what it's about
        pendingPickID = pick.id
        suggestions = Prompt.penQuestions(packs: registry.select(for: ctx).active)
        status = ""
        focusRequest += 1
    }

    /// The question for the pick waiting on the pad: a tap, the person's own words, or nil for Return on its own, which
    /// asks for the short identify-and-explain. One model turn, with everything the pick has ready.
    func answerPick(_ question: String?) {
        guard let pick = pendingPick, !chatBusy else { return }
        pendingPick = nil
        pendingPickID = nil
        suggestions = []
        let q = question?.trimmingCharacters(in: .whitespacesAndNewlines)
        let asked = q?.isEmpty == false ? q : nil
        if let asked, let i = transcript.firstIndex(where: { $0.id == pick.messageID }) { transcript[i].asked = asked }
        chatBusy = true
        Task {
            status = "Looking…"
            guard let ready = await pick.ready.value, pick.generation == captureGeneration else { status = ""; finishRequest(); return }
            var brief = "", facts: String?
            if pick.briefing {
                status = "Checking this page…"
                if let b = await briefs?.brief(for: pick.ctx, wait: 10) { brief = Prompt.brief(b); facts = b.facts }
                guard pick.generation == captureGeneration else { status = ""; finishRequest(); return }
            }
            let target = pick.target, ctx = pick.ctx
            let sent = Set((target.notes + pick.off).map(\.id))
            let elsewhere = registry.notes(for: ctx).filter { !sent.contains($0.id) }
            let text = Prompt.context(ctx, recent: watcher.history, now: clock(), zone: zone) + packsSection(ctx, notes: false) + brief + "\n"
                + Prompt.wandInstruction(target: target, ctx: ctx, question: asked)
                + Prompt.notes(onTarget: target.notes, notOnScreen: pick.off, furtherDown: target.furtherDown, elsewhere: elsewhere,
                               checks: ready.checks)
            // With the page's brief in hand, the crop is enough and the pack's tools have already run: one lean turn.
            let lean = !brief.isEmpty
            let pictures = lean ? [ready.crop ?? ready.full].compactMap { $0 } : [ready.full, ready.crop].compactMap { $0 }
            var content = pictures.map(\.block)
            content.append(["type": "text", "text": text])
            if var seen = ready.seen {
                seen.pictures = pictures.map(\.picture)
                seen.pending = false
                setSeen(seen, on: pick.messageID)
            }
            let asking = Date()
            await send(content: content, ctx: ctx, title: asked ?? target.shortLabel, allowsControl: false, packScripts: !lean,
                       facts: facts, pen: true, held: ready.held, seenOn: pick.messageID)
            let firstWords = firstWordsAt.map { Self.seconds($0.timeIntervalSince(asking)) } ?? "none"
            Log.info("pen: picked→asked \(Self.seconds(asking.timeIntervalSince(pick.at))), asked→first words \(firstWords), "
                     + "asked→answered \(Self.seconds(Date().timeIntervalSince(asking))), brief \(lean ? "in" : "none"), pictures \(pictures.count)")
        }
    }

    private static func seconds(_ t: TimeInterval) -> String { String(format: "%.1fs", t) }

    /// The page brief's own answer on the pick, unless it is already there.
    private func showGlance(_ glance: PageGlance, on pick: UUID, pickedAt: Date) {
        guard let i = transcript.firstIndex(where: { $0.id == pick }) else { return }
        guard !transcript[(i + 1)...].contains(where: { $0.role == .glance }) else { return }
        transcript.append(ChatMessage(role: .glance, text: glance.plainText, glance: glance))
        Log.info("pen: glance on the pick \(Int(Date().timeIntervalSince(pickedAt) * 1000)) ms after it")
    }

    /// Esc, Never mind or Done: the pick stops waiting for its question. One the page's brief answered stays on the pad
    /// (Done); any other goes, with what it put there (Never mind). Nothing was sent either way.
    func dismissPick() {
        guard pendingPick != nil else { return }
        dropPendingPick()
        status = ""
    }

    /// A pick the page's brief already answered stays on the pad when a new pick replaces it (only its chip goes:
    /// nothing was sent); otherwise the waiting pick goes, with everything it put on the pad.
    private func dropPendingPick(keepAnswered: Bool = true) {
        guard let pick = pendingPick else { return }
        pendingPick = nil
        pendingPickID = nil
        pick.ready.cancel()
        suggestions = []
        guard let i = transcript.firstIndex(where: { $0.id == pick.messageID }) else { return }
        if keepAnswered, transcript[(i + 1)...].contains(where: { $0.role == .glance }) {
            transcript[i].seen = nil
            return
        }
        // The waiting pick is the newest thing on the pad: it and everything after it are its own.
        transcript.removeSubrange(i...)
    }

    /// Everything a pick needs from the screen and the notes, from the moment of the pick: the screen taken (with the
    /// capture moment and the chip), and each check's answer under its note. Nil when the pad was cleared meanwhile.
    private func prepare(pick: UUID, target: WandTarget, ctx: ScreenContext?, generation: Int, rows: [String: UUID],
                         checked: [StickyNote], briefing: Bool, pickedAt: Date) async -> PickReady? {
        var ready = PickReady()
        // On the pad while the pick is: a dropped or cleared pick leaves nothing behind.
        func onPad() -> Bool { generation == captureGeneration && transcript.contains { $0.id == pick } }
        var seen = SeenScreen(kind: target.isRegion ? .circled : .pointed, at: Date(), place: SeenScreen.place(ctx), pending: true)
        do {
            let raw = try await captureDisplay(target.screenPoint)
            guard onPad() else { return nil }
            let full = ScreenCapture.downscale(raw.image, maxLongEdge: config.maxImageLongEdge)
            ready.held = FrozenScreen(scene: ctx, at: seen.at, picture: full)
            let f = CGFloat(full.width) / CGFloat(raw.image.width)
            let picked: NSRect
            if let stroke = target.stroke, let region = target.region {
                picked = region
                let pts = stroke.map { raw.imagePoint($0) }
                let annotated = ScreenCapture.annotate(full, stroke: pts.map { CGPoint(x: $0.x * f, y: $0.y * f) })
                if let shot = ScreenCapture.encode(annotated) { ready.full = (imageBlock(shot), annotated) }
                let tl = raw.imagePoint(NSPoint(x: region.minX, y: region.maxY))
                let rect = CGRect(x: tl.x, y: tl.y, width: region.width * raw.pixelsPerPoint, height: region.height * raw.pixelsPerPoint)
                let pad = max(40 * raw.pixelsPerPoint, CGFloat(min(raw.image.width, raw.image.height)) * 0.04)
                if let cropped = ScreenCapture.crop(raw.image, around: rect, padding: pad, maxLongEdge: 1568), let shot = ScreenCapture.encode(cropped) {
                    ready.crop = (imageBlock(shot), cropped)
                }
                Log.info("wand: region \(Int(rect.width))x\(Int(rect.height))px")
            } else {
                let p = raw.imagePoint(target.screenPoint)
                let annotated = ScreenCapture.annotate(full, ringAt: CGPoint(x: p.x * f, y: p.y * f))
                if let shot = ScreenCapture.encode(annotated) { ready.full = (imageBlock(shot), annotated) }
                let cropSize = CGSize(width: 900 * raw.pixelsPerPoint / 2, height: 560 * raw.pixelsPerPoint / 2)
                if let cropped = ScreenCapture.crop(raw.image, around: p, size: cropSize), let shot = ScreenCapture.encode(cropped) {
                    ready.crop = (imageBlock(shot), cropped)
                }
                picked = NSRect(x: target.screenPoint.x - 225, y: target.screenPoint.y - 140, width: 450, height: 280)
                Log.info("wand: point \(Int(p.x)),\(Int(p.y))")
            }
            onCaptured?(CaptureMoment(image: full, screen: raw.screen, region: picked))
            seen.pictures = [ready.full?.picture, ready.crop?.picture].compactMap { $0 }
            seen.held = !controlsForeground
            ready.seen = seen
            setSeen(seen, on: pick)
            lastCapture = (Date(), ctx)
        } catch {
            guard onPad() else { return nil }
            transcript.append(ChatMessage(role: .error, text: error.localizedDescription))
            Log.info("wand: capture failed: \(error.localizedDescription)")
        }

        // The checks run as you, all at once, each stopped at its time limit; each answer goes right under its note.
        if !checked.isEmpty {
            let checker = NoteChecker(registry: registry)
            let results = await withTaskGroup(of: (String, NoteCheckResult)?.self) { group in
                for note in checked {
                    guard let check = note.check else { continue }
                    group.addTask { @MainActor in (note.id, await checker.run(check, context: ctx)) }
                }
                var out: [(String, NoteCheckResult)] = []
                for await result in group { if let result { out.append(result) } }
                return out
            }
            guard onPad() else { return nil }
            for note in checked {
                guard let result = results.first(where: { $0.0 == note.id })?.1 else { continue }
                ready.checks[note.id] = result
                let row = ChatMessage(role: .check, text: result.line, holds: result.verdict == .holds ? true : result.verdict == .fails ? false : nil)
                if let id = rows[note.id], let index = transcript.firstIndex(where: { $0.id == id }) { transcript.insert(row, at: index + 1) }
                else { transcript.append(row) }
                notesUsage?.record("check", counts: ["ms": result.milliseconds], tags: ["script": result.script, "result": result.verdict.rawValue],
                                   notes: [note.id])
            }
        }
        // The brief still running when the pick came: its answer joins the pick as soon as it's in.
        if briefing, let glance = await briefs?.brief(for: ctx, wait: 10)?.glance {
            guard onPad() else { return nil }
            showGlance(glance, on: pick, pickedAt: pickedAt)
        }
        return ready
    }

    // MARK: notes

    /// A note written with the pen: into the first active pack for the scene, or a pack made for it.
    func saveNote(_ note: StickyNote) {
        let ctx = watcher.current ?? watcher.sample()
        Task {
            do {
                let place = try await notes.keep(note, appName: ctx?.appName)
                status = "Note kept"
                notesUsage?.record("note_kept", tags: ["kind": note.kind, "check": note.check == nil ? "no" : "yes"], notes: [note.id])
                Log.info("notes: kept \(note.kind) on \(note.anchor.summary) in \(place)")
                onNotesChanged?()
            } catch {
                shell.expanded = true
                transcript.append(ChatMessage(role: .error, text: "Could not keep the note: \(error.localizedDescription)"))
            }
        }
    }

    func deleteNote(_ id: String) {
        do {
            try notes.remove(id)
            status = "Note removed"
            notesUsage?.record("note_removed", notes: [id])
            onNotesChanged?()
        }
        catch { transcript.append(ChatMessage(role: .error, text: "Could not remove the note: \(error.localizedDescription)")) }
    }

    // MARK: internals

    /// What a typed question takes from the screen: nothing, the page's text, or a picture. In a browser a question
    /// about the screen gets the page itself, read through Accessibility, which is exact on small text, numbers and
    /// links and sends no image; a picture only when the question is about how something looks. Other apps, and the
    /// "always" setting, keep the picture; "never" takes nothing. The model can always ask for a picture with
    /// look_at_screen, or for the page with read_screen.
    enum ScreenEvidence: Equatable { case none, page, screenshot }

    /// What a typed question will take from the screen: the person's choice when they made one (the input's "Looks at"
    /// line); else the guess from the question's words and the screenshot setting.
    func evidence(for question: String, ctx: ScreenContext?) -> ScreenEvidence {
        switch lookOverride {
        case false?:
            return .none
        case true?:
            if let id = ctx?.bundleID, ContextWatcher.browserBundles.contains(id), !Self.soundsVisual(question) { return .page }
            return .screenshot
        case nil:
            return Self.evidence(for: question, mode: config.screenshotMode, bundleID: ctx?.bundleID)
        }
    }

    /// The line over the input: whether the question being written will take the screen, and what is in front. Nil when
    /// a typed question can't take it (a pick or Watch Me is waiting) or nothing is in front.
    func lookLine(for question: String) -> (looks: Bool, text: String)? {
        guard pendingPickID == nil, !awaitingPurpose, !awaitingContext, pendingDraft == nil,
              let scene = inFront else { return nil }
        let looks = evidence(for: question, ctx: scene) != .none
        return (looks, looks ? "Looks at \(Self.sceneName(scene))" : "Doesn't look at your screen")
    }

    /// A click on the line: the other way, for this question.
    func toggleLook(for question: String) {
        guard let line = lookLine(for: question) else { return }
        lookOverride = !line.looks
    }

    /// Whether the line over the input offers the three verbs: not while a card is discussed, or a pick or Watch Me is
    /// waiting, since those messages aren't a request of their own.
    var offersIntents: Bool {
        pendingPickID == nil && !awaitingPurpose && !awaitingContext && pendingDraft == nil
    }

    /// A click on a verb pins it for the next message; clicking the pinned one lets the model judge again.
    func pinIntent(_ intent: Intent) {
        intentOverride = intentOverride == intent ? nil : intent
    }

    /// The window's title in quotes, shortened; the app's name when it has none.
    static func sceneName(_ ctx: ScreenContext) -> String {
        let title = ctx.windowTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return ctx.appName }
        return "“" + (title.count > 40 ? String(title.prefix(39)) + "…" : title) + "”"
    }

    static func evidence(for question: String, mode: String, bundleID: String?) -> ScreenEvidence {
        switch mode {
        case "never": return .none
        case "always": return .screenshot
        default:
            guard soundsScreenRelated(question) else { return .none }
            if let bundleID, ContextWatcher.browserBundles.contains(bundleID), !soundsVisual(question) { return .page }
            return .screenshot
        }
    }

    /// The question is about how something looks, which only a picture shows.
    static func soundsVisual(_ q: String) -> Bool {
        let t = " " + q.lowercased().replacingOccurrences(of: "[^a-z0-9' ]", with: " ", options: .regularExpression) + " "
        let cues = [" look at", " looks ", " look like", " looking ", " colour", " color", " chart", " graph", " plot ", " diagram",
                    " image", " picture", " photo", " screenshot", " layout", " design", " font", " logo", " icon", " style",
                    " aligned", " alignment", " overlap", " blurry", " visual", " appearance", " map "]
        return cues.contains { t.contains($0) }
    }

    /// The page in front, as the question's context: what it says and what can be clicked, and how to see it instead.
    static func pageSection(_ page: PageSnapshot) -> String {
        "\n## The page in front (read through Accessibility, not a picture)\n"
            + "If the question is about how something looks, call look_at_screen to see it.\n\n"
            + page.text(limit: 12_000)
    }

    /// Cheap intent guess for typed questions: deictic words and UI nouns mean "about the screen".
    static func soundsScreenRelated(_ q: String) -> Bool {
        let t = " " + q.lowercased().replacingOccurrences(of: "[^a-z0-9' ]", with: " ", options: .regularExpression) + " "
        if t.split(separator: " ").count <= 3 { return true }   // "why?", "and this?", "what now" refer to the screen
        let cues = [" this ", " that ", " these ", " those ", " here ", " it ", " its ", " screen", " page", " button", " field",
                    " form", " tab ", " menu", " dialog", " popup", " error", " message", " window", " greyed", " grayed",
                    " disabled", " highlighted", " selected", " why is", " why can't", " why cant", " why does", " what does",
                    " what is this", " what's this", " where is", " where's", " which one", " on my screen", " in front of me",
                    " cell", " column", " row ", " sheet", " formula", " dropdown", " checkbox", " link", " icon"]
        return cues.contains { t.contains($0) }
    }

    /// The look_at_screen tool: the screen as it was when they asked, while the answer holds it; else a fresh
    /// screenshot, shown with the capture moment. Either way the question's chip gets the picture.
    private func lookAtScreen(_ ctx: ScreenContext?, generation: Int, held: FrozenScreen? = nil, seenOn: UUID? = nil) async -> ToolResult {
        if let held, let picture = held.picture, let shot = ScreenCapture.encode(picture) {
            addSeen(picture: picture, on: seenOn, ctx: ctx)
            Log.info("look_at_screen: as asked \(Int(Date().timeIntervalSince(held.at)))s ago, \(shot.width)x\(shot.height) \(shot.sizeKB)KB")
            return .blocks([["type": "text", "text": held.pictureLine], imageBlock(shot)])
        }
        do {
            let raw = try await captureDisplay(nil)
            let picture = ScreenCapture.downscale(raw.image, maxLongEdge: config.maxImageLongEdge)
            guard let shot = ScreenCapture.encode(picture) else {
                return .text("Could not encode the screenshot.", isError: true)
            }
            if generation == captureGeneration { lastCapture = (Date(), ctx) }
            onCaptured?(CaptureMoment(image: picture, screen: raw.screen))
            held?.keep(picture: picture)
            addSeen(picture: picture, on: seenOn, ctx: ctx)
            Log.info("look_at_screen: \(shot.width)x\(shot.height) \(shot.sizeKB)KB")
            return .blocks([imageBlock(shot)])
        } catch { return .text(error.localizedDescription, isError: true) }
    }

    /// The read_screen tool: while the answer holds the screen, the window in front when they asked (`FrozenScreen.read`);
    /// else the window in front now.
    private func readScreen(held: FrozenScreen?, seenOn: UUID?, ctx: ScreenContext?) async -> ToolResult {
        guard let held else {
            let result = await ScreenText.readFrontmost()
            if !result.isError, let text = result.content as? String { addSeen(pageText: text, on: seenOn, ctx: ctx) }
            return result
        }
        let (result, kept) = await held.read(now: watcher.sample()) { await ScreenText.readFrontmost() }
        if let kept { addSeen(pageText: kept, on: seenOn, ctx: ctx) }
        return result
    }

    /// Whether an answer now could take the mouse and keyboard on the person's own screen: control on, in the
    /// foreground lane. Such an answer has to see what its actions did, so it doesn't hold the screen.
    private var controlsForeground: Bool {
        config.allowControl && desktop != nil && !watching && !backgroundControl
    }

    private func setSeen(_ seen: SeenScreen, on id: UUID?) {
        guard let id, let i = transcript.firstIndex(where: { $0.id == id }) else { return }
        transcript[i].seen = seen
    }

    /// Adds what a look during the answer showed Claude to the question's chip, starting one if it has none.
    private func addSeen(picture: CGImage? = nil, pageText: String? = nil, on id: UUID?, ctx: ScreenContext?) {
        guard let id, let i = transcript.firstIndex(where: { $0.id == id }) else { return }
        var seen = transcript[i].seen ?? SeenScreen(kind: .screen, at: Date(), place: SeenScreen.place(ctx))
        if let picture, !seen.pictures.contains(where: { $0 === picture }) { seen.pictures.append(picture) }
        if let pageText { seen.pageText = pageText }
        transcript[i].seen = seen
    }

    private func needsFreshCapture(for ctx: ScreenContext?) -> Bool {
        guard config.screenshotReuseSeconds > 0, let last = lastCapture else { return true }
        if Date().timeIntervalSince(last.at) > config.screenshotReuseSeconds { return true }
        if let a = last.scene, let b = ctx { return !a.sameScene(as: b) }
        return true
    }

    private func imageBlock(_ shot: Screenshot) -> [String: Any] {
        ["type": "image", "source": ["type": "base64", "media_type": shot.mediaType, "data": shot.data.base64EncodedString()]]
    }

    func packsSection(_ ctx: ScreenContext?, notes: Bool = true) -> String {
        PackContextProvider.context(for: ctx, registry: registry, docsLimit: config.docsStuffLimitChars,
                                    includeNotes: notes).promptSection
    }

    /// Tests stand in their own connection.
    func useConnection(_ connection: any ConversationClient) { client = connection }

    /// Re-create the API client after settings change.
    func reconfigure(_ newConfig: Config) {
        // Keep the visible conversation while dropping provider-specific tools and image state.
        if newConfig.connectionMode != config.connectionMode {
            captureGeneration += 1
            execution.conversation.retainTextForProviderChange()
            lastCapture = nil
        }
        config = newConfig
        backgroundControl = newConfig.controlInBackground
        client = ConversationBackend.make(config: newConfig)
        objectWillChange.send()
    }

    /// Set by the app; nil in headless runs without control.
    var control: ComputerController? { desktop?.control }

    /// `allowsControl: false` keeps the mouse and keyboard out of a request that only reads and explains.
    /// `held` is the screen as it was when the person asked: the answer's looks use it unless the answer controls the
    /// foreground. `seenOn` is the question whose chip shows what Claude was shown (the typed question by default).
    /// `packScripts: false` leaves the pack's tools out (their brief is already in the request), `facts` is what the
    /// page's brief found, for the pack's tools (`NOTELING_FACTS`), and `pen` runs the turn on the pen's model and
    /// effort (`Config.penModel`, `penEffort`). `intent` is the verb the person pinned for this message: it fixes the
    /// tools (Explain has neither control nor teaching, Teach only teaching, Do control) and tells the model; nil
    /// leaves the model to judge from the words, with every tool it may have.
    func send(content: [[String: Any]], ctx: ScreenContext?, title: String, messageID: UUID? = nil, allowsControl: Bool = true,
              packScripts: Bool = true, facts: String? = nil, pen: Bool = false, intent: Intent? = nil, held: FrozenScreen? = nil,
              seenOn: UUID? = nil) async {
        guard let client else {
            transcript.append(ChatMessage(role: .error, text: ConversationBackend.setupMessage(config: config)))
            finishRequest()
            return
        }
        chatBusy = true
        suggestions = []
        status = "Thinking…"
        let continuing = self.continuing   // Keep going's window, for this request only (#306)
        self.continuing = nil
        // A pen question is a short glance: it runs on the pen's model and effort, then the connection goes back.
        let switchable = client as? ModelSwitchable
        let usual = (model: switchable?.model, effort: client.effort)
        if pen {
            let penModel = config.penModel.trimmingCharacters(in: .whitespacesAndNewlines)
            if !penModel.isEmpty { switchable?.model = penModel }
            client.effort = (switchable?.model ?? "").lowercased().hasPrefix("claude-haiku") ? "" : config.penEffort
        }
        defer {
            if pen {
                if let model = usual.model { switchable?.model = model }
                client.effort = usual.effort
            }
        }
        let controlAllowed = allowsControl && intent != .explain && intent != .teach && config.allowControl && desktop != nil && !watching
        // The answer shows on the pad as it is written (when the connection can), at most about twelve times a second.
        // Not yet for a turn that may control the computer: its work moves to the task screen.
        let streams = controlAllowed ? nil : client as? StreamsText
        // Taken now: a Clear (or a change of connection) while it writes makes what comes after belong to a gone turn.
        let turn = captureGeneration
        let writing = PartialText { [weak self] text in self?.showWriting(text, turn: turn) }
        writingID = nil
        firstWordsAt = nil
        streams?.onText = { text in writing.put(text) }
        defer {
            streams?.onText = nil
            writing.cancel()
        }
        let background = controlAllowed && backgroundControl
        let id = UUID()
        requestMessageID = messageID
        defer { requestMessageID = nil }
        let generation = captureGeneration
        var task: TaskExecution?
        do {
            let plan = TaskPlan(content: content, prepareImages: true, prepare: { [self] in
                let holding = controlAllowed && !background ? nil : held
                let chip = seenOn ?? messageID
                let capture: () async -> ToolResult = { [weak self] in
                    guard let self else { return .text("unavailable", isError: true) }
                    return await self.lookAtScreen(ctx, generation: generation, held: holding, seenOn: chip)
                }
                let read: () async -> ToolResult = { [weak self] in
                    guard let self else { return .text("unavailable", isError: true) }
                    return await self.readScreen(held: holding, seenOn: chip, ctx: ctx)
                }
                let words = intentWords
                let wanted = Prompt.intents(words, pinned: intent) + holdings()
                let teaching = intent == .explain || intent == .act ? [] : (showMe?.routes(context: ctx, words: words) ?? [])
                let sourceRoutes = (folderJobs?.routes() ?? []) + teaching + extraRoutes()
                if controlAllowed, let desktop {
                    return try await desktop.prepare(id: id, registry: registry, context: ctx, background: background,
                                                     title: title, systemExtra: wanted,
                                                     keepGoing: continuing != nil, keepGoingWindow: continuing?.window, facts: facts, additionalRoutes: sourceRoutes,
                                                     recall: recall, lookAtScreen: capture, readScreen: read)
                }
                let router = try ExecutionTools.make(registry: registry, context: ctx, control: nil, background: false,
                                                     packScripts: packScripts, facts: facts, additionalRoutes: sourceRoutes,
                                                     recall: recall, lookAtScreen: capture, readScreen: read)
                // Control is off: a request to do something is told how to turn it on, unless this turn couldn't do
                // things anyway (a pen glance, or a pinned Explain or Teach).
                let noControl = pen || intent == .explain || intent == .teach || config.allowControl ? "" : Prompt.noControl
                return PreparedExecution(system: Prompt.system + wanted + noControl, router: router)
            })
            let onStatus: (String) -> Void = { [weak self] value in
                guard let self, !self.backgroundTaskRunning else { return }
                self.status = value
            }
            let result: ExecutionResult
            diagnoseChat(.executionStarted)
            if let desktop {
                let handle = try desktop.executor.begin(
                    TaskRequest(id: id, title: title, presentation: .conversation), coordinator: execution,
                    onPromoted: { [weak self] in self?.backgroundTaskDidBegin() })
                task = handle
                result = try await handle.run(plan, client: client, onStatus: onStatus)
            } else {
                // Headless conversations have no desktop or task panel lifetime to manage.
                result = try await execution.run(client: client, content: plan.content,
                    prepareImages: plan.prepareImages, prepare: plan.prepare, onStatus: onStatus)
            }
            diagnoseChat(.executionReturned)
            writing.cancel()   // the finished answer replaces what was written so far
            completeExecution(result, task: task)
        } catch {
            task?.finish(outcome: .failed, text: error.localizedDescription, elapsed: 0)
            if let taskNoticeID { transcript.removeAll { $0.id == taskNoticeID } }
            taskNoticeID = nil
            transcript.append(ChatMessage(role: .error, text: error.localizedDescription))   // in the chat as well as the task window
            status = ""
        }
        finishRequest()
    }

    /// Chat interprets its response; the executor owns any promoted task's result.
    func completeExecution(_ result: ExecutionResult, task: TaskExecution?) {
        let wasTask = task?.isPresented == true
        if let task {
            switch result.outcome {
            case .reply(let reply):
                // The task files it by how the turn ended: a turn a failed computer action stopped didn't finish,
                // whatever the reply says (#268), nor did one cut at its step limit or by a timeout (#306).
                task.finish(reply: Self.splitSuggestions(reply.text).0, ended: reply.ended, elapsed: result.elapsed)
            case .cancelled: task.finish(outcome: .stopped, text: "Stopped.", elapsed: result.elapsed)
            case .failed(let error): task.finish(outcome: .failed, text: error.localizedDescription, elapsed: result.elapsed)
            }
        }
        presentExecutionResult(result, wasTask: wasTask, report: wasTask ? desktop?.tasks.history.first?.report : nil)
    }

    /// The result lands in the chat, a task's too: its answer as the assistant's, then a line with the last view of the
    /// window it worked in and how it went. The task window keeps its own copy, so a chat cleared mid-run loses nothing.
    func presentExecutionResult(_ result: ExecutionResult, wasTask: Bool = false, report: TaskReport? = nil) {
        diagnoseChat(.presentationStarted)
        defer { diagnoseChat(.transcriptUpdated) }
        if let taskNoticeID { transcript.removeAll { $0.id == taskNoticeID } }
        taskNoticeID = nil
        let written = writingID.flatMap { id in transcript.firstIndex { $0.id == id } }
        writingID = nil
        guard result.accepted else {
            if let written { transcript.remove(at: written) }
            status = ""
            return
        }
        switch result.outcome {
        case .reply(let reply):
            let (text, tabs) = Self.splitSuggestions(reply.text)
            if let written { transcript[written].text = text }
            else { transcript.append(ChatMessage(role: .assistant, text: text)) }
            suggestions = reviewTabs(tabs) + takeSourceTabs(excluding: tabs)
            let secs = String(format: "%.1f", result.elapsed)
            status = "\(reply.inputTokens) in · \(reply.outputTokens) out · \(reply.toolCalls) tool call\(reply.toolCalls == 1 ? "" : "s") · \(secs)s"
            Log.info("reply: \(reply.outputTokens) out, \(reply.inputTokens) in (cache read \(reply.cacheRead)), \(reply.toolCalls) tool calls, \(secs)s")
        case .cancelled:
            if let written { transcript[written].text += "\n\n_Stopped._" }
            else { transcript.append(ChatMessage(role: .assistant, text: "Stopped.")) }
            suggestions = reviewTabs([]) + takeSourceTabs(excluding: [])
            status = ""
        case .failed(let error):
            transcript.append(ChatMessage(role: .error, text: error.localizedDescription))
            suggestions = reviewTabs([]) + takeSourceTabs(excluding: [])
            status = ""
            Log.info("error: \(error.localizedDescription)")
        }
        // A task's answer gets its line: how it went, where, how long, with the last view of the window it worked in.
        if wasTask, let report { transcript.append(ChatMessage(role: .receipt, text: report.line, image: report.image, task: report.id)) }
    }

    // MARK: saved jobs

    /// A job tool ran or turned on a job: a factual line on the pad, and a way to see it in Jobs.
    private func jobChanged(_ receipt: String) {
        transcript.append(ChatMessage(role: .receipt, text: receipt))
        if !pendingSourceTabs.contains(Self.openJobsTab) { pendingSourceTabs.append(Self.openJobsTab) }
    }

    /// The tabs saved-job tools asked for during this turn, handed out once.
    private func takeSourceTabs(excluding shown: [String]) -> [String] {
        defer { pendingSourceTabs = [] }
        return pendingSourceTabs.filter { !shown.contains($0) }
    }

    private func finishRequest() {
        chatBusy = false
        continuing = nil
        onTurnEnd?()
        diagnoseChat(.requestFinished)
    }

    /// Record transition metadata without retaining the conversation or source contents.
    private func diagnoseChat(_ phase: MainThreadDiagnostics.Phase) {
        let characters = transcript.reduce(0) { $0 + $1.text.utf8.count }
        MainThreadDiagnostics.shared.mark(phase, itemCount: transcript.count, characterCount: characters)
        let longest = transcript.map { $0.text.utf8.count }.max() ?? 0
        let lines = transcript.reduce(0) { $0 + $1.text.reduce(1) { $1 == "\n" ? $0 + 1 : $0 } }
        Log.info("[chat] turn=\(diagnosticTurnID?.uuidString ?? "none") phase=\(phase.rawValue) messages=\(transcript.count) bytes=\(characters) longest=\(longest) lines=\(lines) notes=\(Note.group(transcript).count) tabs=\(suggestions.count) busy=\(chatBusy) size=\(Int(shell.cardSize.width))x\(Int(shell.cardSize.height))")
    }

    /// The answer so far on the pad, while it is being written: never the Suggestions line, even half written. Nothing
    /// from a turn the pad has been cleared of since it was sent.
    private func showWriting(_ text: String, turn: Int) {
        guard turn == captureGeneration, chatBusy, !backgroundTaskRunning else { return }
        let shown = Self.writingText(text)
        guard !shown.isEmpty else { return }   // a new round starts empty: keep what is there until it writes
        if firstWordsAt == nil { firstWordsAt = Date() }
        status = "Writing…"
        if let id = writingID, let i = transcript.firstIndex(where: { $0.id == id }) {
            transcript[i].text = shown
            return
        }
        let m = ChatMessage(role: .assistant, text: shown)
        writingID = m.id
        transcript.append(m)
    }

    static func writingText(_ text: String) -> String {
        var lines = splitSuggestions(text).0.components(separatedBy: "\n")
        if let last = lines.last?.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "*")).lowercased(),
           !last.isEmpty, "suggestions:".hasPrefix(last) {
            lines.removeLast()
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func splitSuggestions(_ text: String) -> (String, [String]) {
        var lines = text.components(separatedBy: "\n")
        while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeLast() }
        guard let last = lines.last?.trimmingCharacters(in: .whitespaces),
              let range = last.range(of: #"^\**Suggestions\**:\s*"#, options: [.regularExpression, .caseInsensitive]) else { return (text, []) }
        let items = last[range.upperBound...].split(separator: "|")
            .map { $0.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "*_")) }
            .filter { !$0.isEmpty }
        lines.removeLast()
        return (lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines), Array(items.prefix(3)))
    }
}

/// The latest text from a connection writing an answer, handed to the main thread at most about twelve times a
/// second; whatever came in between is skipped, since each piece is the whole answer so far.
final class PartialText: @unchecked Sendable {
    private let lock = NSLock()
    private var latest: String?
    private var scheduled = false
    private var cancelled = false
    private let deliver: @MainActor (String) -> Void

    init(deliver: @escaping @MainActor (String) -> Void) { self.deliver = deliver }

    func put(_ text: String) {
        lock.lock()
        defer { lock.unlock() }
        guard !cancelled else { return }
        latest = text
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [self] in flush() }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        latest = nil
        lock.unlock()
    }

    private func flush() {
        lock.lock()
        let text = cancelled ? nil : latest
        latest = nil
        scheduled = false
        lock.unlock()
        guard let text else { return }
        MainActor.assumeIsolated { deliver(text) }
    }
}
