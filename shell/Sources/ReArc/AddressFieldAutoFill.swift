import AppKit
import ObjectiveC
import SidebarModel
import SwiftUI

/// What an address field tells macOS it holds, so that macOS puts no panel
/// of its own under it.
///
/// Each time a text field takes the keyboard, AppKit looks at its content
/// type. A field that names none is an "unannotated context": AppKit asks
/// the system (SafariPlatformSupport) to show its verification code AutoFill
/// panel under the field. The system starts a helper for this the first time
/// a text field of the app takes the keyboard, once per run, and until the
/// helper has answered the panel has nothing in it. A field that names a
/// content type is never offered the panel.
///
/// Build 1615: the first private window of a run opened with an empty,
/// translucent panel of about 330 × 265 pt under its address field, gone at
/// the next click or key. The private window is the one window that puts the
/// keyboard in a text field as it opens, and that field named no content
/// type; opened before any other field had been used, it met the helper
/// before it had started. The panel is the system's: the shell never drew it.
///
/// The command bar's field has been a URL field since 2026-11-07 (it skips
/// the same check, 3 ms on ⌘T and ⌘L). Every address field now says the same.
enum AddressFieldAutoFill {
    /// A web address. Not a credential, a code or a field with no type.
    static let contentType: NSTextContentType = .URL

    /// Whether AppKit leaves `field` out of its AutoFill for fields that name
    /// no type: it does for any field whose content type is not empty.
    static func isLeftAlone(_ field: NSTextField) -> Bool {
        !(field.contentType?.rawValue ?? "").isEmpty
    }

    /// The window's visible, editable field with this placeholder, plain or drawn
    /// in an ink of its own (a private window's): for the tests and the self-test.
    static func field(in window: NSWindow, placeholder: String) -> NSTextField? {
        func search(_ view: NSView) -> NSTextField? {
            if view.isHidden { return nil }
            if let field = view as? NSTextField, field.isEditable,
               (field.placeholderString ?? field.placeholderAttributedString?.string) == placeholder { return field }
            for subview in view.subviews.reversed() {
                if let field = search(subview) { return field }
            }
            return nil
        }
        return window.contentView.flatMap(search)
    }
}

extension View {
    /// For the text field of an address bar: see `AddressFieldAutoFill`.
    func addressFieldInput() -> some View {
        textContentType(AddressFieldAutoFill.contentType)
    }
}

/// Counts how often AppKit asks macOS whether its verification code panel may
/// go under a text field. AppKit asks each time a field that names no content
/// type takes the keyboard, shows the panel when the answer is yes, and never
/// asks for a field that names one, so the count tells whether a field was
/// offered the system's panel. For the unit tests and the self-test only:
/// Darni itself never installs it.
///
/// The question is a method of a system class that is not public
/// (`-[SPSafariPlatformSupport isSecurityCodeAutoFillOfDeliveredCodesInUnannotatedContextsAvailable]`,
/// read in AppKit of macOS 27.2). Where it is missing, `install` says so and
/// nothing is counted. Main thread only, as AppKit's own call is.
enum SystemAutoFillProbe {
    enum Answer {
        /// AppKit is told no: the system's panel is never shown (unit tests).
        case no
        /// AppKit is told what macOS says: nothing changes on screen (the self-test).
        case asMacOS
    }

    /// The times AppKit has asked since `install`.
    nonisolated(unsafe) private(set) static var asks = 0
    nonisolated(unsafe) private static var answer = Answer.no
    nonisolated(unsafe) private static var installed = false

    private static let framework = "/System/Library/PrivateFrameworks/SafariPlatformSupport.framework/SafariPlatformSupport"
    private static let question = "isSecurityCodeAutoFillOfDeliveredCodesInUnannotatedContextsAvailable"

    /// False when this macOS has no such question to count.
    @discardableResult
    static func install(answer: Answer) -> Bool {
        install(answer: answer, shipped: ShippedBuild.current)
    }

    /// Never in a shipped app: only the self-test and unit tests patch the system class
    /// (security, MERGE-c72232558-private-blank-panel.md).
    static func install(answer: Answer, shipped: Bool) -> Bool {
        guard !shipped else { return false }
        self.answer = answer
        if installed { return true }
        // AppKit loads the framework itself, the first time a text field takes the keyboard.
        dlopen(framework, RTLD_LAZY)
        let selector = NSSelectorFromString(question)
        guard let support: AnyClass = NSClassFromString("SPSafariPlatformSupport"),
              let method = class_getInstanceMethod(support, selector),
              method_getTypeEncoding(method).map({ String(cString: $0).hasPrefix("B") }) == true else { return false }
        typealias Question = @convention(c) (AnyObject, Selector) -> Bool
        let original = unsafeBitCast(method_getImplementation(method), to: Question.self)
        let counted: @convention(block) (AnyObject) -> Bool = { support in
            asks += 1
            return self.answer == .asMacOS ? original(support, selector) : false
        }
        method_setImplementation(method, imp_implementationWithBlock(counted))
        installed = true
        return true
    }
}
