import AppKit
import SidebarModel
import SwiftUI

/// The one question asked before a page changes session, on the window it is
/// asked of: Move to Profile for tabs, Change Profile for a space and its tabs
/// (here and in the space editor), and Little Darni's Open in for a space of
/// another profile or container. Cancel and one action, with the three texts
/// from the model. `isPresented` is read from the model each time it is asked,
/// so an answer given elsewhere takes the question down.
///
/// It is a Darni prompt, not the system's alert sheet (owner, 2026-11-20:
/// everything looks Darni): the window dims and takes no click, and the card
/// sits near its top in the space's theme, as a page's sheets do (`PageSheet`).
/// What the alert did stays: Return is the action, Esc and ⌘. are Cancel, and
/// nothing moves until one of them is given. A page never changes session
/// without this answer (security's rule).
struct SessionCrossingPrompt: ViewModifier {
    let text: (title: String, message: String, action: String)?
    let isPresented: () -> Bool
    let cancel: () -> Void
    let confirm: () -> Void
    /// The card has left the window, answered or withdrawn (`DarniConfirm.gone`).
    var gone: () -> Void = {}

    /// A page moving from one session to another.
    static let symbol = "arrow.left.arrow.right"

    func body(content: Content) -> some View {
        let text = isPresented() ? text : nil
        content
            .overlay {
                if let text {
                    DarniConfirm(symbol: Self.symbol, title: text.title, message: text.message, action: text.action, cancel: cancel, confirm: confirm, gone: gone)
                        .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.14), value: text != nil)
    }
}

/// A browser window's two questions of this kind, asked by the key window alone (one
/// model serves every window): Move to Profile's one confirmation, for one row or a
/// whole selection (`BrowserViewModel.requestProfileMove`), and a space's Change Profile.
/// Once answered, the page the window shows takes a keyboard nobody has; so it does when
/// the question went without an answer (the tabs it was about were closed). A question
/// is shown only while it belongs to an open window (`showsQuestion`).
struct BrowserSessionCrossingPrompts: ViewModifier {
    let model: BrowserViewModel
    let window: SidebarWindowID?
    let isOwner: Bool

    func body(content: Content) -> some View {
        content
            .modifier(SessionCrossingPrompt(
                text: model.pendingProfileMove.map(model.profileMoveMessage),
                isPresented: { model.pendingProfileMove != nil && isOwner && model.showsQuestion(askedIn: model.profileMoveWindow, in: window) },
                cancel: { answered { model.pendingProfileMove = nil } },
                confirm: { answered { model.confirmProfileMove() } },
                gone: { model.shownPageTakesKeyboardNobodyHas(in: window) }
            ))
            .modifier(SessionCrossingPrompt(
                text: model.pendingSpaceProfileChange.map(model.spaceProfileChangeMessage),
                isPresented: { model.pendingSpaceProfileChange != nil && isOwner
                    && model.showsQuestion(askedIn: model.spaceProfileChangeWindow, in: window) },
                cancel: { answered { model.pendingSpaceProfileChange = nil } },
                confirm: { answered { model.confirmSpaceProfileChange() } },
                gone: { model.shownPageTakesKeyboardNobodyHas(in: window) }
            ))
    }

    private func answered(_ answer: () -> Void) {
        answer()
        model.shownPageTakesKeyboardNobodyHas(in: window)
    }
}
