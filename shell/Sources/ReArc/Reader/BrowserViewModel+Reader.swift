import AppKit
import SidebarModel

/// What the reader button in the address field shows for a page.
enum ReaderButtonState: Equatable {
    /// The page is no article (or not a web page): no button.
    case hidden
    case available
    /// The article is being read out of the page.
    case opening
    case showing
}

/// The reader view in a browser window and in a private window
/// (docs/FEATURE-SPECS/READER-VIEW.md §3): the button, the View menu's item
/// and ⌥⌘R all come here. A reader belongs to a page: a tab or a private
/// window's tab, by the tab's id, with that page's engine.
extension BrowserViewModel {
    static let readerMenuKey: Character = "r"
    static let readerMenuModifiers: NSEvent.ModifierFlags = [.command, .option]

    // MARK: The page a command is for

    /// The page ⌥⌘R and the menu item act on: the key private window's, else the tab the window shows.
    private func readerPage(in window: SidebarWindowID?) -> (id: UUID, engine: (any WebEngine)?)? {
        if let privateWindow = keyPrivateWindow { return (privateWindow.selectedTabID, privateWindow.engine) }
        guard let tab = selectedTab(in: window) else { return nil }
        return (tab.id, focusedEngine(in: window))
    }

    /// The engine of the page a reader belongs to.
    private func readerEngine(forPage id: UUID) -> (any WebEngine)? {
        if let page = privateTab(withID: id) { return page.tab.engine }
        guard let tab = store.tab(withID: id) else { return nil }
        return engineHost.engine(forTabID: id, profileID: profileID(for: tab))
    }

    // MARK: The button and the menu item

    func readerButtonState(forPage id: UUID?, engine: (any WebEngine)?) -> ReaderButtonState {
        guard let id else { return .hidden }
        if reader.isShowing(id) { return .showing }
        if reader.opening.contains(id) { return .opening }
        guard let engine, engine is any ReaderScriptEvaluating else { return .hidden }
        return reader.availability(for: id, url: engine.currentURL) == .article ? .available : .hidden
    }

    func readerButtonState(for tab: Tab?, engine: (any WebEngine)?) -> ReaderButtonState {
        readerButtonState(forPage: tab?.id, engine: engine)
    }

    /// The menu item: on while a reader shows, or when the page is, or may be, an article.
    func canToggleReader(in window: SidebarWindowID?) -> Bool {
        guard let page = readerPage(in: window) else { return false }
        if reader.isShowing(page.id) { return true }
        guard let engine = page.engine, engine is any ReaderScriptEvaluating, !engine.isLoading else { return false }
        return reader.availability(for: page.id, url: engine.currentURL) != .notArticle
    }

    func readerMenuTitle(in window: SidebarWindowID?) -> String {
        readerPage(in: window).map { reader.isShowing($0.id) } == true ? "Hide Reader" : "Show Reader"
    }

    /// Asks a page that finished loading whether it looks like an article, without waiting for the answer.
    func detectReaderArticle(forPage id: UUID, engine: any WebEngine) {
        Task { @MainActor [weak self] in await self?.lookForReaderArticle(forPage: id, engine: engine) }
    }

    /// A page is on its way: it is loading, or a load was asked for and has not committed.
    /// An address the person asked for shows at once (`WebEngine.load`), while the document
    /// is still the page before, and the engine may not say "loading" yet (Chromium is
    /// handed the load on a later turn). A look in that moment would judge the old
    /// document under the new address.
    static func pageIsOnItsWay(_ engine: any WebEngine) -> Bool {
        engine.isLoading || engine.hasPendingLoad
    }

    /// One look at a page. A page that is on its way, or was unloaded, is not asked: what is
    /// known of it was the document before (`ReaderCenter.pageReloading`), and the page is
    /// asked when it has loaded. So every load is looked at afresh: a reload, and a tab
    /// opened again after an unload.
    @MainActor
    func lookForReaderArticle(forPage id: UUID, engine: any WebEngine) async {
        guard let evaluator = engine as? any ReaderScriptEvaluating else { return }
        if Self.pageIsOnItsWay(engine) || (engine as? TabDiscarding)?.isDiscarded == true { return reader.pageReloading(tabID: id) }
        guard !engine.isCrashed, let url = engine.currentURL, reader.wantsLook(for: id, url: url) else { return }
        await reader.detect(tabID: id, url: url, engine: evaluator, retryAfter: reader.lookRetry)
    }

    /// The look at a shown page, started by the page's own view (`ReaderLook`):
    /// `lookForReaderArticle`, and again after each of `pauses` while nothing has been
    /// learned (the page answered none of a look's asks). Before, a page too busy to say
    /// was never asked again: it had no button until its tab went somewhere else, though
    /// View › Show Reader opened its reader. It ends when the page has answered, loads
    /// again, or its task is cancelled (the view shows another page, or is gone).
    ///
    /// The view's task restarts when its page's key changes (a commit flips the address or the
    /// loading flag), which cancels a look still asking the page. That look then learns nothing,
    /// and before, the new task found the page "checking" and gave up at once: the page stayed
    /// unknown, with no button decided, until its key changed again (12-01, the 159 RC
    /// self-test). So a look first waits for one another task began, then asks itself if that
    /// one learned nothing. The wait ends with this task, and at `checkingWaitLimit`.
    @MainActor
    func keepLookingForReaderArticle(forPage id: UUID, engine: any WebEngine,
                                     pauses: [Duration] = ReaderScripts.lookAgainAfter) async {
        await waitForLookInProgress(forPage: id, engine: engine)
        await lookForReaderArticle(forPage: id, engine: engine)
        readerLookEnded(forShownPage: id, engine: engine)
        for pause in pauses {
            guard !Task.isCancelled, !Self.pageIsOnItsWay(engine), reader.wantsLook(for: id, url: engine.currentURL) else { return }
            try? await Task.sleep(for: pause)
            guard !Task.isCancelled else { return }
            await lookForReaderArticle(forPage: id, engine: engine)
            readerLookEnded(forShownPage: id, engine: engine)
        }
    }

    /// After a look at a shown page (only a shown page is looked at): an
    /// article on a site with "Always use Reader" opens in Reader; any other
    /// article may show the one-time hint.
    ///
    /// A private page shows no hint. The hint is shown once, and "once" is a
    /// mark in the app's settings: nothing is written down because of a page
    /// in a private window or tab, not even that one was an article.
    @MainActor
    func readerLookEnded(forShownPage id: UUID, engine: any WebEngine) {
        guard !Task.isCancelled, !Self.pageIsOnItsWay(engine), readerButtonState(forPage: id, engine: engine) == .available else { return }
        if openReaderByItselfIfAlways(forPage: id, engine: engine) { return }
        guard !isPrivatePage(id, engine: engine) else { return }
        showReaderButtonHintIfFirst()
    }

    // MARK: Always use Reader on a site

    /// Opens the page's reader with no click when its site has "Always use Reader",
    /// unless the person left this page's reader at this address. True when it opens.
    @discardableResult
    func openReaderByItselfIfAlways(forPage id: UUID, engine: any WebEngine) -> Bool {
        guard !reader.isShowing(id), !reader.opening.contains(id),
              reader.availability(for: id, url: engine.currentURL) == .article,
              reader.opensByItself(tabID: id, url: engine.currentURL) else { return false }
        return openReader(pageID: id, automatic: true)
    }

    /// The quick menu's switch can be offered: the reader is on a web page, not in a private window.
    /// A private window never adds a site (the rule names it, and lasts).
    func canSetAlwaysUseReader(forPage id: UUID?) -> Bool {
        guard let id, let url = reader.mounted(for: id)?.article.sourceURL, ReaderSiteRules.siteKey(for: url) != nil else { return false }
        return !isPrivatePage(id)
    }

    func alwaysUsesReader(forPage id: UUID?) -> Bool {
        reader.alwaysUsesReader(for: id.flatMap { reader.mounted(for: $0)?.article.sourceURL })
    }

    func setAlwaysUseReader(_ on: Bool, forPage id: UUID) {
        guard canSetAlwaysUseReader(forPage: id) else { return }
        reader.setAlwaysUseReader(on, forReaderOf: id)
    }

    /// The site the reader's switch names ("example.com").
    func readerSiteName(forPage id: UUID?) -> String? {
        ReaderSiteRules.siteKey(for: id.flatMap { reader.mounted(for: $0)?.article.sourceURL })
    }

    private func isPrivatePage(_ id: UUID) -> Bool {
        if privateTab(withID: id) != nil { return true }
        return readerEngine(forPage: id)?.pagePrompts.privateSession != nil
    }

    /// The same question of a page whose engine is in hand (the one its view shows).
    private func isPrivatePage(_ id: UUID, engine: any WebEngine) -> Bool {
        engine.pagePrompts.privateSession != nil || isPrivatePage(id)
    }

    // MARK: The one-time hint

    static let readerHintMessage = "This page can open in Reader: the page icon beside the address, or ⌥⌘R."
    static let readerHintDuration: TimeInterval = 8

    /// The first time a page that reads as an article is shown on this Mac:
    /// a Darni toast says where Reader is. Never again after that.
    func showReaderButtonHintIfFirst() {
        guard !reader.buttonHint.wasShown else { return }
        reader.buttonHint.markShown()
        showToast(Self.readerHintMessage, systemImage: "doc.plaintext", keycaps: ["⌥⌘R"], duration: Self.readerHintDuration)
    }

    /// The longest one look can take: its first ask and the asks after it, each with its time limit,
    /// its grace and the pause before it (`ReaderCenter.detect`), with room to spare.
    static var checkingWaitLimit: Duration {
        let first = Duration.milliseconds(Int(ReaderScripts.detectionTimeoutMS)) + .seconds(2)
        let again = Duration.milliseconds(Int(ReaderScripts.detectionRetryTimeoutMS)) + .seconds(4)
        return first + again * (ReaderScripts.detectionMaxAsks - 1) + .seconds(5)
    }

    /// Waits while another look is asking this page at its address (`ReaderCenter.Availability.checking`).
    @MainActor
    func waitForLookInProgress(forPage id: UUID, engine: any WebEngine, limit: Duration = BrowserViewModel.checkingWaitLimit) async {
        let clock = ContinuousClock(), deadline = clock.now + limit
        while !Task.isCancelled, clock.now < deadline,
              reader.availability(for: id, url: engine.currentURL) == .checking {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    func detectReaderArticle(for tab: Tab, engine: any WebEngine) {
        detectReaderArticle(forPage: tab.id, engine: engine)
    }

    // MARK: Pictures

    /// Which images a page's reader may load. The reader's page is not the
    /// page's Chromium profile, so a private window or a container shows none.
    func readerImageMode(forPage id: UUID, engine: any WebEngine) -> ReaderImageMode {
        let isPrivate = engine.pagePrompts.privateSession != nil || privateTab(withID: id) != nil
        let profile = engine.pagePrompts.profileID ?? store.tab(withID: id).map(profileID(for:))
        return ReaderImageRule.mode(isPrivate: isPrivate, isContainer: profile.map(store.isContainer) ?? false)
    }

    func readerImageMode(for tab: Tab, engine: any WebEngine) -> ReaderImageMode {
        readerImageMode(forPage: tab.id, engine: engine)
    }

    /// Whether opening this page's reader asks the page to load the article's
    /// lazy pictures first (`ReaderScripts.lazyPicturesSource`). Only
    /// `toggleReader` asks: the person's own opening, of the page they are
    /// looking at. A page put to sleep is not asked (it runs nothing until it
    /// is shown again), nor one whose reader shows no pictures.
    func readerAsksForLazyPictures(forPage id: UUID, engine: any WebEngine) -> Bool {
        let freezing = engine as? any TabFreezing
        let asleep = freezing?.isFreezeRequested == true || freezing?.isPageFrozen == true
        return ReaderLazyPictures.asksPage(images: readerImageMode(forPage: id, engine: engine), pageIsAsleep: asleep)
    }

    // MARK: Open and leave

    /// The menu item and ⌥⌘R: the reader of the page the key window shows.
    func toggleReader(in window: SidebarWindowID? = nil) {
        toggleReader(pageID: readerPage(in: window ?? store.keyWindowID)?.id)
    }

    func toggleReader(tabID: Tab.ID?) { toggleReader(pageID: tabID) }

    /// Opens the page's reader, or leaves it when it is open.
    func toggleReader(pageID: UUID?) {
        guard let pageID else { return }
        if reader.isShowing(pageID) {
            closeReader(pageID: pageID)
            return
        }
        openReader(pageID: pageID, automatic: false)
    }

    /// Opens the page's reader. `automatic`: "Always use Reader" opened it, so
    /// a page with no article to show says nothing (the person asked for nothing).
    /// False when it does not start (already open or opening, or the page is loading).
    @discardableResult
    func openReader(pageID: UUID, automatic: Bool) -> Bool {
        // Already on its way (the page may be loading its pictures): a second press changes nothing.
        guard !reader.opening.contains(pageID), !reader.isShowing(pageID) else { return false }
        guard let engine = readerEngine(forPage: pageID), let evaluator = engine as? any ReaderScriptEvaluating,
              let url = engine.currentURL, !engine.isLoading else { return false }
        let images = readerImageMode(forPage: pageID, engine: engine)
        let lazyPictures = readerAsksForLazyPictures(forPage: pageID, engine: engine)
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.reader.open(tabID: pageID, url: url, engine: evaluator, images: images,
                                           askingForLazyPictures: lazyPictures, currentURL: { engine.currentURL }) { [weak self] link, inNewTab in
                    self?.openReaderLink(link, fromPage: pageID, inNewTab: inNewTab)
                }
            } catch ReaderCenter.OpenError.abandoned, ReaderCenter.OpenError.alreadyOpening {
                // The tab is gone or shows another page, or its reader is already on its way: nothing to tell anyone.
            } catch _ where automatic {
                // Nobody asked: the page stays as it is, its button there to try.
            } catch ReaderCenter.OpenError.noArticle {
                self.showToast("No article to show in the reader", systemImage: "doc.plaintext")
            } catch {
                self.showToast("The reader could not open this page", systemImage: "doc.plaintext")
            }
        }
        return true
    }

    /// Leaves the reader: the page is as it was left, and takes the keyboard back.
    /// On a site with "Always use Reader" the reader stays closed for this page
    /// until it goes somewhere else.
    func closeReader(pageID: UUID) {
        guard let session = reader.session(for: pageID) else { return }
        reader.noteLeftByPerson(tabID: pageID, url: session.article.sourceURL)
        reader.close(tabID: pageID)
        (readerEngine(forPage: pageID) as? PageFocusing)?.focusPage()
    }

    func closeReader(tabID: Tab.ID) { closeReader(pageID: tabID) }

    // MARK: Links

    /// A link clicked in the reader: an ordinary web address only, opened as
    /// a link the page itself gave (never as a typed or trusted address). A
    /// plain click leaves the reader and loads it in the page's own engine;
    /// ⌘-click opens it as the page's "Open Link in New Tab" does (a tab of
    /// the page's own profile, or a window of the same private session) and
    /// the reader stays.
    func openReaderLink(_ url: URL, fromPage pageID: UUID, inNewTab: Bool) {
        guard ReaderLinkRule.allows(url), let engine = readerEngine(forPage: pageID) else { return }
        if inNewTab {
            openLinkInNewTab(url, from: engine.pagePrompts)
        } else {
            closeReader(pageID: pageID)
            engine.loadPageLink(url)
        }
    }

    func openReaderLink(_ url: URL, fromTab tabID: Tab.ID, inNewTab: Bool) {
        openReaderLink(url, fromPage: tabID, inNewTab: inNewTab)
    }
}

/// A link from the reader may be followed only if it is an ordinary web
/// address the shell's navigation policy admits for content from outside
/// Darni's own UI: http or https with a host, no user name or password.
enum ReaderLinkRule {
    static func allows(_ url: URL) -> Bool {
        NavigationURLPolicy.allows(url) && NavigationURLPolicy.isImportableWebPage(url)
    }
}

enum ReaderImageRule {
    static func mode(isPrivate: Bool, isContainer: Bool) -> ReaderImageMode {
        isPrivate || isContainer ? .off : .loadedByPage
    }
}
