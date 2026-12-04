import SwiftUI
import SidebarModel

// Tab groups in the sidebar (Chrome's, docs/briefs/2026-11-17-chrome-features.md):
// the group's row, its editor, and its menus. A group does not look like a
// folder: its row is filled with the group's colour and carries a stack
// glyph, and its tabs have a bar in that colour beside them
// (`SidebarPlainRowCell`).

enum TabGroupMetrics {
    /// A stack of cards, not a folder.
    static let symbol = "square.stack.3d.up.fill"
    /// The coloured header inside the row's pitch.
    static let headerHeight: CGFloat = 30
    /// The bar beside a group's tabs.
    static let barWidth: CGFloat = 3
    /// The bar's centre, from the left edge of the group's own row highlight.
    static let barInset: CGFloat = 7
    static let dotSize: CGFloat = 18
    static let editorWidth: CGFloat = 250
    /// The group's tile in the mini sidebar.
    static let miniTile: CGFloat = SidebarMetrics.iconSize + 8

    /// The bar's left edge beside a member at `depth`, from the row's left
    /// edge: one level in from the member, under the group's header. The
    /// group's tabs (`SidebarPlainRowCell`) and its splits (`SidebarEntryRow`)
    /// both place theirs here, so the bars join into one line.
    static func barX(depth: Int, isMini: Bool) -> CGFloat {
        if isMini { return max(1, CGFloat(MiniSidebarLayout.highlight(depth: depth).x) - barWidth - 1) }
        return SidebarMetrics.rowInset + SidebarMetrics.indent(depth: depth - 1) + barInset - barWidth / 2
    }

    /// The same bar for a row drawn in SwiftUI (`SidebarEntryRow`, a group's
    /// split), from the leading edge of that row's own content: the cell
    /// holds the row `SidebarMetrics.rowInset` in from its left edge
    /// (`SidebarListCell`), and the content is its depth's indent further in.
    /// Without the cell's inset a split's bar sat 8 pt to the right of the
    /// tabs' bars and the line broke (seen on screen, 2026-12-04).
    static func barX(inEntryRowAtDepth depth: Int, isMini: Bool) -> CGFloat {
        barX(depth: depth, isMini: isMini) - SidebarMetrics.rowInset - SidebarMetrics.rowIndent(depth: depth, isMini: isMini)
    }
}

/// The bar in the group's colour beside one of its members: the whole row's
/// pitch tall, so the bars of a group's rows join into one line.
struct TabGroupMemberBar: View {
    let color: TabGroupColor
    /// From the leading edge of the view it is laid over.
    let x: CGFloat
    @Environment(\.themeChrome) private var chrome

    var body: some View {
        Capsule()
            .fill(color.color(dark: chrome.isDark))
            .frame(width: TabGroupMetrics.barWidth)
            .frame(maxHeight: .infinity)
            .offset(x: x)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

extension TabGroupColor {
    /// The colour on a sidebar of the given appearance.
    func color(dark: Bool) -> Color { Color(fill(dark: dark)) }

    /// The name and glyph on a header of this colour.
    func ink(dark: Bool) -> Color { inkIsDark(dark: dark) ? Color.black.opacity(0.85) : .white }
}

/// A tab group's row: a header in the group's colour with the stack glyph,
/// its name (or its tab count while unnamed) and a chevron. A click opens
/// and closes it, as in Chrome; the editor is in its menu.
struct TabGroupRowView<Menu: View>: View {
    let name: String
    let color: TabGroupColor
    let tabCount: Int
    let isExpanded: Bool
    let isDropTarget: Bool
    let onToggle: () -> Void
    /// New Tab in Group, on hover.
    var onNewTab: (() -> Void)? = nil
    /// False while a question of Darni's dims the row's window, as for a tab's row
    /// (`TabRowView.showsHelp`): its own "Delete Group…" asks one, under the pointer.
    var showsHelp = true
    @ViewBuilder let menu: () -> Menu

    @State private var isHovering = false
    @Environment(\.themeChrome) private var chrome
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let ink = color.ink(dark: chrome.isDark)
        HStack(spacing: SidebarMetrics.iconToText) {
            Image(systemName: TabGroupMetrics.symbol)
                .font(.system(size: 13, weight: .semibold))
                .frame(width: SidebarMetrics.iconSize, height: SidebarMetrics.iconSize)
            Text(name)
                .font(.system(size: SidebarMetrics.titleSize, weight: .semibold))
                .lineLimit(1)
            Spacer(minLength: 0)
            if isHovering, let onNewTab {
                Button(action: onNewTab) {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .rowHelp(showsHelp, "New Tab in Group")
                .accessibilityLabel("New Tab in Group")
            } else if !isExpanded {
                Text("\(tabCount)")
                    .font(.system(size: SidebarMetrics.subtitleSize, weight: .semibold))
                    .opacity(0.8)
                    .accessibilityHidden(true)
            }
            Image(systemName: "chevron.right")
                .font(.system(size: 10, weight: .bold))
                .rotationEffect(.degrees(isExpanded ? 90 : 0))
                .frame(width: 12)
                .accessibilityHidden(true)
        }
        .foregroundStyle(ink)
        .padding(.leading, SidebarMetrics.iconLeading)
        .padding(.trailing, 8)
        .frame(height: TabGroupMetrics.headerHeight)
        .background(color.color(dark: chrome.isDark).opacity(isHovering ? 0.88 : 1), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            if isDropTarget {
                RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.accentColor, lineWidth: 2)
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 8))
        .padding(.vertical, (SidebarMetrics.rowPitch - TabGroupMetrics.headerHeight) / 2)
        .gesture(TapGesture().onEnded {
            SidebarListController.toggleDisclosure(isExpanded: isExpanded, reduceMotion: reduceMotion, onToggle)
        })
        .onHover { isHovering = $0 }
        .contextMenu { menu() }
        .rowHelp(showsHelp, "\(name), \(TabGroup.countText(tabCount))")
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Tab group \(name), \(TabGroup.countText(tabCount))")
        .accessibilityAddTraits(.isButton)
        .accessibilityValue(isExpanded ? "expanded" : "collapsed")
    }
}

/// A group's name field ("Name this group") and its nine colour dots, as
/// Chrome's editor has them, then the group's commands. A change applies as
/// it is made, in every space that shows the group.
struct TabGroupEditorView: View {
    let model: BrowserViewModel
    let groupID: TabGroup.ID
    /// The group's row in this space, when the editor opened from one.
    var referenceID: UUID?
    let onClose: () -> Void
    /// Return in the name field; nil closes as Esc does.
    var onReturn: (() -> Void)? = nil

    @State private var name = ""
    @FocusState private var nameFocused: Bool
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let group = model.store.tabGroup(withID: groupID)
        VStack(alignment: .leading, spacing: 12) {
            TextField("Name this group", text: $name)
                .textFieldStyle(.roundedBorder)
                .focused($nameFocused)
                .onSubmit(onReturn ?? onClose)
                .onChange(of: name) { _, text in model.store.renameTabGroup(groupID, to: text) }
                .accessibilityLabel("Group name")
            HStack(spacing: 0) {
                ForEach(TabGroupColor.allCases, id: \.self) { color in
                    TabGroupColorDot(color: color, isChosen: group?.color == color, dark: colorScheme == .dark) {
                        model.store.setTabGroupColor(color, for: groupID)
                    }
                    if color != TabGroupColor.allCases.last { Spacer(minLength: 0) }
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 2) {
                if let referenceID {
                    command("New Tab in Group", "plus") { model.newTab(inGroup: groupID) }
                    command("Remove from This Space", "rectangle.badge.minus") { model.removeTabGroupFromSpace(referenceID) }
                } else {
                    command("Add to This Space", "plus.rectangle") { model.addTabGroupToActiveSpace(groupID) }
                }
                Divider().padding(.vertical, 4)
                command("Ungroup", "square.stack.3d.up.slash") { model.ungroupTabGroup(groupID) }
                command("Delete Group", "trash") { model.requestTabGroupDeletion(groupID) }
            }
        }
        .padding(12)
        .frame(width: TabGroupMetrics.editorWidth)
        .onAppear {
            name = group?.name ?? ""
            // Once the popover's window is up; asked for at once, the field can miss the keyboard.
            DispatchQueue.main.async { nameFocused = true }
        }
        .onExitCommand(perform: onClose)
    }

    private func command(_ title: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
        TabGroupEditorCommand(title: title, symbol: symbol) {
            onClose()
            action()
        }
    }
}

private struct TabGroupEditorCommand: View {
    let title: String
    let symbol: String
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol).frame(width: 18)
                Text(title)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6)
            .frame(height: 26)
            .background(Color.primary.opacity(isHovering ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
    }
}

private struct TabGroupColorDot: View {
    let color: TabGroupColor
    let isChosen: Bool
    let dark: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Circle()
                .fill(color.color(dark: dark))
                .frame(width: TabGroupMetrics.dotSize, height: TabGroupMetrics.dotSize)
                .padding(3)
                .overlay { if isChosen { Circle().strokeBorder(color.color(dark: dark), lineWidth: 2) } }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(color.title)
        .accessibilityLabel(color.title)
        .accessibilityAddTraits(isChosen ? [.isButton, .isSelected] : .isButton)
    }
}

/// The editor under (or beside) the row it was asked from. The popover waits
/// for the row to be in the window: a new group's row is still arriving when
/// its editor is asked for (as `ItemIconPopover` waits).
struct TabGroupEditorPopover: ViewModifier {
    let model: BrowserViewModel
    let anchorID: UUID
    var referenceID: UUID?
    var arrowEdge: Edge = .trailing
    @State private var anchor: NSView?

    func body(content: Content) -> some View {
        let request = model.tabGroupEditor.flatMap { $0.anchorID == anchorID ? $0 : nil }
        content
            .background { if request != nil { AnchorReader { anchor = $0 } } }
            .popover(isPresented: Binding(
                get: { request != nil && anchor != nil },
                set: { if !$0 { close() } }
            ), arrowEdge: arrowEdge) {
                if let request {
                    TabGroupEditorView(model: model, groupID: request.groupID, referenceID: referenceID, onClose: close,
                                       // From a row in the sidebar, the keyboard stays on the row.
                                       onReturn: { model.endTabGroupEditingByReturn(anchorID: anchorID, fromSidebarRow: referenceID != nil) })
                }
            }
            .onChange(of: request != nil) { _, now in if !now { anchor = nil } }
    }

    private func close() {
        if model.tabGroupEditor?.anchorID == anchorID { model.tabGroupEditor = nil }
    }
}

// MARK: - Menus

/// Colour ▸: the nine colours, the group's own ticked.
struct TabGroupColorMenu: View {
    let model: BrowserViewModel
    let group: TabGroup

    var body: some View {
        Menu("Colour") {
            ForEach(TabGroupColor.allCases, id: \.self) { color in
                Toggle(color.title, isOn: Binding(
                    get: { group.color == color },
                    set: { if $0 { model.store.setTabGroupColor(color, for: group.id) } }
                ))
            }
        }
    }
}

/// The menu of a group's row in a space: name, colour, New Tab in Group,
/// Remove from This Space, Ungroup, Delete Group.
struct TabGroupContextMenu: View {
    let model: BrowserViewModel
    let reference: TabGroupReference

    var body: some View {
        let store = model.store
        let group = reference.group
        let expanded = store.isTabGroupExpanded(reference.id)
        Button("Rename Group…") { model.editTabGroup(group.id, from: reference.id) }
        TabGroupColorMenu(model: model, group: group)
        Divider()
        Button("New Tab in Group") { model.newTab(inGroup: group.id) }
        if case .section(let spaceID, let section) = store.parent(of: reference.id) {
            Button(section == .pinned ? "Unpin Group" : "Pin Group") {
                let target: ItemContainerKind.SpaceSection = section == .pinned ? .unpinned : .pinned
                let index = target == .pinned ? store.content(for: spaceID).pinned.count : 0
                model.moveItem(reference.id, to: .section(spaceID: spaceID, section: target), index: index)
            }
        }
        Button(expanded ? "Collapse Group" : "Expand Group") { model.setTabGroupExpanded(reference.id, !expanded) }
        Divider()
        Button("Remove from This Space") { model.removeTabGroupFromSpace(reference.id) }
            .help("The group and its tabs stay in the other spaces that show it, and in the ⌘T bar")
        Button("Ungroup") { model.ungroupTabGroup(group.id) }
        Button("Delete Group…", role: .destructive) { model.requestTabGroupDeletion(group.id) }
    }
}

/// The menu of a group in the command bar (a group the space on screen does
/// not show): add it, name it, colour it, ungroup it here, delete it.
struct TabGroupCommandBarMenu: View {
    let model: BrowserViewModel
    let groupID: TabGroup.ID

    var body: some View {
        if let group = model.store.tabGroup(withID: groupID) {
            Button("Add to This Space") { model.addTabGroupToActiveSpace(groupID) }
            Divider()
            Button("Rename Group…") { model.editTabGroup(groupID, from: groupID) }
            TabGroupColorMenu(model: model, group: group)
            Divider()
            Button("Ungroup") {
                model.dismissCommandBar()
                model.ungroupTabGroup(groupID)
            }
            .help("Its tabs become plain tabs in this space")
            Button("Delete Group…", role: .destructive) {
                // The question is a card over the window: the bar goes first, as for Ungroup.
                model.dismissCommandBar()
                model.requestTabGroupDeletion(groupID)
            }
        }
    }
}

/// A row's tab group items, for a tab and for a split: one view and one rule
/// (2026-12-04; they were two views that offered a split in a group less
/// than a tab in one). A split goes as one unit, its panes together.
/// - In no group: Add Tab to New Group, and Add Tab to Group ▸ with the
///   groups that can take it. "Split" in both titles for a split.
/// - In a group: Add Tab to New Group (out of its group, into a new one),
///   Move to Group ▸ with the other groups, and Remove from Group (the row
///   goes just below the group's row).
/// - A submenu with no group to list is not shown.
/// - While Settings › General › Tab groups is off only Remove from Group
///   shows, for groups made earlier.
struct TabGroupMemberMenuItems: View {
    let model: BrowserViewModel
    /// A tab's id or a split's.
    let id: UUID
    @Environment(\.sidebarWindow) private var window

    /// What the row is called in the titles.
    enum Noun: String {
        case tab = "Tab", split = "Split"
    }

    /// What the menu offers for a row.
    enum Choice: Equatable {
        /// In no group: Add to New Group, and Add to Group ▸ with these groups when there are any.
        case add(groups: [TabGroup.ID])
        /// In a group: Add to New Group, Move to Group ▸ with these other groups when
        /// there are any, and Remove from Group.
        case member(otherGroups: [TabGroup.ID])
        /// In a group, with the setting off: Remove from Group alone.
        case removeOnly
        /// In no group, with the setting off: nothing.
        case none

        var isMember: Bool {
            if case .member = self { true } else { false }
        }

        func titles(_ noun: Noun) -> [String] {
            switch self {
            case .add(let groups):
                [TabGroupMemberMenuItems.newGroupTitle(noun)] + (groups.isEmpty ? [] : [TabGroupMemberMenuItems.addToGroupTitle(noun)])
            case .member(let groups):
                [TabGroupMemberMenuItems.newGroupTitle(noun)] + (groups.isEmpty ? [] : [TabGroupMemberMenuItems.moveToGroupTitle])
                    + [TabGroupMemberMenuItems.removeTitle]
            case .removeOnly: [TabGroupMemberMenuItems.removeTitle]
            case .none: []
            }
        }
    }

    static func newGroupTitle(_ noun: Noun) -> String { "Add \(noun.rawValue) to New Group" }
    static func addToGroupTitle(_ noun: Noun) -> String { "Add \(noun.rawValue) to Group" }
    /// As Move to Folder, Move to Space and Move to Profile: the row is not named.
    static let moveToGroupTitle = "Move to Group"
    static let removeTitle = "Remove from Group"

    static func noun(for id: UUID, in store: SidebarStore) -> Noun {
        store.split(withID: id) == nil ? .tab : .split
    }

    static func choice(for id: UUID, model: BrowserViewModel) -> Choice {
        let inGroup = model.store.tabGroupID(holding: id) != nil
        guard model.tabGroupsEnabled else { return inGroup ? .removeOnly : .none }
        // The groups of its profile that can take it, less its own.
        let groups = model.store.tabGroupsAccepting(id).map(\.id)
        return inGroup ? .member(otherGroups: groups) : .add(groups: groups)
    }

    var body: some View {
        let store = model.store
        let noun = Self.noun(for: id, in: store)
        let choice = Self.choice(for: id, model: model)
        switch choice {
        case .add(let groups), .member(let groups):
            Button(Self.newGroupTitle(noun)) {
                model.newTabGroup(in: store.spaceContaining(entryID: id) ?? model.space(in: window).id, containing: [id])
            }
            if !groups.isEmpty {
                Menu(choice.isMember ? Self.moveToGroupTitle : Self.addToGroupTitle(noun)) {
                    ForEach(groups.compactMap { store.tabGroup(withID: $0) }) { group in
                        Button(group.displayName) { model.addTab(id, toGroup: group.id) }
                    }
                }
            }
            if choice.isMember {
                Button(Self.removeTitle) { model.removeTabFromGroup(id, in: window) }
            }
        case .removeOnly:
            Button(Self.removeTitle) { model.removeTabFromGroup(id, in: window) }
        case .none:
            EmptyView()
        }
    }
}

/// New Tab Group, on the "+ New Tab" row and on the sidebar's blank space.
struct NewTabGroupMenuItem: View {
    let model: BrowserViewModel
    let spaceID: Space.ID

    var body: some View {
        if model.tabGroupsEnabled {
            Button("New Tab Group") { model.newTabGroup(in: spaceID) }
        }
    }
}
