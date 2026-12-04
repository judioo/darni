import AppKit
import SwiftUI

/// A question of Darni's own over a whole window, in the place of the system's alert
/// (docs/design/CHROME-LOOK-AUDIT.md, "Two components to build first"): a title, what it
/// means, Cancel and one action. The look is `PageSheet`'s: the window dims and takes no
/// click, and the card sits near its top in the space's theme. While it shows it has the
/// keyboard (`DarniConfirmKeyView`), and whoever had it gets it back with the answer.
/// A view shows it in an overlay of the whole window, inside the window's `\.themeChrome`.
/// `symbol` is the question's own glyph beside the title (a page changing session:
/// `SessionCrossingPrompt`), so the next question of this kind brings its own.
struct DarniConfirm: View {
    let symbol: String
    let title: String
    let message: String
    let action: String
    let cancel: () -> Void
    let confirm: () -> Void
    @Environment(\.themeChrome) private var chrome
    @State private var keyboard = DarniConfirmKeyboard()

    /// The card's width in a window this wide: 400, less in a narrow window (Little Darni, a sheet).
    static func width(in available: CGFloat) -> CGFloat { max(240, min(400, available - 32)) }

    var body: some View {
        GeometryReader { geometry in
            PageSheet(width: Self.width(in: geometry.size.width)) {
                HStack(spacing: 10) {
                    PromptGlyph(systemName: symbol)
                    Text(title)
                        .font(.headline)
                        .lineLimit(2)
                        .accessibilityAddTraits(.isHeader)
                }
                Text(message)
                    .font(.system(size: 13))
                    .foregroundStyle(chrome.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 8) {
                    Spacer()
                    Button("Cancel") { answer(cancel) }
                        .buttonStyle(PromptButtonStyle(large: true))
                    Button(action) { answer(confirm) }
                        .buttonStyle(PromptButtonStyle(prominent: true, large: true))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .ignoresSafeArea()
        .background(DarniConfirmKeys(keyboard: keyboard, cancel: { answer(cancel) }, confirm: { answer(confirm) }))
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityLabel(title)
    }

    /// The keyboard goes back first, so whoever is asked next finds it where it was.
    private func answer(_ answer: () -> Void) {
        keyboard.view?.giveKeyboardBack()
        answer()
    }
}

/// The question's key view, for the buttons' own clicks to reach.
final class DarniConfirmKeyboard {
    weak var view: DarniConfirmKeyView?
}

/// The keyboard while a question of Darni's is up, as an alert has it: Return and Enter
/// give the action, Esc and ⌘. cancel, and no other key reaches the page or the sidebar
/// under the dimming. A held key's repeats answer nothing: the Return that chose a menu
/// row must not also answer the question that row asked.
///
/// It takes the keyboard when it is in a window and notes who had it. That one gets it
/// back with the answer, or when the question goes for another reason, if it is still
/// in the window; else the window itself has it.
final class DarniConfirmKeyView: NSView {
    var onConfirm: () -> Void = {}
    var onCancel: () -> Void = {}
    private weak var host: NSWindow?
    private weak var previousOwner: NSResponder?

    var holdsKeyboard: Bool { window.map { $0.firstResponder === self } ?? false }

    override var acceptsFirstResponder: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        // Not inside the update that put the question up.
        DispatchQueue.main.async { [weak self] in self?.takeKeyboard() }
    }

    func takeKeyboard() {
        guard let window, window.firstResponder !== self else { return }
        let owner = window.firstResponder
        guard window.makeFirstResponder(self) else { return }
        host = window
        previousOwner = owner === window ? nil : owner
    }

    func giveKeyboardBack() {
        guard let host, host.firstResponder === self else { return }
        let back = (previousOwner as? NSView).flatMap { $0.window === host && !$0.isHiddenOrHasHiddenAncestor ? $0 : nil }
        previousOwner = nil
        if back.map({ host.makeFirstResponder($0) }) != true { host.makeFirstResponder(nil) }
    }

    override func keyDown(with event: NSEvent) {
        // Under the dimming nothing else takes a key: one with a modifier held, a held key's
        // repeats and every other key end here.
        guard event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty, !event.isARepeat else { return }
        switch event.keyCode {
        case 36, 76: onConfirm()
        case 53: onCancel()
        default: break
        }
    }

    /// ⌘. and whatever else AppKit turns into Cancel.
    override func cancelOperation(_ sender: Any?) { onCancel() }

    /// ⌘. arrives as a key equivalent.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard holdsKeyboard, event.type == .keyDown, event.keyCode == 47,
              event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command else {
            return super.performKeyEquivalent(with: event)
        }
        if !event.isARepeat { onCancel() }
        return true
    }
}

/// Puts the question's key view in its window. It draws nothing and takes no click.
struct DarniConfirmKeys: NSViewRepresentable {
    let keyboard: DarniConfirmKeyboard
    let cancel: () -> Void
    let confirm: () -> Void

    func makeNSView(context: Context) -> DarniConfirmKeyView {
        let view = DarniConfirmKeyView()
        keyboard.view = view
        return view
    }

    func updateNSView(_ view: DarniConfirmKeyView, context: Context) {
        view.onCancel = cancel
        view.onConfirm = confirm
    }

    /// The question went without an answer here (given in another window): the keyboard goes back all the same.
    static func dismantleNSView(_ view: DarniConfirmKeyView, coordinator: ()) {
        view.giveKeyboardBack()
    }
}
