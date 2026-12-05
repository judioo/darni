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
}

extension BrowserViewModel {
    /// One of the questions is waiting for its answer.
    var browserQuestionIsPending: Bool { BrowserQuestion.allCases.contains { $0.isPending(in: self) } }

    /// `question` was asked just now, of the browser window that has the keyboard.
    func questionAsked(_ question: BrowserQuestion) {
        questionWindows[question] = store.keyWindowID
        expectBrowserQuestion()
    }

    /// `question` was answered or withdrawn.
    func questionGone(_ question: BrowserQuestion) {
        questionWindows[question] = nil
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
        guard browserQuestionIsPending, let key = store.keyWindowID, let host = openBrowserWindow(key) else { return }
        DarniQuestions.shared.expect(in: host) { [weak self] in
            guard let self else { return false }
            return self.browserQuestionIsPending && self.store.keyWindowID == key
        }
    }

    /// A browser window became the key one (`windowBecameKey`): a question shows there
    /// now. One asked while no window was on record as the key one is this window's from here.
    func questionWindowBecameKey(_ window: SidebarWindowID) {
        for question in BrowserQuestion.allCases where question.isPending(in: self) && questionWindows[question] == nil {
            questionWindows[question] = window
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
        question.isPending(in: self) && showsQuestion(askedIn: questionWindows[question], in: window)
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
