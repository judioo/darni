import AppKit
import SidebarModel
import SwiftUI

/// Sizes of the Task Manager window and its table.
enum TaskManagerMetrics {
    static let windowSize = NSSize(width: 1220, height: 680)
    static let minimumSize = NSSize(width: 520, height: 280)
    static let barPadding: CGFloat = 12
    static let searchWidth: CGFloat = 200
    /// The search beside the filter and view menus, in a window too narrow for their segments.
    static let compactSearchWidth: CGFloat = 160
    static let rowHeight: CGFloat = 24
    static let iconSize: CGFloat = 16
    static let cellInset: CGFloat = 6
    /// A stack's chevron, and how far a process under a stack sits in.
    static let disclosureWidth: CGFloat = 12
    static let indent: CGFloat = 18

    static func width(of column: TaskManagerColumn) -> (ideal: CGFloat, minimum: CGFloat) {
        switch column {
        case .task: return (300, 160)
        case .state: return (150, 70)
        case .idle: return (130, 50)
        case .profile: return (110, 60)
        case .memoryFootprint: return (120, 80)
        case .cpu: return (60, 44)
        case .network: return (90, 60)
        case .processID: return (90, 60)
        case .memoryHistory, .cpuHistory: return (78, 50)
        }
    }

    /// The table keeps this much beside the inspector; narrower, the inspector is a sheet.
    static let tableMinimumWidth: CGFloat = 520
}

/// Window › Task Manager: Chrome's task manager for ReArc. One window for
/// the app; the model keeps it (`BrowserViewModel.showTaskManager`). The
/// figures are read only while the window can be seen.
final class TaskManagerWindowController: NSWindowController, NSWindowDelegate {
    let controller: TaskManagerController

    /// Only the frame is remembered (a launch on `REARC_DATA_DIR` keeps its own).
    static let frameBase = "ReArcTaskManager"
    static var frameName: String { WindowFrameIsolation.name(frameBase) }

    init(controller: TaskManagerController) {
        self.controller = controller
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: TaskManagerMetrics.windowSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Task Manager"
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.contentMinSize = TaskManagerMetrics.minimumSize
        super.init(window: window)
        let hosting = NSHostingView(rootView: TaskManagerView(controller: controller) { [controller] in controller.endTask() })
        // The window's size is its own and the user's, not the table's.
        hosting.sizingOptions = []
        window.contentView = hosting
        if !WindowFrameIsolation.restoreFrame(of: window, base: Self.frameBase) { window.center() }
        WindowFrameIsolation.autosaveFrame(of: window, base: Self.frameBase)
        window.delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        // Now, not at the occlusion change that follows: the window opens with its rows.
        controller.startPolling()
    }

    // MARK: Reading only while on screen

    /// On screen: not closed, minimised, hidden with the app or wholly covered.
    private var isOnScreen: Bool {
        guard let window else { return false }
        return window.isVisible && window.occlusionState.contains(.visible)
    }

    private func syncPolling() {
        if isOnScreen { controller.startPolling() } else { controller.stopPolling() }
    }

    func windowDidChangeOcclusionState(_ notification: Notification) { syncPolling() }

    /// Closing the window cancels End task's question: nothing is ended unseen.
    func windowWillClose(_ notification: Notification) {
        controller.answerEndQuestion(false)
        controller.stopPolling()
    }
}

/// The window's content: the filter (everything in stacks, or one kind of
/// task), the view (List, Heat grid, Memory map) and the search field; tab
/// sleep's summary strip; the view with the inspector beside it; End task
/// under it. Darni-styled: the focused space's tint and accent (§4.3).
struct TaskManagerView: View {
    @Bindable var controller: TaskManagerController
    let endTask: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let ink = TaskManagerInk(theme: controller.spaceTheme, dark: colorScheme == .dark)
        GeometryReader { proxy in
            let wide = proxy.size.width >= TaskManagerMetrics.tableMinimumWidth + TaskManagerInspector.width
            VStack(spacing: 0) {
                toolbar
                Divider()
                if controller.stacks.contains(where: { $0.kind == .tab }) || controller.closeNote != nil || controller.endNotice != nil {
                    TaskManagerSummaryStrip(summary: controller.summary, closeNote: controller.closeNote, endNotice: controller.endNotice)
                    Divider()
                }
                HStack(spacing: 0) {
                    content
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    if wide, controller.isInspectorShown, let stack = controller.focusedStack {
                        Divider()
                        TaskManagerInspector(controller: controller, stack: stack) { controller.isInspectorCollapsed = true }
                            .frame(width: TaskManagerInspector.width)
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                    }
                }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: controller.isInspectorShown)
                Divider()
                bottomBar
            }
            // End task's question: Darni's own sheet over the window, never a stock alert.
            .overlay {
                if let question = controller.endQuestion {
                    TaskManagerEndSheet(question: question) { controller.answerEndQuestion($0) }
                        .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: controller.endQuestion)
            .sheet(isPresented: Binding(
                get: { !wide && controller.isInspectorShown },
                set: { if !$0 { controller.isInspectorCollapsed = true } }
            )) {
                if let stack = controller.focusedStack {
                    VStack(spacing: 0) {
                        TaskManagerInspector(controller: controller, stack: stack)
                        Divider()
                        HStack {
                            Spacer()
                            Button("Done") { controller.isInspectorCollapsed = true }
                                .keyboardShortcut(.defaultAction)
                                .buttonStyle(TaskManagerSheetButtonStyle(ink: ink))
                        }
                        .padding(TaskManagerMetrics.barPadding)
                    }
                    .frame(width: TaskManagerInspector.width, height: max(320, proxy.size.height - 80))
                    .environment(\.taskManagerInk, ink)
                    .background(TaskManagerBackground(ink: ink))
                }
            }
        }
        .environment(\.taskManagerInk, ink)
        .background(TaskManagerBackground(ink: ink))
        .frame(minWidth: TaskManagerMetrics.minimumSize.width, minHeight: TaskManagerMetrics.minimumSize.height)
    }

    private var toolbar: some View { TaskManagerToolbar(controller: controller) }

    @ViewBuilder private var content: some View {
        switch controller.viewMode {
        case .list:
            TaskManagerTable(controller: controller)
                .overlay {
                    if controller.hasReading, controller.rows.isEmpty {
                        Text(controller.search.isEmpty ? "No tasks" : "No tasks match “\(controller.search)”")
                            .foregroundStyle(.secondary)
                    }
                }
        case .heatGrid:
            TaskManagerHeatGridView(controller: controller)
        case .memoryMap:
            TaskManagerMemoryMapView(controller: controller)
        }
    }

    private var bottomBar: some View {
        HStack {
            // What "≈" on a tab's row means, where the figures are read.
            Text("≈ A tab's total is an estimate: a process tabs share is split evenly between them.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(TaskManagerHelp.estimate)
            Spacer(minLength: 8)
            // Here, not in the toolbar: the toolbar has no room left at the window's minimum
            // width, and the bottom bar is the same in every view.
            if let total = controller.memoryTotal {
                TaskManagerTotalPill(total: total)
            }
            Button("End task", action: endTask)
                .disabled(!controller.canEndSelection)
                .help("Ends the selected tabs' processes, leaving alone a frame's process another tab also uses. "
                      + "They stop until you reload them.")
        }
        .padding(TaskManagerMetrics.barPadding)
    }
}

/// The window's toolbar: the filter, the view, the inspector button and the
/// search. As segmented controls it is about 1,050 pt wide; in a narrower
/// window the filter and the view are Darni pop-ups ("All ⌃⌄", "List ⌃⌄"), so the
/// toolbar never makes the window's layout wider than the window (it cut off
/// the bottom bar's total and End task).
struct TaskManagerToolbar: View {
    @Bindable var controller: TaskManagerController

    var body: some View {
        ViewThatFits(in: .horizontal) {
            row(compact: false)
            row(compact: true)
        }
        .padding(TaskManagerMetrics.barPadding)
    }

    private func row(compact: Bool) -> some View {
        HStack(spacing: TaskManagerMetrics.barPadding) {
            pickers(compact: compact)
            Spacer(minLength: 0)
            Button {
                controller.isInspectorCollapsed.toggle()
            } label: {
                Image(systemName: "sidebar.trailing")
            }
            .buttonStyle(.borderless)
            .keyboardShortcut("i", modifiers: [.option, .command])
            .disabled(controller.focusedStack == nil)
            .help(controller.isInspectorCollapsed ? "Show the inspector (⌥⌘I)" : "Hide the inspector (⌥⌘I)")
            .accessibilityLabel(controller.isInspectorCollapsed ? "Show the inspector" : "Hide the inspector")
            TaskManagerSearchField(text: $controller.search)
                .frame(width: compact ? TaskManagerMetrics.compactSearchWidth : TaskManagerMetrics.searchWidth)
        }
    }

    @ViewBuilder private func pickers(compact: Bool) -> some View {
        if compact { compactPickers } else { widePickers }
    }

    /// The narrow row's filter and view: Darni's own pop-ups (the choice and ⌃⌄ on the flat
    /// grey, a Darni menu with a check on the one in effect), never a stock pop-up.
    private var compactPickers: some View {
        HStack(spacing: TaskManagerMetrics.barPadding) {
            SettingsPopUp(label: "Show", selection: $controller.filter,
                          options: TaskManagerFilter.allCases.map { ($0, $0.title) }, minWidth: 0)
            SettingsPopUp(label: "View", selection: $controller.viewMode,
                          options: TaskManagerViewMode.allCases.map { ($0, $0.title) }, minWidth: 0)
        }
    }

    private var widePickers: some View {
        HStack(spacing: TaskManagerMetrics.barPadding) {
            Picker("Show", selection: $controller.filter) {
                ForEach(TaskManagerFilter.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            Picker("View", selection: $controller.viewMode) {
                ForEach(TaskManagerViewMode.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .accessibilityLabel("View")
        }
    }
}

/// The window's total (`TaskManagerMemoryTotal`), beside End task in every
/// view: "Total 6.2 GB", or with a filter or a search, "1.9 GB of 6.2 GB".
/// The space's accent on a wash of it, as the summary strip's icons.
struct TaskManagerTotalPill: View {
    let total: TaskManagerMemoryTotal
    @Environment(\.taskManagerInk) private var ink

    var body: some View {
        Text(total.text)
            .font(.callout.weight(.semibold).monospacedDigit())
            .foregroundStyle(ink.accent)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 10)
            .padding(.vertical, 3)
            .background(ink.accent.opacity(ink.isDark ? 0.18 : 0.12), in: Capsule())
            .help(total.help)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(total.accessibilityLabel)
            .accessibilityHint(total.help)
            .accessibilityAddTraits(.updatesFrequently)
    }
}

/// End task's question (`TaskManagerEndConfirmation`) in Darni's look: the
/// window dims and takes no clicks, and a rounded card on the space's tint
/// names the other tabs it stops. Esc cancels; Return ends.
struct TaskManagerEndSheet: View {
    let question: TaskManagerEndConfirmation
    let answer: (Bool) -> Void
    @Environment(\.taskManagerInk) private var ink

    static let width: CGFloat = 400

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        ZStack(alignment: .top) {
            Color.black.opacity(0.22)
                .contentShape(Rectangle())
                .onTapGesture {}
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(ink.warning)
                        .accessibilityHidden(true)
                    Text(question.title)
                        .font(.headline)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(question.message)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 8) {
                    Spacer()
                    Button("Cancel") { answer(false) }
                        .keyboardShortcut(.cancelAction)
                        .buttonStyle(TaskManagerSheetButtonStyle(ink: ink))
                    Button("End task") { answer(true) }
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(TaskManagerSheetButtonStyle(ink: ink, destructive: true))
                }
            }
            .padding(18)
            .frame(width: Self.width)
            .background(Color(nsColor: .windowBackgroundColor), in: shape)
            .background(ink.accent.opacity(ink.isDark ? 0.12 : 0.06), in: shape)
            .overlay(shape.strokeBorder(ink.cardBorder))
            .shadow(color: .black.opacity(0.25), radius: 24, y: 8)
            .padding(.top, 64)
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
            .accessibilityLabel(question.title)
        }
        .onExitCommand { answer(false) }
    }
}

/// The sheet's buttons, as Darni's page sheets draw theirs (`PromptButtonStyle`):
/// a wash of the text colour, or the warning red for End task.
struct TaskManagerSheetButtonStyle: ButtonStyle {
    let ink: TaskManagerInk
    var destructive = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .lineLimit(1)
            .padding(.horizontal, 12)
            .frame(height: 26)
            .foregroundStyle(destructive ? Color.white : Color.primary)
            .background(destructive ? ink.hot : Color.primary.opacity(0.08), in: shape)
            .contentShape(shape)
            .opacity(configuration.isPressed ? 0.75 : 1)
    }
}

/// The window's background: the system's, washed with the space's tint.
struct TaskManagerBackground: View {
    let ink: TaskManagerInk

    var body: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor)
            ink.tint
        }
        .ignoresSafeArea()
    }
}

/// "Tab sleep now: 6 asleep, 3 unloaded · freed 1.9 GB by unloading this session".
struct TaskManagerSummaryStrip: View {
    let summary: TaskManagerTabSleepSummary
    /// What the tabs closed in the last 90 seconds freed (`TaskManagerController.closeNote`); nil: no line.
    var closeNote: String?
    /// Why End task left a process running (`TaskManagerController.endNotice`); nil: no line.
    var endNotice: String?
    @Environment(\.taskManagerInk) private var ink

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            sleepLine
            if let closeNote {
                HStack(spacing: 8) {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(ink.accent)
                        .accessibilityHidden(true)
                    Text(closeNote)
                        .font(.callout.monospacedDigit())
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 0)
                }
                .help(TaskManagerInsights.closedRule)
                .accessibilityElement(children: .combine)
                .accessibilityHint(TaskManagerInsights.closedRule)
            }
            if let endNotice {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .foregroundStyle(ink.accent)
                        .accessibilityHidden(true)
                    Text(endNotice)
                        .font(.callout)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .help(TaskManagerInsights.endRecheckRule)
                .accessibilityElement(children: .combine)
                .accessibilityHint(TaskManagerInsights.endRecheckRule)
            }
        }
        .padding(.horizontal, TaskManagerMetrics.barPadding)
        .padding(.vertical, 6)
        .background(ink.accent.opacity(0.07))
    }

    private var sleepLine: some View {
        HStack(spacing: 8) {
            Image(systemName: "moon.zzz.fill")
                .foregroundStyle(ink.accent)
                .accessibilityHidden(true)
            Text(summary.text)
                .font(.callout.monospacedDigit())
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 8)
            Text("History in memory only · nothing leaves this Mac")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
        }
        .help(TaskManagerTabSleepSummary.help)
        .accessibilityElement(children: .combine)
        .accessibilityHint(TaskManagerTabSleepSummary.help)
    }
}

/// The system's search field (a magnifier, a clear button), as Chrome's window has.
private struct TaskManagerSearchField: NSViewRepresentable {
    @Binding var text: String

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.placeholderString = "Search"
        field.delegate = context.coordinator
        field.setAccessibilityLabel("Search tasks")
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.text = $text
        if field.stringValue != text { field.stringValue = text }
    }

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var text: Binding<String>

        init(text: Binding<String>) { self.text = text }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSSearchField else { return }
            text.wrappedValue = field.stringValue
        }
    }
}
