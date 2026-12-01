#if REARC_CHROMIUM
import AppKit
import ReArcEngine
import SwiftUI

/// SwiftUI host for a Chromium tab. The engine's view is a leased, +1 retained
/// NSView (C-ABI.md "Core callbacks and ownership"): attach when the host
/// enters a window, detach on dismantle/identity change, then ReArcViewRelease.
struct ChromiumWebView: NSViewRepresentable {
    let engine: ChromiumEngine

    func makeNSView(context: Context) -> ChromiumHostView {
        ChromiumHostView(engine: engine)
    }

    func updateNSView(_ nsView: ChromiumHostView, context: Context) {
        nsView.bind(engine)
    }

    static func dismantleNSView(_ nsView: ChromiumHostView, coordinator: ()) {
        nsView.dismantle()
    }
}

final class ChromiumHostView: NSView {
    private struct Lease {
        let tabID: UInt64
        let attachmentID: UInt64
        let windowID: UInt64
        /// The ABI's +1 retain; balanced by exactly one ReArcViewRelease.
        let retained: UnsafeMutableRawPointer
        let view: NSView
    }

    private(set) var engine: ChromiumEngine
    private var lease: Lease?
    private(set) var pickerOverlay: ChromiumPickerOverlayView?
    private var dismantled = false
    private var reportedSize: CGSize = .zero
    private var reportedScale: CGFloat = 0
    private var keyObserver: NSObjectProtocol?
    private var placeholder: NSTextField?
    private(set) var historySwipe: ChromiumHistorySwipe?

    init(engine: ChromiumEngine) {
        self.engine = engine
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// The engine attachment ID this host holds, if any.
    var leaseAttachmentID: UInt64? { lease?.attachmentID }

    /// The page's RenderWidgetHostViewCocoa, the view that takes its keys.
    var pageKeyView: NSView? {
        guard let root = lease?.view else { return nil }
        var queue = [root]
        while !queue.isEmpty {
            let view = queue.removeFirst()
            if !view.isHidden, NSStringFromClass(type(of: view)).contains("RenderWidgetHostViewCocoa") { return view }
            queue.append(contentsOf: view.subviews)
        }
        return nil
    }

    /// Gives the page keyboard focus (after the command bar closes).
    @discardableResult
    func focusPage() -> Bool {
        guard let window, let view = pageKeyView else { return false }
        return window.firstResponder === view || window.makeFirstResponder(view)
    }

    /// True when this host could attach: live and in a window that has not closed.
    var canAttach: Bool {
        guard !dismantled, let window else { return false }
        return !ChromiumRuntime.shared.isClosed(window)
    }

    func bind(_ newEngine: ChromiumEngine) {
        guard newEngine !== engine else { return }
        historySwipe?.stop()
        historySwipe = window.map { _ in ChromiumHistorySwipe(host: self) }
        releaseLease(detach: true)
        engine.hostDisappeared(self)
        engine = newEngine
        reconcile()
    }

    /// Detaches before the host goes away; idempotent (window teardown calls it
    /// before SwiftUI does).
    func dismantle() {
        guard !dismantled else { return }
        dismantled = true
        historySwipe?.stop()
        historySwipe = nil
        observeKeyWindow(nil)
        releaseLease(detach: true)
        engine.hostDisappeared(self)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observeKeyWindow(window)
        historySwipe?.stop()
        historySwipe = window.map { _ in ChromiumHistorySwipe(host: self) }
        reconcile()
    }

    override func viewDidHide() {
        super.viewDidHide()
        updateVisibility()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        updateVisibility()
    }

    override func layout() {
        super.layout()
        lease?.view.frame = bounds
        pickerOverlay?.frame = bounds
        placeholder?.frame = bounds.insetBy(dx: 16, dy: bounds.height / 2 - 12)
        pushSize()
    }

    /// When a tab is shown in several windows, the key window holds its lease.
    private func observeKeyWindow(_ window: NSWindow?) {
        if let keyObserver { NotificationCenter.default.removeObserver(keyObserver) }
        keyObserver = nil
        guard let window else { return }
        keyObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            guard let self, self.engine.leaseHolder !== self else { return }
            self.reconcile()
        }
    }

    /// Covers the page with the picker overlay while `engine` is picking; nil removes it.
    func setPickerOverlay(_ picking: ChromiumEngine?) {
        guard let picking else {
            guard let overlay = pickerOverlay else { return }
            pickerOverlay = nil
            if window?.firstResponder === overlay { window?.makeFirstResponder(nil) }
            overlay.removeFromSuperview()
            return
        }
        let overlay = pickerOverlay ?? ChromiumPickerOverlayView(frame: bounds)
        overlay.engine = picking
        overlay.frame = bounds
        overlay.autoresizingMask = [.width, .height]
        if subviews.last !== overlay {
            addSubview(overlay, positioned: .above, relativeTo: nil)
        }
        pickerOverlay = overlay
        window?.makeFirstResponder(overlay)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        pushSize()
    }

    /// Attach to the current window, re-attaching after a window or tab change.
    func reconcile() {
        guard canAttach, let window else {
            releaseLease(detach: true)
            // Out of its window, or in one that has closed, this host holds nothing: a host
            // that still shows the tab takes the lease. The engine used to keep a host with no
            // window as the tab's holder until SwiftUI dismantled it, which is not certain for
            // a view whose window's content was removed.
            if !dismantled { engine.hostLeftItsWindow(self) }
            updatePlaceholder()
            return
        }
        engine.hostAppeared(self)
        guard engine.ensureTab() else { return }
        let windowID = ChromiumRuntime.shared.windowID(for: window)
        guard windowID != 0 else { return }
        if let lease, lease.windowID == windowID, lease.tabID == engine.tabID {
            updateVisibility()
            return
        }
        releaseLease(detach: true)
        attach(windowID: windowID, scale: window.backingScaleFactor)
    }

    private func attach(windowID: UInt64, scale: CGFloat) {
        engine.claimLease(for: self)
        let tabID = engine.tabID
        var attachment = ReArcAttachment()
        let size = bounds.size
        let status = PerfSignposts.engineCall("ViewAttach") {
            ReArcViewAttach(tabID, windowID, Double(size.width), Double(size.height), Double(scale), &attachment)
        }
        guard status == .rearcOK, let retained = attachment.native_view else {
            ChromiumLog.info("tab \(tabID) attach rejected: \(status.rearcName)")
            return
        }
        let view = Unmanaged<NSView>.fromOpaque(retained).takeUnretainedValue()
        view.frame = bounds
        view.autoresizingMask = [.width, .height]
        addSubview(view, positioned: .below, relativeTo: nil)
        if let pickerOverlay {
            addSubview(pickerOverlay, positioned: .above, relativeTo: nil)
        }
        lease = Lease(
            tabID: tabID,
            attachmentID: attachment.attachment_id,
            windowID: windowID,
            retained: retained,
            view: view
        )
        reportedSize = size
        reportedScale = scale
        ChromiumLog.trace("tab \(tabID) attached lease \(attachment.attachment_id) in window \(windowID)")
        ChromiumRuntime.shared.registerLease(attachment.attachment_id, host: self)
        engine.leaseChanged(attachment.attachment_id, host: self)
        updateVisibility()
        engine.returnOwedPageFocus()
    }

    /// Ends this host's lease. `detach` is false when the engine already
    /// invalidated it (it emptied the host and dropped its own retain).
    func releaseLease(detach: Bool) {
        guard let lease else { return }
        self.lease = nil
        ChromiumRuntime.shared.unregisterLease(lease.attachmentID)
        // Detach hides the page's view. Hiding the first responder makes AppKit
        // walk the key-view loop for a successor, which reads SwiftUI's focus
        // responders; inside the graph update that is dismantling this host
        // (single page -> split) that hits views being destroyed and aborts in
        // AttributeGraph. Resigning first gives the window focus with no walk.
        let window = window
        let pageHadFocus = window.map { Self.contains(lease.view, firstResponderOf: $0) } ?? false
        if pageHadFocus { window?.makeFirstResponder(nil) }
        if detach {
            if window != nil, !isHiddenOrHasHiddenAncestor, lease.view.alphaValue != 0 { Self.pagesDetachedWhileDrawn += 1 }
            let status = PerfSignposts.engineCall("ViewDetach") { ReArcViewDetach(lease.tabID, lease.attachmentID) }
            if status != .rearcOK, status != ReArcStatus(REARC_STALE_ATTACHMENT) {
                ChromiumLog.info("tab \(lease.tabID) detach rejected: \(status.rearcName)")
            }
        }
        lease.view.removeFromSuperview()
        ReArcViewRelease(lease.retained)
        engine.leaseChanged(nil, host: self)
        if pageHadFocus, let window {
            // The tab's next host (the split pane now showing it) gives its page
            // the focus back, unless something else took focus meanwhile: after
            // this update when that host attached in it, else when it attaches
            // (`attach`). A busy Mac attaches it a turn or more later, and the
            // page then stayed without the keyboard.
            engine.owePageFocus(in: window)
            DispatchQueue.main.async { [engine] in engine.returnOwedPageFocus() }
        }
    }

    /// `PageLeaveHiding`: the page's view stops being drawn, and that alone is sent to the
    /// screen now (`CATransaction.flush`), ahead of the detach that follows in this turn. The
    /// engine's detach hides the page, the GPU process drops its picture at once, and the
    /// window's own change (this host leaving, what is drawn instead) is committed only when
    /// the turn ends: without this the page's view could show for a frame or two with no
    /// picture, which is the engine's white. Should nothing take the page out after all, it
    /// is drawn again after `leaveHideLimit`.
    func hidePageNow() {
        guard let lease, window != nil, lease.view.alphaValue != 0 else { return }
        lease.view.alphaValue = 0
        CATransaction.flush()
        Self.pagesHiddenBeforeLeaving += 1
        let attachment = lease.attachmentID
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.leaveHideLimit) { [weak self] in
            guard let self, let lease = self.lease, lease.attachmentID == attachment else { return }
            lease.view.alphaValue = 1
        }
    }

    static let leaveHideLimit: TimeInterval = 0.5
    /// Pages whose view stopped being drawn before it was taken out, and pages detached
    /// from a window while still drawn (a tab switch does that, and shows another page in
    /// the same change). For the self-test: a Peek's close and an unload add to the first only.
    nonisolated(unsafe) static var pagesHiddenBeforeLeaving = 0
    nonisolated(unsafe) static var pagesDetachedWhileDrawn = 0

    /// The hidden views from `view` up, innermost first.
    private static func hiddenAncestry(of view: NSView) -> String {
        var hidden: [String] = []
        var current: NSView? = view
        while let next = current {
            if next.isHidden { hidden.append(NSStringFromClass(Swift.type(of: next))) }
            current = next.superview
        }
        return hidden.isEmpty ? "none" : hidden.joined(separator: " < ")
    }

    private static func contains(_ view: NSView, firstResponderOf window: NSWindow) -> Bool {
        guard let responder = window.firstResponder as? NSView else { return false }
        return responder === view || responder.isDescendant(of: view)
    }

    /// reason: 0 tab_closed, 1 window_closed, 2 content_replaced, 3 engine_stopped.
    func leaseInvalidated(reason: UInt32) {
        ChromiumLog.info("lease \(lease?.attachmentID ?? 0) invalidated (reason \(reason))")
        releaseLease(detach: false)
        switch reason {
        case 2:
            DispatchQueue.main.async { [weak self] in self?.reconcile() }
        case 1:
            engine.hostDisappeared(self)
        default:
            break
        }
    }

    /// Shown while another window holds this tab's lease.
    func updatePlaceholder() {
        let elsewhere = lease == nil && canAttach && engine.leaseHolder != nil && engine.leaseHolder !== self
        if !elsewhere {
            placeholder?.removeFromSuperview()
            placeholder = nil
            return
        }
        guard placeholder == nil else { return }
        let label = NSTextField(labelWithString: "This tab is open in another window")
        label.alignment = .center
        label.textColor = .secondaryLabelColor
        label.frame = bounds.insetBy(dx: 16, dy: max(bounds.height / 2 - 12, 0))
        addSubview(label)
        placeholder = label
    }

    private var tracedVisible: Bool?

    private func updateVisibility() {
        guard let lease else { return }
        let visible = window != nil && !isHiddenOrHasHiddenAncestor
        if tracedVisible != visible {
            tracedVisible = visible
            ChromiumLog.trace("tab \(lease.tabID) lease \(lease.attachmentID) visible \(visible)"
                              + (visible ? "" : window == nil ? " (no window)" : " (hidden: \(Self.hiddenAncestry(of: self)))"))
        }
        let status = PerfSignposts.engineCall("ViewSetVisible") { ReArcViewSetVisible(lease.tabID, lease.attachmentID, visible) }
        if status != .rearcOK {
            ChromiumLog.info("tab \(lease.tabID) visibility rejected: \(status.rearcName)")
        }
    }

    private func pushSize() {
        guard let lease, let window else { return }
        let size = bounds.size
        let scale = window.backingScaleFactor
        guard size != reportedSize || scale != reportedScale else { return }
        reportedSize = size
        reportedScale = scale
        let status = PerfSignposts.engineCall("ViewResize") {
            ReArcViewResize(lease.tabID, lease.attachmentID, Double(size.width), Double(size.height), Double(scale))
        }
        if status != .rearcOK {
            ChromiumLog.info("tab \(lease.tabID) resize rejected: \(status.rearcName)")
        }
    }

    /// Detaches every Chromium host in `window` before it closes, so each tab's
    /// lease ends in the shell before the engine invalidates the window.
    static func dismantleAll(in window: NSWindow) {
        guard let root = window.contentView else { return }
        var stack: [NSView] = [root]
        while let view = stack.popLast() {
            if let host = view as? ChromiumHostView {
                host.dismantle()
            } else {
                stack.append(contentsOf: view.subviews)
            }
        }
    }
}

extension ChromiumEngine: PageLeaveHiding {
    func hidePageBeforeItLeaves() { leaseHolder?.hidePageNow() }
}

/// Takes pointer and Escape input over the Chromium view while the boost
/// picker cannot use the page's own events (non-http(s) documents, or an
/// engine without isolated page messages). The element under the pointer is
/// found by evaluating the picker script at these top-left view coordinates,
/// which the engine converts to CSS pixels by the page zoom factor.
final class ChromiumPickerOverlayView: NSView {
    weak var engine: ChromiumEngine?
    private var trackingArea: NSTrackingArea?
    private static let escapeKeyCode: UInt16 = 53

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .cursorUpdate, .activeInKeyWindow, .inVisibleRect],
            owner: self
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func cursorUpdate(with event: NSEvent) {
        NSCursor.crosshair.set()
    }

    override func mouseMoved(with event: NSEvent) {
        engine?.pickerHover(at: location(of: event))
    }

    override func mouseDown(with event: NSEvent) {
        engine?.pickerClick(at: location(of: event))
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == Self.escapeKeyCode {
            engine?.pickerCancel()
        } else {
            super.keyDown(with: event)
        }
    }

    private func location(of event: NSEvent) -> CGPoint {
        convert(event.locationInWindow, from: nil)
    }
}
#endif
