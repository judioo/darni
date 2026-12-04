import AppKit
import SidebarModel

/// Arc's tab stacking in the sidebar (ARC-RECORDING-2026-11-06 §8): drop a
/// tab on a tab or split row to stack them, name the collection, and the
/// toast for a fifth pane.
extension BrowserViewModel {

    /// Arc's toast, text only, when a split already has four panes.
    func showSplitFullToast() {
        showToast(SplitViewItem.fullMessage, systemImage: "")
    }

    /// A tab dropped on the middle of a tab or split row. On a tab group's
    /// tab or split the split is made in the group, and the dropped tab
    /// joins the group as a pane: the person's own act, so an extension's
    /// group is told (tab/116). An extension can't make a split.
    func combineIntoSplit(_ draggedID: Tab.ID, onto targetID: UUID) {
        switch store.personsGroupEdit({ store.combineIntoSplit(draggedID, onto: targetID) }) {
        case .combined: loadSelectedIfNeeded()
        case .full: showSplitFullToast()
        case .refused: break
        }
    }

    /// The split menu's Add Tab to Split View: a blank pane, focused.
    func addBlankPane(to splitID: SplitViewItem.ID) {
        guard let split = store.split(withID: splitID) else { return }
        guard !split.isFull else { return showSplitFullToast() }
        store.selectSplit(splitID, focusTabID: split.focusTabID)
        addSplitView(orientation: split.orientation)
    }

    func beginSplitRename(_ splitID: SplitViewItem.ID) {
        renamingSplitID = splitID
    }

    func renameSplit(_ splitID: SplitViewItem.ID, to title: String) {
        if renamingSplitID == splitID { renamingSplitID = nil }
        store.renameSplit(splitID, to: title)
    }

    func copySplitLinks(_ splitID: SplitViewItem.ID, markdown: Bool) {
        // Its panes' links as a selection's are copied: each page's address now, without trackers.
        guard store.split(withID: splitID) != nil else { return }
        copyLinks(of: [splitID], format: markdown ? .markdown : .plain)
    }
}
