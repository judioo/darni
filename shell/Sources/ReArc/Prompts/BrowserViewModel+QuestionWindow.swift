import AppKit
import SidebarModel

/// A browser window's two questions (Move to Profile, a space's Change Profile) belong to
/// the window they were asked in.
///
/// One model serves every window, and the question is one value on it. It shows in the key
/// browser window, so while its own window is open it follows the key window and can be
/// answered there (security accepted this, 2026-12-04). It never outlives its window: on
/// screen that day (r3), ⇧⌘W under the card closed the window and the question went to the
/// other window, or with one window waited and showed on the next new window, where a
/// "Move to …?" nobody remembered asking could be answered from habit.
///
/// So the question is withdrawn, as Cancel, when the window that asked it closes, and when
/// the window that shows its card closes. A window that opens later can show it only while
/// the window that asked is still open.
extension BrowserViewModel {
    /// One of the two questions is waiting for its answer.
    var browserQuestionIsPending: Bool { pendingProfileMove != nil || pendingSpaceProfileChange != nil }

    /// Move to Profile was asked just now, of the browser window that has the keyboard.
    func profileMoveAsked() {
        profileMoveWindow = store.keyWindowID
        expectBrowserQuestion()
    }

    /// Move to Profile was answered or withdrawn.
    func profileMoveAnswered() {
        profileMoveWindow = nil
        DarniQuestions.shared.reviewHolds()
    }

    /// A space's Change Profile was asked, answered or withdrawn (`pendingSpaceProfileChange`).
    func spaceProfileChangeAsked(was old: SpaceProfileChange?) {
        guard pendingSpaceProfileChange != old else { return }
        if pendingSpaceProfileChange == nil {
            spaceProfileChangeWindow = nil
            DarniQuestions.shared.reviewHolds()
        } else {
            spaceProfileChangeWindow = store.keyWindowID
            expectBrowserQuestion()
        }
    }

    /// The key browser window is held for the card of a question that waits
    /// (`DarniQuestions.expect`): asked a moment ago, or this window has just become the
    /// key one and the card is on its way to it. No key reaches the window's page before
    /// the card has the keyboard: not the repeats of a Return held on the menu row that
    /// asked, and not a key pressed as the window comes forward.
    func expectBrowserQuestion() {
        guard browserQuestionIsPending, let key = store.keyWindowID,
              let host = browserWindowRefs.first(where: { $0.id == key })?.window else { return }
        DarniQuestions.shared.expect(in: host) { [weak self] in
            guard let self else { return false }
            return self.browserQuestionIsPending && self.store.keyWindowID == key
        }
    }

    /// A browser window became the key one (`windowBecameKey`): a question shows there
    /// now. One asked while no window was on record as the key one is this window's from here.
    func questionWindowBecameKey(_ window: SidebarWindowID) {
        if pendingProfileMove != nil, profileMoveWindow == nil { profileMoveWindow = window }
        if pendingSpaceProfileChange != nil, spaceProfileChangeWindow == nil { spaceProfileChangeWindow = window }
        // The window the question was in before holds nothing for it now.
        DarniQuestions.shared.reviewHolds()
        expectBrowserQuestion()
    }

    /// `window` is closing (`forgetBrowserWindow`, before the store forgets it): a question
    /// it asked is withdrawn, and so is one whose card it shows. With no window on record
    /// as the key one every window shows the card, so any window that closes withdraws it.
    func withdrawQuestions(closing window: SidebarWindowID) {
        let shows = store.keyWindowID == nil || store.keyWindowID == window
        if askedProfileMove != nil, shows || profileMoveWindow == window { pendingProfileMove = nil }
        if pendingSpaceProfileChange != nil, shows || spaceProfileChangeWindow == window { pendingSpaceProfileChange = nil }
    }

    /// Whether browser window `window` may draw a question asked in `askedIn` (when it is
    /// the key one). A question of a window does, wherever the key window is. A question of
    /// no window only in a window that was already open: a window opening now draws it no
    /// sooner than it is on record (`noteBrowserWindow`), which withdraws it first. Without
    /// this the new window's first drawing could show the card for a moment.
    func showsQuestion(askedIn: SidebarWindowID?, in window: SidebarWindowID?) -> Bool {
        guard askedIn == nil, let window else { return true }
        return browserWindowRefs.contains { $0.id == window && $0.window != nil }
    }

    /// A question of Darni's dims the window a sidebar is in: its rows show no tooltip and
    /// no hover card. Read in a view's body, it is observed (`DarniQuestions`).
    func questionCovers(sidebar: SidebarWindowID?) -> Bool {
        DarniQuestions.shared.isUp(in: hostWindow(ofSidebar: sidebar))
    }

    /// A new browser window is here (`noteBrowserWindow`). A question that is no window's
    /// (asked with no browser window on record as the key one, and none has become key
    /// since) is not one for a window that opens later: it is withdrawn.
    func withdrawQuestionsOfNoWindow() {
        if askedProfileMove != nil, profileMoveWindow == nil { pendingProfileMove = nil }
        if pendingSpaceProfileChange != nil, spaceProfileChangeWindow == nil { pendingSpaceProfileChange = nil }
    }
}
