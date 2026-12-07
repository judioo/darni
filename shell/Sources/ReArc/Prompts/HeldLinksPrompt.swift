import SidebarModel
import SwiftUI

/// "Open N more links?": the flood guard's question when another app sends more than five
/// links in ten seconds (security, 2026-12-05; `ExternalLinkFlood`). A Darni card over the key
/// browser window, or over the Little Darni window in front (`LittleArcHeldLinksPrompt`), never
/// the system's alert (owner: everything looks Darni). Don't Open is
/// always shown, and is the answer Return and Enter give and the button drawn as the default:
/// opening a burst of links another app sent takes a click on Open. Esc and ⌘. are Don't Open.
/// The count follows the links that keep arriving while it is up. It is withdrawn as Don't
/// Open when the window that asked it closes, and when the window that draws it does
/// (`BrowserViewModel+QuestionWindow`).
struct HeldLinksPrompt: ViewModifier {
    let model: BrowserViewModel
    let window: SidebarWindowID?
    let isOwner: Bool

    func body(content: Content) -> some View {
        content.modifier(HeldLinksCard(model: model, isUp: isOwner && model.showsQuestion(.heldLinks, in: window),
                                       gone: { model.shownPageTakesKeyboardNobodyHas(in: window) }))
    }
}

/// The same card on a Little Darni window, when it is the window in front (`heldLinksAsked`):
/// links that open in Little Darni put their windows over the browser window, and a card on
/// the browser window under them was a question nobody saw (on screen, 2026-12-06). The
/// keyboard goes back to whoever had it in this window (`DarniConfirmKeyView`); when that was
/// nobody, the window's page takes it (`littleDarniPageTakesKeyboardNobodyHas`).
struct LittleArcHeldLinksPrompt: ViewModifier {
    let model: BrowserViewModel
    let windowID: LittleArcWindow.ID

    func body(content: Content) -> some View {
        content.modifier(HeldLinksCard(model: model, isUp: model.showsHeldLinks(inLittleArc: windowID),
                                       gone: { model.littleDarniPageTakesKeyboardNobodyHas(windowID) }))
    }
}

/// The card itself, the same in a browser window and in a Little Darni window.
private struct HeldLinksCard: ViewModifier {
    let model: BrowserViewModel
    let isUp: Bool
    /// The card has left the window, answered or withdrawn (`DarniConfirm.gone`).
    let gone: () -> Void

    func body(content: Content) -> some View {
        let held = isUp ? model.heldExternalLinks : nil
        content.darniQuestion(isUp: held != nil) {
            if let held {
                DarniConfirm(
                    symbol: "link",
                    title: held.title,
                    message: ExternalLinkFlood.Held.message,
                    action: ExternalLinkFlood.Held.openTitle,
                    cancel: { answer(open: false) },
                    confirm: { answer(open: true) },
                    gone: gone,
                    // Don't Open is the default answer: opening another app's burst takes a click.
                    cancelIsDefault: true,
                    cancelTitle: ExternalLinkFlood.Held.dontOpenTitle
                )
                // A new burst is a new card.
                .id(held.id)
            }
        }
    }

    private func answer(open: Bool) {
        model.answerHeldLinks(open: open)
        gone()
    }
}
