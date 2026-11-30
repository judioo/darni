import SwiftUI
import UniformTypeIdentifiers
import SidebarModel

/// The sidebar's bottom bar: Library, the space switcher and the + menu.
/// ReArc defaults to coloured circles; Settings also offers Arc's dots.
/// Space menus, reordering and tab drop targets are shared by both styles.
struct BottomBarView: View {
    let model: BrowserViewModel
    @Binding var draggedItemID: UUID?
    @Environment(\.sidebarWindow) private var window
    @Environment(\.themeChrome) private var chrome
    @State private var draggedSpaceID: Space.ID?
    @State private var showingSpaceList = false
    @State private var showingProfileList = false
    @State private var showingPlusMenu = false
    @State private var renamingProfileID: Profile.ID?
    @State private var renameDraft = ""
    @State private var profileActionError: String?
    /// The Library button's downloads stack; local so hover never re-renders the sidebar.
    @State private var libraryReveal = HoverReveal()
    @State private var revealTask: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale

    static let height: CGFloat = 49

    var body: some View {
        let libraryOpen = model.librarySection(in: window) != nil
        let recent = libraryOpen ? [] : model.downloads.recent
        let showsDownloads = libraryReveal.isShown && !recent.isEmpty
        VStack(spacing: 0) {
            // The downloads stack takes the update pill's place while shown.
            // The Library's rail has no pill.
            if !libraryOpen {
                UpdateBannerSlot(update: model.availableUpdate) { model.installUpdate?() }
                    .opacity(showsDownloads ? 0 : 1)
                    .animation(QuickViewMotion.pill(reduceMotion: reduceMotion, showingDownloads: showsDownloads), value: showsDownloads)
            }
            bar(libraryOpen: libraryOpen)
                .overlay(alignment: .top) {
                    // The stack rises from the button and rests wholly above the bar, at its
                    // own height (not the bar's), so it never covers the Library button. Its
                    // bottom sits on a zero-height anchor at the bar's top edge: an overlay
                    // ignores a `.top` guide moved to the content's bottom.
                    Color.clear.frame(height: 0)
                        .overlay(alignment: .bottom) {
                            if showsDownloads {
                                RecentDownloadsStack(records: recent, downloads: model.downloads)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .onHover { setLibraryHover($0, .content) }
                                    .transition(QuickViewMotion.transition(reduceMotion: reduceMotion))
                            }
                        }
                }
        }
        .animation(.linear(duration: showsDownloads ? DownloadsQuickView.openDuration : DownloadsQuickView.closeDuration), value: showsDownloads)
        .background {
            // The bench times hover → quick view shown (PresentationProbe).
            if PresentationProbe.shared.isEnabled {
                ProbeMarker(name: "quickview", token: showsDownloads ? "shown" : "hidden").frame(width: 0, height: 0)
            }
        }
        .onChange(of: libraryOpen) { _, _ in dismissLibraryHover() }
        .task(id: recent.map(\.targetPath)) {
            // The quick view's thumbnails, read before a hover shows them.
            DownloadFileService.shared.prefetch(paths: recent.map(\.targetPath),
                                                pixels: Int((RecentDownloadsStack.iconSize * displayScale).rounded(.up)), kind: .thumbnail)
        }
    }

    @ViewBuilder
    private func bar(libraryOpen: Bool) -> some View {
        let current = model.space(in: window)
        let profile = model.profile(in: window)
        HStack(spacing: 0) {
            if libraryOpen {
                // In the Library the bar shows only Arc's ← (§5.1); Esc leaves too.
                Button { model.closeLibrary(in: window) } label: {
                    Image(systemName: "arrow.left")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(chrome.glyph)
                        .frame(width: 18, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .modifier(BarButtonChip(label: .exitLibrary))
                .accessibilityLabel("Exit Library")
                Spacer(minLength: 0)
            } else {
                normalBar(current: current, profile: profile)
            }
        }
        .padding(.horizontal, 17)
        .frame(height: Self.height)
        .coordinateSpace(.named(BarChip.coordinateSpace))
        .alert("Rename Profile", isPresented: Binding(
            get: { renamingProfileID != nil },
            set: { if !$0 { renamingProfileID = nil } }
        )) {
            TextField("Name", text: $renameDraft)
            Button("Cancel", role: .cancel) { renamingProfileID = nil }
            Button("Save") { commitRename() }
        }
        .alert("Profile", isPresented: Binding(
            get: { profileActionError != nil },
            set: { if !$0 { profileActionError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(profileActionError ?? "")
        }
    }

    /// The bar outside the Library: Library button, space dots, downloads, sync and +.
    @ViewBuilder
    private func normalBar(current: Space, profile: Profile) -> some View {
        // Arc's Home button (`SidebarHomeButton`): opens the Library on
        // its last page, or closes it. Resting on it shows the latest
        // downloads above the bar (ARC-RECORDING-2026-11-06.md §5.1).
        LibraryButton(isRevealed: libraryReveal.isShown) {
            dismissLibraryHover()
            model.toggleLibrary(in: window)
        } onHover: { setLibraryHover($0, .trigger) }
        .modifier(BarButtonChip(label: .library(overrides: model.shortcutOverrides)))
        .accessibilityLabel("Library")
        .accessibilityHint("View Library: Spaces, Downloads, Media, Easels & Notes, Archive and Boosts")
        .popover(isPresented: $showingProfileList, arrowEdge: .top) {
            ProfileListView(
                model: model,
                isPresented: $showingProfileList,
                onRename: beginRename,
                onDelete: attemptDelete
            )
        }
        // Its chip lies over the dots.
        .zIndex(1)

        Spacer(minLength: 6)

        SpaceDotRow(model: model, current: current, draggedItemID: $draggedItemID, draggedSpaceID: $draggedSpaceID)
            .popover(isPresented: $showingSpaceList, arrowEdge: .top) {
                SpaceListView(model: model, isPresented: $showingSpaceList)
            }

        Spacer(minLength: 6)

        if SyncStatusPresentation(model.syncStatus).indicator == .red {
            Circle()
                .fill(model.syncStatusColor)
                .frame(width: 6, height: 6)
                .help(model.syncStatusHelp)
                .padding(.trailing, 8)
        }

        if model.downloads.activeCount > 0 || model.downloads.hasDangerous || model.downloads.isTrayPresented {
            DownloadsButton(downloads: model.downloads, isPresented: Binding(
                get: { model.downloads.isTrayPresented && model.isKeyBrowserWindow(window) },
                set: { model.downloads.isTrayPresented = $0 }
            ), showAll: {
                model.downloads.isTrayPresented = false
                model.openLibrary(.downloads, in: window)
            })
            .padding(.trailing, 8)
        }

        // Arc's + menu: an in-window panel above the bar; the + turns
        // into × while it is open (ARC-RECORDING-ANALYSIS.md §5.1).
        Button { showingPlusMenu.toggle() } label: {
            Image(systemName: showingPlusMenu ? "xmark" : "plus")
                .font(.system(size: showingPlusMenu ? 13 : 15, weight: .medium))
                .foregroundStyle(chrome.glyph)
                .frame(width: 18, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modifier(BarButtonChip(label: .new, placement: .above, isEnabled: !showingPlusMenu))
        .accessibilityLabel(showingPlusMenu ? "Close Menu" : "New")
        .accessibilityHint("New Space, Folder, Easel, Boost, Split or Tab")
        .popover(isPresented: $showingPlusMenu, arrowEdge: .top) {
            PlusMenuPanel(sections: plusMenu(current: current, profile: profile)) { showingPlusMenu = false }
        }
    }

    // MARK: Library hover

    private func setLibraryHover(_ hovering: Bool, _ region: HoverReveal.Region) {
        libraryReveal.setHovering(hovering, region, at: ProcessInfo.processInfo.systemUptime)
        revealTask?.cancel()
        guard let deadline = libraryReveal.deadline else { return }
        revealTask = Task { @MainActor in
            let wait = max(deadline - ProcessInfo.processInfo.systemUptime, 0)
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            guard !Task.isCancelled else { return }
            libraryReveal.advance(to: max(ProcessInfo.processInfo.systemUptime, deadline))
        }
    }

    private func dismissLibraryHover() {
        revealTask?.cancel()
        libraryReveal.dismiss()
    }

    /// Arc's rows and shortcuts in Arc's order, then ReArc's extras.
    private func plusMenu(current: Space, profile: Profile) -> [[PlusMenuPanel.Row]] {
        [
            [.init("New Space", "plus.rectangle.portrait") { model.beginSpaceCreation() },
             .init("New Folder", "folder.badge.plus") { model.newFolder() }],
            [.init("New Easel", "scribble.variable", shortcut: "⌃⇧E") { _ = model.createEasel() },
             .init("New Boost", "paintbrush.pointed") { model.newBoost() }],
            [.init("New Split", "rectangle.split.2x1", shortcut: "⌃⇧=") { model.addSplitView(orientation: .horizontal) },
             .init("New Tab", "plus.square", shortcut: "⌘T") { model.newTab() }],
            [.init("New Note", "note.text") { _ = model.createEasel(title: "Note", note: true) },
             .init("Split Below", "rectangle.split.1x2") { model.addSplitView(orientation: .vertical) },
             .init("Spaces in \(profile.name)…", "square.stack") { showingSpaceList = true },
             .init("Profiles…", "person.2") { showingProfileList = true }],
        ]
    }

    private func beginRename(_ profile: Profile) {
        renamingProfileID = profile.id
        renameDraft = profile.name
        showingProfileList = false
    }

    private func commitRename() {
        guard let id = renamingProfileID else { return }
        if let error = model.store.renameProfile(id, to: renameDraft) {
            profileActionError = profileErrorMessage(error)
        }
        renamingProfileID = nil
    }

    /// A profile with spaces asks first, then goes with its spaces (Arc DeleteProfileDialog).
    private func attemptDelete(_ profile: Profile) {
        showingProfileList = false
        if !model.store.spaces(listedIn: profile.id).isEmpty, model.store.listedProfiles.count > 1 {
            model.pendingDeletion = .profile(profile.id)
            return
        }
        if let error = model.deleteProfile(profile.id) {
            profileActionError = profileErrorMessage(error)
        }
    }

    private func profileErrorMessage(_ error: ProfileMutationError) -> String {
        switch error {
        case .profileNotFound:
            return "Profile not found."
        case .cannotDeleteLastProfile:
            return "You can't delete the last profile."
        case .profileOwnsSpaces(let count):
            return "This profile still has \(count) space(s). Remove or move them before deleting."
        case .duplicateName:
            return "Enter a profile name."
        }
    }
}

/// Both space switcher styles share the hover chip, menus and drag targets.
private struct SpaceDotRow: View {
    let model: BrowserViewModel
    let current: Space
    @Binding var draggedItemID: UUID?
    @Binding var draggedSpaceID: Space.ID?
    @State private var hoveredSpaceID: Space.ID?
    @State private var chip = HoverChipTiming<Space.ID>()
    @State private var chipTask: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // Its containers' spaces too, in their places.
        let spaces = model.store.spaces(listedIn: current.profileID)
        let circles = model.spaceIconStyle == .colouredCircles
        let appearances = SpaceDots.appearances(spaces: spaces, current: current.id, hovered: hoveredSpaceID)
        let layout = SpaceDotLayout(appearances: appearances, hovered: spaces.firstIndex { $0.id == hoveredSpaceID })
        let widths = circles ? SpaceCircles.widths(count: spaces.count) : layout.widths
        ScrollViewReader { reader in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 0) {
                    ForEach(Array(spaces.enumerated()), id: \.element.id) { index, space in
                        SpaceIconButton(
                            model: model,
                            space: space,
                            index: index,
                            appearance: appearances[index],
                            width: widths[index],
                            isCircle: circles,
                            isCurrent: space.id == current.id,
                            isHovered: space.id == hoveredSpaceID,
                            isLabelled: chip.shown == space.id,
                            draggedItemID: $draggedItemID,
                            draggedSpaceID: $draggedSpaceID
                        )
                        .id(space.id)
                    }
                }
                .onContinuousHover { phase in
                    switch phase {
                    case let .active(location):
                        let hitLayout = SpaceDotLayout(widths: widths)
                        if circles {
                            hover(hitLayout.index(at: location.x - hitLayout.width / 2).map { spaces[$0].id })
                        } else {
                            hover(SpaceDotLayout.hovered(at: location.x - layout.width / 2, spaces: spaces,
                                                         current: current.id, hovered: hoveredSpaceID))
                        }
                    case .ended:
                        hover(nil)
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 28)
            .onChange(of: current.id, initial: true) { _, id in reader.scrollTo(id, anchor: .center) }
            .onChange(of: model.spaceIconStyle) { _, _ in
                hover(nil)
                reader.scrollTo(current.id, anchor: .center)
            }
        }
        // Outside the scroll view, so the chip is not clipped to the row.
        .overlayPreferenceValue(SpaceDotChipAnchor.self) { anchor in
            if let anchor, let index = spaces.firstIndex(where: { $0.id == chip.shown }) {
                GeometryReader { proxy in
                    let row = proxy.frame(in: .named(BarChip.coordinateSpace))
                    BarChipAboveLayout(anchor: proxy[anchor], minX: -row.minX, maxX: model.sidebarWidth - row.minX) {
                        spaceChip(spaces[index], index: index)
                    }
                }
                .transition(.opacity)
            }
        }
    }

    /// The row reflows in the same transaction as the morph.
    private func hover(_ next: Space.ID?) {
        guard next != hoveredSpaceID else { return }
        if let previous = hoveredSpaceID { hoverChip($chip, $chipTask, hovering: false, id: previous) }
        if let next { hoverChip($chip, $chipTask, hovering: true, id: next) }
        withAnimation(SidebarMotion.spring(response: SpaceIconButton.morphResponse, reduceMotion: reduceMotion)) {
            hoveredSpaceID = next
        }
    }

    private func spaceChip(_ space: Space, index: Int) -> BarChip {
        let dark = space.theme.appearance.isDark(systemDark: SystemAppearance.isSystemDark)
        let colors = model.themeColors.colors(for: space.id, theme: space.theme, dark: dark)
        return BarChip(label: .space(named: space.name, at: index, overrides: model.shortcutOverrides),
                       fill: colors.toast, text: colors.title, secondary: colors.secondaryText, swatch: Color(space.theme))
    }
}

/// The bounds of the dot whose chip shows.
private struct SpaceDotChipAnchor: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = value ?? nextValue()
    }
}

/// One space in the bottom bar. A sidebar item dropped on it moves to that
/// space (keeping its section); held over it for a moment, the drag switches
/// to the space so it can be placed precisely. A space dropped on it takes
/// its position.
private struct SpaceIconButton: View {
    let model: BrowserViewModel
    let space: Space
    let index: Int
    let appearance: SpaceDotAppearance
    /// The dot's slot from `SpaceDotLayout`, which is also its hit area.
    let width: CGFloat
    let isCircle: Bool
    let isCurrent: Bool
    let isHovered: Bool
    let isLabelled: Bool
    @Binding var draggedItemID: UUID?
    @Binding var draggedSpaceID: Space.ID?
    @State private var isTargeted = false

    /// The window this icon is in (its drop delegate reads it).
    @Environment(\.sidebarWindow) var window
    @Environment(\.themeChrome) private var chrome
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Dot ↔ icon in about 0.15 s (§5.2: 130–200 ms).
    static let morphResponse = 0.15

    private var spaceAccessibilityLabel: String {
        var label = model.store.container(ofSpace: space.id) == nil ? space.name : "\(space.name), container: own sign-ins"
        if model.debuggedSpaceIDs.contains(space.id) { label += ", " + DebuggerSessionText.spaceHelp.lowercased() }
        return label
    }

    var body: some View {
        Button { model.selectSpace(space.id) } label: {
            ZStack {
                if isCircle {
                    circleIcon
                } else if appearance == .icon {
                    SpaceIconView(space: space, size: 11)
                        .foregroundStyle(chrome.accent)
                        .transition(morph)
                } else {
                    // 4 pt on a 9 pt pitch; the current space's dot is 8 pt.
                    let large = appearance == .largeDot
                    Circle()
                        .fill(large ? chrome.accent : chrome.tertiaryText)
                        .frame(width: large ? 8 : 4, height: large ? 8 : 4)
                        .transition(morph)
                }
            }
            // A container's space: the ring around its icon or its dot.
            .containerMark(model.containerLabel(forSpace: space.id), ring: containerRing, badge: isCircle ? 10 : nil)
            // DB-01: a tab here is controlled by an extension's debugger; seen from any space.
            .overlay(alignment: .topTrailing) {
                if model.debuggedSpaceIDs.contains(space.id) {
                    Circle().fill(DebuggerMarker.color).frame(width: 5, height: 5).offset(x: 3, y: -3)
                        .help(DebuggerSessionText.spaceHelp)
                }
            }
            .frame(width: width, height: 24)
            .background(isTargeted ? Color.accentColor.opacity(0.35) : .clear, in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .anchorPreference(key: SpaceDotChipAnchor.self, value: .bounds) { isLabelled ? $0 : nil }
        .accessibilityLabel(spaceAccessibilityLabel)
        .accessibilityHint("Drop a tab here to move it to this space")
        .contextMenu { SpaceContextMenu(model: model, space: space) }
        .onDrag {
            draggedSpaceID = space.id
            return SidebarDragPayload.itemProvider(for: space.id)
        }
        .onDrop(of: [.plainText, SidebarDragPayload.contentType], delegate: SpaceIconDropDelegate(icon: self, isTargeted: $isTargeted))
    }

    /// A coloured circle has the current space's ring, so it keeps a badge.
    private var containerRing: ContainerRing {
        if isCircle { return .badgeOnly(SpaceCircles.diameter) }
        switch appearance {
        case .icon: return .roundedSquare(19)
        case .largeDot: return .circle(13)
        case .dot: return .circle(8.5)
        }
    }

    private var circleInk: Color {
        SpaceCircles.prefersLightInk(on: space.theme) ? .white : .black
    }

    private var circleIcon: some View {
        ZStack {
            Circle()
                .fill(Color(space.theme))
                .overlay { Circle().strokeBorder(circleInk.opacity(0.18), lineWidth: 0.5) }
                .frame(width: SpaceCircles.diameter, height: SpaceCircles.diameter)
            if !space.hasIcon {
                Text(SpaceCircles.initial(for: space.name))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(circleInk)
            } else if space.iconPicture != nil {
                SpaceIconView(space: space, size: 9)
            } else if let emoji = SpaceCircles.emoji(forSymbol: Space.symbolToDraw(for: space.iconName) ?? space.iconName) {
                Text(emoji).font(.system(size: 10))
            } else if let symbol = Space.symbolToDraw(for: space.iconName) {
                Image(systemName: symbol)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(circleInk)
            } else {
                Text(space.iconName).font(.system(size: 10))
            }
            if isCurrent {
                Circle().stroke(chrome.accent, lineWidth: SpaceCircles.ringWidth)
                    .frame(width: SpaceCircles.ringDiameter, height: SpaceCircles.ringDiameter)
            }
        }
        .scaleEffect(isHovered && !reduceMotion ? 1.06 : 1)
        .brightness(isHovered && reduceMotion ? 0.06 : 0)
    }

    private var morph: AnyTransition {
        reduceMotion ? .opacity : .scale(scale: 0.4).combined(with: .opacity)
    }
}

private struct SpaceIconDropDelegate: DropDelegate {
    let icon: SpaceIconButton
    @Binding var isTargeted: Bool
    /// Spring-loading: a held drag switches to the space after this delay.
    static let springDelay: TimeInterval = 0.7

    /// The dragged row: this window's own, or another window's drag over this icon.
    /// A space icon being dragged is not a row.
    private func draggedItem(_ info: DropInfo) -> UUID? {
        guard icon.draggedSpaceID == nil else { return icon.draggedItemID }
        return SidebarDragPayload.draggedItem(info, local: icon.draggedItemID, model: icon.model)
    }

    func validateDrop(info: DropInfo) -> Bool {
        SidebarDragPayload.noteOffered(info, in: icon.window, model: icon.model)
        return draggedItem(info) != nil || icon.draggedSpaceID != nil
    }

    func dropEntered(info: DropInfo) {
        isTargeted = true
        // Spring-loading switches the key window's space (`selectSpace`), so it
        // is for the key window's own icons. In another window a drop on the
        // icon still moves the row to that space.
        guard let dragged = draggedItem(info), icon.model.isKeyBrowserWindow(icon.window) else { return }
        let spaceID = icon.space.id
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.springDelay) { [model = icon.model] in
            // Still hovering the same drag over this icon: open the space.
            guard isTargeted, model.sidebarDragItem(offered: icon.draggedItemID, carriesSidebarItem: true) == dragged,
                  model.store.activeSpaceID != spaceID else { return }
            model.selectSpace(spaceID)
        }
    }

    func dropExited(info: DropInfo) { isTargeted = false }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: validateDrop(info: info) ? .move : .forbidden)
    }

    func performDrop(info: DropInfo) -> Bool {
        isTargeted = false
        // Read before the drag is cleared below.
        let item = draggedItem(info)
        defer {
            icon.draggedItemID = nil
            icon.draggedSpaceID = nil
        }
        if let space = icon.draggedSpaceID {
            guard space != icon.space.id else { return false }
            withAnimation(.easeInOut(duration: 0.15)) { icon.model.moveSpace(space, toIndex: icon.index) }
            return true
        }
        guard let item else { return false }
        withAnimation(.easeInOut(duration: 0.15)) {
            // A selected row carries its window's whole selection.
            if let selection = icon.model.draggedSelection(item) {
                icon.model.moveItems(selection, toSpace: icon.space.id)
            } else {
                icon.model.moveEntry(item, toSpace: icon.space.id)
            }
        }
        return true
    }
}

private struct SpaceListView: View {
    let model: BrowserViewModel
    @Binding var isPresented: Bool
    @Environment(\.sidebarWindow) private var window

    var body: some View {
        let current = model.space(in: window)
        VStack(alignment: .leading, spacing: 2) {
            ForEach(model.store.spaces(listedIn: current.profileID)) { space in
                Button {
                    model.selectSpace(space.id)
                    isPresented = false
                } label: {
                    HStack(spacing: 8) {
                        SpaceIconView(space: space)
                            .frame(width: 18)
                            .containerMark(model.containerLabel(forSpace: space.id), ring: .roundedSquare(22), badge: nil, surface: .window)
                        Text(space.name)
                            .lineLimit(1)
                        Spacer()
                        if space.id == current.id {
                            Image(systemName: "checkmark")
                                .font(.system(size: 10, weight: .bold))
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .contextMenu { SpaceContextMenu(model: model, space: space) }
            }
            Divider().padding(.vertical, 4)
            Button {
                isPresented = false
                model.beginSpaceCreation()
            } label: {
                Label("New Space…", systemImage: "plus")
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 6)
        .frame(minWidth: 200)
    }
}

private struct ProfileListView: View {
    let model: BrowserViewModel
    @Binding var isPresented: Bool
    var onRename: (Profile) -> Void
    var onDelete: (Profile) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            // Containers are not profiles to the person: they show under their spaces.
            ForEach(model.store.listedProfiles) { profile in
                HStack(spacing: 0) {
                    Button {
                        model.selectProfile(profile.id)
                        isPresented = false
                    } label: {
                        HStack(spacing: 8) {
                            ProfileAvatarView(profile: profile, diameter: 22)
                            Text(profile.name)
                                .lineLimit(1)
                            Spacer()
                            if profile.id == model.store.activeOwningProfileID {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 10, weight: .bold))
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    Menu {
                        Button("Rename…") { onRename(profile) }
                        Button("Edit Avatar and Color…") {
                            isPresented = false
                            model.beginProfileEditing(profile)
                        }
                        Menu("Archive Today Tabs After") {
                            ForEach(AutoArchiveThreshold.allCases, id: \.self) { threshold in
                                Toggle(threshold.title, isOn: Binding(
                                    get: { model.store.autoArchiveThreshold(for: profile.id) == threshold },
                                    set: { if $0 { model.store.setAutoArchiveThreshold(threshold, for: profile.id) } }
                                ))
                            }
                        }
                        Divider()
                        Button("Delete…", role: .destructive) { onDelete(profile) }
                            .disabled(model.store.listedProfiles.count < 2)
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 28, height: 28)
                    }
                    .menuStyle(.borderlessButton)
                    .padding(.trailing, 4)
                }
            }

            Divider().padding(.vertical, 4)

            Button {
                model.beginProfileCreation()
                isPresented = false
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "plus.circle.fill")
                    Text("Add Profile")
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 6)
        .frame(minWidth: 220)
    }
}

/// The + menu's panel: sections of rows with an SF Symbol, the title and
/// Arc's shortcut, a grey chip under the hovered row (§5.1; ≈ 213 pt wide).
struct PlusMenuPanel: View {
    struct Row: Identifiable {
        let id = UUID()
        var title: String
        var systemImage: String
        var shortcut: String?
        var action: () -> Void

        init(_ title: String, _ systemImage: String, shortcut: String? = nil, action: @escaping () -> Void) {
            self.title = title
            self.systemImage = systemImage
            self.shortcut = shortcut
            self.action = action
        }
    }

    let sections: [[Row]]
    let dismiss: () -> Void
    @State private var hovered: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(sections.enumerated()), id: \.offset) { index, rows in
                if index > 0 { Divider().padding(.vertical, 4).padding(.horizontal, 8) }
                ForEach(rows) { row in
                    Button {
                        dismiss()
                        row.action()
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: row.systemImage).frame(width: 18).foregroundStyle(.secondary)
                            Text(row.title)
                            Spacer(minLength: 12)
                            if let shortcut = row.shortcut {
                                Text(shortcut).foregroundStyle(.tertiary)
                            }
                        }
                        .font(.system(size: 13))
                        .padding(.horizontal, 8)
                        .frame(height: 26)
                        .background(hovered == row.id ? Color.primary.opacity(0.08) : .clear,
                                    in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .onHover { hovered = $0 ? row.id : (hovered == row.id ? nil : hovered) }
                }
            }
        }
        .padding(6)
        .frame(width: 213)
    }
}
