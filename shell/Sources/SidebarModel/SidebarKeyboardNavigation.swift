import Foundation

/// The keys that act on the row the keyboard is on in a sidebar.
public enum SidebarKeyboardKey: Equatable, Sendable {
    case up, down, left, right
    /// Return.
    case open
}

/// What a key does from the row the keyboard is on.
public enum SidebarKeyboardStep: Equatable, Sendable {
    /// The keyboard goes to this row.
    case move(UUID)
    /// A closed folder or tab group opens; the keyboard stays on it.
    case expand(UUID)
    /// An open folder or tab group closes; the keyboard stays on it.
    case collapse(UUID)
    /// The row does what a click on it does: its tab shows, a folder or group opens or closes.
    case open(UUID)
    case none
}

/// The rows the keyboard can be on in one sidebar, top to bottom: the favourites'
/// grid of tiles, then the list's rows (Pinned, then Today, with the rows of open
/// folders and tab groups). The header, the Today line and New Tab are not stops.
///
/// Up and Down go through all of it. In the list, Right and Left are Finder's: Right
/// opens a closed folder and steps into an open one; Left closes an open folder and,
/// from a row inside one, goes to the folder. Among the favourites they go from tile
/// to tile, and Up and Down go from one line of tiles to the next.
public struct SidebarKeyboardStops: Equatable, Sendable {
    public struct Row: Equatable, Sendable {
        public var id: UUID
        public var depth: Int
        /// Nil for a row that does not open (a tab, a split, an easel); for a folder
        /// or a tab group, whether it is open.
        public var isExpanded: Bool?

        public init(id: UUID, depth: Int = 0, isExpanded: Bool? = nil) {
            self.id = id
            self.depth = depth
            self.isExpanded = isExpanded
        }
    }

    public var favorites: [UUID]
    /// Tiles in one line of the favourites' grid.
    public var favoriteColumns: Int
    public var rows: [Row]

    public init(favorites: [UUID] = [], favoriteColumns: Int = 1, rows: [Row] = []) {
        self.favorites = favorites
        self.favoriteColumns = max(1, favoriteColumns)
        self.rows = rows
    }

    /// Every stop, top to bottom.
    public var ids: [UUID] { favorites + rows.map(\.id) }

    public func contains(_ id: UUID) -> Bool {
        favorites.contains(id) || rows.contains { $0.id == id }
    }

    /// With the keyboard on no row (or on one that is gone), Down starts at the
    /// first stop and Up at the last.
    public func step(_ key: SidebarKeyboardKey, from current: UUID?) -> SidebarKeyboardStep {
        if let current, let index = favorites.firstIndex(of: current) { return favoriteStep(key, at: index) }
        if let current, let index = rows.firstIndex(where: { $0.id == current }) { return rowStep(key, at: index) }
        switch key {
        case .down: return (favorites.first ?? rows.first?.id).map(SidebarKeyboardStep.move) ?? .none
        case .up: return (rows.last?.id ?? favorites.last).map(SidebarKeyboardStep.move) ?? .none
        case .left, .right, .open: return .none
        }
    }

    private func favoriteStep(_ key: SidebarKeyboardKey, at index: Int) -> SidebarKeyboardStep {
        let columns = favoriteColumns
        let lastLine = (favorites.count - 1) / columns
        switch key {
        case .left:
            return index > 0 ? .move(favorites[index - 1]) : .none
        case .right:
            return index + 1 < favorites.count ? .move(favorites[index + 1]) : .none
        case .up:
            return index >= columns ? .move(favorites[index - columns]) : .none
        case .down:
            if index + columns < favorites.count { return .move(favorites[index + columns]) }
            // Above a short last line: its last tile. On the last line: into the list.
            if index / columns < lastLine { return .move(favorites[favorites.count - 1]) }
            return rows.first.map { .move($0.id) } ?? .none
        case .open:
            return .open(favorites[index])
        }
    }

    private func rowStep(_ key: SidebarKeyboardKey, at index: Int) -> SidebarKeyboardStep {
        let row = rows[index]
        switch key {
        case .down:
            return index + 1 < rows.count ? .move(rows[index + 1].id) : .none
        case .up:
            if index > 0 { return .move(rows[index - 1].id) }
            // From the list's first row: the first tile of the favourites' last line.
            guard !favorites.isEmpty else { return .none }
            return .move(favorites[(favorites.count - 1) / favoriteColumns * favoriteColumns])
        case .right:
            switch row.isExpanded {
            case false?: return .expand(row.id)
            case true?:
                let next = index + 1
                return next < rows.count && rows[next].depth > row.depth ? .move(rows[next].id) : .none
            case nil: return .none
            }
        case .left:
            if row.isExpanded == true { return .collapse(row.id) }
            let parent = rows[..<index].last { $0.depth < row.depth }
            return parent.map { .move($0.id) } ?? .none
        case .open:
            return .open(row.id)
        }
    }

    /// Where the keyboard goes when its row `lost` left these stops (its tab closed,
    /// a click closed the folder around it): the nearest stop before it in `old` that
    /// is still here, else the nearest after it. Nil when none of the old stops is left.
    public func replacement(for lost: UUID, in old: SidebarKeyboardStops) -> UUID? {
        let before = old.ids
        guard let index = before.firstIndex(of: lost) else { return nil }
        let here = Set(ids)
        return before[..<index].last(where: here.contains) ?? before[(index + 1)...].first(where: here.contains)
    }
}
