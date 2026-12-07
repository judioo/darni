import AppKit
import Observation

// Darni's own menu: what it holds and how the keyboard moves in it. The rows
// are drawn by `DarniMenuList`, in a panel `DarniMenuPresenter` shows. A
// right-click menu (`View.darniMenu`) and a pop-up of choices
// (`DarniPopUpButton`) are both this one menu.
//
// It is here because a stock menu is not Darni's (the owner's rule: every
// menu looks like Darni). Before it the shell had the look without the menu:
// the + menu's panel (`PlusMenuPanel`) draws these rows in a popover and
// takes the pointer only.

/// One row of a Darni menu, or the line between two groups of rows.
struct DarniMenuItem {
    var title: String
    var systemImage: String?
    /// The command's shortcut, shown at the trailing edge. The menu does not run it.
    var shortcut: String?
    var isEnabled = true
    /// The choice in effect, in a menu of choices: it has the check mark.
    var isChecked = false
    /// Why a row is off, or what it does: its VoiceOver hint. A row has no
    /// tooltip: an open menu is above every tooltip (`DarniMenuPanel.menuLevel`).
    var help: String?
    var isSeparator = false
    var action: () -> Void

    init(_ title: String, systemImage: String? = nil, shortcut: String? = nil, isEnabled: Bool = true,
         isChecked: Bool = false, help: String? = nil, action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.shortcut = shortcut
        self.isEnabled = isEnabled
        self.isChecked = isChecked
        self.help = help
        self.action = action
    }

    /// The line between two groups.
    static var separator: DarniMenuItem {
        var item = DarniMenuItem("") {}
        item.isSeparator = true
        return item
    }

    /// The keys and the pointer can land on it and choose it.
    var canPick: Bool { !isSeparator && isEnabled }
}

/// What a key press means to an open menu.
enum DarniMenuKey: Equatable {
    case up, down, first, last
    /// Return, Enter or Space: the highlighted row.
    case pick
    /// Escape, or ⌘. as in any Mac menu.
    case close
    /// A letter or a digit: the next row whose title starts with it.
    case type(String)

    init?(_ event: NSEvent) {
        self.init(keyCode: event.keyCode, characters: event.charactersIgnoringModifiers ?? "",
                  modifiers: event.modifierFlags)
    }

    init?(keyCode: UInt16, characters: String, modifiers: NSEvent.ModifierFlags) {
        let held = modifiers.intersection([.command, .control, .option])
        switch keyCode {
        case 126: self = held.contains(.command) || held.contains(.option) ? .first : .up
        case 125: self = held.contains(.command) || held.contains(.option) ? .last : .down
        case 115, 116: self = .first
        case 119, 121: self = .last
        case 36, 76, 49: self = .pick
        case 53: self = .close
        default:
            if held == .command, characters == "." {
                self = .close
            } else if held.isEmpty, let first = characters.first, first.isLetter || first.isNumber {
                self = .type(String(first))
            } else {
                return nil
            }
        }
    }
}

/// Where the highlight goes. It lands only on rows that can be chosen: a
/// row that is off and the lines between groups are stepped over.
enum DarniMenuNavigation {
    /// ↑ and ↓ from `current`. With no highlight yet, ↓ takes the first row
    /// and ↑ the last. At either end it stays, as a Mac menu does.
    static func step(from current: Int?, by offset: Int, in items: [DarniMenuItem]) -> Int? {
        guard let current, items.indices.contains(current) else {
            return offset < 0 ? last(in: items) : first(in: items)
        }
        var index = current + offset.signum()
        while items.indices.contains(index) {
            if items[index].canPick { return index }
            index += offset.signum()
        }
        return items[current].canPick ? current : nil
    }

    static func first(in items: [DarniMenuItem]) -> Int? { items.firstIndex(where: \.canPick) }
    static func last(in items: [DarniMenuItem]) -> Int? { items.lastIndex(where: \.canPick) }

    /// A typed letter: the next row after `current` whose title starts with
    /// it, round the menu, so the same letter again steps through its rows.
    static func match(_ typed: String, after current: Int?, in items: [DarniMenuItem]) -> Int? {
        guard !typed.isEmpty, !items.isEmpty else { return nil }
        let start = (current ?? -1) + 1
        for step in 0 ..< items.count {
            let index = (start + step) % items.count
            let item = items[index]
            if item.canPick, item.title.range(of: typed, options: [.anchored, .caseInsensitive, .diacriticInsensitive]) != nil {
                return index
            }
        }
        return nil
    }
}

/// An open menu: its rows and its one highlight, which the keys and the
/// pointer both move. A choice closes the menu and then runs.
@MainActor
@Observable
final class DarniMenuState {
    /// What VoiceOver calls the menu.
    let label: String
    let items: [DarniMenuItem]
    private(set) var highlighted: Int?
    /// Called once, when the menu closes for any reason.
    @ObservationIgnored var onClose: (() -> Void)?
    @ObservationIgnored private(set) var isClosed = false

    init(label: String, items: [DarniMenuItem], highlighted: Int? = nil) {
        self.label = label
        self.items = items
        self.highlighted = highlighted.flatMap { items.indices.contains($0) && items[$0].canPick ? $0 : nil }
    }

    /// A menu of choices keeps a column for the check mark.
    var showsChecks: Bool { items.contains(where: \.isChecked) }
    var showsImages: Bool { items.contains { $0.systemImage != nil } }

    /// A key press while the menu is open. Every key is the menu's: none
    /// reaches the window under it.
    func handle(_ key: DarniMenuKey) {
        switch key {
        case .up: highlighted = DarniMenuNavigation.step(from: highlighted, by: -1, in: items)
        case .down: highlighted = DarniMenuNavigation.step(from: highlighted, by: 1, in: items)
        case .first: highlighted = DarniMenuNavigation.first(in: items)
        case .last: highlighted = DarniMenuNavigation.last(in: items)
        case .type(let typed):
            if let index = DarniMenuNavigation.match(typed, after: highlighted, in: items) { highlighted = index }
        case .pick:
            if let highlighted { pick(highlighted) }
        case .close: close()
        }
    }

    /// The pointer is on row `index`, or left it. A row that cannot be chosen takes no highlight.
    func hover(_ index: Int, inside: Bool) {
        if inside {
            highlighted = items.indices.contains(index) && items[index].canPick ? index : nil
        } else if highlighted == index {
            highlighted = nil
        }
    }

    /// Chooses row `index`: the menu closes, then the row's command runs. A
    /// row that is off does nothing and the menu stays.
    func pick(_ index: Int) {
        guard !isClosed, items.indices.contains(index), items[index].canPick else { return }
        let action = items[index].action
        close()
        action()
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        onClose?()
    }
}

/// The menu's sizes: the + menu's rows (`PlusMenuPanel`, SIDEBAR-SPEC §5.1)
/// in the panel of Little Darni's space picker.
enum DarniMenuMetrics {
    static let rowHeight: CGFloat = 26
    static let rowRadius: CGFloat = 6
    static let rowInset: CGFloat = 8
    /// A row's symbol column, and the space between it and the title.
    static let imageColumn: CGFloat = 18
    static let imageSpacing: CGFloat = 8
    /// Where a row's title starts, from the row's edge: a search field over
    /// the rows puts its magnifier in the symbol column and its text here.
    static var titleInset: CGFloat { rowInset + imageColumn + imageSpacing }
    static let padding: CGFloat = 6
    static let fontSize: CGFloat = 13
    static let cornerRadius: CGFloat = 10
    static let minWidth: CGFloat = 170
    static let maxWidth: CGFloat = 360
    /// Between a pop-up's button and its menu.
    static let gap: CGFloat = 4
}

/// Where a menu opens, in screen coordinates.
enum DarniMenuAnchor: Equatable {
    /// At the pointer: the menu's top leading corner is there.
    case point(NSPoint)
    /// Under a control, leading edges in line.
    case below(NSRect)
}

enum DarniMenuLayout {
    /// The menu's frame. It opens down and to the trailing side; where the
    /// screen has no room it opens up, or to the leading side, and it never
    /// leaves `screen`. With no screen (a window on none) it is left where
    /// its anchor puts it.
    static func frame(size: NSSize, anchor: DarniMenuAnchor, screen: NSRect?) -> NSRect {
        var origin: NSPoint
        switch anchor {
        case .point(let point):
            origin = NSPoint(x: point.x, y: point.y - size.height)
            guard let screen else { break }
            if origin.y < screen.minY { origin.y = point.y }
            if origin.x + size.width > screen.maxX { origin.x = point.x - size.width }
        case .below(let control):
            origin = NSPoint(x: control.minX, y: control.minY - DarniMenuMetrics.gap - size.height)
            guard let screen else { break }
            if origin.y < screen.minY { origin.y = control.maxY + DarniMenuMetrics.gap }
            if origin.x + size.width > screen.maxX { origin.x = control.maxX - size.width }
        }
        if let screen {
            origin.x = min(max(origin.x, screen.minX), max(screen.minX, screen.maxX - size.width))
            // A menu taller than the screen keeps its top on it.
            origin.y = min(max(origin.y, screen.minY), screen.maxY - size.height)
        }
        return NSRect(origin: origin, size: size)
    }
}
