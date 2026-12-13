import AppKit
import SwiftUI
import SidebarModel

/// One space's sidebar list as an AppKit table (perf-5). SwiftUI's
/// `ScrollView` + `LazyVStack` flushed the list's graph, placed its lazy
/// rows and walked every accessibility responder on each scroll step. Here
/// `NSTableView` virtualises the rows: a scroll step moves layers, and each
/// visible row is its own small `NSHostingView`, reused as rows scroll by.
///
/// The row list comes from `SidebarListController`, which observes the
/// space's outline, expansion and peeked selections and turns a change into
/// row inserts and removals. A change inside one row (its title, selection,
/// loading ring) stays in that row's hosting view.
///
/// Environment does not cross a hosting view, so the values rows read are
/// carried into each cell (`SidebarListCellContext`).
struct SidebarListTable: NSViewRepresentable {
    let model: BrowserViewModel
    let spaceID: Space.ID
    var tint: Color
    /// The drag under way shows the drop row after each section
    /// (`SidebarDragLayout`): any drag but a pane chip's along its own row.
    var opensDropAreas: Bool
    @Binding var draggedItemID: UUID?
    @Binding var dropState: SidebarDropState?
    @Environment(\.themeChrome) private var chrome
    @Environment(\.sidebarWindow) private var window
    @Environment(\.spacePager) private var pager
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.sidebarCoveredByLibrary) private var covered
    @Environment(\.isMiniSidebar) private var isMini

    func makeCoordinator() -> SidebarListController {
        SidebarListController(model: model, spaceID: spaceID, context: SidebarListCellContext(
            chrome: chrome, window: window, pager: pager, colorScheme: colorScheme, tint: tint
        ))
    }

    func makeNSView(context: Context) -> NSScrollView {
        let controller = context.coordinator
        sync(controller)
        let view = controller.makeScrollView()
        view.isHidden = covered
        return view
    }

    /// Under the Library the table is hidden, not rebuilt, so AppKit never
    /// hands it a click meant for the Library.
    func updateNSView(_ view: NSScrollView, context: Context) {
        sync(context.coordinator)
        if view.isHidden != covered { view.isHidden = covered }
    }

    static func dismantleNSView(_ view: NSScrollView, coordinator: SidebarListController) {
        coordinator.invalidate()
    }

    /// Takes the size it is offered: the window never measures the list.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
    }

    private func sync(_ controller: SidebarListController) {
        let cells = controller.context
        if cells.chrome != chrome { cells.chrome = chrome }
        if cells.window != window { cells.window = window }
        if cells.pager !== pager { cells.pager = pager }
        if cells.colorScheme != colorScheme { cells.colorScheme = colorScheme }
        if cells.tint != tint { cells.tint = tint }
        if cells.isMini != isMini { cells.isMini = isMini }
        let dragged = $draggedItemID, drop = $dropState
        cells.writeDragged = { dragged.wrappedValue = $0 }
        cells.writeDropState = { drop.wrappedValue = $0 }
        if cells.draggedItemID != draggedItemID { cells.draggedItemID = draggedItemID }
        if cells.dropState != dropState {
            cells.dropState = dropState
            controller.dropAimChanged()
        }
        controller.reduceMotion = reduceMotion
        controller.update(spaceID: spaceID, isDragging: draggedItemID != nil, opensDropAreas: opensDropAreas)
    }
}

/// What every cell of one list reads besides the model: the sidebar's
/// environment and the drag in progress. Observed, so a theme change or a
/// drag update redraws the visible cells without configuring them again.
@Observable
final class SidebarListCellContext {
    var chrome: ThemeChromeColors
    var window: SidebarWindowID?
    var pager: SpacePagerController?
    var colorScheme: ColorScheme
    var tint: Color
    /// The mini column (⇧⌘S): rows draw their icons only.
    var isMini = false
    var draggedItemID: UUID?
    var dropState: SidebarDropState?
    /// The aim the list's own drop areas gave the drag: a section's end row,
    /// and every part of the list that is no row's drop target
    /// (`SidebarListDropArea`). A row's drop target writes `dropState`
    /// instead; whichever wrote last is the drag's aim.
    var listAim: SidebarDropAim?
    /// The sidebar's own bindings; the mirrors above follow at once so a
    /// cell sees its write before SwiftUI updates the table.
    @ObservationIgnored var writeDragged: (UUID?) -> Void = { _ in }
    @ObservationIgnored var writeDropState: (SidebarDropState?) -> Void = { _ in }
    /// The list moves its drop line (`SidebarListController.dropAimChanged`).
    @ObservationIgnored var onDropAimChange: () -> Void = {}

    init(chrome: ThemeChromeColors, window: SidebarWindowID?, pager: SpacePagerController?, colorScheme: ColorScheme, tint: Color) {
        self.chrome = chrome
        self.window = window
        self.pager = pager
        self.colorScheme = colorScheme
        self.tint = tint
    }

    var draggedBinding: Binding<UUID?> {
        Binding(get: { self.draggedItemID }, set: { value in
            self.draggedItemID = value
            self.writeDragged(value)
        })
    }

    var dropStateBinding: Binding<SidebarDropState?> {
        Binding(get: { self.dropState }, set: { value in
            self.dropState = value
            // A row's drop target has the drag now.
            if value != nil, self.listAim != nil { self.listAim = nil }
            self.writeDropState(value)
            self.onDropAimChange()
        })
    }

    /// The place between two rows the drag is aimed at, if it is aimed at
    /// one: the list's drop line is there. A drop into a row (a folder, a
    /// tab group, a split) is the row's own highlight, and no line.
    var dropAim: SidebarDropAim? {
        if let listAim { return listAim }
        guard let dropState else { return nil }
        switch dropState.position {
        case .before: return .before(dropState.targetID)
        case .after: return .after(dropState.targetID)
        case .atStart: return .firstChild(dropState.targetID)
        case .into: return nil
        }
    }

    /// From the list's own drop areas. No row is the drag's target then.
    func setListAim(_ aim: SidebarDropAim?) {
        if listAim != aim { listAim = aim }
        if aim != nil, dropState != nil {
            dropState = nil
            writeDropState(nil)
        }
        onDropAimChange()
    }

    /// Whether a section's end row is the drag's aim, for that row
    /// (`SectionEndDropZone`). A drag aimed at an empty section's first
    /// place is aimed at its "Drop here" row too.
    func sectionEndBinding(_ section: ItemContainerKind.SpaceSection) -> Binding<Bool> {
        Binding(get: { self.listAim == .sectionEnd(section) || self.listAim == .sectionStart(section) }, set: { targeted in
            if targeted {
                self.setListAim(.sectionEnd(section))
            } else if self.listAim == .sectionEnd(section) {
                self.setListAim(nil)
            }
        })
    }
}

/// The table's data source: the flattened rows, their heights, and the
/// observation that keeps both current.
final class SidebarListController: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSGestureRecognizerDelegate {
    let model: BrowserViewModel
    private(set) var spaceID: Space.ID
    let context: SidebarListCellContext
    var reduceMotion = false
    private(set) var rows: [SidebarListRow] = []
    /// The drop line on show: the place between two rows where the dragged
    /// rows will land (`SidebarDropLine`); nil when the drag is not aimed at
    /// one in this list. Kept by `dropAimChanged` (SidebarDropLineView.swift).
    var dropLine: SidebarDropLine?
    let dropLineView = SidebarDropLineView()
    var dropAimPending = false
    var dropAimGeneration = 0
    /// For tests: Reduce Motion as if the Mac had it on (or off).
    var reduceMotionForTesting: Bool?
    private var isDragging = false
    /// The section drop rows are in the list (`SidebarDragLayout`).
    private var opensDropAreas = false
    private var measured: [SidebarListRow.ID: Double] = [:]
    private let heights = SidebarListHeights.sidebar
    private(set) weak var tableView: NSTableView?
    private(set) var isActive = true
    private var heightsPending: Set<SidebarListRow.ID> = []
    private var shownSelection: UUID?
    private var shownReveal: SidebarReveal?
    private var externalDrag = false
    private var externalDragTimer: Timer?
    /// The empty-space menu last shown. Its items target themselves weakly
    /// (ClosureMenuItem), and AppKit sends the chosen item's action after the
    /// menu closes: without this the menu was gone by then and no item ran.
    private var shownEmptySpaceMenu: NSMenu?
    private var observers: [NSObjectProtocol] = []
    /// Takes ⌃⇧-click on a row while there is a selection (`takesControlShiftClick`).
    private var controlShiftClickMonitor: Any?
    /// A scroll gesture is moving the list: rows passing under a still
    /// pointer stay plain until it ends.
    private(set) var isLiveScrolling = false
    /// A context menu is open; the row it came from stays live.
    private(set) var isMenuTracking = false
    /// Every visible plain row hosts its SwiftUI row: a drag is under way,
    /// so the rows' own drop targets must be there.
    var hostsAllRows: Bool { isDragging || externalDrag }
    /// Tab cards and folder lists for rows under the pointer.
    private(set) lazy var hoverPreview = SidebarHoverPreview(controller: self)
    /// Holds the keyboard while this list has a multi-row selection, so ⌘C
    /// copies its links and Esc drops it; the page gets it back after.
    private let selectionKeys = SidebarSelectionKeyView()
    private weak var focusBeforeSelection: NSResponder?
    /// Holds the keyboard while it is on a row of this window's sidebar (after a rename
    /// ended with Return, Reveal Current Tab): the page does not take what is typed next,
    /// and the arrow keys, Return and Esc act on the row (`handleKey`).
    let rowKeys = SidebarRowKeyView()

    static let cellID = NSUserInterfaceItemIdentifier("SidebarListCell")
    static let plainCellID = NSUserInterfaceItemIdentifier("SidebarPlainRow")
    static let rowViewID = NSUserInterfaceItemIdentifier("SidebarListRow")
    /// Larger changes (a Clear, a space's first load) reload all rows at once.
    static let animatedChangeLimit = 24
    /// Arc's folder disclosure (2026-11-09 recording, 60 fps): children
    /// slide down and fade in over about 11 frames, and fold away in about 6.
    static let expandDuration: TimeInterval = 0.18
    static let collapseDuration: TimeInterval = 0.1

    /// A click on a row that opens and closes (a folder, a tab group, at
    /// full or mini width): `toggle` runs at the disclosure's pace, or at
    /// once with Reduce Motion.
    static func toggleDisclosure(isExpanded: Bool, reduceMotion: Bool, _ toggle: () -> Void) {
        let duration = isExpanded ? collapseDuration : expandDuration
        withAnimation(reduceMotion ? nil : .easeInOut(duration: duration)) { toggle() }
    }

    init(model: BrowserViewModel, spaceID: Space.ID, context: SidebarListCellContext) {
        self.model = model
        self.spaceID = spaceID
        self.context = context
    }

    func makeScrollView() -> NSScrollView {
        let table = SidebarTableView()
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("row"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .plain
        table.rowSizeStyle = .custom
        table.intercellSpacing = .zero
        table.backgroundColor = .clear
        table.selectionHighlightStyle = .none
        table.allowsEmptySelection = true
        table.allowsMultipleSelection = false
        table.allowsColumnReordering = false
        table.allowsColumnResizing = false
        table.gridStyleMask = []
        table.focusRingType = .none
        table.usesAutomaticRowHeights = false
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.refusesFirstResponder = true
        table.dataSource = self
        table.delegate = self
        tableView = table

        let scroll = SidebarScrollView()
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.contentView.drawsBackground = false
        // No scroll bar, as in Arc: the list still scrolls (owner, 2026-11-18).
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        scroll.horizontalScrollElasticity = .none
        scroll.verticalScrollElasticity = .allowed
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsetsZero
        let emptySpaceClick = NSClickGestureRecognizer(target: self, action: #selector(openTabFromEmptySpace(_:)))
        emptySpaceClick.numberOfClicksRequired = 2
        emptySpaceClick.delaysPrimaryMouseButtonEvents = false
        emptySpaceClick.delegate = self
        scroll.addGestureRecognizer(emptySpaceClick)
        scroll.emptySpaceMenu = { [weak self] event in self?.emptySpaceMenu(for: event) }
        // The list's own drop area: every part of it that is no row's drop target.
        scroll.dropArea = self
        scroll.registerForDraggedTypes([.string, .URL, .fileURL, SidebarDragPayload.pasteboardType])
        table.addSubview(dropLineView)
        context.onDropAimChange = { [weak self] in self?.dropAimChanged() }
        rebuild(animated: false, reloadAll: true)
        trackSelection()
        observeInteraction(scroll)
        selectionKeys.bind(to: model) { [weak self] in self?.context.window }
        scroll.addSubview(selectionKeys)
        trackMultiSelection()
        rowKeys.onEscape = { [weak self] in self?.model.restorePageFocus() }
        rowKeys.onKey = { [weak self] in self?.handleKey($0) }
        rowKeys.readRow = { [weak self] in self.flatMap { $0.model.sidebarKeyboardRow(in: $0.context.window) } }
        rowKeys.writeRow = { [weak self] id in self.map { $0.model.setSidebarKeyboardRow(id, in: $0.context.window) } }
        rowKeys.focusedElement = { [weak self] in self?.keyboardRowCell() }
        rowKeys.rowLabel = { [weak self] in self?.model.sidebarRowAccessibilityLabel($0) }
        rowKeys.rowValue = { [weak self] in self?.model.sidebarRowAccessibilityValue($0) }
        rowKeys.rowFrame = { [weak self] in self?.screenFrame(ofStop: $0) }
        scroll.addSubview(rowKeys)
        model.sidebarRowKeyboardHolders.append { [weak self] id, window in self?.holdKeyboard(onRow: id, in: window) ?? .gone }
        controlShiftClickMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            // A click that is a question's of Darni's (its card's buttons over the sidebar) selects nothing.
            if DarniQuestions.shared.takesClick(at: event.locationInWindow, in: event.window) { return event }
            return self?.takesControlShiftClick(event) == true ? nil : event
        }
        return scroll
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: NSGestureRecognizer) -> Bool {
        guard let tableView, let scroll = tableView.enclosingScrollView,
              scroll.contentView.bounds.contains(gestureRecognizer.location(in: scroll.contentView)) else { return false }
        let point = gestureRecognizer.location(in: tableView)
        let bottom = tableView.numberOfRows > 0 ? tableView.rect(ofRow: tableView.numberOfRows - 1).maxY : 0
        return SidebarEmptySpaceClick.opensNewTab(clickCount: 2, rowIndex: tableView.row(at: point),
                                                  y: point.y, rowsBottom: bottom)
    }

    @objc private func openTabFromEmptySpace(_ recognizer: NSClickGestureRecognizer) {
        guard gestureRecognizerShouldBegin(recognizer) else { return }
        model.newTab()
    }

    /// A right-click under the last row: the sidebar's own menu. A row's
    /// SwiftUI menu takes a right-click on the row before it gets here.
    private func emptySpaceMenu(for event: NSEvent) -> NSMenu? {
        guard let tableView else { return nil }
        let point = tableView.convert(event.locationInWindow, from: nil)
        let bottom = tableView.numberOfRows > 0 ? tableView.rect(ofRow: tableView.numberOfRows - 1).maxY : 0
        guard SidebarEmptySpaceClick.opensMenu(rowIndex: tableView.row(at: point), y: point.y, rowsBottom: bottom) else { return nil }
        let menu = SidebarEmptySpaceMenu.menu(model: model, spaceID: spaceID)
        shownEmptySpaceMenu = menu
        return menu
    }

    func invalidate() {
        isActive = false
        // A list that leaves with the keyboard on one of its rows leaves no ring behind.
        if rowKeys.holdsKeyboard { rowKeys.rowID = nil }
        tableView?.dataSource = nil
        tableView?.delegate = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        externalDragTimer?.invalidate()
        hoverPreview.invalidate()
        if let controlShiftClickMonitor { NSEvent.removeMonitor(controlShiftClickMonitor) }
        controlShiftClickMonitor = nil
    }

    // MARK: Live rows

    private func observeInteraction(_ scroll: NSScrollView) {
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: NSScrollView.willStartLiveScrollNotification, object: scroll, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.isLiveScrolling = true
                    self?.hoverPreview.cancel()
                }
            },
            center.addObserver(forName: NSScrollView.didEndLiveScrollNotification, object: scroll, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.isLiveScrolling = false
                    self?.syncPlainCells()
                }
            },
            center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.isMenuTracking = true
                    self?.hoverPreview.cancel()
                    self?.dropSelectionForMenuOutsideIt()
                }
            },
            center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.hoverPreview.cancel() }
            },
            center.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.isMenuTracking = false
                    self?.syncPlainCells()
                }
            },
        ]
    }

    /// A row's context menu opened on a row outside the selection: the menu
    /// acts on that row alone (`SidebarStore.menuTargets`) and the selection goes.
    private func dropSelectionForMenuOutsideIt() {
        guard let table = tableView, let event = NSApp.currentEvent, event.window === table.window,
              event.type == .rightMouseDown || (event.type == .leftMouseDown && event.modifierFlags.contains(.control)) else { return }
        let index = table.row(at: table.convert(event.locationInWindow, from: nil))
        guard rows.indices.contains(index), case .item(let item, _) = rows[index],
              model.store.multiSelection(in: context.window)?.spaceID == spaceID,
              !model.store.isMultiSelected(item.id, in: context.window) else { return }
        model.clearSelection(in: context.window)
    }

    // MARK: Keyboard on a row

    /// The keyboard on row `id`, if it is a row of this list and the list is in a window: the
    /// window's first responder becomes the list's own key view, so the page loses the keyboard
    /// now and does not get it back when a popover over the row closes. The row is one of the
    /// keyboard's stops in the space the window shows (a favourite of its profile among them);
    /// a split's pane stands for its split's row. `window` limits the answer to the list in it.
    func holdKeyboard(onRow id: UUID, in window: NSWindow? = nil) -> SidebarRowKeyboard {
        guard isActive else { return .gone }
        // Not a list under the Library, which is hidden: its rows cannot show the ring.
        guard let own = rowKeys.window, window == nil || window === own, tableView?.enclosingScrollView?.isHidden != true,
              model.space(in: context.window).id == spaceID, let stop = keyboardStop(for: id) else { return .notMyRow }
        guard rowKeys.hold(on: stop) else { return .notMyRow }
        scrollToVisible(stop)
        announceKeyboardRow()
        return .held
    }

    /// The keyboard's stops in this list's sidebar: the favourites above it, then its rows.
    func keyboardStops() -> SidebarKeyboardStops {
        model.sidebarKeyboardStops(rows: rows, in: context.window)
    }

    private func keyboardStop(for id: UUID) -> UUID? {
        if keyboardStops().contains(id) { return id }
        return model.store.splitContaining(tabID: id).map(\.split.id).flatMap { split in
            rows.contains { $0.id == .item(split) } ? split : nil
        }
    }

    /// An arrow key or Return while the keyboard is in this sidebar. Always taken: with
    /// nowhere to go the key does nothing, and it never reaches the page.
    func handleKey(_ key: SidebarKeyboardKey) {
        guard isActive else { return }
        // Its space slid away (a shortcut, a swipe): the keyboard is the page's again.
        guard model.space(in: context.window).id == spaceID else { return model.restorePageFocus() }
        switch keyboardStops().step(key, from: rowKeys.rowID) {
        case .move(let id):
            rowKeys.rowID = id
            scrollToVisible(id)
            announceKeyboardRow()
        case .expand(let id):
            model.setSidebarRowExpanded(id, true, reduceMotion: reduceMotion)
        case .collapse(let id):
            model.setSidebarRowExpanded(id, false, reduceMotion: reduceMotion)
        case .open(let id):
            model.openSidebarRow(id, reduceMotion: reduceMotion)
        case .none:
            break
        }
    }

    /// The row the keyboard was on left the list (its tab closed, a click closed the
    /// folder around it): the keyboard goes to the nearest row still there, or back to
    /// the page when there is none.
    private func repairKeyboardRow(after old: SidebarKeyboardStops?) {
        guard let old, let lost = rowKeys.rowID else { return }
        let now = keyboardStops()
        guard !now.contains(lost) else { return }
        if let next = now.replacement(for: lost, in: old) {
            rowKeys.rowID = next
            announceKeyboardRow()
        } else {
            model.restorePageFocus()
        }
    }

    /// The plain cell of the row the keyboard is on, when that row is on screen as one:
    /// it is then the accessibility focus. For any other stop (a tab group, a split, an
    /// easel, a favourite) the key view itself stands for the row.
    func keyboardRowCell() -> SidebarPlainRowCell? {
        guard let id = rowKeys.rowID, let table = tableView, let index = rows.firstIndex(where: { $0.id == .item(id) }),
              index < table.numberOfRows else { return nil }
        return table.view(atColumn: 0, row: index, makeIfNecessary: false) as? SidebarPlainRowCell
    }

    /// Where a stop is on screen, for the key view standing for it: a row of the list, or
    /// a favourite's tile above it, which is no row of the table and says where it is itself
    /// (`SidebarRowFrameAnchor`). Before, a tile had the key view's own empty frame.
    func screenFrame(ofStop id: UUID) -> NSRect? {
        guard let table = tableView, let window = table.window, let index = rows.firstIndex(where: { $0.id == .item(id) }),
              index < table.numberOfRows else { return model.sidebarRowScreenFrame(id, in: context.window) }
        return window.convertToScreen(table.convert(table.rect(ofRow: index), to: nil))
    }

    /// Tells VoiceOver the keyboard's row changed: it reads the row.
    private func announceKeyboardRow() {
        guard rowKeys.window != nil else { return }
        NSAccessibility.post(element: keyboardRowCell() ?? rowKeys, notification: .focusedUIElementChanged)
    }

    // MARK: Keyboard for a selection

    /// Takes the keyboard when this list's window gets a selection in its
    /// space, and hands it back to what had it when the selection ends.
    private func trackMultiSelection() {
        guard isActive else { return }
        let selected = withObservationTracking {
            model.store.multiSelection(in: context.window)?.spaceID == spaceID
        } onChange: { [weak self] in
            DispatchQueue.main.async { self?.trackMultiSelection() }
        }
        guard let window = selectionKeys.window else { return }
        if selected {
            guard window.firstResponder !== selectionKeys else { return }
            focusBeforeSelection = window.firstResponder
            window.makeFirstResponder(selectionKeys)
        } else if window.firstResponder === selectionKeys {
            let previous = (focusBeforeSelection as? NSView).flatMap { $0.window === window ? $0 : nil }
            window.makeFirstResponder(previous)
            focusBeforeSelection = nil
        }
    }

    /// Each visible plain row re-reads the pointer and whether it should be live.
    private func syncPlainCells() {
        tableView?.enumerateAvailableRowViews { rowView, _ in
            (rowView.view(atColumn: 0) as? SidebarPlainRowCell)?.syncPointer()
        }
    }

    /// A link or file dragged over a plain row from a page or another app,
    /// or a row dragged in from another window's sidebar (`pasteboard` then
    /// carries the sidebar's type, and this window's sidebar opens for the
    /// drop). The rows stay live until the button comes up.
    func noteExternalDrag(_ pasteboard: NSPasteboard? = nil) {
        if let pasteboard, SidebarDragPayload.isSidebarDrag(pasteboard) { model.sidebarDragReached(context.window) }
        guard !externalDrag else { return }
        externalDrag = true
        syncPlainCells()
        externalDragTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self, NSEvent.pressedMouseButtons == 0 else { return }
                timer.invalidate()
                self.externalDragTimer = nil
                self.externalDrag = false
                self.syncPlainCells()
                // The drag is over: no drop line stays.
                self.dropAimChanged()
            }
        }
    }

    /// The SwiftUI row a plain cell hosts while it is live.
    func hostedRoot(for id: UUID, cell: SidebarPlainRowCell) -> SidebarHostedRow? {
        guard let row = rows.first(where: { $0.id == .item(id) }) else { return nil }
        return SidebarHostedRow(
            cell: SidebarListCell(row: row, model: model, spaceID: spaceID, context: context, onHeight: nil),
            onHover: { [weak cell] in cell?.hostedHoverChanged($0) }
        )
    }

    /// Accessibility's press on a plain row: what a click on the row does.
    func press(_ id: UUID, kind: SidebarOutlineNode.Kind) {
        switch kind {
        case .folder:
            model.store.toggleFolderExpanded(id)
        case .tabGroup:
            model.toggleTabGroupExpanded(id)
        default:
            model.selectTab(id)
        }
    }

    /// Tab and folder rows draw in AppKit; the others are SwiftUI cells.
    static func isPlain(_ row: SidebarListRow) -> Bool {
        guard case .item(let item, _) = row else { return false }
        return item.node.kind == .tab || item.node.kind == .folder
    }

    /// From the representable: a different space reloads; a drag starting or
    /// ending makes every row a drop target or plain again, and adds or
    /// takes away the section drop rows. A pane chip dragged along its own
    /// row gets the drop targets at once and the drop rows only when it
    /// leaves the row: they move the rows after them.
    func update(spaceID: Space.ID, isDragging: Bool, opensDropAreas: Bool? = nil) {
        let opensDropAreas = opensDropAreas ?? isDragging
        guard spaceID != self.spaceID || isDragging != self.isDragging || opensDropAreas != self.opensDropAreas else { return }
        let spaceChanged = spaceID != self.spaceID
        let dragChanged = isDragging != self.isDragging
        self.spaceID = spaceID
        self.isDragging = isDragging
        self.opensDropAreas = opensDropAreas
        if spaceChanged { measured = [:] }
        // The drag is over: whatever it was aimed at last, no line stays. A row's drop
        // target that was never told the drag ended (let go over nothing, Esc) would
        // otherwise still name its row when the next drag begins. On the next turn:
        // this runs inside SwiftUI's own update, which may not write its state.
        if dragChanged, !isDragging {
            if context.listAim != nil { context.setListAim(nil) }
            DispatchQueue.main.async { [context] in
                if context.draggedItemID == nil, context.dropState != nil { context.dropStateBinding.wrappedValue = nil }
            }
        }
        rebuild(animated: false, reloadAll: spaceChanged)
        if dragChanged {
            syncPlainCells()
            dropAimChanged()
        }
    }

    // MARK: Rows

    /// Reads the rows under observation; any change the rows depend on
    /// schedules one rebuild on the next turn of the main queue.
    private func observedRows() -> [SidebarListRow] {
        withObservationTracking {
            let store = model.store
            let spaceID = spaceID
            let window = context.window
            return SidebarListRow.rows(
                outline: store.outline(for: spaceID),
                expanded: store.expandedFolderIDs,
                pinnedCollapsed: model.isPinnedSectionCollapsed(spaceID: spaceID, in: window),
                isDragging: opensDropAreas,
                // "At the bottom": + New Tab sits under the last tab, new tabs appear above it.
                newTabRowLast: model.newTabPosition.showsNewTabRowLast,
                selection: { store.selection(among: $0, inSpace: spaceID, in: window) }
            )
        } onChange: { [weak self] in
            DispatchQueue.main.async { self?.rebuild(animated: true) }
        }
    }

    private func rebuild(animated: Bool, reloadAll: Bool = false) {
        let stops = rowKeys.rowID == nil ? nil : keyboardStops()
        applyRows(animated: animated, reloadAll: reloadAll)
        repairKeyboardRow(after: stops)
    }

    private func applyRows(animated: Bool, reloadAll: Bool) {
        guard isActive else { return }
        let new = observedRows()
        let old = rows
        let diff = SidebarListDiff.between(old, new)
        guard let table = tableView else {
            rows = new
            return
        }
        guard !diff.isEmpty || reloadAll else { return }
        // The line's place is a row index: it is worked out again for the new rows.
        defer { rowsChangedUnderDropLine() }
        let ids = Set(new.map(\.id))
        measured = measured.filter { ids.contains($0.key) }
        guard !reloadAll, !old.isEmpty, diff.structuralCount <= Self.animatedChangeLimit else {
            rows = new
            table.reloadData()
            return
        }
        // Small changes keep the other rows' cells where they are (a drag's
        // source cell among them). Folder children slide out from under their
        // folder and fade, opening or closing the rows' height as Arc does.
        let animate = animated && !reduceMotion && table.window != nil
        let insertion: NSTableView.AnimationOptions = animate ? [.effectFade, .slideDown] : []
        let removal: NSTableView.AnimationOptions = animate ? [.effectFade, .slideUp] : []
        NSAnimationContext.runAnimationGroup { animation in
            animation.duration = animate ? (diff.inserted.isEmpty ? Self.collapseDuration : Self.expandDuration) : 0
            animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            table.beginUpdates()
            rows = new
            if !diff.removed.isEmpty { table.removeRows(at: diff.removed, withAnimation: removal) }
            if !diff.inserted.isEmpty { table.insertRows(at: diff.inserted, withAnimation: insertion) }
            table.endUpdates()
        }
        if !diff.reloaded.isEmpty {
            table.reloadData(forRowIndexes: diff.reloaded, columnIndexes: IndexSet(integer: 0))
            table.noteHeightOfRows(withIndexesChanged: diff.reloaded)
        }
    }

    // MARK: Scroll to the selection

    /// Keeps the space's selection in view when it changes (a shortcut, ⌃Tab,
    /// a new tab), the way Arc's outline does, and scrolls to a row the model
    /// reveals (a media strip's go to tab, which can open a folder around a
    /// selection that did not move).
    private func trackSelection() {
        guard isActive else { return }
        let (selected, reveal) = withObservationTracking {
            (model.store.selectedItemID(in: context.window), model.sidebarRowReveal)
        } onChange: { [weak self] in
            DispatchQueue.main.async {
                // After the rows' own rebuild, which is queued the same way.
                DispatchQueue.main.async { self?.trackSelection() }
            }
        }
        defer {
            shownSelection = selected
            shownReveal = reveal
        }
        if let reveal, reveal != shownReveal, model.store.spaceContaining(entryID: reveal.id) == spaceID {
            return scrollToVisible(reveal.id)
        }
        guard let selected, selected != shownSelection else { return }
        scrollToVisible(selected)
    }

    private func scrollToVisible(_ id: UUID) {
        guard let table = tableView, table.window != nil else { return }
        let index = rows.firstIndex { row in
            guard case .item(let item, _) = row else { return false }
            return item.id == id || (item.node.kind == .split && model.store.split(withID: item.id)?.tabs.contains { $0.id == id } == true)
        }
        guard let index else { return }
        // With + New Tab under the last tab, a tab that opens there keeps it in view: the next click on it needs no scroll.
        if rows.indices.contains(index + 1), rows[index + 1] == .newTab, !table.visibleRect.contains(table.rect(ofRow: index + 1)) {
            table.scrollRowToVisible(index + 1)
        }
        if !table.visibleRect.contains(table.rect(ofRow: index)) { table.scrollRowToVisible(index) }
    }

    // MARK: Heights

    /// A measured row reports its content height; the table hears of it on
    /// the next turn, outside the cell's own layout pass.
    fileprivate func measuredHeight(_ height: Double, for id: SidebarListRow.ID) {
        guard isActive, abs((measured[id] ?? 0) - height) > 0.5 else { return }
        measured[id] = height
        let first = heightsPending.isEmpty
        heightsPending.insert(id)
        guard first else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let table = tableView else { return }
            let pending = heightsPending
            heightsPending = []
            var indexes = IndexSet()
            for (index, row) in rows.enumerated() where pending.contains(row.id) { indexes.insert(index) }
            if !indexes.isEmpty {
                NSAnimationContext.runAnimationGroup { animation in
                    animation.duration = 0
                    table.noteHeightOfRows(withIndexesChanged: indexes)
                }
            }
        }
    }

    // MARK: NSTableViewDataSource, NSTableViewDelegate

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard rows.indices.contains(row) else { return 1 }
        let item = rows[row]
        return CGFloat(heights.height(item, measured: measured[item.id]))
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        if let view = tableView.makeView(withIdentifier: Self.rowViewID, owner: nil) as? SidebarTableRowView { return view }
        let view = SidebarTableRowView()
        view.identifier = Self.rowViewID
        return view
    }

    /// A row view comes on show (scrolled in, inserted, reused from another
    /// row): it takes its place beside the drop line, or none.
    func tableView(_ tableView: NSTableView, didAdd rowView: NSTableRowView, forRow row: Int) {
        (rowView as? SidebarTableRowView)?.setGapOffset(dropGapOffset(forRowAt: row), animated: false)
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard rows.indices.contains(row) else { return nil }
        let item = rows[row]
        if Self.isPlain(item), case .item(let outline, _) = item {
            SidebarListCellCounters.configures += 1
            let cell = tableView.makeView(withIdentifier: Self.plainCellID, owner: nil) as? SidebarPlainRowCell ?? {
                let cell = SidebarPlainRowCell()
                cell.identifier = Self.plainCellID
                return cell
            }()
            cell.configure(row: outline, controller: self)
            return cell
        }
        let measures = heights.fixed(item) == nil
        let root = SidebarListCell(
            row: item, model: model, spaceID: spaceID, context: context,
            onHeight: measures ? { [weak self] in self?.measuredHeight($0, for: item.id) } : nil
        )
        if let cell = tableView.makeView(withIdentifier: Self.cellID, owner: nil) as? SidebarListCellView {
            SidebarListCellCounters.configures += 1
            cell.hosting.rootView = root
            return cell
        }
        let cell = SidebarListCellView(root: root)
        cell.identifier = Self.cellID
        cell.hosting.multiDragItems = { [weak self] host, items in self?.multiDragItems(in: host, original: items) }
        return cell
    }
}

extension SidebarListHeights {
    /// `SidebarMetrics`' pitch and header geometry.
    static let sidebar: SidebarListHeights = {
        var heights = SidebarListHeights()
        heights.rowPitch = Double(SidebarMetrics.rowPitch)
        heights.header = Double(SidebarMetrics.headerHeight + SidebarMetrics.headerToFirstRow)
        return heights
    }()
}

/// The sidebar's own place for the keyboard while it is "on a row": after a
/// row's edit ended with Return, what is typed next is not the page's. It draws
/// nothing and takes no click; the row it is on draws the ring. ↑ ↓ ← → and Return
/// go to `onKey` (`SidebarKeyboardStops`), Esc gives the keyboard back to the page,
/// and a click in the page, the command bar or another field takes it as usual.
/// Other keys, Space among them, go on up the responder chain as before.
///
/// For VoiceOver the row is the focus: the row's own cell when there is one
/// (`focusedElement`), else this view under the row's name and place.
final class SidebarRowKeyView: NSView {
    /// The row the keyboard is on; nil when this view does not have the keyboard.
    var rowID: UUID? {
        get { holdsKeyboard ? readRow() : nil }
        set { writeRow(newValue) }
    }
    /// Where the row is kept: the model's place for this view's window, so the rows
    /// that draw the ring read it too. On its own the view keeps it itself.
    lazy var readRow: () -> UUID? = { [unowned self] in self.ownRow }
    lazy var writeRow: (UUID?) -> Void = { [unowned self] in self.ownRow = $0 }
    private var ownRow: UUID?
    var onEscape: () -> Void = {}
    var onKey: (SidebarKeyboardKey) -> Void = { _ in }
    /// The row's own accessibility element, if it has one on screen.
    var focusedElement: () -> Any? = { nil }
    var rowLabel: (UUID) -> String? = { _ in nil }
    var rowValue: (UUID) -> String? = { _ in nil }
    /// The row's frame on screen, when it is known.
    var rowFrame: (UUID) -> NSRect? = { _ in nil }

    var holdsKeyboard: Bool { window.map { $0.firstResponder === self } ?? false }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        // The row draws Darni's ring; the system's is never drawn for this view.
        focusRingType = .none
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Takes the keyboard and puts it on `id`. The view that had it lets go first
    /// (another list of the same window clears the shared row as it does), so the
    /// row is written after.
    func hold(on id: UUID) -> Bool {
        guard let window, window.makeFirstResponder(self) else { return false }
        rowID = id
        return true
    }

    override var acceptsFirstResponder: Bool { true }

    override func resignFirstResponder() -> Bool {
        rowID = nil
        return super.resignFirstResponder()
    }

    override func cancelOperation(_ sender: Any?) { onEscape() }

    /// The key a key-down stands for here, with no ⌘, ⌃, ⌥ or ⇧ held.
    static func key(for event: NSEvent) -> SidebarKeyboardKey? {
        guard event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty else { return nil }
        switch event.keyCode {
        case 126: return .up
        case 125: return .down
        case 123: return .left
        case 124: return .right
        case 36, 76: return .open
        default: return nil
        }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { return onEscape() }
        if let key = Self.key(for: event) { return onKey(key) }
        super.keyDown(with: event)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    // MARK: Accessibility

    override var accessibilityFocusedUIElement: Any? {
        guard rowID != nil else { return super.accessibilityFocusedUIElement }
        return focusedElement() ?? self
    }

    override func isAccessibilityElement() -> Bool { rowID != nil && focusedElement() == nil }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? { rowID.flatMap(rowLabel) }
    override func accessibilityValue() -> Any? { rowID.flatMap(rowValue) }
    override func isAccessibilityFocused() -> Bool { rowID != nil }
    override func accessibilityFrame() -> NSRect { rowID.flatMap(rowFrame) ?? super.accessibilityFrame() }
    override func accessibilityPerformPress() -> Bool {
        guard rowID != nil else { return false }
        onKey(.open)
        return true
    }
}

/// The responder a list's multi-row selection holds the keyboard with:
/// Edit › Copy (⌘C) copies the selected rows' links, Esc drops the selection.
/// Other keys go on up the responder chain.
final class SidebarSelectionKeyView: NSView, NSMenuItemValidation {
    var onCopy: () -> Bool = { false }
    var onCancel: () -> Bool = { false }
    var hasSelection: () -> Bool = { false }
    /// Rows are selected in this view's window, whether or not a Peek has set them aside:
    /// the keyboard here is the selection's. Without one this view shows nothing
    /// (`BrowserViewModel.keyboardIsNobodys`).
    var holdsSelection: () -> Bool = { false }

    /// The keys act on `model`'s selection in the window `window` names. A
    /// Peek in front sets the selection aside (`activeSelectionIDs`): ⌘C
    /// copies nothing, and Esc never gets here while it is open, since the
    /// Peek's Esc runs first (`handlePeekEscape`, before the responders).
    func bind(to model: BrowserViewModel, window: @escaping () -> SidebarWindowID?) {
        onCopy = { [weak model] in
            guard let model, let ids = model.activeSelectionIDs(in: window()) else { return false }
            model.copyLinks(of: ids)
            return true
        }
        onCancel = { [weak model] in
            guard let model, model.store.multiSelection(in: window()) != nil else { return false }
            model.clearSelection(in: window())
            return true
        }
        hasSelection = { [weak model] in model?.activeSelectionIDs(in: window()) != nil }
        holdsSelection = { [weak model] in model?.store.multiSelection(in: window()) != nil }
    }

    override var acceptsFirstResponder: Bool { true }

    @objc func copy(_ sender: Any?) {
        if !onCopy() { NSSound.beep() }
    }

    override func cancelOperation(_ sender: Any?) {
        if !onCancel() { super.cancelOperation(sender) }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53, onCancel() { return }
        super.keyDown(with: event)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        item.action == #selector(copy(_:)) ? hasSelection() : true
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// A table that never takes keyboard focus or draws a selection, and lets
/// clicks reach the SwiftUI rows inside its cells.
/// Responsive scrolling takes a gesture's events after the first straight off
/// the queue, past `sendEvent`, so the space-swipe monitor (a local event
/// monitor) only ever saw a swipe begin and the pager was left mid-swipe.
private final class SidebarScrollView: NSScrollView {
    override class var isCompatibleWithResponsiveScrolling: Bool { false }

    /// The menu for a right-click no row took (the table and the clip view
    /// have none, so the click comes up to here); nil for none.
    var emptySpaceMenu: ((NSEvent) -> NSMenu?)?

    override func menu(for event: NSEvent) -> NSMenu? {
        emptySpaceMenu?(event) ?? super.menu(for: event)
    }

    // MARK: The list's own drop area

    /// AppKit offers a drag to the deepest view registered for it, so a
    /// row's own drop target, which is inside this view, comes first. What
    /// reaches here is over the rest of the list: the space header, the
    /// Today divider, New Tab, the rows' margins, the room under the last
    /// row. The list aims the drag by where the pointer is
    /// (`SidebarListController.listDragUpdated`).
    weak var dropArea: SidebarListController?

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { dropArea?.listDragUpdated(sender) ?? [] }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { dropArea?.listDragUpdated(sender) ?? [] }
    override func draggingExited(_ sender: NSDraggingInfo?) { dropArea?.listDragExited() }
    override func draggingEnded(_ sender: NSDraggingInfo) { dropArea?.listDragExited() }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { dropArea != nil }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool { dropArea?.listDragPerform(sender) ?? false }
}

private final class SidebarTableView: NSTableView {
    override var acceptsFirstResponder: Bool { false }
    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?) -> Bool { true }
    override func menu(for event: NSEvent) -> NSMenu? { nil }
}

/// A row view with nothing of its own to draw: the SwiftUI row draws its
/// hover and selected states.
///
/// While a drag's drop line is above the row, the row's cell is drawn
/// `gapOffset` lower to make room for the line. The row view itself stays
/// where the table put it, so the table's own layout, its row rectangles and
/// the pointer's place among them are the same with and without the line.
final class SidebarTableRowView: NSTableRowView {
    /// How far down the row's cell is drawn (`SidebarDropLineMetrics.gap`, or 0).
    private(set) var gapOffset: CGFloat = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        // The cell is drawn past the row's lower edge while the line is above it.
        clipsToBounds = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func drawSelection(in dirtyRect: NSRect) {}
    override func drawBackground(in dirtyRect: NSRect) {}
    override var isEmphasized: Bool {
        get { false }
        set {}
    }

    private var cell: NSView? { numberOfColumns > 0 ? view(atColumn: 0) as? NSView : nil }

    /// The cell's place in the row for `gapOffset`.
    private func cellOrigin(_ cell: NSView) -> NSPoint {
        NSPoint(x: cell.frame.origin.x, y: isFlipped ? gapOffset : -gapOffset)
    }

    /// Animated: the cell goes to its new place on the sidebar's spring. Not
    /// animated: it is there at once, and a move still running ends.
    func setGapOffset(_ offset: CGFloat, animated: Bool) {
        guard offset != gapOffset || !animated else { return }
        gapOffset = offset
        guard let cell else { return }
        SidebarDropSpring.move(cell, to: cellOrigin(cell), animated: animated)
    }

    /// A row that comes on show under the line gets its cell after its offset.
    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        if gapOffset != 0 { needsLayout = true }
    }

    /// The table lays the cell out at the row's top: it goes back to its
    /// place beside the line. A move still running goes on, since it is
    /// drawn relative to that place.
    override func layout() {
        super.layout()
        guard let cell else { return }
        let origin = cellOrigin(cell)
        if cell.frame.origin != origin { cell.setFrameOrigin(origin) }
    }
}

/// How often the cells' hosting views lay out and are handed a new row.
/// The bench's scroll scenario reads and resets them per iteration (perf-6):
/// a scroll step should lay out only the newly configured cells.
enum SidebarListCellCounters {
    @MainActor static var layouts = 0
    @MainActor static var configures = 0
    /// Plain rows that started hosting their SwiftUI row (perf-7).
    @MainActor static var hostings = 0
}

/// A reusable cell: one hosting view filling it.
private final class SidebarListCellView: NSView {
    let hosting: SidebarCountingHostingView<SidebarListCell>

    init(root: SidebarListCell) {
        hosting = SidebarCountingHostingView(rootView: root)
        super.init(frame: .zero)
        hosting.sizingOptions = []
        hosting.autoresizingMask = [.width, .height]
        hosting.frame = bounds
        addSubview(hosting)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }
}

/// One cell's SwiftUI root: the carried environment, then the row. The row
/// id is the content's identity, so a reused cell starts the new row with
/// fresh state (hover, rename) instead of the last one's.
struct SidebarListCell: View {
    let row: SidebarListRow
    let model: BrowserViewModel
    let spaceID: Space.ID
    let context: SidebarListCellContext
    /// Set for rows that size to their content.
    let onHeight: ((Double) -> Void)?

    var body: some View {
        content
            .id(row.id)
            .padding(.horizontal, SidebarMetrics.rowInset)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .foregroundStyle(context.chrome.title)
            .tint(context.tint)
            .environment(\.themeChrome, context.chrome)
            .environment(\.sidebarWindow, context.window)
            .coversHelpUnderQuestion(model, sidebar: context.window)
            .environment(\.spacePager, context.pager)
            .environment(\.colorScheme, context.colorScheme)
            .environment(\.isMiniSidebar, context.isMini)
            .ignoresSafeArea()
    }

    @ViewBuilder
    private var content: some View {
        if let onHeight {
            rowContent
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: Double.self) { Double($0.size.height) } action: { onHeight($0) }
        } else {
            rowContent
        }
    }

    @ViewBuilder
    private var rowContent: some View {
        switch row {
        case .header:
            SidebarHeaderCell(model: model, spaceID: spaceID)
        case .item(let item, _):
            SidebarEntryRow(
                id: item.id,
                depth: item.depth,
                spaceID: spaceID,
                model: model,
                dropPosition: context.dropState?.targetID == item.id ? context.dropState?.position : nil,
                draggedItemID: context.draggedBinding,
                dropState: context.dropStateBinding
            )
            .equatable()
        case .todayDivider:
            if context.isMini {
                MiniTodayDivider()
            } else {
                SidebarTodayCell(model: model, spaceID: spaceID)
            }
        case .newTab:
            Group {
                if context.isMini {
                    MiniNewTabRowView { model.newTab() }
                } else {
                    NewTabRowView { model.newTab() }
                }
            }
            .contextMenu { NewTabGroupMenuItem(model: model, spaceID: spaceID) }
        case .sectionEnd(let section, let isEmpty):
            SectionEndDropZone(
                destination: .section(spaceID: spaceID, section: section),
                placeholder: isEmpty ? (section == .pinned ? "Drop here to pin" : "Drop here to unpin") : nil,
                model: model,
                draggedItemID: context.draggedBinding,
                dropState: context.dropStateBinding,
                miniSymbol: section == .pinned ? "pin" : "pin.slash",
                listAim: context.sectionEndBinding(section)
            )
        }
    }
}

/// The space header row. It reads the space, whether Pinned has rows and
/// its collapse here, in the cell, so only this cell redraws for them.
private struct SidebarHeaderCell: View {
    let model: BrowserViewModel
    let spaceID: Space.ID
    @Environment(\.sidebarWindow) private var window
    @Environment(\.isMiniSidebar) private var isMini

    var body: some View {
        let space = model.store.space(withID: spaceID) ?? model.space(in: window)
        let collapsed = model.isPinnedSectionCollapsed(spaceID: space.id, in: window)
        Group {
            if isMini {
                MiniSpaceHeaderView(
                    model: model,
                    space: space,
                    hasPinned: !model.store.outline(for: space.id).pinned.isEmpty,
                    isPinnedCollapsed: collapsed,
                    onTogglePinned: { model.togglePinnedSection(spaceID: space.id, in: window) }
                )
            } else {
                SpaceHeaderView(
                    model: model,
                    space: space,
                    hasPinned: !model.store.outline(for: space.id).pinned.isEmpty,
                    isPinnedCollapsed: collapsed,
                    onTogglePinned: { model.togglePinnedSection(spaceID: space.id, in: window) }
                )
            }
        }
        .padding(.bottom, SidebarMetrics.headerToFirstRow)
    }
}

/// The Today divider row; it reads whether Today has tabs in the cell.
private struct SidebarTodayCell: View {
    let model: BrowserViewModel
    let spaceID: Space.ID

    var body: some View {
        TodayHeaderView(model: model, spaceID: spaceID, hasTabs: !model.store.outline(for: spaceID).today.isEmpty)
    }
}
