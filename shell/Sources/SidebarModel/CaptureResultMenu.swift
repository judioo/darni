import Foundation

/// What can be done with an area or element capture, from the menu beside it
/// (Arc's `CapturedImageActionsView`, EASEL-CAPTURE §4.2; owner's report of
/// 2026-12-07). The capture stays where it was taken on the page, outlined,
/// and this menu sits next to it: "Send To…" at the top, then these rows.
public enum CaptureResultAction: String, CaseIterable, Sendable {
    case saveToLibrary
    case copy
    case save
    case sendViaMessages
    case edit
    case retake
    case newEasel

    public var title: String {
        switch self {
        case .saveToLibrary: return "Save to Library"
        case .copy: return "Copy"
        case .save: return "Save…"
        case .sendViaMessages: return "Send via iMessage…"
        case .edit: return "Edit"
        case .retake: return "Retake"
        case .newEasel: return "New Easel"
        }
    }

    public var systemImage: String {
        switch self {
        case .saveToLibrary: return "photo.on.rectangle"
        case .copy: return "doc.on.doc"
        case .save: return "square.and.arrow.down"
        case .sendViaMessages: return "message"
        case .edit: return "pencil.tip.crop.circle"
        case .retake: return "arrow.counterclockwise"
        case .newEasel: return "plus"
        }
    }

    /// Arc's groups, a line between each: keep or send it; change it; a new Easel.
    public static let groups: [[CaptureResultAction]] = [
        [.saveToLibrary, .copy, .save, .sendViaMessages],
        [.edit, .retake],
        [.newEasel],
    ]

    /// The search field's placeholder.
    public static let sendToPlaceholder = "Send To…"
}

/// Somewhere "Send To…" can put the capture: an Easel gets it as a picture,
/// a space gets a new Easel holding it.
public enum CaptureSendTarget: Equatable, Hashable, Sendable {
    case easel(documentID: UUID, title: String)
    case space(id: UUID, name: String)

    public var title: String {
        switch self {
        case .easel(_, let title): return title
        case .space(_, let name): return name
        }
    }

    public var systemImage: String {
        switch self {
        case .easel: return "scribble.variable"
        case .space: return "square.stack"
        }
    }
}

public enum CaptureSendSearch {
    /// The most rows the menu lists under the field.
    public static let limit = 8

    /// Easels first, then spaces, each in the order given, whose title
    /// contains every word of `query` (case and accents ignored). An empty
    /// query lists them all. Untitled rows are left out.
    public static func targets(query: String, easels: [(documentID: UUID, title: String)],
                               spaces: [(id: UUID, name: String)]) -> [CaptureSendTarget] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        func matches(_ title: String) -> Bool {
            guard !title.trimmingCharacters(in: .whitespaces).isEmpty else { return false }
            return words.allSatisfy { title.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        }
        var seen = Set<UUID>()
        var found: [CaptureSendTarget] = []
        for easel in easels where matches(easel.title) && seen.insert(easel.documentID).inserted {
            found.append(.easel(documentID: easel.documentID, title: easel.title))
        }
        for space in spaces where matches(space.name) && seen.insert(space.id).inserted {
            found.append(.space(id: space.id, name: space.name))
        }
        return Array(found.prefix(limit))
    }
}

/// Where the menu sits beside the capture, in the page view's points
/// (top-left origin), and which clicks dismiss it.
public enum CaptureResultMenuLayout {
    /// Between the capture's outline and the menu.
    public static let gap = 12.0
    /// Between the menu and the page's edge.
    public static let margin = 8.0

    /// The menu's top-left corner. Arc puts it to the left of the capture,
    /// tops in line; where that does not fit, to the right, then below, then
    /// above, and last inside the capture's top-left corner. It is always
    /// kept inside the page.
    public static func origin(region: CaptureRect, menuWidth: Double, menuHeight: Double,
                              viewWidth: Double, viewHeight: Double) -> (x: Double, y: Double) {
        let maxX = max(viewWidth - menuWidth - margin, margin)
        let maxY = max(viewHeight - menuHeight - margin, margin)
        func clampY(_ y: Double) -> Double { min(max(y, margin), maxY) }
        func clampX(_ x: Double) -> Double { min(max(x, margin), maxX) }
        let left = region.x - gap - menuWidth
        if left >= margin { return (left, clampY(region.y)) }
        let right = region.x + region.width + gap
        if right + menuWidth <= viewWidth - margin { return (right, clampY(region.y)) }
        let below = region.y + region.height + gap
        if below + menuHeight <= viewHeight - margin { return (clampX(region.x), below) }
        let above = region.y - gap - menuHeight
        if above >= margin { return (clampX(region.x), above) }
        return (clampX(region.x + margin), clampY(region.y + margin))
    }

    /// A click on the page dismisses the capture unless it is on the capture or the menu.
    public static func clickDismisses(x: Double, y: Double, region: CaptureRect, menu: CaptureRect) -> Bool {
        func inside(_ r: CaptureRect) -> Bool { x >= r.x && x <= r.x + r.width && y >= r.y && y <= r.y + r.height }
        return !inside(region) && !inside(menu)
    }
}

public enum CaptureFileName {
    /// "Save…"'s suggested name: the page's title and when it was taken, as a
    /// Mac screenshot is named ("Food | The Guardian 2026-12-07 at 10.15.32.png").
    /// Characters a file name cannot hold become spaces; no title gives "Capture".
    public static func suggested(title: String, date: Date, timeZone: TimeZone = .current) -> String {
        let cleaned = title
            .map { "/:\\\n\r\t".contains($0) ? " " : $0 }
            .reduce(into: "") { $0.append($1) }
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let base = cleaned.isEmpty ? "Capture" : String(cleaned.prefix(120))
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return "\(base) \(formatter.string(from: date)).png"
    }
}

/// The menu's rows and which one the arrows have highlighted. With the
/// "Send To…" field empty the rows are the actions; once something is typed
/// they are the matching Easels and spaces.
public struct CaptureResultMenuState: Equatable {
    public enum Row: Equatable {
        case action(CaptureResultAction)
        case target(CaptureSendTarget)
    }

    public private(set) var query = ""
    public private(set) var targets: [CaptureSendTarget] = []
    public private(set) var highlighted: Int?
    /// Actions this Mac cannot do (no Messages, no Markup): left out, not dimmed.
    public var hiddenActions: Set<CaptureResultAction>

    public init(hiddenActions: Set<CaptureResultAction> = []) {
        self.hiddenActions = hiddenActions
    }

    public var isSearching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    /// The action groups, each without its hidden rows; empty groups go.
    public var actionGroups: [[CaptureResultAction]] {
        CaptureResultAction.groups.map { $0.filter { !hiddenActions.contains($0) } }.filter { !$0.isEmpty }
    }

    public var rows: [Row] {
        isSearching ? targets.map(Row.target) : actionGroups.flatMap { $0.map(Row.action) }
    }

    /// Typing replaces the rows; the first match is highlighted, as a search is.
    /// The same text again is not typing: the field writes its text back on
    /// Return, before Return picks, and that must not move the highlight off
    /// the row ↓ put it on. The highlight then stays on its row (nothing
    /// highlighted stays nothing); only a row no longer listed gives it up.
    public mutating func setQuery(_ text: String, targets: [CaptureSendTarget]) {
        let kept = text == query ? submittedRow : nil
        let keepsNone = text == query && highlighted == nil
        query = text
        self.targets = targets
        if let kept, let index = rows.firstIndex(of: kept) {
            highlighted = index
        } else if !keepsNone {
            highlighted = isSearching && !targets.isEmpty ? 0 : nil
        }
    }

    /// ↓ (`by: 1`) and ↑ (`by: -1`), round from one end to the other.
    public mutating func move(by step: Int) {
        let count = rows.count
        guard count > 0 else { highlighted = nil; return }
        guard let current = highlighted else { highlighted = step > 0 ? 0 : count - 1; return }
        highlighted = ((current + step) % count + count) % count
    }

    public mutating func highlight(_ row: Row?) {
        highlighted = row.flatMap { rows.firstIndex(of: $0) }
    }

    /// Return: the highlighted row, if any.
    public var submittedRow: Row? {
        guard let highlighted, rows.indices.contains(highlighted) else { return nil }
        return rows[highlighted]
    }
}
