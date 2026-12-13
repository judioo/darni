import SwiftUI
import UniformTypeIdentifiers
import SidebarModel

/// Where a drag hovering a sidebar row lands: next to it, or into it (a
/// folder or a tab group takes the item; a tab stacks into a split).
/// `atStart`: under an open folder's or tab group's row, the first place
/// inside it, which is where the pointer is.
enum SidebarDropPosition: Equatable {
    case before, after, into, atStart
}

struct SidebarDropState: Equatable {
    var targetID: UUID
    var position: SidebarDropPosition
}

/// One visible row: an entry and its folder depth. A collapsed folder still
/// shows its selected descendant (Arc's "peeked" expansion state). A closed
/// tab group shows none of its tabs.
struct SidebarRowItem: Identifiable {
    let entry: SidebarEntry
    let depth: Int
    var id: UUID { entry.id }

    static func rows(_ entries: [SidebarEntry], depth: Int = 0, expanded: Set<UUID>, selected: UUID?) -> [SidebarRowItem] {
        entries.flatMap { entry -> [SidebarRowItem] in
            let children: [SidebarEntry]
            switch entry {
            case .folder(let folder): children = folder.children
            case .tabGroup(let reference): children = reference.group.members.map(\.entry)
            case .tab, .split, .easel: return [SidebarRowItem(entry: entry, depth: depth)]
            }
            let header = SidebarRowItem(entry: entry, depth: depth)
            if expanded.contains(entry.id) {
                return [header] + rows(children, depth: depth + 1, expanded: expanded, selected: selected)
            }
            if entry.isFolder, let selected, let leaf = SidebarTree.leaves(children).first(where: { $0.id == selected }) {
                return [header, SidebarRowItem(entry: leaf, depth: depth + 1)]
            }
            return [header]
        }
    }
}

/// One sidebar row by id. Equal inputs skip the body, so a cell whose
/// context changes does not rebuild its row; the row's own reads (its entry,
/// its selection, its engine's activity) redraw it when they change.
struct SidebarEntryRow: View, Equatable {
    let id: UUID
    let depth: Int
    let spaceID: Space.ID
    let model: BrowserViewModel
    /// The drag hovering this row, if any.
    let dropPosition: SidebarDropPosition?
    @Binding var draggedItemID: UUID?
    @Binding var dropState: SidebarDropState?
    @Environment(\.sidebarWindow) private var window
    @Environment(\.isMiniSidebar) private var isMini

    static func == (lhs: SidebarEntryRow, rhs: SidebarEntryRow) -> Bool {
        lhs.id == rhs.id && lhs.depth == rhs.depth && lhs.spaceID == rhs.spaceID
            && lhs.model === rhs.model && lhs.dropPosition == rhs.dropPosition
    }

    var body: some View {
        if let entry = model.store.entry(withID: id) {
            SidebarDropRow(
                entry: entry,
                model: model,
                draggedItemID: $draggedItemID,
                dropState: $dropState
            ) {
                if isMini {
                    MiniSidebarEntryContent(entry: entry, spaceID: spaceID, model: model, isDropTarget: isDropInto)
                } else {
                    entryRow(entry)
                }
            }
            .overlay(alignment: .leading) {
                // A tab group's split has the group's bar beside it, as the group's tabs do
                // (`SidebarPlainRowCell` draws theirs).
                if case .split = entry, let color = model.store.tabGroupColor(holding: id) {
                    TabGroupMemberBar(color: color, x: TabGroupMetrics.barX(inEntryRowAtDepth: depth, isMini: isMini))
                }
            }
            .modifier(ItemIconPopover(model: model, itemID: id))
            .modifier(TabGroupEditorPopover(model: model, anchorID: id, referenceID: id))
            .overlay {
                // The keyboard is on this row. A plain row at rest draws the ring itself
                // (`SidebarPlainRowCell`); this is the live row's, and a group's, a split's, an easel's.
                if model.sidebarKeyboardRow(in: window) == id {
                    SidebarKeyboardRing().padding(.vertical, Self.ringInset(entry))
                }
            }
            .padding(.leading, leadingIndent)
        }
    }

    /// The row's indent for its depth.
    private var leadingIndent: CGFloat {
        SidebarMetrics.rowIndent(depth: depth, isMini: isMini)
    }

    /// From the row's pitch in to its highlight: 36 pt of the 41, a group's header 30,
    /// and an easel's row as tall as its content.
    static func ringInset(_ entry: SidebarEntry) -> CGFloat {
        switch entry {
        case .tabGroup: (SidebarMetrics.rowPitch - TabGroupMetrics.headerHeight) / 2
        case .easel: 0
        case .tab, .folder, .split: (SidebarMetrics.rowPitch - SidebarMetrics.rowHeight) / 2
        }
    }

    private var isDropInto: Bool { dropPosition == .into }

    private func isSelected(_ id: UUID) -> Bool { model.store.isSelected(id, inSpace: spaceID, in: window) }

    /// In this window's ⇧/⌘-click selection, drawn grey unless it is the active row.
    private func isMultiSelected(_ id: UUID) -> Bool { model.store.isMultiSelected(id, in: window) }

    /// A ⇧- or ⌘-click changes the selection instead of `action` (`BrowserViewModel.rowClick`).
    private func click(_ id: UUID, _ action: @escaping () -> Void) -> () -> Void {
        model.rowClick(id, in: window, action)
    }

    @ViewBuilder
    private func entryRow(_ entry: SidebarEntry) -> some View {
        switch entry {
        case .tab(let tab):
            TabRowView(
                tab: tab,
                favicon: model.favicon(for: tab),
                isSelected: isSelected(tab.id),
                showsAudibleIndicator: model.showsAudibleIndicator(for: tab.id),
                isMuted: model.isUserMuted(tab.id),
                isDropTarget: isDropInto,
                isUnloaded: model.isTabUnloaded(tab.id),
                isInPictureInPicture: model.isPictureInPicture(tab.id),
                debuggerHelp: DebuggerSessionText.rowHelp(model.controllingSessions(onTab: tab.id)),
                activity: model.tabActivity(tab.id),
                onSelect: click(tab.id) { model.selectTab(tab.id) },
                onClose: { model.closeTabFromRow(tab.id) },
                onMute: { model.toggleMute(tab.id) },
                onPictureInPicture: { model.setPictureInPicture(false, tabID: tab.id) },
                onCloseOption: { model.unsplitTabIfInSplit(tab.id) },
                onReset: tab.isAwayFromSavedURL ? { model.resetTabToSavedURL(tab.id) } : nil,
                subtitle: model.renameHintSubtitle(for: tab.id),
                closeKind: model.rowCloseKind(of: tab.id),
                onRename: { model.beginRename(.tab(tab.id)) },
                rename: SidebarRowRename(row: tab.id, model: model),
                isMultiSelected: isMultiSelected(tab.id),
                isKeptFromAutoArchive: model.store.isKeptFromAutoArchive(tab.id)
            ) {
                TabContextMenu(model: model, tab: tab)
            }
        case .folder(let folder):
            FolderRowView(
                folder: folder,
                isExpanded: model.store.isFolderExpanded(folder.id),
                isDropTarget: isDropInto,
                holdsOpenTabs: model.folderHoldsOpenTab(folder.id),
                onCloseFolder: { model.closeFolderTabs(folder.id) },
                rename: SidebarRowRename(row: folder.id, model: model),
                isMultiSelected: isMultiSelected(folder.id),
                onToggle: click(folder.id) { model.store.toggleFolderExpanded(folder.id) }
            ) {
                FolderContextMenu(model: model, folder: folder)
            }
        case .tabGroup(let reference):
            TabGroupRowView(
                name: reference.group.displayName,
                color: reference.group.color,
                tabCount: reference.group.tabs.count,
                isExpanded: model.store.isTabGroupExpanded(reference.id),
                isDropTarget: isDropInto,
                onToggle: click(reference.id) { model.toggleTabGroupExpanded(reference.id) },
                onNewTab: { model.newTab(inGroup: reference.groupID) }
            ) {
                TabGroupContextMenu(model: model, reference: reference)
            }
        case .easel(let ref):
            EaselRowView(
                ref: ref,
                title: model.easelTitle(for: ref),
                isNote: model.easelDocumentStore.document(id: ref.easelDocumentID)?.kind == .note,
                isSelected: isSelected(ref.id),
                onSelect: click(ref.id) { model.selectEasel(ref.id) },
                onClose: { model.deleteEaselSidebarItem(ref.id) },
                onRename: { model.renameEasel(documentID: ref.easelDocumentID, title: $0) }
            )
            .contextMenu { SectionItemContextMenu(model: model, entry: entry) }
        case .split(let split):
            SplitRowView(
                split: split,
                isSelected: isSelected(split.id),
                isDropTarget: isDropInto,
                isMultiSelected: isMultiSelected(split.id) && !isSelected(split.id),
                focusedTabID: split.focusTabID,
                favicon: { model.favicon(for: $0) },
                showsAudibleIndicator: { model.showsAudibleIndicator(for: $0) },
                onMutePane: { model.toggleMute($0) },
                onSelectSplit: click(split.id) { model.selectSplit(split.id) },
                onSelectPane: { pane in click(split.id) { model.selectSplit(split.id, focusTabID: pane) }() },
                onCloseSplit: { model.closeSplit(split.id) },
                onClosePane: { option, tabID in
                    if option {
                        model.unsplit(split.id)
                    } else {
                        model.closeTab(tabID)
                    }
                },
                isRenaming: Binding(
                    get: { model.renamingSplitID == split.id },
                    set: { model.renamingSplitID = $0 ? split.id : nil }
                ),
                onRename: { model.renameSplit(split.id, to: $0) },
                paneRename: { SidebarRowRename(row: $0, model: model) },
                onRenamePane: { model.beginRename(.tab($0)) },
                paneDropBoundary: model.splitPaneChipDrag?.boundary(in: split),
                onHoverPane: { pane, hovering in model.splitPaneChipHovered(hovering, tabID: pane, in: split.id) },
                onDragPane: { pane in
                    // The chip's own drag: it carries the split's row, as the row's drag does,
                    // and along the row it reorders the panes.
                    model.splitPaneChipDragBegan(pane, in: split)
                    draggedItemID = split.id
                    SidebarDropHaptics.dragBegan()
                    return SidebarDragPayload.itemProvider(for: split.id)
                }
            ) { paneID in
                SectionItemContextMenu(model: model, entry: entry, paneID: paneID)
            }
        }
    }
}

/// The sidebar's insertion line: where a dragged row lands between rows, or
/// a split's pane between its chips. One weight and one colour for both:
/// the accent every drop area of the sidebar uses (`Color.accentColor`,
/// the Mac's own; on macOS it does not follow a view's `tint`).
struct SidebarInsertionLine: View {
    /// The line's weight, across its length.
    static let thickness: CGFloat = 2
    /// The upright line's length: the split row's whole height. A chip's
    /// drag image is the chip, 26 pt tall, so the line shows above and
    /// below it wherever the image is.
    static let uprightLength: CGFloat = SidebarMetrics.rowHeight

    /// `.horizontal` lies between two rows; `.vertical` stands between two chips.
    let axis: Axis

    var body: some View {
        Capsule()
            .fill(Color.accentColor)
            .frame(width: axis == .vertical ? Self.thickness : nil,
                   height: axis == .vertical ? Self.uprightLength : Self.thickness)
            .allowsHitTesting(false)
    }
}

/// Makes a row draggable and a drop target (Arc `SidebarCellDropFeedbackView`).
/// Where the drag will land is the list's to show: one line for the whole
/// list (`SidebarDropLineView`), or this row's highlight for a drop into it.
/// Placement rules live in `SidebarStore.moveItem`.
struct SidebarDropRow<Content: View>: View {
    let entry: SidebarEntry
    let model: BrowserViewModel
    @Binding var draggedItemID: UUID?
    @Binding var dropState: SidebarDropState?
    @ViewBuilder let content: () -> Content

    @State private var size = CGSize(width: 0, height: 28)
    @Environment(\.sidebarWindow) private var window

    var body: some View {
        content()
            // A geometry observer, not a GeometryReader view per row.
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
            .onDrag {
                draggedItemID = entry.id
                // On a split's pane chip the same drag can reorder the panes along the row.
                model.sidebarDragBegan(on: entry)
                SidebarDropHaptics.dragBegan()
                return SidebarDragPayload.itemProvider(for: entry.id)
            }
            .onDrop(
                of: SidebarURLDropLoader.acceptedTypes,
                delegate: SidebarRowDropDelegate(
                    target: entry,
                    rowHeight: size.height,
                    rowWidth: size.width,
                    model: model,
                    window: window,
                    draggedItemID: $draggedItemID,
                    dropState: $dropState
                )
            )
    }
}

/// A tab dropped on the middle of another tab or a split stacks them (Arc's
/// drag-to-combine), but only once the pointer has rested there: a quick
/// pass over a row, or a click that turned into a short drag, reorders.
@MainActor
enum SidebarGroupingDwell {
    static let delay: TimeInterval = 0.5
    private static var target: UUID?
    private static var since: TimeInterval = 0

    /// Whether the pointer has been over `targetID`'s middle for `delay`; nil resets.
    static func isReady(over targetID: UUID?, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        guard let targetID else {
            target = nil
            return false
        }
        if target != targetID {
            target = targetID
            since = now
        }
        return now - since >= delay
    }
}

struct SidebarRowDropDelegate: DropDelegate {
    let target: SidebarEntry
    let rowHeight: CGFloat
    var rowWidth: CGFloat = 0
    let model: BrowserViewModel
    /// The window this row is in.
    var window: SidebarWindowID? = nil
    @Binding var draggedItemID: UUID?
    @Binding var dropState: SidebarDropState?

    /// The dragged row: this window's own, or the drag that began in another
    /// window and is now over this row (`BrowserViewModel.sidebarDrag`).
    private func draggedItem(_ info: DropInfo) -> UUID? {
        SidebarDragPayload.draggedItem(info, local: draggedItemID, model: model)
    }

    /// A split's own row under the drag of one of its pane chips: the place
    /// the pane would take there (nil over its own chip). Any other drag
    /// over any other row is nil, and goes on as a row drag.
    private func paneDestination(for info: DropInfo) -> Int? {
        guard draggedItem(info) == target.id, case .split(let split) = target else { return nil }
        return model.splitPaneChipDestination(
            in: split,
            x: info.location.x - SplitRowMetrics.chipsLeading,
            width: rowWidth - SplitRowMetrics.chipsLeading - SplitRowMetrics.rowTrailing
        )
    }

    private func position(for info: DropInfo) -> SidebarDropPosition? {
        let draggedItemID = draggedItem(info)
        if draggedItemID == nil, SidebarDragPayload.hasItem(info) || SidebarURLDropLoader.hasLinks(info) {
            // An external link, or a sidebar drag the model does not know, lands next to this row.
            return info.location.y / max(rowHeight, 1) < 0.5 ? .before : .after
        }
        guard let draggedItemID, draggedItemID != target.id,
              model.store.entry(withID: draggedItemID) != nil else { return nil }
        let fraction = info.location.y / max(rowHeight, 1)
        if let rows = model.draggedSelection(draggedItemID) { return position(carrying: rows, fraction: fraction) }
        switch target {
        case .folder(let folder):
            // The store's own rule: a tab, a split, an easel, or a folder this one is not inside.
            if model.store.canMove(draggedItemID, intoFolder: folder.id), (0.25 ... 0.75).contains(fraction) { return .into }
        case .tabGroup(let reference):
            // A tab joins the group; any other row lands beside the group's.
            if model.store.canMove(draggedItemID, intoTabGroup: reference.groupID), (0.25 ... 0.75).contains(fraction) { return .into }
        case .tab, .split:
            if model.store.canCombineIntoSplit(draggedItemID, onto: target.id), (0.3 ... 0.7).contains(fraction) {
                if SidebarGroupingDwell.isReady(over: target.id) { return .into }
            } else {
                _ = SidebarGroupingDwell.isReady(over: nil)
            }
        case .easel:
            break
        }
        return beside(carrying: [draggedItemID], fraction: fraction)
    }

    /// A drag of several rows (a selection): into a folder or a tab group
    /// when one of them can go in, stacked with a tab or split when all of
    /// them can (`SidebarStore.canStackEntries`), else beside the row when
    /// one of them can land there. Nil: no place here (`.forbidden`).
    private func position(carrying rows: [UUID], fraction: CGFloat) -> SidebarDropPosition? {
        let store = model.store
        switch target {
        case .folder(let folder):
            if store.canDropEntries(rows, intoFolder: folder.id), (0.25 ... 0.75).contains(fraction) { return .into }
        case .tabGroup(let reference):
            if store.canDropEntries(rows, intoTabGroup: reference.groupID), (0.25 ... 0.75).contains(fraction) { return .into }
        case .tab, .split:
            if store.canStackEntries(rows, onto: target.id), (0.3 ... 0.7).contains(fraction) {
                if SidebarGroupingDwell.isReady(over: target.id) { return .into }
            } else {
                _ = SidebarGroupingDwell.isReady(over: nil)
            }
        case .easel:
            break
        }
        return beside(carrying: rows, fraction: fraction)
    }

    /// Beside the row: before it above its midpoint, after it below. Under
    /// an open folder's or tab group's row the place is the first one inside
    /// it, when the rows can go there: that is where the line is, between
    /// the row and its first child. Nil when none of the rows has a place
    /// here (`.forbidden`): no line is shown for a drop that would move nothing.
    private func beside(carrying rows: [UUID], fraction: CGFloat) -> SidebarDropPosition? {
        let store = model.store
        if fraction >= 0.5, let first = model.firstShownChild(of: target), store.canDropEntries(rows, beside: first) { return .atStart }
        guard store.canDropEntries(rows, beside: target.id) else { return nil }
        return fraction < 0.5 ? .before : .after
    }

    func validateDrop(info: DropInfo) -> Bool {
        // A drag from another window is over this one: its sidebar opens for the drop.
        SidebarDragPayload.noteOffered(info, in: window, model: model)
        return draggedItemID != nil || SidebarDragPayload.hasItem(info) || SidebarURLDropLoader.hasLinks(info)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        let draggedItemID = draggedItem(info)
        if draggedItemID == target.id, case .split(let split) = target {
            // The row under its own drag: a pane chip over another chip's place, or nothing.
            let destination = paneDestination(for: info)
            model.splitPaneChipDragMoved(to: destination, in: split)
            if dropState?.targetID == target.id { dropState = nil }
            // The same tick as a row's new drop position: one per chip place.
            if let destination, split.tabs.indices.contains(destination) {
                SidebarDropHaptics.positionChanged(to: SidebarDropState(targetID: split.tabs[destination].id, position: .into))
            }
            return DropProposal(operation: destination == nil ? .forbidden : .move)
        }
        // Over any other row a chip's drag is off its own row, whether or not that row saw it go.
        model.splitPaneChipDragLeftRow()
        guard let position = position(for: info) else {
            if dropState?.targetID == target.id { dropState = nil }
            return DropProposal(operation: .forbidden)
        }
        let state = SidebarDropState(targetID: target.id, position: position)
        if dropState != state { dropState = state }
        if draggedItemID != nil { SidebarDropHaptics.positionChanged(to: state) }
        return DropProposal(operation: draggedItemID != nil || SidebarDragPayload.hasItem(info) ? .move : .copy)
    }

    func dropExited(info: DropInfo) {
        if dropState?.targetID == target.id { dropState = nil }
        // Off its row the chip's drag is the split's own again: no insertion line left behind,
        // and the sidebar's drop areas open, as for any row's drag.
        if case .split(let split) = target {
            model.splitPaneChipDragMoved(to: nil, in: split)
            if draggedItem(info) == target.id { model.splitPaneChipDragLeftRow() }
        }
    }

    func performDrop(info: DropInfo) -> Bool {
        // Read before the drag is cleared below.
        let draggedItemID = draggedItem(info)
        defer {
            self.draggedItemID = nil
            dropState = nil
            _ = SidebarGroupingDwell.isReady(over: nil)
            model.sidebarDragEnded()
        }
        if case .split(let split) = target, let destination = paneDestination(for: info) {
            let moved = model.dropSplitPaneChip(in: split, at: destination)
            SidebarDropHaptics.dropped(moved: moved)
            return moved
        }
        if draggedItemID == nil, let position = position(for: info) {
            let target = target.id, model = model
            if SidebarDragPayload.hasItem(info) {
                return SidebarDragPayload.load(info) { id in
                    model.moveItem(id, relativeTo: target, after: position == .after)
                }
            }
            return SidebarURLDropLoader.load(info) { urls in
                model.openDroppedURLs(urls, relativeTo: target, after: position == .after)
            }
        }
        guard let draggedItemID, let position = position(for: info) else { return false }
        withAnimation(.easeInOut(duration: 0.15)) {
            // A drag begun on a selected row carries the whole selection (`rowsForDrag`).
            let selection = model.draggedSelection(draggedItemID)
            switch (position, target) {
            case (.into, .folder(let folder)):
                if let selection { model.moveItems(selection, intoFolder: folder.id) }
                else { model.moveItem(draggedItemID, intoFolder: folder.id) }
            case (.into, .tabGroup(let reference)):
                if let selection { model.addTabs(selection, toGroup: reference.groupID) }
                else { model.addTab(draggedItemID, toGroup: reference.groupID) }
            case (.into, _):
                if let selection { model.stackDraggedRows(selection, onto: target.id) }
                else { model.combineIntoSplit(draggedItemID, onto: target.id) }
            case (.before, _), (.after, _):
                let after = position == .after
                if let selection { model.moveDraggedSelection(selection, relativeTo: target.id, after: after) }
                else { model.moveItem(draggedItemID, relativeTo: target.id, after: after) }
            case (.atStart, _):
                // Before the first row inside: the same move as a drop on that row's upper half.
                guard let first = model.firstShownChild(of: target) else { break }
                if let selection { model.moveDraggedSelection(selection, relativeTo: first, after: false) }
                else { model.moveItem(draggedItemID, relativeTo: first, after: false) }
            }
        }
        SidebarDropHaptics.dropped(moved: true)
        return true
    }
}

/// Drop area after a container's last row: appends there (pins into an
/// empty Pinned section, unpins into Today, adds to favorites).
struct SectionEndDropZone: View {
    let destination: SidebarStore.ItemDestination
    let placeholder: String?
    let model: BrowserViewModel
    @Binding var draggedItemID: UUID?
    @Binding var dropState: SidebarDropState?
    /// The mini sidebar's stand-in for the placeholder's words.
    var miniSymbol = "plus"
    /// In a space's list: whether the section's end is the drag's aim, read
    /// and written here. The list then draws the drop line itself, under the
    /// section's last row (`SidebarDropLineView`), and this zone draws none.
    var listAim: Binding<Bool>? = nil

    @State private var isTargetedHere = false
    @Environment(\.isMiniSidebar) private var isMini
    @Environment(\.sidebarWindow) fileprivate var window

    private var isTargeted: Bool { listAim?.wrappedValue ?? isTargetedHere }

    var body: some View {
        ZStack {
            if let placeholder {
                Group {
                    if isMini {
                        Image(systemName: miniSymbol)
                            .font(.system(size: 11, weight: .medium))
                            .darniHelp(placeholder)
                    } else {
                        Text(placeholder)
                            .font(.caption)
                    }
                }
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                            .foregroundStyle(isTargeted ? Color.accentColor : Color.secondary.opacity(0.5))
                    )
            } else if listAim == nil {
                Capsule()
                    .fill(isTargeted ? Color.accentColor : .clear)
                    .frame(height: 2)
                    .padding(.horizontal, 6)
            }
        }
        // Takes no room until a drag is under way, so the rows keep Arc's pitch.
        .frame(maxWidth: .infinity, minHeight: placeholder == nil ? (draggedItemID == nil ? 0 : 10) : nil,
               maxHeight: placeholder == nil && draggedItemID == nil ? 0 : nil)
        .contentShape(Rectangle())
        .onDrop(of: SidebarURLDropLoader.acceptedTypes, delegate: EndDropDelegate(zone: self, isTargeted: listAim ?? $isTargetedHere))
    }

    private struct EndDropDelegate: DropDelegate {
        let zone: SectionEndDropZone
        @Binding var isTargeted: Bool

        /// The dragged row: this window's own, or another window's drag over this zone.
        private func draggedItem(_ info: DropInfo) -> UUID? {
            SidebarDragPayload.draggedItem(info, local: zone.draggedItemID, model: zone.model)
        }

        func validateDrop(info: DropInfo) -> Bool {
            SidebarDragPayload.noteOffered(info, in: zone.window, model: zone.model)
            return zone.draggedItemID != nil || SidebarDragPayload.hasItem(info) || SidebarURLDropLoader.hasLinks(info)
        }

        func dropEntered(info: DropInfo) {
            aim(info)
            zone.dropState = nil
            if draggedItem(info) != nil { SidebarDropHaptics.enteredSectionEnd() }
        }

        /// The zone is the drag's aim. In a space's list that is what puts the
        /// drop line under the section's last row, so a drag the zone refuses
        /// is not aimed here, and the aim is said again on every move: the
        /// list's own drop area lets go of the drag as this zone takes it,
        /// in whichever order AppKit tells the two.
        private func aim(_ info: DropInfo) {
            let targeted = zone.listAim == nil || !refuses(draggedItem(info))
            if isTargeted != targeted { isTargeted = targeted }
        }

        /// Another profile's favorites take no drop (`asksBeforeProfileDrop`
        /// refuses the move): the zone says so instead of accepting it. A
        /// drag of several rows is refused when the zone can take none of
        /// them (folders after Today's last row, no plain tab for favorites).
        private func refuses(_ id: UUID?) -> Bool {
            guard let id else { return false }
            let model = zone.model, parent = model.store.resolvedParent(zone.destination)
            if let rows = model.draggedSelection(id) { return model.draggedRows(rows, thatCanGoInto: parent).isEmpty }
            guard case .favorites(let profileID) = parent else { return false }
            return model.store.crossesProfile([id], to: .favorites(profileID))
        }

        func dropUpdated(info: DropInfo) -> DropProposal? {
            if zone.listAim != nil { aim(info) }
            if zone.draggedItemID == nil, !SidebarDragPayload.hasItem(info) {
                return DropProposal(operation: SidebarURLDropLoader.hasLinks(info) ? .copy : .forbidden)
            }
            return DropProposal(operation: refuses(draggedItem(info)) ? .forbidden : .move)
        }

        func dropExited(info: DropInfo) { isTargeted = false }

        func performDrop(info: DropInfo) -> Bool {
            isTargeted = false
            // Read before the drag is cleared below.
            let dragged = draggedItem(info)
            defer { zone.draggedItemID = nil }
            if refuses(dragged) { return false }
            guard let dragged else {
                let model = zone.model, destination = zone.destination
                if SidebarDragPayload.hasItem(info) {
                    return SidebarDragPayload.load(info) { id in
                        let parent = model.store.resolvedParent(destination)
                        let count = model.store.entries(in: parent).filter { $0.id != id }.count
                        model.moveItem(id, to: destination, index: count)
                    }
                }
                return SidebarURLDropLoader.load(info) { urls in model.openDroppedURLs(urls, appendingTo: destination) }
            }
            let store = zone.model.store
            let count = store.entries(in: store.resolvedParent(zone.destination)).filter { $0.id != dragged }.count
            withAnimation(.easeInOut(duration: 0.15)) {
                if var selection = zone.model.draggedSelection(dragged) {
                    // A favorites strip takes its own rule's rows; any other end moves what it can (`moveEntries`).
                    if case .favorites = store.resolvedParent(zone.destination) {
                        selection = zone.model.draggedRows(selection, thatCanGoInto: store.resolvedParent(zone.destination))
                    }
                    zone.model.moveDraggedSelection(selection, appendingTo: zone.destination)
                } else {
                    zone.model.moveItem(dragged, to: zone.destination, index: count)
                }
            }
            SidebarDropHaptics.dropped(moved: true)
            return true
        }
    }
}

/// Reads links and files dropped on the sidebar from pages and other apps.
enum SidebarURLDropLoader {
    /// Sidebar drags carry their UUID as plain text (and `SidebarDragType`).
    static let acceptedTypes: [UTType] = [.plainText, .url, .fileURL, SidebarDragPayload.contentType]

    static func hasLinks(_ info: DropInfo) -> Bool {
        info.hasItemsConforming(to: [.url, .fileURL])
    }

    /// Loads every dropped URL, then calls `open` once on the main queue. False when nothing can load.
    static func load(_ info: DropInfo, open: @escaping ([URL]) -> Void) -> Bool {
        let providers = info.itemProviders(for: [.fileURL, .url])
        guard !providers.isEmpty else { return false }
        let group = DispatchGroup()
        let lock = NSLock()
        var urls = [URL?](repeating: nil, count: providers.count)
        for (index, provider) in providers.enumerated() {
            group.enter()
            _ = provider.loadObject(ofClass: NSURL.self) { object, _ in
                lock.lock()
                urls[index] = (object as? NSURL).map { $0 as URL }
                lock.unlock()
                group.leave()
            }
        }
        group.notify(queue: .main) { open(urls.compactMap { $0 }) }
        return true
    }
}
