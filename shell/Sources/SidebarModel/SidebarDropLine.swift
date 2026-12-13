import Foundation

/// Where in a space's list a sidebar drag is aimed: a place between two rows.
/// A drop on a row itself (into a folder or a tab group, stacked into a
/// split) has no place between rows and is not an aim.
public enum SidebarDropAim: Equatable {
    /// Before the row, in the container that holds it.
    case before(UUID)
    /// After the row, in the container that holds it. After an open folder
    /// or tab group this is under its last shown row.
    case after(UUID)
    /// The first place inside an open folder or tab group: right under its row.
    case firstChild(UUID)
    /// A section's first place (index 0).
    case sectionStart(ItemContainerKind.SpaceSection)
    /// After a section's last row.
    case sectionEnd(ItemContainerKind.SpaceSection)
}

/// The sidebar's drop line: the one place between two rows of a list where
/// the dragged rows will land, and how far in the line starts.
public struct SidebarDropLine: Equatable {
    /// The row the line is drawn above; `rows.count` is under the last row.
    public var boundary: Int
    /// The folder depth the rows land at: the line follows that indent.
    public var depth: Int
    /// The section the place is in. Only its rows make room for the line.
    public var section: ItemContainerKind.SpaceSection

    public init(boundary: Int, depth: Int, section: ItemContainerKind.SpaceSection) {
        self.boundary = boundary
        self.depth = depth
        self.section = section
    }

    /// The line for `aim` in `rows`, the list as it is shown. Nil when the
    /// aim's row is not in the list, or its section is empty (the section's
    /// "Drop here" placeholder says it instead).
    public static func line(for aim: SidebarDropAim, in rows: [SidebarListRow]) -> SidebarDropLine? {
        switch aim {
        case .before(let id):
            guard let (index, row, section) = item(id, in: rows) else { return nil }
            return SidebarDropLine(boundary: index, depth: row.depth, section: section)
        case .after(let id):
            guard let (index, row, section) = item(id, in: rows) else { return nil }
            // Past the rows shown inside it: they move with it.
            var next = index + 1
            while next < rows.count, case .item(let inner, let innerSection) = rows[next],
                  innerSection == section, inner.depth > row.depth {
                next += 1
            }
            return SidebarDropLine(boundary: next, depth: row.depth, section: section)
        case .firstChild(let id):
            guard let (index, row, section) = item(id, in: rows) else { return nil }
            return SidebarDropLine(boundary: index + 1, depth: row.depth + 1, section: section)
        case .sectionStart(let section):
            guard let first = rows.firstIndex(where: { isItem($0, of: section) }) else {
                return line(for: .sectionEnd(section), in: rows)
            }
            return SidebarDropLine(boundary: first, depth: 0, section: section)
        case .sectionEnd(let section):
            for (index, row) in rows.enumerated() {
                guard case .sectionEnd(section, let isEmpty) = row else { continue }
                return isEmpty ? nil : SidebarDropLine(boundary: index, depth: 0, section: section)
            }
            guard let last = rows.lastIndex(where: { isItem($0, of: section) }) else { return nil }
            return SidebarDropLine(boundary: last + 1, depth: 0, section: section)
        }
    }

    /// Whether the row at `index` moves down to open the gap the line sits
    /// in: the rows of the line's section from the line on, the section's
    /// end row, and New Tab when it sits under Today's rows (New tabs open ›
    /// At the bottom) and the line is in Today above it. The rows above, the
    /// other section, the header, the Today divider and a New Tab that heads
    /// Today stay where they are.
    public func opensGap(beforeRowAt index: Int, in rows: [SidebarListRow]) -> Bool {
        guard index >= boundary, rows.indices.contains(index) else { return false }
        switch rows[index] {
        case .item(_, let rowSection): return rowSection == section
        case .sectionEnd(let rowSection, _): return rowSection == section
        // From the line on, so under Today's rows: it goes down with them.
        case .newTab: return section == .unpinned
        case .header, .todayDivider: return false
        }
    }

    private static func item(_ id: UUID, in rows: [SidebarListRow]) -> (Int, SidebarOutlineRow, ItemContainerKind.SpaceSection)? {
        for (index, row) in rows.enumerated() {
            if case .item(let item, let section) = row, item.id == id { return (index, item, section) }
        }
        return nil
    }

    private static func isItem(_ row: SidebarListRow, of section: ItemContainerKind.SpaceSection) -> Bool {
        if case .item(_, section) = row { return true }
        return false
    }
}

/// The list's own drop area: every part of a space's list that is not a
/// row's drop target. A drag over it is aimed by where the pointer is, never
/// refused for being between two targets: the lower half of the Today
/// divider is Today's first place, the lower half of the space header is
/// Pinned's first place, and the room under the last row is Today's last.
/// New Tab is the place beside it: Today's first place where it heads
/// Today, Today's last where it sits under Today's rows (New tabs open › At
/// the bottom).
public enum SidebarListDropArea {
    /// Whether New Tab sits under Today's rows in `rows`, the list as it is
    /// shown (`SidebarListRow.rows(newTabRowLast:)`): it does not come right
    /// after the Today divider. With Today empty and no drop row it does
    /// either way, and Today's first place is then its last one too.
    public static func newTabRowLast(in rows: [SidebarListRow]) -> Bool {
        guard let index = rows.firstIndex(of: .newTab), index > 0 else { return false }
        return rows[index - 1] != .todayDivider
    }

    /// The aim of a pointer `fraction` of the way down `row` (0 at its top,
    /// 1 at its bottom); `row` nil is the room under the list's last row.
    /// Over a row of the outline (its margins beside the row's own target)
    /// the row's midpoint decides, as it does on the row. `newTabRowLast`:
    /// New Tab sits under Today's rows (`newTabRowLast(in:)`).
    public static func aim(over row: SidebarListRow?, fraction: Double, newTabRowLast: Bool = false) -> SidebarDropAim? {
        guard let row else { return .sectionEnd(.unpinned) }
        switch row {
        case .header:
            return fraction >= 0.5 ? .sectionStart(.pinned) : nil
        case .todayDivider:
            return fraction < 0.5 ? .sectionEnd(.pinned) : .sectionStart(.unpinned)
        case .newTab:
            // The place the row is beside: a drop on it lands next to it, and the line stays there.
            return newTabRowLast ? .sectionEnd(.unpinned) : .sectionStart(.unpinned)
        case .sectionEnd(let section, _):
            return .sectionEnd(section)
        case .item(let item, _):
            return fraction < 0.5 ? .before(item.id) : .after(item.id)
        }
    }
}
