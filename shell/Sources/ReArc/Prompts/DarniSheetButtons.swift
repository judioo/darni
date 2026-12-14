import AppKit
import SwiftUI

/// One button of a sheet's row (`DarniSheetButtons`).
struct DarniSheetButton {
    var title: String
    var isEnabled = true
    var action: () -> Void

    init(_ title: String, isEnabled: Bool = true, action: @escaping () -> Void) {
        self.title = title
        self.isEnabled = isEnabled
        self.action = action
    }
}

/// A button's place in a sheet's row: its look and its key.
enum DarniSheetButtonPlace: Equatable {
    case cancel, primary, destructive

    /// The filled button is the one Return answers with.
    func style(cancelIsDefault: Bool = false) -> PromptButtonStyle {
        switch self {
        case .cancel: PromptButtonStyle(prominent: cancelIsDefault, large: true)
        case .primary: PromptButtonStyle(prominent: !cancelIsDefault, large: true)
        case .destructive: .darniSheet
        }
    }

    /// The key the place carries, when the row has the keys.
    func key(cancelIsDefault: Bool = false) -> KeyboardShortcut? {
        switch self {
        case .cancel: cancelIsDefault ? .defaultAction : .cancelAction
        case .primary: cancelIsDefault ? nil : .defaultAction
        case .destructive: nil
        }
    }
}

extension ButtonStyle where Self == PromptButtonStyle {
    /// Every other button of a sheet (Export…, Choose Image…, Open in Web Store): Darni's sheet button, not filled.
    static var darniSheet: PromptButtonStyle { PromptButtonStyle(large: true) }
}

/// The row of buttons at the foot of a sheet, a page's sheet or a question of
/// Darni's, in the one look they share (`PromptButtonStyle`, a size up from
/// the toast cards'): never the system's push buttons. The row is, from the
/// leading edge: `leading` (what the sheet adds: Export…, a spinner, a
/// count), `destructive`, a gap, `cancel`, `primary`.
///
/// - `primary` is the sheet's answer: the filled button, and Return's
///   (`.defaultAction`).
/// - `cancel` leaves without the answer: Escape's (`.cancelAction`).
/// - `destructive` destroys something and is no answer to the sheet (Delete
///   Space…): it sits apart from the pair, and no key reaches it.
/// - `cancelIsDefault`: the answer destroys something, or was asked for by
///   another app. Cancel is then the filled button and Return's as well as
///   Escape's, and the answer takes a click on its own button
///   (`DarniConfirm.cancelIsDefault`).
/// - `keys: false`: the keyboard is somebody else's (`DarniConfirmKeyView`
///   has it while a question is up), so the buttons carry no key.
///
/// Return belongs to text while text is typed. A key with no modifier is
/// offered to a window's buttons before the view that has the keyboard, so a
/// button that kept Return would take it from the line being typed: Save
/// instead of a new line of CSS, Done instead of the site just typed. While a
/// text view or a field has the keyboard in the row's window, no button
/// carries Return (`DarniSheetTyping`): an editor gets its new line, and a
/// field its own `onSubmit` (the sheet puts its answer there when Return in
/// the field should give it). Escape stays Cancel's throughout.
///
/// Buttons in `leading` wear the row's plain style without asking.
struct DarniSheetButtons<Leading: View>: View {
    var cancel: DarniSheetButton?
    var primary: DarniSheetButton?
    var destructive: DarniSheetButton?
    var cancelIsDefault = false
    var keys = true
    @ViewBuilder var leading: () -> Leading
    @State private var typing = DarniSheetTyping.nothing

    var body: some View {
        HStack(spacing: 8) {
            leading().buttonStyle(.darniSheet)
            if let destructive { button(destructive, .destructive) }
            Spacer(minLength: 12)
            if let cancel { button(cancel, .cancel) }
            if let primary { button(primary, .primary) }
        }
        // Return is Cancel's here, and a button carries one key: Escape has a carrier of its own, never drawn or read.
        .background {
            if keys, cancelIsDefault, let cancel {
                Button("", action: cancel.action)
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(.plain)
                    .frame(width: 0, height: 0)
                    .opacity(0)
                    .disabled(!cancel.isEnabled)
                    .accessibilityHidden(true)
            }
        }
        .background {
            if keys { DarniSheetTypingWatch(typing: $typing).accessibilityHidden(true) }
        }
    }

    /// The key a place carries now: none without the keys, and no Return while text is typed.
    private func key(for place: DarniSheetButtonPlace) -> KeyboardShortcut? {
        guard keys, let key = place.key(cancelIsDefault: cancelIsDefault) else { return nil }
        return key == .defaultAction && typing != .nothing ? nil : key
    }

    private func button(_ button: DarniSheetButton, _ place: DarniSheetButtonPlace) -> some View {
        Button(button.title, role: place == .destructive ? .destructive : nil, action: button.action)
            .keyboardShortcut(key(for: place))
            .buttonStyle(place.style(cancelIsDefault: cancelIsDefault))
            .disabled(!button.isEnabled)
    }
}

/// What has the keyboard in a sheet's window, for its row's Return key.
enum DarniSheetTyping: Equatable {
    case nothing
    /// A one-line field: Return is its `onSubmit`.
    case field
    /// A text editor: Return is a new line.
    case editor

    init(firstResponder: NSResponder?) {
        guard let text = firstResponder as? NSText else {
            self = .nothing
            return
        }
        self = text.isFieldEditor ? .field : .editor
    }
}

/// Tells a sheet's row what has the keyboard in its window. It draws nothing and takes no event.
private struct DarniSheetTypingWatch: NSViewRepresentable {
    @Binding var typing: DarniSheetTyping

    func makeNSView(context: Context) -> DarniSheetTypingWatchView {
        let view = DarniSheetTypingWatchView()
        view.report = report
        return view
    }

    func updateNSView(_ view: DarniSheetTypingWatchView, context: Context) { view.report = report }

    private var report: (DarniSheetTyping) -> Void {
        let typing = $typing
        return { now in if typing.wrappedValue != now { typing.wrappedValue = now } }
    }
}

final class DarniSheetTypingWatchView: NSView {
    var report: (DarniSheetTyping) -> Void = { _ in }
    private var watch: NSKeyValueObservation?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // The window's first responder is observable; the answer goes to the row on the main queue's
        // next turn, never in the middle of the change of keyboard that is being reported.
        watch = window?.observe(\.firstResponder, options: [.initial, .new]) { [weak self] window, _ in
            let typing = DarniSheetTyping(firstResponder: window.firstResponder)
            DispatchQueue.main.async { self?.report(typing) }
        }
    }
}

extension DarniSheetButtons where Leading == EmptyView {
    init(cancel: DarniSheetButton? = nil, primary: DarniSheetButton? = nil, destructive: DarniSheetButton? = nil,
         cancelIsDefault: Bool = false, keys: Bool = true) {
        self.init(cancel: cancel, primary: primary, destructive: destructive, cancelIsDefault: cancelIsDefault, keys: keys) { EmptyView() }
    }
}

/// The inks of a sheet that has no space behind it (a system sheet over a
/// window, a Settings sheet): a space's inks are fitted to its own backdrop,
/// which such a sheet does not have, so its Darni buttons take the default
/// theme's in the sheet's own appearance: dark ink in a light sheet, light
/// ink in a dark one.
struct DarniSheetChrome: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    static func colors(dark: Bool) -> ThemeChromeColors { .outsideSpaces(dark: dark) }

    func body(content: Content) -> some View {
        content.environment(\.themeChrome, Self.colors(dark: colorScheme == .dark))
    }
}

extension View {
    /// A sheet off any space: its Darni controls draw in the sheet's own appearance (`DarniSheetChrome`).
    func darniSheetChrome() -> some View { modifier(DarniSheetChrome()) }
}
