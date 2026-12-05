import SidebarModel
import SwiftUI

/// "Delete tab group?", and the same question before a group loses its last
/// tabs ("Close tabs and delete group?", "Remove tabs and delete group?"), on
/// the browser window it is asked of. Chrome's wording and its "Don't ask
/// again" tick, in a Darni prompt (`DarniConfirm`) where the system's alert
/// was (owner: everything looks Darni; seen on screen 2026-12-04, the splits
/// in tab groups list, item 7).
///
/// What the alert did stays: Cancel is the default, so Return never deletes,
/// Esc and ⌘. cancel, and nothing closes or moves until Delete Group is
/// clicked. One model serves every window, so the key window alone asks. The
/// question goes down by itself when its group has gone
/// (`shownTabGroupDeletionQuestion`), and is withdrawn as Cancel when the window
/// that asked it closes (`BrowserViewModel+QuestionWindow`).
struct TabGroupDeletionPrompt: ViewModifier {
    let model: BrowserViewModel
    let window: SidebarWindowID?
    let isOwner: Bool

    func body(content: Content) -> some View {
        // Shown only while it belongs to an open window (`showsQuestion`), as the other two.
        let question = isOwner && model.showsQuestion(.tabGroupDeletion, in: window) ? model.shownTabGroupDeletionQuestion : nil
        content.darniQuestion(isUp: question != nil) {
            if let question {
                TabGroupDeletionCard(model: model, window: window, question: question)
                    // A new question is a new card: its tick starts off.
                    .id(question.group.id)
            }
        }
    }
}

private struct TabGroupDeletionCard: View {
    let model: BrowserViewModel
    let window: SidebarWindowID?
    let question: TabGroupDeletionQuestion
    @State private var dontAskAgain = false

    var body: some View {
        DarniConfirm(
            symbol: TabGroupMetrics.symbol,
            title: question.title,
            message: question.message(syncOn: model.isSyncEnabled),
            action: TabGroupDeleteConfirmation.confirmTitle,
            cancel: { answer(delete: false) },
            confirm: { answer(delete: true) },
            gone: { model.shownPageTakesKeyboardNobodyHas(in: window) },
            tick: (TabGroupDeleteConfirmation.dontAskTitle, $dontAskAgain),
            // Return never deletes: Delete Group takes a click.
            cancelIsDefault: true
        )
    }

    private func answer(delete: Bool) {
        model.answerPendingTabGroupDeletion(delete: delete, dontAskAgain: dontAskAgain)
        model.shownPageTakesKeyboardNobodyHas(in: window)
    }
}

/// A browser window's questions of Darni's own, as one link of the window's chain of
/// modifiers: the questions before a page changes session (`BrowserSessionCrossingPrompts`),
/// "Delete tab group?" and "Open N more links?" (`HeldLinksPrompt`). (One link more on `BrowserView`'s chain was more than the
/// compiler type-checks in reasonable time.)
struct BrowserWindowQuestions: ViewModifier {
    let model: BrowserViewModel
    let window: SidebarWindowID?
    let isOwner: Bool

    func body(content: Content) -> some View {
        content
            .modifier(BrowserSessionCrossingPrompts(model: model, window: window, isOwner: isOwner))
            .modifier(TabGroupDeletionPrompt(model: model, window: window, isOwner: isOwner))
            .modifier(HeldLinksPrompt(model: model, window: window, isOwner: isOwner))
    }
}
