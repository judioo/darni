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
///
/// While it is up, the commands of its window are off, as under a sheet (`DarniQuestions`,
/// `ShellMenuItem.inKeyWindow`), and nothing takes the keyboard from it. `gone` is called
/// when the card has left its window, answered or not, once the keyboard is back with
/// whoever had it.
struct DarniConfirm: View {
    let symbol: String
    let title: String
    let message: String
    let action: String
    let cancel: () -> Void
    let confirm: () -> Void
    var gone: () -> Void = {}
    /// A tick under the message, for a question that has one ("Don't ask again").
    var tick: (title: String, isOn: Binding<Bool>)? = nil
    /// The action destroys something (Delete Group). Cancel is then the answer Return
    /// and Enter give and the button drawn as the default, as in the alert this stands
    /// for: the action takes a click on its own button.
    var isDestructive = false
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
                if let tick {
                    Toggle(tick.title, isOn: tick.isOn)
                        .toggleStyle(PromptCheckboxStyle())
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack(spacing: 8) {
                    Spacer()
                    Button("Cancel") { answer(cancel) }
                        .buttonStyle(PromptButtonStyle(prominent: isDestructive, large: true))
                    Button(action) { answer(confirm) }
                        .buttonStyle(PromptButtonStyle(prominent: !isDestructive, large: true))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .ignoresSafeArea()
        .background(DarniConfirmKeys(keyboard: keyboard, cancel: { answer(cancel) }, confirm: { answer(isDestructive ? cancel : confirm) }, gone: gone))
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityLabel(title)
    }

    /// The keyboard goes back first, so whoever is asked next finds it where it was, and
    /// the window has its commands again at once, not when the card has faded.
    private func answer(_ answer: () -> Void) {
        keyboard.view?.answered()
        answer()
    }
}

/// The windows a question of Darni's is up in. A sheet stopped its window's commands by
/// being a sheet; the card is a view, so what must stand still under it asks here: the
/// menus (`ShellMenuItem.inKeyWindow`, `inBrowserWindowOnly`) and the shell's own key
/// handling (`BrowserViewModel.questionTakesKey`). A question's key view is counted from
/// the moment it is in a window until it is answered or leaves.
///
/// The question also keeps the keyboard while it is counted (`keepKeyboard`): whatever
/// shows a page under the card (a tab shown by a key, the command bar closing) asks here
/// before it gives that page the keyboard, and finds that somebody has it.
@Observable
final class DarniQuestions {
    static let shared = DarniQuestions()

    private struct Question {
        weak var view: DarniConfirmKeyView?
        weak var window: NSWindow?
    }

    /// Each question's key view, and the window it is asked in.
    private var asked: [ObjectIdentifier: Question] = [:]

    func begin(_ view: DarniConfirmKeyView, in window: NSWindow) {
        guard asked[ObjectIdentifier(view)]?.window !== window else { return }
        asked[ObjectIdentifier(view)] = Question(view: view, window: window)
    }

    func end(_ view: DarniConfirmKeyView) {
        guard asked[ObjectIdentifier(view)] != nil else { return }
        asked[ObjectIdentifier(view)] = nil
    }

    /// Whether a question is up in `window`, or in the window it is a sheet, a popover
    /// or a menu of. Another window's question is not this window's.
    func isUp(in window: NSWindow?) -> Bool {
        question(over: window) != nil
    }

    /// The question over `window` has the keyboard, taking it back if something else got
    /// it. False when no question is up there: the keyboard is for whoever asks.
    @discardableResult
    func keepKeyboard(in window: NSWindow?) -> Bool {
        guard let question = question(over: window) else { return false }
        question.view?.takeKeyboard()
        return true
    }

    private func question(over window: NSWindow?) -> Question? {
        let asking = asked.values.filter { $0.view != nil && $0.window != nil }
        guard var window, !asking.isEmpty else { return nil }
        // At most a popover on a sheet on a window: a few steps.
        for _ in 0 ..< 8 {
            if let question = asking.first(where: { $0.window === window }) { return question }
            guard let owner = window.sheetParent ?? window.parent else { return nil }
            window = owner
        }
        return nil
    }
}

extension BrowserViewModel {
    /// A question of Darni's is up in the window that has the keyboard: that window's
    /// commands are off until it is answered.
    var keyWindowHoldsQuestion: Bool { DarniQuestions.shared.isUp(in: keyWindowProvider()) }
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
///
/// Until then it does not give the keyboard up (`resignFirstResponder`): on screen,
/// 2026-12-04, ⌘T and then Esc under the question left the question up with the page
/// under the dimming taking Return, Esc and every other key. A page, a field or the
/// command bar that asks for the keyboard in this window is refused while it is asked.
///
/// Return and Enter answer nothing for `confirmDelay` after it takes the keyboard, and
/// after its window becomes the key window again with the question still up (it waited
/// while another window or app was in front). A Return pressed for something else, on its
/// way at that moment, is not the answer to a question the person has not yet read
/// (security, 2026-12-04). Esc and ⌘. cancel at once, and so does a click on a button.
final class DarniConfirmKeyView: NSView {
    var onConfirm: () -> Void = {}
    var onCancel: () -> Void = {}
    private weak var host: NSWindow?
    private weak var previousOwner: NSResponder?

    /// How long after the question has the keyboard Return and Enter are not yet its answer.
    static let confirmDelay: TimeInterval = 0.3
    /// The time now, in seconds; a test puts its own clock here.
    static var clock: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    /// When the question last got the keyboard, or its window last became the key one.
    private var keyboardSince: TimeInterval?
    /// In a window and not yet answered: the keyboard stays here.
    private var isAsked = false

    /// Return and Enter are the answer now.
    var takesConfirm: Bool {
        keyboardSince.map { Self.clock() - $0 >= Self.confirmDelay } ?? false
    }

    var holdsKeyboard: Bool { window.map { $0.firstResponder === self } ?? false }

    override var acceptsFirstResponder: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
        guard let window else { return DarniQuestions.shared.end(self) }
        isAsked = true
        DarniQuestions.shared.begin(self, in: window)
        NotificationCenter.default.addObserver(self, selector: #selector(windowBecameKey), name: NSWindow.didBecomeKeyNotification, object: window)
        // Not inside the update that put the question up.
        DispatchQueue.main.async { [weak self] in self?.takeKeyboard() }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        // Leaving its window: it holds nothing back.
        if newWindow == nil { isAsked = false }
    }

    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        keyboardSince = Self.clock()
        return true
    }

    /// The keyboard stays with the question until it is answered or leaves.
    override func resignFirstResponder() -> Bool {
        !isAsked && super.resignFirstResponder()
    }

    /// The question is in front again: it is read again before Return answers it.
    @objc func windowBecameKey() {
        if holdsKeyboard { keyboardSince = Self.clock() }
    }

    /// Answered: the keyboard goes back, and the window's commands are its own again.
    func answered() {
        isAsked = false
        giveKeyboardBack()
        DarniQuestions.shared.end(self)
    }

    func takeKeyboard() {
        guard isAsked, let window, window.firstResponder !== self else { return }
        let owner = window.firstResponder
        guard window.makeFirstResponder(self) else { return }
        // Taken back from something that got it under the question: who had it before
        // the question is still the one it goes back to.
        if host !== window { previousOwner = owner === window ? nil : owner }
        host = window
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
        case 36, 76: if takesConfirm { onConfirm() }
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
    var gone: () -> Void = {}

    /// What to call when the card has left its window.
    final class Coordinator {
        var gone: () -> Void = {}
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> DarniConfirmKeyView {
        let view = DarniConfirmKeyView()
        keyboard.view = view
        return view
    }

    func updateNSView(_ view: DarniConfirmKeyView, context: Context) {
        view.onCancel = cancel
        view.onConfirm = confirm
        context.coordinator.gone = gone
    }

    /// The question went without an answer here (given in another window, or what it asked
    /// about has gone): the keyboard goes back all the same.
    static func dismantleNSView(_ view: DarniConfirmKeyView, coordinator: Coordinator) {
        view.answered()
        coordinator.gone()
    }
}

extension DarniConfirm {
    /// How a question's card comes and goes, as a page's sheets do (`PagePromptViews`).
    static let fade = Animation.easeOut(duration: 0.14)
}

extension View {
    /// A question of Darni's over this view's window: `card` (a `DarniConfirm`, or a
    /// view that makes one) fades in while `isUp`, and out when it is answered or
    /// withdrawn. Every question takes the same way on and off.
    func darniQuestion<Card: View>(isUp: Bool, @ViewBuilder card: () -> Card) -> some View {
        overlay {
            if isUp { card().transition(.opacity) }
        }
        .animation(DarniConfirm.fade, value: isUp)
    }
}
