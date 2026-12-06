import AppKit
import SidebarModel

/// A browser window's questions belong to the window they were asked in: Move to Profile,
/// a space's Change Profile, "Delete tab group?" (with its "Close/Remove tabs and
/// delete group?" forms), and "Open N more links?" (withdrawn as Don't Open).
///
/// One model serves every window, and each question is one value on it. It shows in the
/// key browser window, so while its own window is open it follows the key window and can be
/// answered there (security accepted this, 2026-12-04). It never outlives its window: on
/// screen that day (r3), ⇧⌘W under the card closed the window and the question went to the
/// other window, or with one window waited and showed on the next new window, where a
/// "Move to …?" nobody remembered asking could be answered from habit.
///
/// So a question is withdrawn, as Cancel, when the window that asked it closes, and when
/// the window that shows its card closes. A window that opens later can show it only while
/// the window that asked is still open.
///
/// "Open N more links?" is the one question another app asks. Its rules above are the
/// same, and it is also put where the person will see it ("A question another app asked",
/// below): a Little Darni window in front draws its card, and a browser window that
/// draws it behind another window comes forward.
///
/// Every rule below loops over `BrowserQuestion.allCases`: a question added to the enum
/// must say how it is pending, asked and withdrawn, or the switches do not compile. The
/// third question, "Delete tab group?", came from another branch and was missed by rules
/// written one line per question (consistency, REVIEW-22723b17a-46c821e9e.md).
enum BrowserQuestion: CaseIterable {
    case profileMove
    case spaceProfileChange
    case tabGroupDeletion
    /// "Open N more links?", the flood guard on links from other apps (`BrowserViewModel+IncomingLinks`).
    case heldLinks

    /// It waits for its answer and its card shows: what it names is still there.
    func isPending(in model: BrowserViewModel) -> Bool {
        switch self {
        case .profileMove: model.pendingProfileMove != nil
        case .spaceProfileChange: model.pendingSpaceProfileChange != nil
        case .tabGroupDeletion: model.shownTabGroupDeletionQuestion != nil
        case .heldLinks: model.heldExternalLinks != nil
        }
    }

    /// It is stored, even when what it names has gone meanwhile: a window that closes
    /// withdraws it all the same.
    func isAsked(in model: BrowserViewModel) -> Bool {
        switch self {
        case .profileMove: model.askedProfileMove != nil
        case .spaceProfileChange: model.pendingSpaceProfileChange != nil
        case .tabGroupDeletion: model.pendingTabGroupDeletion != nil
        case .heldLinks: model.heldExternalLinks != nil
        }
    }

    /// Withdrawn, as Cancel: nothing moves, nothing is deleted.
    func withdraw(in model: BrowserViewModel) {
        switch self {
        case .profileMove: model.pendingProfileMove = nil
        case .spaceProfileChange: model.pendingSpaceProfileChange = nil
        case .tabGroupDeletion: model.answerPendingTabGroupDeletion(delete: false)
        case .heldLinks: model.answerHeldLinks(open: false)
        }
    }

    /// A browser window draws its card. Not "Open N more links?" while a Little Darni
    /// window draws it (`heldLinksLittleArcID`).
    func showsInBrowserWindow(in model: BrowserViewModel) -> Bool {
        switch self {
        case .profileMove, .spaceProfileChange, .tabGroupDeletion: true
        case .heldLinks: model.heldLinksLittleArcID == nil
        }
    }

    /// Asked just now. The person asked the others in the window they were in; another
    /// app asked "Open N more links?", so it finds the window the person is looking at.
    func wasAsked(in model: BrowserViewModel) {
        switch self {
        case .profileMove, .spaceProfileChange, .tabGroupDeletion: break
        case .heldLinks: model.heldLinksAsked()
        }
    }

    /// No Little Darni window draws it from here: it was answered or withdrawn, or a
    /// browser window took the keyboard and draws it.
    func leaveLittleDarni(in model: BrowserViewModel) {
        switch self {
        case .profileMove, .spaceProfileChange, .tabGroupDeletion: break
        case .heldLinks: model.heldLinksLittleArcID = nil
        }
    }
}

extension BrowserViewModel {
    /// One of the questions is waiting for its answer.
    var browserQuestionIsPending: Bool { BrowserQuestion.allCases.contains { $0.isPending(in: self) } }

    /// One of the questions waits for its answer on a card a browser window draws.
    var browserWindowQuestionIsDue: Bool {
        BrowserQuestion.allCases.contains { $0.isPending(in: self) && $0.showsInBrowserWindow(in: self) }
    }

    /// `question` was asked just now, of the browser window that has the keyboard.
    func questionAsked(_ question: BrowserQuestion) {
        questionWindows[question] = store.keyWindowID
        question.wasAsked(in: self)
        expectBrowserQuestion()
    }

    /// `question` was answered or withdrawn.
    func questionGone(_ question: BrowserQuestion) {
        questionWindows[question] = nil
        question.leaveLittleDarni(in: self)
        DarniQuestions.shared.reviewHolds()
    }

    /// A space's Change Profile was asked, answered or withdrawn (`pendingSpaceProfileChange`).
    func spaceProfileChangeAsked(was old: SpaceProfileChange?) {
        guard pendingSpaceProfileChange != old else { return }
        if pendingSpaceProfileChange == nil { questionGone(.spaceProfileChange) } else { questionAsked(.spaceProfileChange) }
    }

    /// The key browser window is held for the card of a question that waits
    /// (`DarniQuestions.expect`): asked a moment ago, or this window has just become the
    /// key one and the card is on its way to it. No key reaches the window's page before
    /// the card has the keyboard: not the repeats of a Return held on the menu row that
    /// asked, and not a key pressed as the window comes forward.
    func expectBrowserQuestion() {
        guard browserWindowQuestionIsDue, let key = store.keyWindowID, let host = openBrowserWindow(key) else { return }
        DarniQuestions.shared.expect(in: host) { [weak self] in
            guard let self else { return false }
            return self.browserWindowQuestionIsDue && self.store.keyWindowID == key
        }
    }

    /// A browser window became the key one (`windowBecameKey`): a question shows there
    /// now. One asked while no window was on record as the key one is this window's from here.
    func questionWindowBecameKey(_ window: SidebarWindowID) {
        for question in BrowserQuestion.allCases where question.isPending(in: self) {
            if questionWindows[question] == nil { questionWindows[question] = window }
            // The keyboard is in a browser window: its card is drawn here, not in a Little Darni window.
            question.leaveLittleDarni(in: self)
        }
        // The window the question was in before holds nothing for it now.
        DarniQuestions.shared.reviewHolds()
        expectBrowserQuestion()
    }

    /// `window` is closing (`forgetBrowserWindow`, before the store forgets it): a question
    /// it asked is withdrawn, and so is one whose card it shows. With no window on record
    /// as the key one every window shows the card, so any window that closes withdraws it.
    func withdrawQuestions(closing window: SidebarWindowID) {
        let shows = store.keyWindowID == nil || store.keyWindowID == window
        for question in BrowserQuestion.allCases where question.isAsked(in: self) && (shows || questionWindows[question] == window) {
            question.withdraw(in: self)
        }
    }

    /// Whether browser window `window` may draw `question` (when it is the key one): it
    /// waits, and was asked in a window that is still open or in one that was already open.
    func showsQuestion(_ question: BrowserQuestion, in window: SidebarWindowID?) -> Bool {
        question.isPending(in: self) && question.showsInBrowserWindow(in: self)
            && showsQuestion(askedIn: questionWindows[question], in: window)
    }

    /// Whether browser window `window` may draw a question asked in `askedIn` (when it is
    /// the key one). A question of a window does, wherever the key window is. A question of
    /// no window only in a window that was already open: a window opening now draws it no
    /// sooner than it is on record (`noteBrowserWindow`), which withdraws it first. Without
    /// this the new window's first drawing could show the card for a moment.
    func showsQuestion(askedIn: SidebarWindowID?, in window: SidebarWindowID?) -> Bool {
        guard askedIn == nil, let window else { return true }
        return openBrowserWindow(window) != nil
    }

    /// A question of Darni's dims the window a sidebar is in: its rows and tiles show no
    /// tooltip (`coversHelpUnderQuestion`, `darniHelp`). Read in a view's body, it is
    /// observed (`DarniQuestions`). The hover card asks the same rule from a row's cell
    /// (`SidebarHoverPreview.questionCovers`).
    func questionCovers(sidebar: SidebarWindowID?) -> Bool {
        DarniQuestions.shared.isUp(in: hostWindow(ofSidebar: sidebar))
    }

    /// A new browser window is here (`noteBrowserWindow`). A question that is no window's
    /// (asked with no browser window on record as the key one, and none has become key
    /// since) is not one for a window that opens later: it is withdrawn.
    ///
    /// Links held from a burst asked of no window (only Little Darni was open) are dropped so,
    /// and the new window says how many in a Darni toast, with the count only: nothing another app
    /// sent goes without a word (security, MERGE-5f7a44b76..6c061d7f5).
    func withdrawQuestionsOfNoWindow() {
        let notOpened = questionWindows[.heldLinks] == nil ? heldExternalLinks?.notOpened ?? 0 : 0
        for question in BrowserQuestion.allCases where question.isAsked(in: self) && questionWindows[question] == nil {
            question.withdraw(in: self)
        }
        if notOpened > 0 { showToast(ExternalLinkFlood.Held.notOpenedNotice(notOpened), systemImage: "link") }
    }
}

// MARK: - A question another app asked

/// "Open N more links?" is asked by another app's burst of links, not by the person in a
/// window, so its card goes where the person is looking. On screen, 2026-12-06 (shipped
/// 2326): seven links with Little Darni as their destination opened five Little Darni
/// windows over the browser window, and the card showed on the browser window under them.
///
/// - A Little Darni window in front when it is asked draws the card (`heldLinksLittleArcID`,
///   `LittleArcHeldLinksPrompt`): the same `DarniConfirm`, with Don't Open the default.
/// - Otherwise a browser window draws it by the rules above. When that window is not the
///   one in front (Settings or a private window is, or it is minimised) it comes forward,
///   once, as the question is asked.
/// - The card follows the keyboard: a Little Darni window that takes it draws the card, and
///   so does a browser window that takes it back. It stays where it is while another kind
///   of window or another app has the keyboard.
/// - It is withdrawn as Don't Open when the Little Darni window that draws it closes, as
///   when a browser window that draws it does.
///
/// The window that asked is still the key browser window (`questionWindows`), so every rule
/// above holds wherever the card is drawn: the question goes when that window closes, and
/// one asked of no browser window is withdrawn, with its count, when one opens.
extension BrowserViewModel {
    /// "Open N more links?" was asked just now. The window in front is the presenter's to
    /// say (AppKit's order, which does not wait for the app to be active). Without one
    /// (SwiftUI's scenes) it is the Little Darni window on record as having the keyboard,
    /// and one that reports it later takes the card then (`heldLinksFollow`).
    func heldLinksAsked() {
        switch windowPresenter?.frontWindow() {
        case .littleArc(let id):
            showHeldLinks(inLittleArc: id)
        case .browser(let id) where id == store.keyWindowID:
            break
        case .browser, .other:
            // The browser window that draws the card is behind another window, or minimised.
            if let key = store.keyWindowID { windowPresenter?.focusBrowserWindow(key) }
        case nil:
            if let keyLittleArcID { showHeldLinks(inLittleArc: keyLittleArcID) }
        }
    }

    /// Little Darni window `id` took the keyboard (`keyLittleArcID`) while the question
    /// waits: it draws the card from here.
    func heldLinksFollow(littleArc id: LittleArcWindow.ID) {
        guard heldExternalLinks != nil else { return }
        showHeldLinks(inLittleArc: id)
    }

    /// Whether Little Darni window `id` draws "Open N more links?".
    func showsHeldLinks(inLittleArc id: LittleArcWindow.ID) -> Bool {
        heldExternalLinks != nil && heldLinksLittleArcID == id
    }

    /// Little Darni window `id` is closing: the question goes with the window that draws
    /// its card, as Don't Open.
    func withdrawQuestions(closingLittleArc id: LittleArcWindow.ID) {
        guard showsHeldLinks(inLittleArc: id) else { return }
        BrowserQuestion.heldLinks.withdraw(in: self)
    }

    /// The card is Little Darni window `id`'s from here. The window is held for it in this
    /// call, as a browser window is (`expectBrowserQuestion`), and a browser window held
    /// for the card is let go.
    private func showHeldLinks(inLittleArc id: LittleArcWindow.ID) {
        guard store.littleArcWindow(withID: id) != nil, heldLinksLittleArcID != id else { return }
        heldLinksLittleArcID = id
        DarniQuestions.shared.reviewHolds()
        guard let host = windowPresenter?.window(forLittleArc: id) else { return }
        DarniQuestions.shared.expect(in: host) { [weak self] in self?.showsHeldLinks(inLittleArc: id) ?? false }
    }
}
