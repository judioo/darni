import AppKit

/// A held key's repeats reach Darni's windows only when its press did.
///
/// A menu reads its own keys in a loop of its own: AppKit's for a stock menu (a row's
/// context menu, the menu bar), `DarniMenuPresenter.track` for a Darni menu. The Return
/// that chooses a row goes down inside that loop, and nothing else sees it. When the key
/// is held, its repeats go on coming after the menu has closed, and AppKit sends them to
/// the key window as usual. On screen, 2026-12-04 (r4), Return held on Move to Profile ›
/// Beta › Beta One sent up to three Enter repeats to the page under the question, before
/// the row's action had run and the question could hold its window: a form there could be
/// sent by a Return meant for the menu.
///
/// So the shell's key monitor (`BrowserViewModel.shellMonitorEvent`), which sees every key
/// that is sent to a window, notes each press (`pressed`), and a menu that opens forgets
/// it. A repeat of any other key than the last press it saw is a press it never saw: it
/// goes nowhere. A new press goes through as always, and so do the repeats of a key that
/// went down in a window. Nothing that waits for a menu's action, or for a question's
/// card, has to be in place first. Used on the main thread only, as `DarniQuestions` is.
final class KeyRepeatGate {
    static let shared = KeyRepeatGate()

    /// The last key that went down in a window of Darni's, while no menu has opened since.
    private(set) var pressed: UInt16?
    private var observer: NSObjectProtocol?

    /// Listens from now for every stock menu: a context menu, a pop-up's, the menu bar's.
    /// Called when the shell's key monitor is installed (`installTabSwitcherMonitor`), so the
    /// gate hears menus from the moment it is asked about keys. A second call does nothing.
    func start() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil,
                                                          queue: nil) { [weak self] _ in self?.menuOpened() }
    }

    /// A menu opens: the keys are its own until it closes, and whatever goes down there
    /// is not a press of the window's.
    func menuOpened() { pressed = nil }

    /// Whether `event` goes on to the window. A key's press is noted; a repeat goes on
    /// only if its press was the last one noted.
    func passes(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown else { return true }
        guard event.isARepeat else {
            pressed = event.keyCode
            return true
        }
        return pressed == event.keyCode
    }

    /// Its menu observer is installed: `start` has run.
    var isListening: Bool { observer != nil }

    /// For a test: no press noted, as at launch. It keeps listening once started.
    func reset() { pressed = nil }

    /// For a test: as before `start`, so a test can see what starts it.
    func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
    }
}
