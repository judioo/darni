import AppKit
import SwiftUI
import SidebarModel

// Sidebar item context menus (SIDEBAR-SPEC §4.9: pin/unpin, rename, duplicate,
// copy URL, move to space, archive, close; folders: rename, expand, delete).

struct TabContextMenu: View {
    let model: BrowserViewModel
    let tab: Tab
    @Environment(\.sidebarWindow) private var window

    var body: some View {
        let targets = model.store.menuTargets(for: tab.id, in: window)
        if targets.count > 1 {
            SelectionContextMenu(model: model, ids: targets)
        } else {
            singleTabMenu
        }
    }

    @ViewBuilder
    private var singleTabMenu: some View {
        let store = model.store
        let kind = store.kind(of: tab.id)
        let inSplit = store.splitContaining(tabID: tab.id) != nil
        // A tab group's tab is the group's, not one space's: it has the group's items in place of a space tab's.
        let inGroup = store.tabGroupID(holding: tab.id) != nil
        let isSpaceTab = (kind == .pinned || kind == .today) && !inSplit && !inGroup

        if kind == .favorite {
            Button("Remove from Favorites") { model.removeFavorite(tab.id) }
            Button("Move to Pinned") { model.moveFavoriteToPinned(tab.id) }
        } else if isSpaceTab {
            Button(kind == .pinned ? "Unpin Tab" : "Pin Tab") { model.togglePin(tab.id) }
            Button("Add to Favorites") { model.addToFavorites(tab.id) }
        }
        if kind != .favorite, !inSplit {
            TabGroupTabMenuItems(model: model, tabID: tab.id)
        }
        if kind == .pinned, !inSplit {
            Divider()
            Button("Reset to Pinned URL") { model.resetTabToSavedURL(tab.id) }
                .disabled(!tab.isAwayFromSavedURL)
            Button("Make This the Pinned URL") { model.updateSavedURLToCurrent(tab.id) }
                .disabled(!tab.isAwayFromSavedURL)
        }
        Divider()
        // The person's Sleep, as the Task Manager's Sleep Tab (same order: Sleep, then
        // Unload): the tab stops at once until it is opened; off with the reason when it
        // can't apply.
        let sleepRefusal = model.sleepTabUnavailable(tab.id)
        Button("Sleep Tab") { model.sleepTabFromSidebar(tab.id) }
            .disabled(sleepRefusal != nil)
            .help(sleepRefusal?.text ?? TabSleepUnavailable.sleepHelp)
        Button("Unload Tab") { model.unloadTab(tab.id) }
            .disabled(!model.canUnloadTab(tab.id))
            .help(TabSleepUnavailable.unloadHelp)
        Button("Rename…") { model.beginRename(.tab(tab.id)) }
        if tab.customTitle != nil {
            Button("Reset Title") { model.resetTitle(tab.id) }
                .help("Shows the page’s own title again")
        }
        ItemIconMenu(model: model, itemID: tab.id)
        Button("Duplicate") { model.duplicateTab(tab.id) }
        Button("Copy Link") { model.copyURL(of: tab.id) }
        Button("Copy Link as Markdown") { model.copyURL(of: tab.id, format: .markdown) }
        if model.tabActivity(tab.id) == .crashed {
            Button("Reload Crashed Page") { model.reloadCrashedTab(tab.id) }
        }
        if isSpaceTab {
            Menu("Move to Folder") {
                let outline = store.folderOutline(in: store.spaceContaining(tabID: tab.id))
                ForEach(outline, id: \.folder.id) { item in
                    Button(String(repeating: "    ", count: item.depth) + item.folder.title) {
                        model.moveItem(tab.id, intoFolder: item.folder.id)
                    }
                    .disabled(store.parentFolderID(of: tab.id) == item.folder.id)
                }
                if !outline.isEmpty { Divider() }
                Button("New Folder with Tab") { model.newFolder(containing: [tab.id]) }
                if store.parentFolderID(of: tab.id) != nil, let spaceID = store.spaceContaining(tabID: tab.id) {
                    Button("Out of Folder") {
                        let count = store.content(for: spaceID).pinned.count
                        model.moveItem(tab.id, to: .section(spaceID: spaceID, section: .pinned), index: count)
                    }
                }
            }
            if let spaceID = store.spaceContaining(tabID: tab.id) {
                MoveToSpaceMenu(model: model, spaceID: spaceID) { model.moveTab(tab.id, toSpace: $0) }
                MoveToProfileMenu(model: model, ids: [tab.id], spaceID: spaceID)
            }
        }
        if model.canSplitWithSelectedTab(tab.id) {
            Button("Split with Current Tab") { model.splitWithSelectedTab(tab.id) }
        }
        AddToSplitViewMenu(model: model, ids: [tab.id])
        Button("Open in Little Darni") { model.openLittleArc(url: tab.url, title: tab.displayTitle, profileID: model.profileID(for: tab)) }
        if BoostScopeMatcher.urlIsEligibleForBoosts(tab.url) {
            Button("Edit Boost for This Site") {
                model.selectTab(tab.id)
                model.editBoostFromTabContextMenu()
            }
        }
        Divider()
        // A plain Today tab only: nothing else is archived by the clock.
        if let keep = store.autoArchiveKeepChoice(for: [tab.id]) {
            Button(keep.title) { model.toggleKeepFromAutoArchive([tab.id]) }
                .help(AutoArchiveKeepChoice.menuHelp)
        }
        if isSpaceTab || inGroup {
            Button("Archive Tab") { model.archiveTab(tab.id) }
        }
        if kind == .pinned, !inSplit {
            Button("Unload Tab") { model.closeTab(tab.id) }
            Button("Delete Tab") { model.deleteTab(tab.id) }
        } else {
            Button(kind == .favorite ? "Unload Tab" : "Close Tab") { model.closeTab(tab.id) }
        }
    }
}

struct FolderContextMenu: View {
    let model: BrowserViewModel
    let folder: SidebarFolder
    @Environment(\.sidebarWindow) private var window

    var body: some View {
        let targets = model.store.menuTargets(for: folder.id, in: window)
        if targets.count > 1 {
            SelectionContextMenu(model: model, ids: targets)
        } else {
            singleFolderMenu
        }
    }

    @ViewBuilder
    private var singleFolderMenu: some View {
        let store = model.store
        let expanded = store.isFolderExpanded(folder.id)
        Button("Rename Folder…") { model.beginRename(.folder(folder.id)) }
        ItemIconMenu(model: model, itemID: folder.id)
        Button("New Folder Inside") { model.newFolder(parentFolderID: folder.id) }
        if let spaceID = store.spaceContaining(entryID: folder.id) {
            // The folder goes whole: its tabs, its folders and their order (`moveEntries`).
            MoveToSpaceMenu(model: model, spaceID: spaceID) { model.moveItems([folder.id], toSpace: $0) }
            MoveToProfileMenu(model: model, ids: [folder.id], spaceID: spaceID)
        }
        Divider()
        Button(expanded ? "Collapse Folder" : "Expand Folder") { store.setFolderExpanded(folder.id, !expanded) }
        Button("Expand All Folders") { store.setAllFoldersExpanded(true) }
        Button("Collapse All Folders") { store.setAllFoldersExpanded(false) }
        Divider()
        Button("Remove Folder, Keep Tabs") { model.deleteFolder(folder.id, keepingChildren: true) }
        Button("Delete Folder and Tabs…", role: .destructive) {
            model.pendingDeletion = .folderAndContents(folder.id)
        }
    }
}

/// Splits and easels move between Pinned and Today as one item.
struct SectionItemContextMenu: View {
    let model: BrowserViewModel
    let entry: SidebarEntry
    /// The split pane right-clicked, for its own items.
    var paneID: Tab.ID? = nil
    @Environment(\.sidebarWindow) private var window

    var body: some View {
        let targets = model.store.menuTargets(for: entry.id, in: window)
        if targets.count > 1 {
            SelectionContextMenu(model: model, ids: targets)
        } else {
            singleItemMenu
        }
    }

    @ViewBuilder
    private var singleItemMenu: some View {
        let store = model.store
        if let spaceID = store.spaceContaining(entryID: entry.id),
           case .section(_, let section) = store.parent(of: entry.id) {
            let target: ItemContainerKind.SpaceSection = section == .pinned ? .unpinned : .pinned
            Button(section == .pinned ? "Unpin" : "Pin") {
                let index = target == .pinned ? store.content(for: spaceID).pinned.count : 0
                model.moveItem(entry.id, to: .section(spaceID: spaceID, section: target), index: index)
            }
        } else if let spaceID = store.spaceContaining(entryID: entry.id), store.parentFolderID(of: entry.id) != nil {
            // In a folder it is pinned: Unpin takes it to the top of Today, as a tab's does.
            Button("Unpin") { model.moveItem(entry.id, to: .section(spaceID: spaceID, section: .unpinned), index: 0) }
        }
        // A split or an easel goes into a folder as a tab does.
        if let spaceID = store.spaceContaining(entryID: entry.id) {
            Menu("Move to Folder") {
                let outline = store.folderOutline(in: spaceID)
                ForEach(outline, id: \.folder.id) { item in
                    Button(String(repeating: "    ", count: item.depth) + item.folder.title) {
                        model.moveItem(entry.id, intoFolder: item.folder.id)
                    }
                    .disabled(store.parentFolderID(of: entry.id) == item.folder.id)
                }
                if !outline.isEmpty { Divider() }
                Button("New Folder") { model.newFolder(containing: [entry.id]) }
                if store.parentFolderID(of: entry.id) != nil {
                    Button("Out of Folder") {
                        let count = store.content(for: spaceID).pinned.count
                        model.moveItem(entry.id, to: .section(spaceID: spaceID, section: .pinned), index: count)
                    }
                }
            }
        }
        if case .split(let split) = entry {
            TabGroupSplitMenuItems(model: model, splitID: split.id)
            Button("Rename…") { model.beginSplitRename(split.id) }
        }
        ItemIconMenu(model: model, itemID: entry.id)
        switch entry {
        case .split(let split):
            // Arc's Split View Context Menu: add a tab, separate all, flip,
            // then the right-clicked pane's own items under its title.
            Divider()
            Button("Add Tab to Split View") { model.addBlankPane(to: split.id) }
            Button("Separate All Tabs") { model.unsplit(split.id) }
            Button(split.orientation == .horizontal ? "Arrange Top and Bottom" : "Arrange Side by Side") {
                model.flipSplitOrientation(split.id)
            }
            Button("Expand Current Split") {
                model.selectSplit(split.id, focusTabID: split.focusTabID)
                model.toggleExpandedSplitPane(split.id)
            }
            if let pane = split.tabs.first(where: { $0.id == (paneID ?? split.focusTabID) }) {
                Section(pane.displayTitle) {
                    Button("Rename Pane…") { model.beginRename(.tab(pane.id)) }
                    SplitPaneMoveMenuItems(model: model, tabID: pane.id, moves: split.paneMoves(for: pane.id))
                    Button("Separate from Split View") { model.unsplitTabIfInSplit(pane.id) }
                    Button("Copy Link") { model.copyURL(of: pane.id) }
                    Button("Close Pane") { model.closeTab(pane.id) }
                }
            }
            Divider()
            Button("Copy Links") { model.copySplitLinks(split.id, markdown: false) }
            Button("Copy Links as Markdown") { model.copySplitLinks(split.id, markdown: true) }
            Divider()
            if let spaceID = store.spaceContaining(entryID: split.id) {
                MoveToProfileMenu(model: model, ids: [split.id], spaceID: spaceID)
            }
            Button("Close Split View") { model.closeSplit(split.id) }
        case .easel(let ref):
            Divider()
            Button("Delete") { model.deleteEaselSidebarItem(ref.id) }
        case .tab, .folder, .tabGroup:
            EmptyView()
        }
    }
}

/// The menu of a row inside a multi-row selection: the single row's
/// commands that make sense for several, acting on all of them in sidebar
/// order. A right-click outside the selection gets that row's own menu
/// (and the selection goes, `SidebarListController`).
struct SelectionContextMenu: View {
    let model: BrowserViewModel
    let ids: [UUID]

    /// The rows of a selection that Add to New Group takes: plain tabs and
    /// splits (a split goes whole), and how many tabs that is.
    static func groupableRows(_ ids: [UUID], in store: SidebarStore) -> (rows: [UUID], tabCount: Int) {
        let rows = store.topmostEntries(ids).filter { id in
            switch store.entry(withID: id) {
            case .tab: store.splitContaining(tabID: id) == nil
            case .split: true
            default: false
            }
        }
        return (rows, rows.reduce(0) { $0 + (store.split(withID: $1)?.tabs.count ?? 1) })
    }

    var body: some View {
        let store = model.store
        let tabs = store.plainTabIDs(ids).filter { store.splitContaining(tabID: $0) == nil }
        let today = tabs.filter { store.kind(of: $0) == .today }
        let pinned = tabs.filter { store.kind(of: $0) == .pinned }
        let spaceID = ids.first.flatMap { store.spaceContaining(entryID: $0) }

        Button("Copy Links") { model.copyLinks(of: ids) }
            .disabled(store.linkTabIDs(for: ids).isEmpty)
        Button("Copy Links as Markdown") { model.copyLinks(of: ids, format: .markdown) }
            .disabled(store.linkTabIDs(for: ids).isEmpty)
        Divider()
        if !today.isEmpty {
            Button(today.count == 1 ? "Pin Tab" : "Pin \(today.count) Tabs") { model.pinTabs(today) }
        }
        if !pinned.isEmpty {
            Button(pinned.count == 1 ? "Unpin Tab" : "Unpin \(pinned.count) Tabs") { model.unpinTabs(pinned) }
        }
        if !tabs.isEmpty {
            Button("Add to Favorites") { model.addTabsToFavorites(tabs) }
            Button(tabs.count == 1 ? "Duplicate" : "Duplicate \(tabs.count) Tabs") { model.duplicateTabs(tabs) }
        }
        if model.canOpenInSplitView(ids) {
            Button("Open in Split View") { model.openInSplitView(ids) }
        }
        AddToSplitViewMenu(model: model, ids: ids)
        // Tabs and splits of the selection, in order; the count is of tabs ("Add 3 Tabs to
        // New Group" for one tab and one split of two).
        let groupable = SelectionContextMenu.groupableRows(ids, in: store)
        if model.tabGroupsEnabled, !groupable.rows.isEmpty, let spaceID {
            Button(groupable.tabCount == 1 ? "Add Tab to New Group" : "Add \(groupable.tabCount) Tabs to New Group") {
                model.store.clearMultiSelection(in: model.store.keyWindowID)
                model.newTabGroup(in: spaceID, containing: groupable.rows)
            }
        }
        // Sleep and Unload, as the row menu's (same order): N counts the tabs each
        // acts on; the rest are skipped and the toast says why. Off, with the reason,
        // when no tab can take it; not shown when the rows hold no tab.
        if !store.carriedTabIDs(ids).isEmpty {
            Divider()
            let sleep = model.sleepPlan(for: ids)
            let unload = model.unloadPlan(for: ids)
            Button(sleep.menuTitle) { model.sleepTabs(ids) }
                .disabled(!sleep.isEnabled)
                .help(sleep.help)
            Button(unload.menuTitle) { model.unloadTabs(ids) }
                .disabled(!unload.isEnabled)
                .help(unload.help)
        }
        Divider()
        if let spaceID {
            Menu("Move to Folder") {
                let outline = store.folderOutline(in: spaceID).filter { !ids.contains($0.folder.id) }
                ForEach(outline, id: \.folder.id) { item in
                    Button(String(repeating: "    ", count: item.depth) + item.folder.title) {
                        model.moveItems(ids, intoFolder: item.folder.id)
                    }
                }
                if !outline.isEmpty { Divider() }
                Button("New Folder with Selection") { model.newFolder(withSelection: ids) }
            }
            MoveToSpaceMenu(model: model, spaceID: spaceID) { model.moveItems(ids, toSpace: $0) }
            MoveToProfileMenu(model: model, ids: ids, spaceID: spaceID)
        }
        Divider()
        // The selection's plain Today tabs: N counts the ones it changes.
        if let keep = store.autoArchiveKeepChoice(for: tabs) {
            Button(keep.title) { model.toggleKeepFromAutoArchive(tabs) }
                .help(AutoArchiveKeepChoice.menuHelp)
        }
        if !tabs.isEmpty {
            Button(tabs.count == 1 ? "Archive Tab" : "Archive \(tabs.count) Tabs") { model.archiveTabs(tabs) }
        }
        // Plain tabs that ⌘W would archive: "Archive N Tabs" above is the same command.
        let hasSplit = ids.contains { store.split(withID: $0) != nil }
        let closeTitle = model.closeMenuTitle(for: ids)
        if hasSplit || tabs.isEmpty || closeTitle != "Archive Tabs" {
            Button(closeTitle) { model.closeItems(ids) }
                .disabled(tabs.isEmpty && !hasSplit)
        }
    }
}

/// Move to Space ▸: the other spaces of the row's profile, its containers'
/// too (`spaceMoveDestinations`). A move into another session asks first
/// (`moveEntry`). `move` is the row's own move: a tab, a folder or a selection.
struct MoveToSpaceMenu: View {
    let model: BrowserViewModel
    let spaceID: Space.ID
    let move: (Space.ID) -> Void

    var body: some View {
        let destinations = model.store.spaceMoveDestinations(from: spaceID)
        if !destinations.isEmpty {
            Menu("Move to Space") {
                ForEach(destinations) { space in
                    Button(model.spaceMenuTitle(space)) { move(space.id) }
                }
            }
        }
    }
}

/// Add to Split View ▸: the space's splits with room for these tabs, each
/// named as its sidebar row reads. The tabs become the chosen split's last
/// panes. Not shown when no split can take them (none in the space, all
/// full, or a row that is not a plain tab of the space).
struct AddToSplitViewMenu: View {
    let model: BrowserViewModel
    let ids: [UUID]

    var body: some View {
        let splits = model.addToSplitChoices(for: ids)
        if !splits.isEmpty {
            Menu("Add to Split View") {
                ForEach(splits) { split in
                    Button(split.menuTitle) { model.addTabs(ids, toSplit: split.id) }
                }
            }
        }
    }
}

/// Move to Profile ▸: the other profiles' spaces under each profile's name.
/// Move to Space lists only the row's own profile, so a move that changes
/// the tabs' cookies and sign-ins is always a choice made here, and confirmed.
struct MoveToProfileMenu: View {
    let model: BrowserViewModel
    let ids: [UUID]
    let spaceID: Space.ID

    var body: some View {
        let destinations = model.store.profileMoveDestinations(from: spaceID)
        if !destinations.isEmpty {
            Menu("Move to Profile") {
                // A submenu per profile, not a section: a section header drops the avatar.
                ForEach(destinations, id: \.profile.id) { destination in
                    Menu {
                        ForEach(destination.spaces) { space in
                            Button(model.spaceMenuTitle(space)) { model.requestProfileMove(ids, toSpace: space.id) }
                        }
                    } label: {
                        Image(nsImage: ProfileAvatarPictures.menuImage(for: destination.profile))
                        Text(destination.profile.name)
                    }
                }
            }
        }
    }
}

/// The space menu on the sidebar header and in the space switcher
/// (Arc `spaceHeaderContextMenu`: rename, edit theme, boosts, delete; ReArc adds archive).
struct SpaceContextMenu: View {
    let model: BrowserViewModel
    let space: Space

    var body: some View {
        Button("Rename Space…") { model.beginRename(.space(space.id)) }
        Button("Edit Theme Color") {
            if model.store.activeSpaceID != space.id { model.selectSpace(space.id) }
            model.themePopoverSpaceID = space.id
        }
        Button("Edit Theme and Icon…") { model.spaceEditorID = space.id }
        SpaceProfileMenu(model: model, space: space)
        if model.store.container(ofSpace: space.id) != nil {
            // The state, in words, where New Container for This Space was.
            Text("Container: On")
            Button("Remove Container…") { model.requestContainerRemoval(forSpace: space.id) }
        }
        Divider()
        Button("New Space…") { model.beginSpaceCreation() }
        Button("Reset All Tabs in This Space") {
            if model.store.activeSpaceID != space.id { model.selectSpace(space.id) }
            model.resetPinnedTabs()
        }
        Button("Clear Unpinned Tabs") {
            if model.store.activeSpaceID != space.id { model.selectSpace(space.id) }
            model.clearTodayTabs()
        }
        Divider()
        Button("New Folder") {
            if model.store.activeSpaceID != space.id { model.selectSpace(space.id) }
            model.newFolder()
        }
        Button("Expand All Folders") { model.store.setAllFoldersExpanded(true, in: space.id) }
        Button("Collapse All Folders") { model.store.setAllFoldersExpanded(false, in: space.id) }
        Divider()
        // Under the profile's master switch: with that off there is nothing to turn off here.
        Toggle("Boosts in This Space", isOn: Binding(
            get: { space.boostsEnabled },
            set: { model.setSpaceBoostsEnabled($0, for: space.id) }
        ))
        .disabled(!model.store.boostLibrary(for: space.profileID).masterEnabled)
        Divider()
        // ReArc's own: back from Settings › Profiles › Archived Spaces.
        Button("Archive Space") { model.archiveSpace(space.id) }
            .disabled(!model.canArchiveSpace(space.id))
        Button("Delete Space…", role: .destructive) { model.pendingDeletion = .space(space.id) }
            .disabled(!model.canDeleteSpaces)
    }
}

/// The same complete container choices in the header, space menu and edit sheet.
struct SpaceProfileChoices: View {
    let model: BrowserViewModel
    let space: Space
    /// The heading over the profile rows where the menu opens from an avatar,
    /// which says nothing by itself; a submenu already has its title.
    var heading: String? = nil
    var onSelect: ((Profile.ID) -> Void)? = nil

    var body: some View {
        if model.store.space(withID: space.id) != nil {
            if let heading {
                Section(heading) { rows }
            } else {
                rows
            }
        }
        Divider()
        Button("New Profile…") { model.beginProfileCreation(forSpace: space.id) }
        // A container's space shows Container: On in the space menu instead.
        if model.store.container(ofSpace: space.id) == nil {
            Button("New Container for This Space") { model.createContainerForSpace(space.id) }
        }
    }

    private var rows: some View {
        ProfileMenuChoices(store: model.store, active: space.profileID, disablesActive: true) { profileID in
            if let onSelect { onSelect(profileID) }
            else { model.requestSpaceProfileChange(space.id, to: profileID) }
        }
    }
}

struct SpaceProfileMenu: View {
    let model: BrowserViewModel
    let space: Space

    var body: some View {
        Menu("Change Profile") { SpaceProfileChoices(model: model, space: space) }
            .help("Choose the cookies, sign-ins and site storage used by this space")
    }
}

/// A right-click on the sidebar's empty space, under the last row. As the
/// menu on Chrome's vertical tab strip: what a tab list offers with no tab
/// under the pointer, then Task Manager last, after a divider. New Tab
/// Group is there while Settings › General › Tab groups is on; it makes the
/// group in `spaceID`, the list's space.
enum SidebarEmptySpaceMenu {
    static func menu(model: BrowserViewModel, spaceID: Space.ID) -> NSMenu {
        let menu = NSMenu.darniContextMenu()
        menu.addItem(ClosureMenuItem("New Tab") { model.newTab() })
        menu.addItem(ClosureMenuItem("New Folder") { model.newFolder() })
        if model.tabGroupsEnabled {
            menu.addItem(ClosureMenuItem("New Tab Group") { model.newTabGroup(in: spaceID) })
        }
        menu.addItem(ClosureMenuItem("Reopen Closed Tab") { model.reopenClosedTab() })
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem("Task Manager") { model.showTaskManager() })
        return menu
    }
}
