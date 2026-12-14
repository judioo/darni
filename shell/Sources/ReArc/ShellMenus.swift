import AppKit
import SwiftUI
import SidebarModel

/// A menu command shared by the WebKit path (SwiftUI `Commands`) and the
/// Chromium path (`NSMenu` built by `ChromiumShell`), so both menu bars offer
/// the same items and shortcuts.
struct ShellMenuItem: Identifiable {
    enum Key {
        case character(Character)
        case leftArrow
        case rightArrow
        case upArrow
        case downArrow
        case function(Int)
    }

    let title: String
    let key: Key?
    let modifiers: NSEvent.ModifierFlags
    /// An alternate key for the item above it, as in Arc's nib (⌘← for Back,
    /// F12 for Developer Tools): hidden, its key still works (Chromium path).
    let isAlternate: Bool
    /// The title as the app's state has it now, nil to hide the item (Arc's
    /// Spaces menu names its spaces; Show/Hide Sidebar flips). `title` is the fallback.
    var liveTitle: (() -> String?)?
    /// Whether the item can act now, nil for always (Move Pane Left on the
    /// first pane is there and disabled, as in Arc).
    var isEnabled: (() -> Bool)?
    let action: () -> Void

    var id: String { isAlternate ? "\(title) (alternate)" : title }

    init(_ title: String, _ key: Key? = nil, _ modifiers: NSEvent.ModifierFlags = .command, alternate: Bool = false,
         liveTitle: (() -> String?)? = nil, isEnabled: (() -> Bool)? = nil, action: @escaping () -> Void) {
        self.title = title
        self.key = key
        self.modifiers = modifiers
        self.isAlternate = alternate
        self.liveTitle = liveTitle
        self.isEnabled = isEnabled
        self.action = action
    }

    init(_ title: String, _ character: Character, _ modifiers: NSEvent.ModifierFlags = .command, alternate: Bool = false,
         liveTitle: (() -> String?)? = nil, action: @escaping () -> Void) {
        self.init(title, .character(character), modifiers, alternate: alternate, liveTitle: liveTitle, action: action)
    }

    /// Arc's binding for this item's keys, if it has one (docs/SHORTCUTS.md).
    var arcShortcut: ArcShortcut? {
        guard let shortcutKey else { return nil }
        return ArcShortcuts.binding(for: shortcutKey, modifiers: ShortcutRouter.modifiers(of: modifiers))
    }

    var shortcutKey: ShortcutKey? {
        switch key {
        case .character("\t"): return .tab
        case .character(let character): return .character(Character(character.lowercased()))
        case .leftArrow: return .leftArrow
        case .rightArrow: return .rightArrow
        case .upArrow: return .upArrow
        case .downArrow: return .downArrow
        case .function(let number): return .function(number)
        case nil: return nil
        }
    }

    /// `NSMenuItem.keyEquivalent`.
    var menuKeyEquivalent: String {
        switch key {
        case .character(let character): return String(character)
        case .leftArrow: return String(Character(UnicodeScalar(NSLeftArrowFunctionKey)!))
        case .rightArrow: return String(Character(UnicodeScalar(NSRightArrowFunctionKey)!))
        case .upArrow: return String(Character(UnicodeScalar(NSUpArrowFunctionKey)!))
        case .downArrow: return String(Character(UnicodeScalar(NSDownArrowFunctionKey)!))
        case .function(let number): return String(Character(UnicodeScalar(NSF1FunctionKey + number - 1)!))
        case nil: return ""
        }
    }

    /// The key and mask for an `NSMenuItem` (Chromium path): AppKit matches a
    /// shifted shortcut by its shifted character with Shift left out of the
    /// mask ("C" + ⌘ for ⇧⌘C, "+" + ⌃ for ⌃⇧=), as Arc's nib stores them; a
    /// lowercase key with an explicit Shift never matches a real key press.
    /// A digit is the exception: it keeps its key and an explicit Shift
    /// ("2" + ⇧⌘ for Capture), which the menu shows as ⇧⌘2, like macOS's own
    /// ⇧⌘3–5, and not as ⌘@. AppKit matches it: with ⌘ held a real ⇧2 press
    /// reports "2" as its characters.
    var appKitKeyEquivalent: (key: String, mask: NSEvent.ModifierFlags) {
        Self.appKitKeyEquivalent(menuKeyEquivalent, modifiers)
    }

    /// US-layout shifted characters, for `appKitKeyEquivalent`. No digits: ⇧⌘2 stays "2" with Shift.
    private static let shiftedCharacters: [Character: Character] = [
        "`": "~", "-": "_", "=": "+", "[": "{", "]": "}", "\\": "|", ";": ":", "'": "\"", ",": "<", ".": ">", "/": "?",
    ]

    static func appKitKeyEquivalent(_ key: String, _ modifiers: NSEvent.ModifierFlags) -> (key: String, mask: NSEvent.ModifierFlags) {
        guard modifiers.contains(.shift), key.count == 1, let character = key.first else { return (key, modifiers) }
        let shifted: Character
        if character.isLetter, character.isLowercase {
            shifted = Character(character.uppercased())
        } else if let mapped = shiftedCharacters[character] {
            shifted = mapped
        } else {
            return (key, modifiers)  // Digits, Tab, Delete, arrows and function keys keep an explicit Shift.
        }
        return (String(shifted), modifiers.subtracting(.shift))
    }

    /// The item as a command of a browser window (its sidebar, spaces, splits,
    /// Library, Peek, captures, DevTools): off, key included, while a private
    /// window has the keyboard (`BrowserViewModel.browserWindowHasCommands`).
    /// It used to act on the browser window behind the private one.
    /// Off under a question of Darni's too, as every command of a window is (`inKeyWindow`).
    func inBrowserWindowOnly(_ model: BrowserViewModel) -> ShellMenuItem {
        only(model) { $0.browserWindowHasCommands && !$0.keyWindowHoldsQuestion }
    }

    /// The item as a command of the window that has the keyboard (its page, its tabs,
    /// its sidebar and spaces): off, key included, while a question of Darni's is up in
    /// that window (`DarniConfirm`, `BrowserViewModel.keyWindowHoldsQuestion`), as it was
    /// under the system's sheet. ⌘W, ⌘T, ⌘1 to ⌘9 and the rest then change nothing the
    /// question is about (security, 2026-12-04). Another window's commands stay its own.
    func inKeyWindow(_ model: BrowserViewModel) -> ShellMenuItem {
        only(model) { !$0.keyWindowHoldsQuestion }
    }

    /// The item, enabled and acting only while `allowed` holds.
    private func only(_ model: BrowserViewModel, while allowed: @escaping (BrowserViewModel) -> Bool) -> ShellMenuItem {
        let isEnabled = isEnabled
        let action = action
        return ShellMenuItem(title, key, modifiers, alternate: isAlternate, liveTitle: liveTitle,
                             isEnabled: { [weak model] in (model.map(allowed) ?? false) && (isEnabled?() ?? true) },
                             action: { [weak model] in
                                 guard let model, allowed(model) else { return }
                                 action()
                             })
    }

    /// The title to show now; nil hides the item.
    var shownTitle: String? { liveTitle.map { $0() } ?? title }

    /// Whether the item can act now.
    var isEnabledNow: Bool { isEnabled?() ?? true }

    var keyEquivalent: KeyEquivalent? {
        switch key {
        case .character(let character): return KeyEquivalent(character)
        case .leftArrow: return .leftArrow
        case .rightArrow: return .rightArrow
        case .upArrow: return .upArrow
        case .downArrow: return .downArrow
        case .function(let number): return KeyEquivalent(Character(UnicodeScalar(NSF1FunctionKey + number - 1)!))
        case nil: return nil
        }
    }

    var eventModifiers: EventModifiers {
        var result: EventModifiers = []
        if modifiers.contains(.command) { result.insert(.command) }
        if modifiers.contains(.shift) { result.insert(.shift) }
        if modifiers.contains(.option) { result.insert(.option) }
        if modifiers.contains(.control) { result.insert(.control) }
        return result
    }
}

extension Array where Element == [ShellMenuItem] {
    /// Every item a browser window's own command (`ShellMenuItem.inBrowserWindowOnly`).
    func inBrowserWindowOnly(_ model: BrowserViewModel) -> [[ShellMenuItem]] {
        map { $0.map { $0.inBrowserWindowOnly(model) } }
    }

    /// Every item a command of the window that has the keyboard (`ShellMenuItem.inKeyWindow`).
    func inKeyWindow(_ model: BrowserViewModel) -> [[ShellMenuItem]] {
        map { $0.map { $0.inKeyWindow(model) } }
    }
}

/// Wave 17 menu groups (dividers between groups). Arc's evidenced commands
/// (SIDEBAR-SPEC §6); since wave 30 the keys are Arc's own (`ArcShortcuts`,
/// docs/SHORTCUTS.md).
///
/// Which window a command acts on while a private window has the keyboard:
/// the page and tab commands (⌘T, ⌘L, ⌘W, ⌘S, back, forward, reload, find,
/// zoom, the reader, print, Copy URL, ⌃Tab, ⌘1…9) act on the private window;
/// the commands of a browser window's sidebar (spaces, pins, folders, splits,
/// the Library, Peek, captures, DevTools, the mini sidebar) are off
/// (`inBrowserWindowOnly`); Chromium's own pages open in a browser window that
/// comes forward (`openBrowserPageFromMenu`); the rest are the app's.
///
/// While a question of Darni's is up in the window that has the keyboard, every command
/// of that window is off, a browser window's and a private window's alike (`inKeyWindow`,
/// `inBrowserWindowOnly`). The app's own stay: Settings, the Task Manager, import, a new
/// window, the Little Darni windows, Quit.
///
/// Off with them since the on-screen run of 2026-12-04 (r3), by security's ruling: Close
/// Window (it closed the question's window), the Chrome Web Store, Clear Browsing Data…
/// and About Chromium Engine (each opens a tab in that window), and Air Traffic Control….
/// Enter Full Screen stays on: it changes the window's frame and nothing the question is
/// about, and the card is drawn again at the new size. So do the system's own Edit items.
enum ShellMenus {
    /// Whether New Tab, Open Command Bar and Close Tab, which each menu bar builds for
    /// itself, can act now: not under a question in the window that has the keyboard.
    static func keyWindowTakesCommands(_ model: BrowserViewModel) -> Bool {
        !model.keyWindowHoldsQuestion
    }

    /// File menu, engine menu bar: Close Window (⇧⌘W) closes the window that has the
    /// keyboard, whichever kind it is, by the menu bar's own `close`. Not under a question:
    /// its window stays until it is answered.
    static func closeWindow(_ model: BrowserViewModel, close: @escaping () -> Void) -> [[ShellMenuItem]] {
        [[ShellMenuItem("Close Window", .character("w"), [.command, .shift], action: close)]].inKeyWindow(model)
    }

    /// Darni menu, engines with Chromium's own pages: Clear Browsing Data… (⇧⌘⌫) and About
    /// Chromium Engine. Each opens a tab in the key browser window; from a private window,
    /// in a browser window that comes forward (`openBrowserPageFromMenu`).
    static func enginePages(_ model: BrowserViewModel) -> [[ShellMenuItem]] {
        [[
            ShellMenuItem("Clear Browsing Data…", .character("\u{8}"), [.command, .shift]) { model.openBrowserPageFromMenu(.clearBrowsingData) },
            ShellMenuItem("About Chromium Engine") { model.openBrowserPageFromMenu(.version) },
        ]].inKeyWindow(model)
    }

    /// View menu, engines with an extension toolbar: the Chrome Web Store, in a new tab of
    /// the key browser window.
    static func chromeWebStore(_ model: BrowserViewModel) -> [[ShellMenuItem]] {
        [[ShellMenuItem("Chrome Web Store") { model.openChromeWebStoreFromMenu() }]].inKeyWindow(model)
    }

    /// Darni menu, both menu bars: the Air Traffic Control window.
    static func airTrafficControl(_ model: BrowserViewModel) -> [[ShellMenuItem]] {
        [[ShellMenuItem("Air Traffic Control…") { model.showAirTrafficControl() }]].inKeyWindow(model)
    }

    /// File and Tabs menus: Reopen Closed Tab (⇧⌘T). A private window keeps no closed tabs.
    static func reopenClosedTab(_ model: BrowserViewModel) -> [[ShellMenuItem]] {
        [[ShellMenuItem("Reopen Closed Tab", "t", [.command, .shift]) { model.reopenClosedTab() }]].inBrowserWindowOnly(model)
    }

    /// View menu: Show/Hide Sidebar (⌘S) in the window that has the keyboard,
    /// a private window included, then Darni's mini sidebar, then Reveal Current Tab
    /// (Arc's `focusSidebar`): the keyboard on the shown tab's row, for the arrow keys.
    /// It has no key of its own yet (Arc's is ⌃Space, which macOS also uses for input sources).
    static func sidebar(_ model: BrowserViewModel) -> [[ShellMenuItem]] {
        [[ShellMenuItem("Hide Sidebar", .character("s"), liveTitle: { model.sidebarMenuTitle },
                        isEnabled: { model.canToggleSidebar }) { model.toggleSidebar() }] + miniSidebar(model)
            + [ShellMenuItem("Reveal Current Tab", isEnabled: { model.canToggleSidebar }) { model.revealCurrentTabInSidebar() }]]
            .inKeyWindow(model)
    }

    /// View menu: View Page Source (⌥⌘U) opens a tab in a browser window.
    static func viewSource(_ model: BrowserViewModel) -> [[ShellMenuItem]] {
        [[ShellMenuItem("View Page Source", "u", [.command, .option]) { model.viewSelectedPageSource() }]].inBrowserWindowOnly(model)
    }

    /// ReArc menu: remains available after dismissing the sidebar card.
    static func finishSetup(_ model: BrowserViewModel) -> [[ShellMenuItem]] {
        [[ShellMenuItem("Finish Setting Up Darni…", liveTitle: {
            model.onboardingSetupState.showsMenuItem ? "Finish Setting Up Darni…" : nil
        }) { model.showBrowserImport() }]]
    }

    /// View menu: page navigation (Arc keeps these in the sidebar, not a toolbar).
    static func navigation(_ model: BrowserViewModel) -> [[ShellMenuItem]] {
        [[
            ShellMenuItem("Back", "[") { model.goBack() },
            ShellMenuItem("Back", .leftArrow, alternate: true) { model.goBack() },
            ShellMenuItem("Forward", "]") { model.goForward() },
            ShellMenuItem("Forward", .rightArrow, alternate: true) { model.goForward() },
            ShellMenuItem("Reload Page", "r") { model.reload() },
            ShellMenuItem("Reload Ignoring Cache", "r", [.command, .shift]) { model.reload(ignoringCache: true) },
            ShellMenuItem("Stop Loading", ".") { model.stopLoading() },
        ]].inKeyWindow(model)
    }

    /// View menu: Show Reader / Hide Reader, ⌥⌘R as in Firefox. No Arc
    /// command and no other Darni item has that key (docs/SHORTCUTS.md).
    static func reader(_ model: BrowserViewModel) -> [[ShellMenuItem]] {
        [[
            ShellMenuItem("Show Reader", .character(BrowserViewModel.readerMenuKey), BrowserViewModel.readerMenuModifiers,
                          liveTitle: { model.readerMenuTitle(in: model.store.keyWindowID) },
                          isEnabled: { model.canToggleReader(in: model.store.keyWindowID) }) { model.toggleReader() },
        ]].inKeyWindow(model)
    }

    /// Edit menu: find in page (Chrome/Safari shortcuts). Esc and Return live in the bar.
    static func find(_ model: BrowserViewModel) -> [[ShellMenuItem]] {
        [[
            ShellMenuItem("Find…", "f") { model.showFindBar() },
            ShellMenuItem("Find Next", "g") { model.findNext(forward: true) },
            ShellMenuItem("Find Previous", "g", [.command, .shift]) { model.findNext(forward: false) },
            ShellMenuItem("Jump to Selection", "j") { model.jumpToSelection() },
        ]].inKeyWindow(model)
    }

    /// File menu, after Open Command Bar: Darni's Peek at URL… (⇧⌘P). The
    /// command bar opens in Peek mode; what is typed, or a copied link, opens
    /// in a Peek. Arc has the command in its bar only, with no key (docs/SHORTCUTS.md).
    static func peek(_ model: BrowserViewModel) -> [[ShellMenuItem]] {
        [[ShellMenuItem("Peek at URL…", "p", [.command, .shift]) { model.peekAtURL() }]].inBrowserWindowOnly(model)
    }

    /// File menu: Arc's New Note (⌃⇧N) and New Easel (⌃⇧E), and ⌘O, Arc's
    /// "Open Little Arc or Peek in…": the Peek, or the key Little Arc, moves to
    /// a tab in the active space (Arc asks which space; ReArc has no chooser yet).
    static func documents(_ model: BrowserViewModel) -> [[ShellMenuItem]] {
        [[
            ShellMenuItem("New Note", "n", [.control, .shift]) { _ = model.executeCommand(.newNote, commandID: nil) },
            ShellMenuItem("New Easel", "e", [.control, .shift]) { _ = model.executeCommand(.newEasel, commandID: nil) },
            ShellMenuItem("Open Little Darni or Peek in Space", "o") { model.openLittleArcOrPeekInSpace() },
        ]].inBrowserWindowOnly(model)
    }

    /// View menu: Zoom In (⌘=, and ⌘+), Zoom Out (⌘-, and ⇧⌘-), Actual Size.
    static func zoom(_ model: BrowserViewModel) -> [[ShellMenuItem]] {
        [[
            ShellMenuItem("Zoom In", "=") { model.zoom(.zoomIn) },
            ShellMenuItem("Zoom In", "=", [.command, .shift], alternate: true) { model.zoom(.zoomIn) },
            ShellMenuItem("Zoom Out", "-") { model.zoom(.zoomOut) },
            ShellMenuItem("Zoom Out", "-", [.command, .shift], alternate: true) { model.zoom(.zoomOut) },
            ShellMenuItem("Actual Size", "0") { model.zoom(.reset) },
        ]].inKeyWindow(model)
    }

    /// Tabs menu: Arc's Next/Previous Tab (⌥⌘↓ / ⌥⌘↑, sidebar order) and Cycle
    /// Tab (⌃⌘← / ⌃⌘→, back and forth through the tabs visited).
    static func tabNavigation(_ model: BrowserViewModel) -> [[ShellMenuItem]] {
        [[
            ShellMenuItem("Next Tab", .downArrow, [.command, .option]) { model.selectNextTab() },
            ShellMenuItem("Previous Tab", .upArrow, [.command, .option]) { model.selectPreviousTab() },
            ShellMenuItem("Cycle Tab Backward", .leftArrow, [.command, .control]) { model.cycleTabHistory(forward: false) },
            ShellMenuItem("Cycle Tab Forward", .rightArrow, [.command, .control]) { model.cycleTabHistory(forward: true) },
        ]].inKeyWindow(model)
    }

    /// View menu, as Arc's: Add Split View (⌃⇧=), Close this Split Pane (⌃⇧-),
    /// Separate Page from Split View, then the focused pane's two moves (Left
    /// and Right side by side, Up and Down stacked; disabled at the ends and
    /// with no split).
    static func split(_ model: BrowserViewModel) -> [[ShellMenuItem]] {
        [[
            ShellMenuItem("Add Split View", "=", [.control, .shift]) { model.addSplitView(orientation: .horizontal) },
            ShellMenuItem("Close this Split Pane", "-", [.control, .shift]) { model.closeFocusedSplitPane() },
            ShellMenuItem("Separate Page from Split View", isEnabled: { model.focusedSplitPane != nil }) {
                model.separateFocusedPageFromSplit()
            },
        ], [-1, 1].map { offset in
            ShellMenuItem(
                SplitPaneMove.title(offset: offset, orientation: .horizontal),
                liveTitle: { model.focusedSplitPaneMove(offset: offset).title },
                isEnabled: { model.focusedSplitPaneMove(offset: offset).isEnabled }
            ) { model.moveFocusedSplitPane(by: offset) }
        }].inBrowserWindowOnly(model)
    }

    /// The View menu's page groups on both engines: the page navigation,
    /// then Arc's split view items (Arc has them in View, not in a tab menu).
    static func viewPageAndSplit(_ model: BrowserViewModel) -> [[ShellMenuItem]] {
        navigation(model) + reader(model) + split(model)
    }

    /// File menu: print the key page (⌘P, as every browser) and Export as PDF… (Safari's name).
    static func printing(_ model: BrowserViewModel) -> [[ShellMenuItem]] {
        [[
            ShellMenuItem("Export as PDF…") { model.exportPageAsPDF() },
            ShellMenuItem("Print…", "p") { model.printPage() },
        ]].inKeyWindow(model)
    }

    /// File menu: import. ReArc's own window for Arc, Chrome and Brave
    /// (PROFILE-IMPORT.md); Chromium's importer (Safari and Firefox, with
    /// passwords and history) where the engine has it; on both engines, a
    /// bookmarks file exported from any browser.
    static func importing(_ model: BrowserViewModel, chromiumImporter: Bool) -> [[ShellMenuItem]] {
        var items = [
            ShellMenuItem("Import from Arc, Chrome or Brave…") { model.showBrowserImport() },
            ShellMenuItem("Import Bookmarks from HTML File…") { model.importBookmarksFile() },
        ]
        if chromiumImporter {
            items.insert(ShellMenuItem("Import from Safari or Firefox…") { model.openBrowserPageFromMenu(.importData) }, at: 1)
        }
        return [items]
    }

    /// File menu: Arc's capture commands (EASEL-CAPTURE §5). ⇧⌘2 sits beside
    /// macOS's own ⇧⌘3–5 screenshots.
    static func capture(_ model: BrowserViewModel) -> [[ShellMenuItem]] {
        [[
            ShellMenuItem("Capture", "2", [.command, .shift]) { model.beginPageCapture() },
            ShellMenuItem(CaptureCommandTitle.fullPage) { Task { await model.performCapture(scope: .fullPage) } },
            ShellMenuItem(CaptureCommandTitle.visibleArea) { Task { await model.performCapture(scope: .visible) } },
            ShellMenuItem("Capture in Portrait Mode") { Task { await model.capturePortrait() } },
            ShellMenuItem("Portrait Capture Watermark On/Off") { model.portraitCaptureWatermark.toggle() },
        ]].inBrowserWindowOnly(model)
    }

    /// View menu: the selected tab's video in or out of Picture in Picture.
    static func pictureInPicture(_ model: BrowserViewModel) -> [[ShellMenuItem]] {
        [[
            ShellMenuItem("Picture in Picture") { model.togglePictureInPicture() },
        ]].inKeyWindow(model)
    }

    /// View menu, after Show/Hide Sidebar: ReArc's mini sidebar (⇧⌘S). The
    /// title names what the key window's sidebar becomes.
    static func miniSidebar(_ model: BrowserViewModel) -> [ShellMenuItem] {
        // A private window's sidebar has no mini column: off there.
        [ShellMenuItem("Show Mini Sidebar", "s", [.command, .shift], liveTitle: { model.miniSidebarMenuTitle }) {
            model.toggleMiniSidebar()
        }.inBrowserWindowOnly(model)]
    }

    /// View menu: the sidebar's downloads tray (both engines).
    static func downloads(_ model: BrowserViewModel) -> [[ShellMenuItem]] {
        [[
            ShellMenuItem("Show Downloads", "j", [.command, .shift]) { model.toggleDownloadsTray() },
        ]].inBrowserWindowOnly(model)
    }

    /// View menu, Chromium with `webui_daily_pages` only: Chromium's own
    /// history, downloads, passwords and extensions pages (Arc's View and
    /// Extensions menus). Shortcuts follow Chrome on macOS.
    static func browserPages(_ model: BrowserViewModel) -> [[ShellMenuItem]] {
        [[
            // From a private window: a tab of a browser window, which comes forward (`openBrowserPageFromMenu`).
            ShellMenuItem("History", "y") { model.openBrowserPageFromMenu(.history) },
            ShellMenuItem("Downloads", "l", [.command, .option]) { model.openBrowserPageFromMenu(.downloads) },
            ShellMenuItem("Passwords") { model.openBrowserPageFromMenu(.passwords) },
            ShellMenuItem("Manage Extensions…") { model.openBrowserPageFromMenu(.extensions) },
        ]].inKeyWindow(model)
    }

    /// View > Developer, Chromium with `devtools` (ABI 1.40): the page's
    /// DevTools, docked beside it (Arc's default) or in their own window.
    /// Dockable frontends (ABI 1.54) dock from their own ⋮ menu, as in Chrome.
    static func developer(_ model: BrowserViewModel) -> [[ShellMenuItem]] {
        var items = [
            ShellMenuItem("Developer Tools", "i", [.command, .option]) { model.toggleDevTools() },
            ShellMenuItem("Developer Tools", .function(12), [], alternate: true) { model.toggleDevTools() },
            // The frontend opens on its last panel: the ABI has no panel or inspect-mode choice.
            ShellMenuItem("Inspect Elements", "c", [.command, .option]) { model.showDevTools() },
            ShellMenuItem("JavaScript Console", "j", [.command, .option]) { model.showDevTools() },
        ]
        if !model.devToolsDockable {
            items += [
                ShellMenuItem("Open Developer Tools in a Window") { model.setDevToolsPlacement(.window) },
                ShellMenuItem("Dock Developer Tools") { model.setDevToolsPlacement(.docked) },
            ]
        }
        // DevTools belong to a sidebar tab: a private tab has none yet.
        return [items].inBrowserWindowOnly(model)
    }

    /// Tabs menu: Arc's Tab Switcher (forward/backward), recent tabs first.
    /// The app-wide key monitor handles the keys; the items show them.
    static func tabSwitcher(_ model: BrowserViewModel) -> [[ShellMenuItem]] {
        [[
            ShellMenuItem("Tab Switcher (Forward)", "\t", .control) { model.cycleRecentTabs(forward: true) },
            ShellMenuItem("Tab Switcher (Backward)", "\t", [.control, .shift]) { model.cycleRecentTabs(forward: false) },
        ]].inKeyWindow(model)
    }

    /// Tabs menu: Cmd+1…8 select that sidebar row (favorites, pinned, Today),
    /// Cmd+9 the last one (Arc / Chrome "Switch to Nth Tab").
    static func tabPositions(_ model: BrowserViewModel) -> [[ShellMenuItem]] {
        [(1 ... 9).map { number in
            ShellMenuItem(number == 9 ? "Last Tab" : "Tab \(number)", Character("\(number)")) {
                model.selectItem(atPosition: number)
            }
        }].inKeyWindow(model)
    }

    /// Spaces menu: Ctrl+1…9, next/previous, and space management.
    static func spaces(_ model: BrowserViewModel) -> [[ShellMenuItem]] {
        [
            [
                ShellMenuItem("Next Space", .rightArrow, [.command, .option]) { model.cycleSpace(forward: true) },
                ShellMenuItem("Previous Space", .leftArrow, [.command, .option]) { model.cycleSpace(forward: false) },
            ],
            // Arc's live Spaces menu lists the spaces by name, ⌃1…⌃9 on the first nine.
            (1 ... 9).map { number in
                ShellMenuItem("Space \(number)", Character("\(number)"), .control, liveTitle: {
                    let spaces = model.store.spacesInActiveProfile
                    return spaces.indices.contains(number - 1) ? spaces[number - 1].name : nil
                }) { model.selectSpace(atIndex: number - 1) }
            },
            [
                ShellMenuItem("New Space…") { model.beginSpaceCreation() },
                ShellMenuItem("Rename Space…") { model.beginRename(.space(model.store.activeSpaceID)) },
                ShellMenuItem("Edit Theme and Icon…") { model.spaceEditorID = model.store.activeSpaceID },
            ],
            SpaceAppearance.allCases.map { appearance in
                ShellMenuItem("Appearance: \(appearance.title)") { model.setSpaceAppearance(appearance) }
            },
            [
                ShellMenuItem("Move Space Left") { model.moveActiveSpace(by: -1) },
                ShellMenuItem("Move Space Right") { model.moveActiveSpace(by: 1) },
                ShellMenuItem("Archive Space") {
                    guard model.canArchiveSpace(model.store.activeSpaceID) else { return }
                    model.archiveSpace(model.store.activeSpaceID)
                },
                ShellMenuItem("Delete Space…") {
                    guard model.canDeleteSpaces else { return }
                    model.pendingDeletion = .space(model.store.activeSpaceID)
                },
            ],
        ].inBrowserWindowOnly(model)
    }

    /// Edit menu (Arc's place for them): Copy URL ⇧⌘C, as Markdown ⌥⇧⌘C and
    /// as Quote ⌃⇧⌘C, links cleaned of trackers, with Arc's toast. Each copies the page of
    /// the window that has the keyboard: a private window's, a Little Darni's (its toast
    /// in that window), else the browser window's (`BrowserViewModel.copyURL`).
    static func copyLink(_ model: BrowserViewModel) -> [[ShellMenuItem]] {
        [[
            ShellMenuItem("Copy URL", "c", [.command, .shift]) { model.copyURL() },
            ShellMenuItem("Copy URL as Markdown", "c", [.command, .shift, .option]) { model.copyURL(format: .markdown) },
            ShellMenuItem("Copy URL as Quote", "c", [.command, .shift, .control]) { model.copyURL(format: .quote) },
        ]].inKeyWindow(model)
    }

    /// Tabs menu additions: pin/favorite, item commands, folders, archive.
    static func sidebarItems(_ model: BrowserViewModel) -> [[ShellMenuItem]] {
        [
            [
                ShellMenuItem("Pin/Unpin Tab", "d") { model.togglePin() },
                ShellMenuItem("Add to Favorites") { model.addToFavorites() },
                ShellMenuItem("Rename Tab…") {
                    if let id = model.store.selectedTabID { model.beginRename(.tab(id)) }
                },
                ShellMenuItem("Duplicate Tab") { model.duplicateTab() },
                ShellMenuItem("Archive Tab") { model.archiveTab() },
                // Named for what it would do now; off when the tab is not a plain Today tab.
                ShellMenuItem("Keep from Auto-Archive", liveTitle: { model.keepFromAutoArchiveChoice()?.title ?? "Keep from Auto-Archive" },
                              isEnabled: { model.keepFromAutoArchiveChoice() != nil }) { model.toggleKeepFromAutoArchive() },
            ],
            [
                ShellMenuItem("Reset Tab to Original URL") { model.resetTabToSavedURL() },
                ShellMenuItem("Reset All Tabs in This Space") { model.resetPinnedTabs() },
                ShellMenuItem("Clear Unpinned Tabs", "k", [.command, .shift]) { model.clearTodayTabs() },
                // Max › Tidy Tabs: shown while it can run.
                ShellMenuItem("Tidy Tabs", liveTitle: { model.canTidyTabs() ? "Tidy Tabs" : nil }) { model.tidyTabs() },
            ],
            [
                ShellMenuItem("Flip Split Orientation") { model.flipSplitOrientation() },
                ShellMenuItem("Expand Current Split") { model.toggleExpandedSplitPane() },
            ],
            [
                ShellMenuItem("Expand Pinned Section") { model.setPinnedSectionCollapsed(false) },
                ShellMenuItem("Collapse Pinned Section") { model.setPinnedSectionCollapsed(true) },
            ],
            [
                ShellMenuItem("New Folder") { model.newFolder() },
                ShellMenuItem("Expand All Folders") { model.store.setAllFoldersExpanded(true) },
                ShellMenuItem("Collapse All Folders") { model.store.setAllFoldersExpanded(false) },
            ],
            [
                ShellMenuItem("New Boost") { model.newBoost() },
                ShellMenuItem("New Legacy Boost (Advanced)") { model.newLegacyBoost() },
                ShellMenuItem("Import Boosts…") { BoostFilePanels.importBoosts(model: model) },
            ],
        ].inBrowserWindowOnly(model)
    }

    /// View menu: Arc's View Library and its pages (`openLibrary`,
    /// `viewEaselsAndNotes`, `viewScreenshotsAndCaptures`, `openDownloads`,
    /// `viewArchive`, `viewBoosts`; SIDEBAR-SPEC §6).
    /// Window menu (P3.22). Arc binds no keys to these.
    static func littleArcs(_ model: BrowserViewModel) -> [[ShellMenuItem]] {
        [[
            ShellMenuItem("Show All Little Darnis") { model.showAllLittleArcs() },
            ShellMenuItem("Close All Little Darnis") { model.closeAllLittleArcs() },
        ]]
    }

    /// Window menu: Chrome's Task Manager (it binds no key on macOS).
    static func taskManager(_ model: BrowserViewModel) -> [[ShellMenuItem]] {
        [[ShellMenuItem("Task Manager") { model.showTaskManager() }]]
    }

    static func library(_ model: BrowserViewModel) -> [[ShellMenuItem]] {
        [
            [ShellMenuItem("View Library", "l", [.command, .shift]) { model.openLibrary(nil) }],
            LibrarySection.allCases.map { section in
                ShellMenuItem(section.menuTitle) { model.openLibrary(section) }
            },
        ].inBrowserWindowOnly(model)
    }
}

/// Renders menu groups as SwiftUI menu buttons (WebKit path).
struct ShellMenuButtons: View {
    let groups: [[ShellMenuItem]]
    /// Settings › Shortcuts.
    var overrides = ShortcutOverrides()

    var body: some View {
        ForEach(groups.indices, id: \.self) { index in
            if index > 0 { Divider() }
            ForEach(groups[index].filter { !$0.isAlternate && $0.shownTitle != nil }) { item in
                if let shortcut = item.keyboardShortcut(with: overrides) {
                    Button(item.shownTitle ?? item.title, action: item.action)
                        .keyboardShortcut(shortcut)
                        .disabled(!item.isEnabledNow)
                } else {
                    Button(item.shownTitle ?? item.title, action: item.action)
                        .disabled(!item.isEnabledNow)
                }
            }
        }
    }
}
