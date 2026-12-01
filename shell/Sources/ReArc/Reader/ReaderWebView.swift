import AppKit
import SidebarModel
import SwiftUI
import WebKit

/// The reader's page: a WKWebView that runs no page script and has no way
/// back into the shell (docs/FEATURE-SPECS/READER-VIEW.md §6). It is the
/// second barrier behind `ReaderSanitiser`:
///
/// - JavaScript from content is off in the configuration and again for every
///   navigation (`allowsContentJavaScript = false`).
/// - No script message handler and no user script is ever added, so the page
///   has no bridge to call even if a script ran.
/// - Its data store is non-persistent and its own: no cookie, cache or
///   storage is shared with a profile, another reader or the disk.
/// - It shows one document, the one Darni wrote. Every other navigation (a
///   link, a redirect, a form) is cancelled; a link the person clicked is
///   handed to the shell as a plain URL.
final class ReaderPage: NSObject, WKNavigationDelegate, WKUIDelegate {
    let webView: WKWebView
    /// A link the person clicked: the URL and whether ⌘ was held.
    var onLink: ((URL, Bool) -> Void)?
    /// The document finished loading (tests wait on it).
    var onLoad: (() -> Void)?
    /// The document's content is laid out (tests).
    var onContent: (() -> Void)?
    /// What the page was denied, for tests: each cancelled navigation's URL.
    private(set) var cancelledNavigations: [URL] = []
    private var documentNavigation: WKNavigation?
    private var hasDocument = false
    private var appearance = ReaderAppearance()

    /// How the page came to count as drawn (`whenDrawn`).
    enum Drawn: Equatable {
        /// Its article was laid out and a frame of it was made, in a window.
        case frame
        /// Its article was laid out while nothing could draw it: the page was in no window, or in a
        /// hidden view, or its window was not to be seen (closed, minimised, covered, off every screen).
        case notInView
        /// Its article was laid out in a window, and no frame was reported in `frameLimit`.
        case grace
        /// It never had an article to draw: its document had not come in `drawnLimit`, or its web
        /// process ended. A reader in this state is not shown (`ReaderCenter.open` fails).
        case never
    }

    /// Nil until the article has been drawn, or the wait for that is over.
    private(set) var drawn: Drawn?
    /// The document Darni wrote is in the page, parsed and laid out, with the article in it.
    /// Nothing counts as drawn before this (but `never`): the reader is not shown without content.
    private(set) var hasContent = false
    private var drawnWaiters: [() -> Void] = []
    /// One per document: a wait that belongs to an earlier document ends nothing.
    private var documentGeneration = 0
    /// How often a page that has its content but has reported no frame looks whether it can still draw.
    static let drawnGrace: TimeInterval = 0.25
    /// The longest wait for a frame once the content is there, in a window that is in view.
    var frameLimit: TimeInterval = 1.5
    /// The longest wait for the document to have content at all; a test may shorten its own page's.
    /// The tab's page stays in view meanwhile, so this can be long: a web process started while
    /// the Mac is busy took over two seconds (1615 clips, a photo story on Medium).
    var drawnLimit: TimeInterval = 10

    /// The world the appearance attributes are set from. Content JavaScript
    /// stays off; this is the app's own call (`applyAppearance`).
    private static let appearanceWorld = WKContentWorld.world(name: "DarniReaderAppearance")

    static func makeConfiguration() -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.preferences.isElementFullscreenEnabled = false
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.allowsAirPlayForMediaPlayback = false
        configuration.suppressesIncrementalRendering = false
        return configuration
    }

    override init() {
        webView = ReaderWKWebView(frame: .zero, configuration: Self.makeConfiguration())
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = false
        webView.allowsLinkPreview = false
        webView.allowsMagnification = true
        webView.setValue(false, forKey: "drawsBackground")
        webView.setAccessibilityLabel("Reader")
    }

    /// Shows `article`. The base URL is about:blank, so the document's origin
    /// is its own (opaque): not the article's site, not a Darni page.
    func show(_ article: ReaderArticle, appearance: ReaderAppearance) {
        self.appearance = appearance
        loadDocument(ReaderHTML.document(for: article, appearance: appearance))
    }

    /// Loads HTML as the reader's document (tests load hostile HTML straight in).
    func loadDocument(_ html: String) {
        hasDocument = false
        hasContent = false
        drawn = nil
        documentGeneration += 1
        documentNavigation = webView.loadHTMLString(html, baseURL: nil)
        endDrawnWait(after: drawnLimit, as: .never)
    }

    // MARK: Drawn

    /// Returns once the article has been drawn, so the reader can be shown with
    /// its article in it and never as an empty page.
    ///
    /// A web view draws nothing until its web process has loaded the document,
    /// laid it out and made a frame. So the reader's page is put in the window
    /// unseen first (`ReaderCenter.staged`), and this waits for two things, both
    /// asked from the app's own content world (content JavaScript stays off):
    ///
    /// 1. The content: the document is parsed and its column has a height
    ///    (`contentSource`). It is asked when the document is committed, not when
    ///    it has finished loading: a document finishes loading when its last
    ///    picture has come, which for a photo story is seconds after its text.
    /// 2. The frame: two turns of the page's own animation clock after that. The
    ///    first turn comes before the frame that draws the article, the second
    ///    after it.
    ///
    /// No clock alone makes a page count as drawn. Seen on build 1549 and again
    /// on 1615 (a Medium story): the reader showed its bare background, the first
    /// time because it was shown as soon as it was made, the second because a
    /// one-second limit ended the wait while the document was still on its way.
    /// Now the wait ends in one of these ways:
    ///
    /// - `frame`: the content, then its frame.
    /// - `notInView`: the content, and nothing can draw the page now (`canDraw`:
    ///   a test's page in no window, a tab that is not on screen; WebKit makes no
    ///   frame then, so there is none to wait for).
    /// - `grace`: the content, in view, and no frame reported in `frameLimit`.
    ///   The article is laid out, so the reader shows; this is not expected on screen.
    /// - `never`: no content in `drawnLimit`, or the page's web process ended.
    ///   The reader is not shown and the tab's page stays (`ReaderCenter.open`).
    @MainActor
    func whenDrawn() async {
        guard drawn == nil else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            drawnWaiters.append { continuation.resume() }
        }
    }

    private func markDrawn(_ how: Drawn) {
        guard drawn == nil else { return }
        drawn = how
        let waiters = drawnWaiters
        drawnWaiters = []
        for waiter in waiters { waiter() }
    }

    private func endDrawnWait(after delay: TimeInterval, as how: Drawn) {
        let generation = documentGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.documentGeneration == generation else { return }
            // Content that came in time is shown however late its frame is reported.
            if how == .never, self.hasContent { return }
            self.markDrawn(how)
        }
    }

    /// Whether WebKit draws this page now: by its own rule for a view that is in view (in a
    /// window that is on screen and not covered, in no hidden view). How see-through the view
    /// is does not count, so the reader's page draws while it waits in the card unseen.
    var canDraw: Bool {
        guard let window = webView.window, window.isVisible, window.occlusionState.contains(.visible) else { return false }
        return !webView.isHiddenOrHasHiddenAncestor
    }

    /// Answers true once the document is parsed and its column is laid out with a height:
    /// the article is there to draw. Reading the column's box makes the page lay it out.
    static let contentSource = """
        if (document.readyState === "loading") {
          await new Promise(function (done) { document.addEventListener("DOMContentLoaded", done, {once: true}); });
        }
        var column = document.querySelector("main") || document.body;
        return !!column && column.getBoundingClientRect().height > 0 && (column.textContent || "").trim().length > 0;
        """

    /// The document is in the page (committed), or has finished loading: ask for its content.
    /// A document that has finished loading has all the content it will ever have, so it
    /// counts whatever it answers (a test's document may have no text at all).
    private func awaitContent(finishedLoading: Bool) {
        guard drawn == nil, !hasContent else { return }
        let generation = documentGeneration
        webView.callAsyncJavaScript(Self.contentSource, arguments: [:], in: nil, in: Self.appearanceWorld) { [weak self] result in
            guard let self, self.documentGeneration == generation else { return }
            var there = false
            if case .success(let value) = result { there = (value as? Bool) == true }
            if there || finishedLoading { self.contentArrived() }
        }
    }

    /// The article is laid out: wait for a frame of it.
    private func contentArrived() {
        guard drawn == nil, !hasContent else { return }
        hasContent = true
        onContent?()
        guard canDraw else { return markDrawn(.notInView) }
        let generation = documentGeneration
        let twoFrames = "await new Promise(function (done) { requestAnimationFrame(function () { requestAnimationFrame(done); }); }); return true;"
        webView.callAsyncJavaScript(twoFrames, arguments: [:], in: nil, in: Self.appearanceWorld) { [weak self] result in
            guard let self, self.documentGeneration == generation, case .success = result else { return }
            self.markDrawn(.frame)
        }
        awaitFrame(since: Date(), generation: generation)
    }

    /// While the frame is awaited: a page that can no longer draw (its window was covered or
    /// minimised meanwhile) stops waiting, and so does one whose frame is `frameLimit` late.
    private func awaitFrame(since start: Date, generation: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.drawnGrace) { [weak self] in
            guard let self, self.documentGeneration == generation, self.drawn == nil else { return }
            if !self.canDraw { return self.markDrawn(.notInView) }
            if Date().timeIntervalSince(start) >= self.frameLimit { return self.markDrawn(.grace) }
            self.awaitFrame(since: start, generation: generation)
        }
    }

    /// A changed setting: the root element's attributes change in place, with
    /// no reload. The stylesheet already has a rule for every value; no style
    /// text is written. A new font, size or width reflows the text, so the place
    /// in the article is kept by hand: the first line of text in the view starts
    /// with the same words, at the same height, after the change (`keepingPlace`).
    func applyAppearance(_ appearance: ReaderAppearance) {
        guard appearance != self.appearance else { return }
        self.appearance = appearance
        guard hasDocument else { return }
        let assignments = appearance.rootAttributes.map { attribute in
            "document.documentElement.setAttribute(\(Self.literal(attribute.name)), \(Self.literal(attribute.value)));"
        }.joined()
        webView.evaluateJavaScript(Self.keepingPlace(assignments), in: nil, in: Self.appearanceWorld) { _ in }
    }

    /// Runs `change` with the reading place held.
    ///
    /// The place is a line, not a paragraph: the character that starts the
    /// first line of text in the view, and how far below the view's top that
    /// line is. After the change the line that character is on is put back at
    /// that height. The text reflowed, so the line may now start a few words
    /// earlier; it never starts later, so nothing unread goes above the view.
    /// (Held by paragraph, as it was, the top line moved by about a line with
    /// each new size: the same share of a paragraph's height is not the same text.)
    ///
    /// The place is remembered (`darniReaderPlace`, in the app's own world) and
    /// held again by the next change while it is still where it was put: the
    /// view has not moved since. Without that each change would hold the line
    /// the last one left on top, which starts a little earlier every time, and
    /// the place would creep upwards.
    ///
    /// With no line of text in the view (a tall picture fills it) the first
    /// block under the view's top is held instead, by the share of its height
    /// above the view. At the very top nothing is held, so the title stays in view.
    static func keepingPlace(_ change: String) -> String {
        """
        (function () {
          var column = document.querySelector("main") || document.body;
          function characterBox(node, offset) {
            if (offset < 0 || offset >= node.nodeValue.length) return null;
            var range = document.createRange();
            range.setStart(node, offset);
            range.setEnd(node, offset + 1);
            var boxes = range.getClientRects();
            for (var i = 0; i < boxes.length; i++) { if (boxes[i].height > 0) return boxes[i]; }
            return null;
          }
          function firstLine() {
            if (!document.caretRangeFromPoint) return null;
            var box = column.getBoundingClientRect();
            var x = document.documentElement.getAttribute("dir") === "rtl" ? box.right - 1 : box.left + 1;
            for (var y = 1; y < window.innerHeight; y += 3) {
              var caret = document.caretRangeFromPoint(x, y), node = caret && caret.startContainer;
              if (!node || node.nodeType !== 3) continue;
              // The character there; one to either side when the caret sits at a line's end.
              var offsets = [caret.startOffset, caret.startOffset + 1, caret.startOffset - 1];
              for (var i = 0; i < offsets.length; i++) {
                var found = characterBox(node, offsets[i]);
                if (found && found.top <= y && y <= found.bottom) return {node: node, offset: offsets[i], y: found.top};
              }
            }
            return null;
          }
          function firstBlock() {
            var box = column.getBoundingClientRect(), x = box.left + box.width / 2, skip = ["HTML", "BODY", "MAIN", "ARTICLE", "HEADER"];
            for (var probe = 1; probe < window.innerHeight / 2; probe += 12) {
              var e = document.elementFromPoint(x, probe);
              while (e && e.parentElement && getComputedStyle(e).display.indexOf("inline") === 0) { e = e.parentElement; }
              if (e && skip.indexOf(e.tagName) < 0) {
                var r = e.getBoundingClientRect();
                if (r.height > 0) return {block: e, into: (probe - r.top) / r.height, y: probe};
              }
            }
            return null;
          }
          // Where the held place is now, down from the view's top; null when it is gone.
          function where(place) {
            if (place.node) {
              var found = place.node.isConnected ? characterBox(place.node, place.offset) : null;
              return found ? found.top : null;
            }
            if (!place.block.isConnected) return null;
            var r = place.block.getBoundingClientRect();
            return r.top + place.into * r.height;
          }
          var place = null, last = window.darniReaderPlace;
          if (window.scrollY > 0) {
            // Still where the last change put it (to a scroll offset's rounding): the view has not moved.
            var now = last ? where(last) : null;
            place = now !== null && Math.abs(now - last.y) < 2.5 ? last : firstLine() || firstBlock();
          }
          \(change)
          window.darniReaderPlace = null;
          if (place) {
            var after = where(place);
            if (after !== null) {
              window.scrollBy(0, after - place.y);
              window.darniReaderPlace = place;
            }
          }
          return true;
        })()
        """
    }

    /// Where the view is: the page's scroll offset and the text at the top of the view (tests).
    @MainActor
    func readingPlace() async throws -> (scrollY: Double, topText: String) {
        let json = try await ReaderWebKitEvaluation.evaluate("""
            (function () {
              var column = document.querySelector("main") || document.body, box = column.getBoundingClientRect();
              var e = document.elementFromPoint(box.left + box.width / 2, 2);
              return JSON.stringify({y: window.scrollY, text: e ? (e.textContent || "").slice(0, 40) : ""});
            })()
            """, in: webView)
        let object = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
        return ((object?["y"] as? NSNumber)?.doubleValue ?? 0, object?["text"] as? String ?? "")
    }

    /// The root element's appearance attributes as the page has them now (tests).
    func readAppearanceAttributes(_ completion: @escaping ([String: String]) -> Void) {
        let names = appearance.rootAttributes.map(\.name)
        let script = "JSON.stringify(Object.fromEntries(" + "[\(names.map(Self.literal).joined(separator: ","))]"
            + ".map(function (n) { return [n, document.documentElement.getAttribute(n)]; })))"
        webView.evaluateJavaScript(script, in: nil, in: Self.appearanceWorld) { result in
            guard case .success(let value) = result, let text = value as? String,
                  let object = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: String] else {
                return completion([:])
            }
            completion(object)
        }
    }

    private static func literal(_ text: String) -> String {
        let data = try? JSONSerialization.data(withJSONObject: [text])
        let array = data.flatMap { String(data: $0, encoding: .utf8) } ?? "[\"\"]"
        return String(array.dropFirst().dropLast())
    }

    // MARK: WKNavigationDelegate

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 preferences: WKWebpagePreferences, decisionHandler: @escaping (WKNavigationActionPolicy, WKWebpagePreferences) -> Void) {
        preferences.allowsContentJavaScript = false
        let url = navigationAction.request.url
        let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? false
        // The one document Darni wrote: loadHTMLString's own navigation.
        if isMainFrame, navigationAction.navigationType == .other, url?.absoluteString == "about:blank", !hasDocument {
            return decisionHandler(.allow, preferences)
        }
        if let url {
            cancelledNavigations.append(url)
            if navigationAction.navigationType == .linkActivated {
                onLink?(url, navigationAction.modifierFlags.contains(.command))
            }
        }
        decisionHandler(.cancel, preferences)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        // Nothing but the written document is ever shown; a response is never a download.
        decisionHandler(navigationResponse.response.url?.absoluteString == "about:blank" ? .allow : .cancel)
    }

    /// The document is in the page: its text is there well before its last picture has loaded.
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        guard navigation === documentNavigation else { return }
        awaitContent(finishedLoading: false)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard navigation === documentNavigation else { return }
        hasDocument = true
        onLoad?()
        awaitContent(finishedLoading: true)
    }

    /// The page's web process ended: there will be no article to draw.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        markDrawn(.never)
    }

    func webView(_ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge,
                 completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        // No credential is ever given: an image that wants one does not load.
        switch challenge.protectionSpace.authenticationMethod {
        case NSURLAuthenticationMethodServerTrust: completionHandler(.performDefaultHandling, nil)
        default: completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }

    // MARK: WKUIDelegate

    /// target=_blank and window.open: no window is made.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url {
            cancelledNavigations.append(url)
            if navigationAction.navigationType == .linkActivated { onLink?(url, true) }
        }
        return nil
    }

    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo,
                 type: WKMediaCaptureType, decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        decisionHandler(.deny)
    }
}

/// The reader's web view: a plain context menu, exactly Copy and Look Up.
/// No "Open Link in New Window", "Download Image" or "Reload", which would
/// act outside the tab's profile or load something Darni did not write.
/// WebKit's own Copy Link is dropped too: it would copy the link with its
/// trackers, past `LinkCleaner` (security note R-2). A link is copied from the page.
///
/// The menu is Darni's own, shown with `NSMenu.popUp(positioning:at:in:)`, which
/// adds nothing: AppKit's contextual additions (Services, Writing Tools, Siri
/// and the like) come only with a context menu shown through
/// `popUpContextMenu`. Darni ships no AI features, so none may appear here.
/// Should WebKit still open its own menu (the keyboard's menu key, VoiceOver),
/// `willOpenMenu` replaces every item with Darni's two.
final class ReaderWKWebView: WKWebView {
    static let copyIdentifier = NSUserInterfaceItemIdentifier("DarniReaderMenuCopy")
    static let lookUpIdentifier = NSUserInterfaceItemIdentifier("DarniReaderMenuLookUp")
    /// The app's own world for reading the selection; content JavaScript stays off.
    private static let selectionWorld = WKContentWorld.world(name: "DarniReaderSelection")

    /// The selected text and where its first line sits (the view's coordinates).
    struct Selection: Equatable {
        var text: String
        var origin: CGPoint
    }

    /// What the menu last open was made for: Look Up shows it.
    private var menuSelection: Selection?

    override func rightMouseDown(with event: NSEvent) {
        openMenu(for: event)
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) { return openMenu(for: event) }
        super.mouseDown(with: event)
    }

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        menuSelection = nil
        Self.fill(menu, target: self, selection: nil)
        super.willOpenMenu(menu, with: event)
    }

    /// Makes `menu` exactly Copy and Look Up, with nothing AppKit may add.
    /// `selection` nil: not known yet (WebKit's own menu), both items stay on
    /// and act on whatever is selected then.
    static func fill(_ menu: NSMenu, target: AnyObject?, selection: Selection?) {
        menu.removeAllItems()
        menu.autoenablesItems = false
        menu.allowsContextMenuPlugIns = false
        if #available(macOS 15.2, *) { menu.automaticallyInsertsWritingToolsItems = false }
        let hasText = selection.map { !$0.text.isEmpty } ?? true
        let copy = NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "")
        copy.identifier = copyIdentifier
        let lookUp = NSMenuItem(title: "Look Up", action: #selector(ReaderWKWebView.lookUpSelection(_:)), keyEquivalent: "")
        lookUp.identifier = lookUpIdentifier
        for item in [copy, lookUp] {
            item.target = target
            item.isEnabled = hasText
            menu.addItem(item)
        }
    }

    /// A right-click on a word with nothing selected selects the word, as in
    /// Safari; then Darni's menu opens at the pointer.
    private func openMenu(for event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        window?.makeFirstResponder(self)
        readSelection(selectingWordAt: point) { [weak self] selection in
            guard let self else { return }
            self.menuSelection = selection
            let menu = NSMenu(title: "Reader")
            Self.fill(menu, target: self, selection: selection ?? Selection(text: "", origin: .zero))
            menu.popUp(positioning: nil, at: point, in: self)
        }
    }

    @objc func lookUpSelection(_ sender: Any?) {
        if let selection = menuSelection, !selection.text.isEmpty { return showDefinition(selection) }
        readSelection(selectingWordAt: nil) { [weak self] selection in
            guard let selection, !selection.text.isEmpty else { return }
            self?.showDefinition(selection)
        }
    }

    private func showDefinition(_ selection: Selection) {
        let text = NSAttributedString(string: selection.text, attributes: [.font: NSFont.systemFont(ofSize: NSFont.systemFontSize + 4)])
        showDefinition(for: text, at: selection.origin)
    }

    /// The page's selection (the word at `point` selected first when nothing
    /// is), in the reader's own document, from the app's own world.
    private func readSelection(selectingWordAt point: CGPoint?, _ completion: @escaping (Selection?) -> Void) {
        let scale = magnification > 0 ? magnification : 1
        var select = "false"
        if let point {
            let x = point.x / scale, y = (isFlipped ? point.y : bounds.height - point.y) / scale
            select = "\(Double(x)), \(Double(y))"
        }
        let script = """
        (function (at) {
          var s = getSelection();
          if (at && (s.rangeCount === 0 || s.isCollapsed) && document.caretRangeFromPoint) {
            var caret = document.caretRangeFromPoint(at[0], at[1]);
            if (caret && caret.startContainer.nodeType === 3) {
              s.removeAllRanges(); s.addRange(caret);
              s.modify("move", "backward", "word"); s.modify("extend", "forward", "word");
            }
          }
          if (s.rangeCount === 0 || s.isCollapsed) return null;
          var text = s.toString().trim().slice(0, 2000);
          var r = s.getRangeAt(0).getClientRects()[0] || s.getRangeAt(0).getBoundingClientRect();
          return text ? {text: text, x: r.left, y: r.bottom} : null;
        })(\(point == nil ? "null" : "[" + select + "]"))
        """
        evaluateJavaScript(script, in: nil, in: Self.selectionWorld) { [weak self] result in
            guard let self, case .success(let value) = result, let object = value as? [String: Any],
                  let text = object["text"] as? String, let x = object["x"] as? Double, let y = object["y"] as? Double else {
                return completion(nil)
            }
            let viewY = (self.isFlipped ? y * scale : self.bounds.height - y * scale)
            completion(Selection(text: text, origin: CGPoint(x: x * scale, y: viewY)))
        }
    }
}

/// The reader's page in SwiftUI. The page takes the keyboard when it is shown, so the arrow
/// keys, Space and ⌘C act on the article and not on the page underneath. While it is in the
/// window unseen, waiting for its first frame (`isShown` false), the keyboard stays where it is.
struct ReaderPageView: NSViewRepresentable {
    let page: ReaderPage
    var isShown = true

    final class Coordinator {
        var tookKeyboard = false
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        // Not in a window yet: try once it is.
        if isShown {
            DispatchQueue.main.async { [weak view = page.webView, coordinator = context.coordinator] in
                guard let view else { return }
                Self.takeKeyboard(view, coordinator)
            }
        }
        return page.webView
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {
        if isShown { Self.takeKeyboard(nsView, context.coordinator) }
    }

    /// Once, when the reader first shows in a key window: later the keyboard is wherever the person put it.
    private static func takeKeyboard(_ view: WKWebView, _ coordinator: Coordinator) {
        guard !coordinator.tookKeyboard, let window = view.window else { return }
        coordinator.tookKeyboard = true
        if window.isKeyWindow { window.makeFirstResponder(view) }
    }
}
