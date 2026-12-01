import Foundation

// tab/116 (security PRE-extension-tab-groups.md): an extension's tab group shown as a Darni
// group. What the shell takes from the engine is cleaned here.

public enum ExtensionTabGroupText {
    public static let titleLimit = 64

    /// A title as the sidebar shows it: no control characters or newlines, no bidirectional
    /// override or isolate (U+202A to U+202E, U+2066 to U+2069), no zero-width character (so a title
    /// cannot reorder or hide text), trimmed, at most 64 characters.
    public static func title(_ raw: String) -> String {
        let hidden: Set<UInt32> = [0x200B, 0x200C, 0x200D, 0x200E, 0x200F, 0x2060, 0xFEFF]
        let scalars = raw.unicodeScalars.filter { scalar in
            let v = scalar.value
            if CharacterSet.controlCharacters.contains(scalar) || CharacterSet.newlines.contains(scalar) { return false }
            if (0x202A...0x202E).contains(v) || (0x2066...0x2069).contains(v) || hidden.contains(v) { return false }
            return true
        }
        let cleaned = String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespaces)
        return String(cleaned.prefix(titleLimit))
    }

    /// Chromium's nine colours (tab_groups::TabGroupColorId order: grey, blue, red, yellow, green,
    /// pink, purple, cyan, orange) are Darni's nine; anything else is grey.
    public static func color(chromiumIndex: UInt32) -> TabGroupColor {
        let all = TabGroupColor.allCases
        return Int(chromiumIndex) < all.count ? all[Int(chromiumIndex)] : .grey
    }

    /// A Chromium extension ID: 32 letters a to p.
    public static func isExtensionID(_ id: String) -> Bool {
        id.utf8.count == 32 && id.utf8.allSatisfy { (UInt8(ascii: "a")...UInt8(ascii: "p")).contains($0) }
    }

    public static func chromiumIndex(_ color: TabGroupColor) -> UInt32 {
        UInt32(TabGroupColor.allCases.firstIndex(of: color) ?? 0)
    }

    /// The header's tooltip: the extension's name and ID (a name alone is the extension's own claim).
    public static func headerHelp(extensionName: String, extensionID: String) -> String {
        "Made by \(extensionName.isEmpty ? "an extension" : extensionName) (\(extensionID)). "
            + "Share it into another space or pin it to make it yours."
    }
}

extension SidebarSnapshot {
    /// What goes to disk (sidebar.json and its backups): an extension's group is not saved as a
    /// group (security MERGE-tab-116-shell-glue.md). Its tabs are written as plain Today tabs at the
    /// group's place, with no group and no mark; the group lives in memory for the session, as it
    /// does in the engine. So an older build, which does not know the mark, never reads such a group
    /// as the person's and syncs it, and no marked group is left over after a relaunch. A
    /// handed-over group has no mark and is saved as any group.
    public func withoutExtensionGroups() -> SidebarSnapshot {
        let marked = tabGroups.groups.filter { $0.extensionOwnerID != nil }.map(\.id)
        guard !marked.isEmpty else { return self }
        let copy = SidebarStore(spaces: spaces)
        copy.applySnapshot(self)
        for id in marked {
            if copy.tabGroup(withID: id)?.tabs.isEmpty ?? true {
                copy.deleteTabGroup(id)
            } else {
                copy.ungroupTabGroup(id)
            }
        }
        var saved = copy.makeSnapshot()
        // The copy's own bookkeeping is not this store's: the journal and the selection stay as they were.
        saved.lastFlushedSequence = lastFlushedSequence
        // Nothing on disk names the group or its row, the journal tail included (a build that
        // replays the tail uploads what it names). Entries about its tabs stay: Today tabs.
        let gone = Set(marked).union(tabGroups.references.filter { marked.contains($0.groupID) }.map(\.id))
        saved.journalPersistedTail = journalPersistedTail.filter { entry in
            switch entry.mutation {
            case .insertItem(let id, _, _, _), .upsertItem(let id), .moveItem(let id, _, _, _),
                 .placeItemInFolder(let id, _, _), .deleteItem(let id):
                return !gone.contains(id)
            default:
                return true
            }
        }
        saved.selectedItemID = selectedItemID
        saved.selectionBySpace = selectionBySpace
        return saved
    }
}
