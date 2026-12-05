import SidebarModel
import SwiftUI

/// "Open N more links?": the flood guard's question when another app sends more than five
/// links in ten seconds (security, 2026-12-05; `ExternalLinkFlood`). A Darni card over the key
/// browser window (owner: everything looks Darni), never the system's alert. Don't Open is
/// always shown, and is the answer Return and Enter give and the button drawn as the default:
/// opening a burst of links another app sent takes a click on Open. Esc and ⌘. are Don't Open.
/// The count follows the links that keep arriving while it is up. It is withdrawn as Don't
/// Open when the window that asked it closes (`BrowserViewModel+QuestionWindow`).
struct HeldLinksPrompt: ViewModifier {
    let model: BrowserViewModel
    let window: SidebarWindowID?
    let isOwner: Bool

    func body(content: Content) -> some View {
        let held = isOwner && model.showsQuestion(.heldLinks, in: window) ? model.heldExternalLinks : nil
        content.darniQuestion(isUp: held != nil) {
            if let held {
                DarniConfirm(
                    symbol: "link",
                    title: held.title,
                    message: ExternalLinkFlood.Held.message,
                    action: ExternalLinkFlood.Held.openTitle,
                    cancel: { answer(open: false) },
                    confirm: { answer(open: true) },
                    gone: { model.shownPageTakesKeyboardNobodyHas(in: window) },
                    // Not destructive: this only makes Don't Open the default answer, as for a deletion.
                    isDestructive: true,
                    cancelTitle: ExternalLinkFlood.Held.dontOpenTitle
                )
                // A new burst is a new card.
                .id(held.id)
            }
        }
    }

    private func answer(open: Bool) {
        model.answerHeldLinks(open: open)
        model.shownPageTakesKeyboardNobodyHas(in: window)
    }
}
