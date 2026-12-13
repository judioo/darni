import Foundation
import SidebarModel

/// A sidebar drag let go at a place between two rows (`SidebarDropAim`): the
/// list's own drop area makes its drops through here. Every move is one a
/// row's or a section end's drop target already makes (`moveItem`,
/// `moveDraggedSelection`), so the placement rules and the other-profile
/// question apply to the place the rows land in, as they do there.
extension BrowserViewModel {

    /// The first row shown inside an open folder or tab group; nil for a
    /// closed or an empty one, and for any other row.
    func firstShownChild(of entry: SidebarEntry) -> UUID? {
        switch entry {
        case .folder(let folder):
            return store.isFolderExpanded(folder.id) ? store.entries(in: .folder(folder.id)).first?.id : nil
        case .tabGroup(let reference):
            return store.isTabGroupExpanded(reference.id) ? store.entries(in: .tabGroup(reference.groupID)).first?.id : nil
        case .tab, .split, .easel:
            return nil
        }
    }

    /// Whether a drag that began on `id` has a place at `aim` in the list of
    /// `spaceID`: at least one of the rows it carries can land there. A place
    /// that would take none of them shows no line and refuses the drop.
    func canDropDraggedRows(from id: UUID, at aim: SidebarDropAim, in spaceID: Space.ID) -> Bool {
        let rows = draggedSelection(id) ?? [id]
        switch aim {
        case .before(let target), .after(let target):
            return store.canDropEntries(rows, beside: target)
        case .firstChild(let container):
            guard let first = store.entry(withID: container).flatMap(firstShownChild(of:)) else { return false }
            return store.canDropEntries(rows, beside: first)
        case .sectionStart(let section), .sectionEnd(let section):
            return !store.entriesThatCanGo(rows, into: .section(spaceID: spaceID, section: section)).isEmpty
        }
    }

    /// The drop: the rows a drag that began on `id` carries land at `aim`.
    func dropDraggedRows(from id: UUID, at aim: SidebarDropAim, in spaceID: Space.ID) {
        let selection = draggedSelection(id)
        func beside(_ target: UUID, after: Bool) {
            if let selection { moveDraggedSelection(selection, relativeTo: target, after: after) }
            else { moveItem(id, relativeTo: target, after: after) }
        }
        switch aim {
        case .before(let target):
            beside(target, after: false)
        case .after(let target):
            beside(target, after: true)
        case .firstChild(let container):
            guard let first = store.entry(withID: container).flatMap(firstShownChild(of:)) else { return }
            beside(first, after: false)
        case .sectionStart(let section):
            let destination = SidebarStore.ItemDestination.section(spaceID: spaceID, section: section)
            if let selection { moveDraggedSelection(selection, toStartOf: destination) }
            else { moveItem(id, to: destination, index: 0) }
        case .sectionEnd(let section):
            let destination = SidebarStore.ItemDestination.section(spaceID: spaceID, section: section)
            if let selection {
                moveDraggedSelection(selection, appendingTo: destination)
            } else {
                let count = store.entries(in: store.resolvedParent(destination)).filter { $0.id != id }.count
                moveItem(id, to: destination, index: count)
            }
        }
    }

    /// A drag of several rows dropped at a container's first place: they
    /// land there together, in order (`SidebarStore.moveEntries(_:to:)`).
    func moveDraggedSelection(_ ids: [UUID], toStartOf destination: SidebarStore.ItemDestination) {
        if asksBeforeProfileDrop(ids, to: .at(destination, index: 0)) { return }
        takingFromTabGroups(ids, to: store.resolvedParent(destination)) { [self] in
            guard !store.moveEntries(ids, to: .at(destination, index: 0)).isEmpty else { return }
            reconcileEngineOwnership()
            loadSelectedIfNeeded()
        }
    }

    /// Links dropped at a place between two rows: Today tabs put there, in
    /// drop order; the first is shown.
    @discardableResult
    func openDroppedURLs(_ urls: [URL], at aim: SidebarDropAim, in spaceID: Space.ID) -> [Tab.ID] {
        switch aim {
        case .before(let target):
            return openDroppedURLs(urls, relativeTo: target, after: false)
        case .after(let target):
            return openDroppedURLs(urls, relativeTo: target, after: true)
        case .firstChild(let container):
            guard let first = store.entry(withID: container).flatMap(firstShownChild(of:)) else { return [] }
            return openDroppedURLs(urls, relativeTo: first, after: false)
        case .sectionStart(let section):
            return openDroppedURLs(urls, toStartOf: .section(spaceID: spaceID, section: section))
        case .sectionEnd(let section):
            return openDroppedURLs(urls, appendingTo: .section(spaceID: spaceID, section: section))
        }
    }
}
