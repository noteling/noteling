import AppKit
import Combine
import SwiftUI

@MainActor final class BackgroundTaskPanelController: NSObject, NSWindowDelegate {
    private let store: BackgroundTaskStore
    private let panel: BackgroundTaskPanel
    private var observation: AnyCancellable?
    private var focusObservation: AnyCancellable?
    private var screenObservation: NSObjectProtocol?
    private var hiddenForForegroundGrant = false
    private var requestedVisible = false
    private var expanded = false
    private var positioned = false
    private var adjustingFrame = false
    private let placement = FloatingWindowPlacement("backgroundTasks", anchor: .topRight)

    init(store: BackgroundTaskStore, hideFromScreenShare: Bool) {
        self.store = store
        panel = BackgroundTaskPanel(hideFromScreenShare: hideFromScreenShare)
        super.init()
        if let frame = placement.restore(size: panel.frame.size) {
            panel.setFrame(frame, display: false)
            positioned = true
        }
        panel.delegate = self
        panel.contentView = NSHostingView(rootView: BackgroundTaskPanelView(store: store, feed: store.feed,
            onDragFinished: { [weak self] _ in self?.finishedDragging() }))
        observation = store.$isVisible.combineLatest(store.$isExpanded)
            // Published emits before storing its value. Resizing synchronously can force SwiftUI
            // to lay out the old compact body, leaving a completed task blank until another update.
            .receive(on: RunLoop.main)
            .sink { [weak self] visible, expanded in
                guard let self else { return }
                self.requestedVisible = visible
                self.expanded = expanded
                self.updatePanel()
            }
        focusObservation = store.explicitOpenRequests.receive(on: RunLoop.main).sink { [weak self] in
            guard let self, self.store.isVisible, !self.hiddenForForegroundGrant else { return }
            // A deliberate Open can accept keyboard focus without activating Noteling or its chat.
            // Do not retain this intent: restoring the panel after a mouse grant must stay passive.
            self.requestedVisible = self.store.isVisible
            self.expanded = self.store.isExpanded
            self.updatePanel()
            self.panel.makeKeyAndOrderFront(nil)
        }
        screenObservation = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.updatePanel() }
        }
    }

    func setHiddenForForegroundGrant(_ hidden: Bool) {
        hiddenForForegroundGrant = hidden
        updatePanel()
    }

    func updateSharing(_ hideFromScreenShare: Bool) {
        panel.sharingType = hideFromScreenShare ? .none : .readOnly
    }

    /// A handoff can animate toward the dock before the visibility subscriber runs.
    var landingFrame: NSRect? {
        guard let visible = presentationScreen?.visibleFrame else { return nil }
        if positioned { return clamped(panel.frame, to: visible) }
        return NSRect(x: visible.maxX - 340, y: visible.maxY - 104, width: 320, height: 84)
    }

    func close() {
        observation?.cancel()
        observation = nil
        focusObservation?.cancel()
        focusObservation = nil
        if let screenObservation { NotificationCenter.default.removeObserver(screenObservation) }
        screenObservation = nil
        panel.orderOut(nil)
        panel.close()
    }

    func windowDidMove(_ notification: Notification) {
        // Allow the drag to cross between displays; constrain the final position after mouse-up.
        guard !adjustingFrame, NSEvent.pressedMouseButtons == 0 else { return }
        finishedDragging()
    }

    private func finishedDragging() {
        keepOnScreen()
        placement.save(panel.frame)
    }

    private func updatePanel() {
        guard requestedVisible, !hiddenForForegroundGrant else {
            panel.orderOut(nil)
            return
        }
        let size = expanded ? NSSize(width: 360, height: 400) : NSSize(width: 320, height: 84)
        let visible = presentationScreen?.visibleFrame
        var frame = panel.frame
        if !positioned, let visible {
            frame = NSRect(x: visible.maxX - size.width - 20, y: visible.maxY - size.height - 20,
                           width: size.width, height: size.height)
            positioned = true
        } else {
            frame = NSRect(x: frame.maxX - size.width, y: frame.maxY - size.height,
                           width: size.width, height: size.height)
        }
        adjustingFrame = true
        panel.setFrame(clamped(frame, to: visible), display: true)
        adjustingFrame = false
        panel.orderFrontRegardless()
    }

    private func keepOnScreen() {
        let frame = clamped(panel.frame, to: presentationScreen?.visibleFrame)
        guard frame != panel.frame else { return }
        adjustingFrame = true
        panel.setFrame(frame, display: true)
        adjustingFrame = false
    }

    private func clamped(_ frame: NSRect, to visible: NSRect?) -> NSRect {
        guard let visible else { return frame }
        return FloatingWindowPlacement.clamped(frame, to: visible)
    }

    /// The preview belongs on a user's display even when the target's key window
    /// makes AppKit's `main` screen point at Noteling's virtual workspace.
    private var presentationScreen: NSScreen? {
        FloatingWindowPlacement.screen(for: positioned ? panel.frame : .zero, fallback: NSScreen.main)
    }
}

private final class BackgroundTaskPanel: NSPanel {
    init(hideFromScreenShare: Bool) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 320, height: 84),
                   styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView], backing: .buffered, defer: false)
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        title = "Background Tasks"
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        isReleasedWhenClosed = false
        isMovableByWindowBackground = false
        sharingType = hideFromScreenShare ? .none : .readOnly
        animationBehavior = .utilityWindow
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Compact execution status is always useful; screenshots and results are available only when opened.
struct BackgroundTaskPanelView: View {
    @ObservedObject var store: BackgroundTaskStore
    @ObservedObject var feed: PeekFeed
    var onDragFinished: ((NSWindow) -> Void)? = nil

    private var showingLive: Bool { store.isShowingActiveTask }
    private var needsDecision: Bool {
        guard showingLive else { return false }
        switch feed.phase {
        case .asking, .confirming: return true
        default: return false
        }
    }
    private var title: String {
        showingLive ? store.activeTask?.title ?? "Background task"
            : store.selectedRecord?.title ?? "Background tasks"
    }
    private var state: String {
        guard showingLive else {
            return store.selectedRecord?.outcome.label ?? "Ready"
        }
        switch feed.phase {
        case .asking, .confirming: return "Needs you"
        case .thinking: return "Thinking"
        case .foreground: return "Using the desktop"
        case .done: return "Finishing"
        case .stopped: return "Stopping"
        case .idle, .working: return "Working"
        }
    }
    private var stateColor: Color {
        if needsDecision { return Color(red: 0.65, green: 0.34, blue: 0.07) }
        if store.selectedRecord?.outcome == .failed { return Pad.redInk }
        return showingLive ? Pad.penInk : Pad.inkSoft
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            statusRow
            if store.isExpanded {
                Divider().overlay(Pad.tabEdge.opacity(0.4)).padding(.top, 10)
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if showingLive {
                            PeekNoteView(feed: feed, decisionFirst: true, showsStop: false)
                        } else if let record = store.selectedRecord {
                            result(record)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                }
                if let active = store.activeTask, !showingLive {
                    Button { store.selectTask(id: active.id) } label: {
                        Label("Back to current task", systemImage: "arrow.uturn.backward")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Pad.penInk)
                    .padding(.horizontal, 14).padding(.bottom, 12)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(LinearGradient(colors: [Pad.tabPaper, Pad.fieldPaper], startPoint: .top, endPoint: .bottom))
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Pad.tabEdge.opacity(0.65), lineWidth: 1))
        .foregroundStyle(Pad.ink)
    }

    private var header: some View {
        HStack(spacing: 8) {
            WindowDragHandle { window in onDragFinished?(window) }
                .overlay(alignment: .leading) {
                    HStack(spacing: 6) {
                        Image(systemName: "sparkles").font(.system(size: 11)).foregroundStyle(Pad.penInk)
                        Text("Background task").font(HandFont.font(size: 13))
                        Spacer(minLength: 0)
                    }
                    .allowsHitTesting(false)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 18)
                .help("Drag to move background tasks")
            historyMenu
            Button { store.toggleExpanded() } label: {
                Image(systemName: store.isExpanded ? "chevron.up" : "chevron.down")
            }
            .help(store.isExpanded ? "Collapse task" : "Open task")
            .accessibilityLabel(store.isExpanded ? "Collapse task" : "Open task")
            Button { store.dismiss() } label: { Image(systemName: "xmark") }
                .help(showingLive ? "Hide task · execution continues" : "Hide task")
                .accessibilityLabel(showingLive ? "Hide task; execution continues" : "Hide task")
        }
        .buttonStyle(.plain)
        .font(.system(size: 10, weight: .semibold))
        .foregroundStyle(Pad.inkSoft)
        .padding(.horizontal, 14).padding(.top, 10)
    }

    private var statusRow: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 12, weight: .semibold)).lineLimit(1).truncationMode(.tail)
                HStack(spacing: 5) {
                    Circle().fill(stateColor).frame(width: 5, height: 5)
                    Text(state).foregroundStyle(stateColor)
                    if showingLive, feed.step > 0 {
                        Text("· step \(feed.step)").foregroundStyle(Pad.inkSoft)
                    } else if let record = store.selectedRecord {
                        Text("· \(duration(record.elapsed))").foregroundStyle(Pad.inkSoft)
                    }
                }
                .font(.system(size: 10.5, weight: .medium))
                .lineLimit(1)
            }
            Spacer(minLength: 0)
            if needsDecision && !store.isExpanded {
                Button("Review") { store.toggleExpanded() }
                    .buttonStyle(TaskActionStyle(accent: true))
            }
            if showingLive {
                Button("Stop") { feed.onStop?() }
                    .buttonStyle(TaskActionStyle(accent: false))
                    .help("Stop this task")
            } else {
                if let record = store.selectedRecord, record.handback?.canKeepGoing == true, store.onKeepGoing != nil {
                    Button("Keep going") { _ = store.onKeepGoing?(record.report) }
                        .buttonStyle(TaskActionStyle(accent: true))
                        .help("Carries on from where it stopped, in the same conversation")
                }
                if let record = store.selectedRecord, store.onChatAbout != nil {
                    Button("Chat about it") { store.onChatAbout?(record.report) }
                        .buttonStyle(TaskActionStyle(accent: true))
                        .help("Opens the chat on this result, to follow up")
                }
                if !store.isExpanded {
                    Button("View") { store.toggleExpanded() }
                        .buttonStyle(TaskActionStyle(accent: false))
                }
            }
        }
        .padding(.horizontal, 14).padding(.top, 9)
    }

    private var historyMenu: some View {
        Menu {
            if let active = store.activeTask {
                Button("Working · \(menuTitle(active.title))") { store.selectTask(id: active.id) }
                if !store.history.isEmpty { Divider() }
            }
            ForEach(store.history) { record in
                Button("\(record.outcome.label) · \(menuTitle(record.title))") { store.selectTask(id: record.id) }
            }
            if !store.hasTasks { Text("No recent tasks") }
        } label: { Image(systemName: "clock.arrow.circlepath") }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Recent background tasks")
        .accessibilityLabel("Recent background tasks")
    }

    private func result(_ record: BackgroundTaskRecord) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if let handback = record.handback {
                // Where it stopped, or what was refused on the way to a result, in the person's words (#306); the reply follows.
                Text(handback.stoppedAt).font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(handback.canKeepGoing || record.outcome == .completed ? Pad.ink : Pad.redInk)
                    .frame(maxWidth: .infinity, alignment: .leading)
                // The model's own lines (#428).
                ForEach([handback.also, handback.next.map { "Next: \($0)" }].compactMap { $0 }, id: \.self) { line in
                    Text(line).font(.system(size: 12)).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            TaskResultText(text: record.text.isEmpty ? record.outcome.label : record.text)
                .font(.system(size: 12.5)).lineSpacing(3)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let frame = record.frame {
                Image(decorative: frame, scale: 1).resizable().aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Pad.tabEdge.opacity(0.6)))
                    .accessibilityLabel("Last view of \(record.appName.isEmpty ? "the task window" : record.appName)")
            }
            if !record.metaLine.isEmpty {
                Text(record.metaLine).font(.system(size: 10.5)).foregroundStyle(Pad.inkSoft)
            }
            Text("Recent tasks are kept until Noteling quits.")
                .font(.system(size: 10)).foregroundStyle(Pad.inkSoft)
        }
    }

    private func duration(_ elapsed: TimeInterval) -> String {
        let seconds = Int(elapsed)
        return seconds < 60 ? "\(seconds)s" : "\(seconds / 60)m \(seconds % 60)s"
    }

    private func menuTitle(_ title: String) -> String {
        title.count > 46 ? String(title.prefix(45)) + "…" : title
    }

}

private struct TaskActionStyle: ButtonStyle {
    var accent: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 10.5, weight: .semibold)).fixedSize()
            .padding(.horizontal, 9).padding(.vertical, 5)
            .foregroundStyle(accent ? Color.white : Pad.ink)
            .background(accent ? Pad.penInk : Pad.paperDeep.opacity(configuration.isPressed ? 0.6 : 0.3),
                        in: RoundedRectangle(cornerRadius: 6))
            .opacity(configuration.isPressed ? 0.75 : 1)
    }
}
