import Foundation
import Observation
import SidebarModel

/// An engine that can run one of the reader's scripts in the reader's own
/// isolated world of the page it shows, and give back the script's answer
/// (JSON text). Chromium: `ReArcTabEvaluateScript` with the reader's world id.
protocol ReaderScriptEvaluating: AnyObject {
    @MainActor func evaluateReaderScript(_ source: String, timeoutMS: UInt32) async throws -> String
}

/// The readers that are open, which pages look like articles, and how the
/// reader looks (docs/FEATURE-SPECS/READER-VIEW.md §3). Nothing here is
/// written to disk but the appearance settings: an article lives in memory
/// while its reader is open and is gone when it closes.
@Observable
final class ReaderCenter {
    enum Availability: Equatable {
        case unknown, checking, article, notArticle
    }

    /// One open reader, over one tab's page. The page underneath is not touched.
    struct Session: Identifiable {
        let id = UUID()
        let tabID: UUID
        let article: ReaderArticle
        let page: ReaderPage
    }

    enum OpenError: Error, Equatable {
        case notReadable
        case noArticle
        case failed
        /// The tab went away, or went to another page, while its reader was being made: nothing to say to anyone.
        case abandoned
        /// The tab's reader is already being made: this asking changes nothing.
        case alreadyOpening
    }

    private(set) var sessions: [UUID: Session] = [:]
    /// Readers made whose page has not drawn yet: in the tab's card, unseen
    /// (`ReaderOverlayModifier`), so the page can draw before the reader is
    /// shown. To everything else the reader is still opening.
    private(set) var staged: [UUID: Session] = [:]
    /// The last answer for each tab, with the address it was given for.
    private var answers: [UUID: (url: URL, state: Availability)] = [:]
    /// Tabs whose "article" is from before their page last loaded (a reload, a tab opened
    /// again after an unload). It stays on show, so the button does not blink, and the
    /// page is asked again once it has loaded (`wantsLook`).
    @ObservationIgnored private var stale: Set<UUID> = []
    /// One number for each look at a tab's page. A look that is no longer the tab's latest
    /// (its page loaded again, was unloaded or went meanwhile) notes nothing.
    @ObservationIgnored private var looks: [UUID: Int] = [:]
    /// Times each tab's page has been asked whether it is an article (tests and the
    /// self-test: "the page was asked, and nobody but its own view asked it"). In memory
    /// only, and gone with the tab (`forget`).
    @ObservationIgnored private(set) var asks: [UUID: Int] = [:]
    /// Tabs whose article is being extracted now.
    private(set) var opening: Set<UUID> = []
    @ObservationIgnored private let store: ReaderAppearanceStore
    @ObservationIgnored private let siteRuleStore: ReaderSiteRuleStore
    @ObservationIgnored let buttonHint: ReaderButtonHintStore

    /// Font, text size, width and theme, kept in the app's settings: the look of
    /// every reader but those of the sites in `siteRules`, which have their own.
    /// A change shows in each of those open readers at once.
    var appearance: ReaderAppearance {
        didSet {
            guard appearance != oldValue else { return }
            store.save(appearance, replacing: oldValue)
            applyLooks()
        }
    }

    /// The sites the person asked to always read in Reader, each with its own look.
    private(set) var siteRules: ReaderSiteRules

    /// Pages whose reader the person left, at the address they left it on:
    /// "Always use Reader" does not open it again until the page goes somewhere else.
    @ObservationIgnored private var leftByPerson: [UUID: URL] = [:]

    init(defaults: UserDefaults = .standard) {
        store = ReaderAppearanceStore(defaults: defaults)
        siteRuleStore = ReaderSiteRuleStore(defaults: defaults)
        buttonHint = ReaderButtonHintStore(defaults: defaults)
        appearance = store.load()
        siteRules = siteRuleStore.load()
    }

    // MARK: Looks and "Always use Reader"

    /// The look of a reader of `url`: its site's own, or the app's.
    func look(forPageAt url: URL?) -> ReaderAppearance {
        siteRules.look(for: url) ?? appearance
    }

    /// The look of the tab's reader (shown or on its way).
    func look(forReaderOf tabID: UUID?) -> ReaderAppearance {
        look(forPageAt: tabID.flatMap { mounted(for: $0)?.article.sourceURL })
    }

    /// A change in a reader's menu: its site's look when the site has the rule, else the app's.
    func setLook(_ look: ReaderAppearance, forReaderOf tabID: UUID?) {
        let url = tabID.flatMap { mounted(for: $0)?.article.sourceURL }
        if siteRules.isOn(for: url) {
            siteRules.setLook(look, for: url)
            siteRuleStore.save(siteRules)
            applyLooks()
        } else {
            appearance = look
        }
    }

    func alwaysUsesReader(for url: URL?) -> Bool { siteRules.isOn(for: url) }

    /// Turns "Always use Reader" on or off for the site of the tab's reader.
    /// On, the site keeps the look its reader shows now.
    func setAlwaysUseReader(_ on: Bool, forReaderOf tabID: UUID) {
        guard let url = mounted(for: tabID)?.article.sourceURL else { return }
        if on {
            siteRules.turnOn(for: url, look: look(forPageAt: url))
        } else {
            siteRules.turnOff(for: url)
        }
        siteRuleStore.save(siteRules)
        applyLooks()
    }

    /// Settings: the site no longer opens in Reader by itself, and its readers take the app's look.
    func removeAlwaysUseReader(site: String) {
        siteRules.turnOff(site: site)
        siteRuleStore.save(siteRules)
        applyLooks()
    }

    /// Clear Browsing Data with its Reader tick on: every site and its look go,
    /// and the open readers take the app's look. The number of sites it took.
    @discardableResult
    func forgetAllSiteRules() -> Int {
        let count = siteRules.sites.count
        guard count > 0 else { return 0 }
        siteRules = ReaderSiteRules()
        siteRuleStore.save(siteRules)
        applyLooks()
        return count
    }

    /// Each open reader shows its own look.
    private func applyLooks() {
        for session in Array(sessions.values) + Array(staged.values) {
            session.page.applyAppearance(look(forPageAt: session.article.sourceURL))
        }
    }

    /// The person left the tab's reader at `url`.
    func noteLeftByPerson(tabID: UUID, url: URL?) {
        leftByPerson[tabID] = url
    }

    /// Whether "Always use Reader" may open the tab's reader at `url` by itself:
    /// the site has the rule, and the person did not leave its reader at this address.
    func opensByItself(tabID: UUID, url: URL?) -> Bool {
        guard let url, siteRules.isOn(for: url) else { return false }
        return leftByPerson[tabID] != url
    }

    // MARK: Is it an article?

    func availability(for tabID: UUID, url: URL?) -> Availability {
        guard let url, ReaderURLPolicy.isReadable(url) else { return .notArticle }
        guard let answer = answers[tabID], answer.url == url else { return .unknown }
        return answer.state
    }

    /// How long a look waits before it asks a page again (a test shortens it).
    @ObservationIgnored var lookRetry: Duration = .seconds(2)

    /// Whether the page is to be asked: nothing is known of this address, or what is known
    /// is from before the page last loaded. False while it is being asked.
    func wantsLook(for tabID: UUID, url: URL?) -> Bool {
        guard let url, ReaderURLPolicy.isReadable(url) else { return false }
        guard let answer = answers[tabID], answer.url == url else { return true }
        return stale.contains(tabID)
    }

    /// The tab's page is loading again, or was unloaded: what was known was the document
    /// before. An "article" stays on show until the page that comes has answered; anything
    /// else is forgotten, so a page judged before it had built itself is judged again. A
    /// look still running was the old document's and notes nothing.
    ///
    /// Before this an address was asked once for as long as its tab showed it: after an
    /// unload and after ⌘R the answer was whatever the last look had left (1615 clips: an
    /// article with no button until View › Show Reader was chosen).
    func pageReloading(tabID: UUID) {
        looks[tabID, default: 0] += 1
        guard let answer = answers[tabID] else { return }
        if answer.state == .article {
            stale.insert(tabID)
        } else {
            answers[tabID] = nil
            stale.remove(tabID)
        }
    }

    /// One look: asks the page whether it is an article. A page still building itself when
    /// it finished loading is asked a second time a moment later. A page too busy to answer
    /// in time (a heavy long read just after loading) is not taken for "not an article": it
    /// is asked again with a longer wait, and if it never answers its address stays unknown
    /// (`wantsLook`), so the next look asks again (`BrowserViewModel.keepLookingForReaderArticle`).
    /// A page known as an article from before it loaded again keeps that until it says no.
    @MainActor
    func detect(tabID: UUID, url: URL, engine: any ReaderScriptEvaluating,
                retryAfter delay: Duration = .seconds(2)) async {
        guard wantsLook(for: tabID, url: url) else { return }
        let look = (looks[tabID] ?? 0) + 1
        looks[tabID] = look
        let known = stale.remove(tabID) != nil && answers[tabID]?.url == url && answers[tabID]?.state == .article
        if !known { answers[tabID] = (url, .checking) }
        // Still the tab's latest look, at the address it was begun for.
        @MainActor func current() -> Bool { looks[tabID] == look && answers[tabID]?.url == url }
        asks[tabID, default: 0] += 1
        var answer = await probe(engine, timeoutMS: ReaderScripts.detectionTimeoutMS)
        var asked = 1
        // A "no" is asked once more; a page that did not answer, up to twice more.
        while answer != .article, !Task.isCancelled, delay > .zero, current(),
              asked < (answer == .noAnswer ? ReaderScripts.detectionMaxAsks : 2) {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, current() else { break }
            asks[tabID, default: 0] += 1
            answer = await probe(engine, timeoutMS: ReaderScripts.detectionRetryTimeoutMS)
            asked += 1
        }
        // The tab moved on or loaded again while the page was asked: the answer is for a page no longer shown.
        guard current() else { return }
        switch answer {
        case .article:
            answers[tabID] = (url, .article)
        case .notArticle where !Task.isCancelled:
            answers[tabID] = (url, .notArticle)
        case .notArticle, .noAnswer:
            // Nothing learned: an article known from before stays, to be asked again; else the address is unknown.
            if known { stale.insert(tabID) } else { answers[tabID] = nil }
        }
    }

    enum DetectionAnswer: Equatable {
        case article, notArticle
        /// The script failed or timed out: the page said nothing either way.
        case noAnswer
    }

    @MainActor
    private func probe(_ engine: any ReaderScriptEvaluating, timeoutMS: UInt32) async -> DetectionAnswer {
        guard let source = try? ReaderScripts.detection() else { return .notArticle }
        guard let json = await Self.answer(of: engine, to: source, timeoutMS: timeoutMS) else { return .noAnswer }
        return ReaderExtraction.looksLikeArticle(json: json) ? .article : .notArticle
    }

    /// The engine's answer to a script; nil when it failed, timed out, or never came back
    /// at all. An engine dropped with a script still running (an unloaded tab's) may never
    /// answer, and a look must end: `grace` after the engine's own time limit it does.
    @MainActor
    static func answer(of engine: any ReaderScriptEvaluating, to source: String, timeoutMS: UInt32,
                       grace: Duration = .seconds(2)) async -> String? {
        let once = OneAnswer()
        return await withCheckedContinuation { (continuation: CheckedContinuation<String?, Never>) in
            once.continuation = continuation
            Task { @MainActor in once.give(try? await engine.evaluateReaderScript(source, timeoutMS: timeoutMS)) }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(Int(timeoutMS)) + grace)
                once.give(nil)
            }
        }
    }

    /// Resumes its continuation once, with whichever answer comes first.
    private final class OneAnswer {
        var continuation: CheckedContinuation<String?, Never>?
        func give(_ value: String?) {
            continuation?.resume(returning: value)
            continuation = nil
        }
    }

    // MARK: Open and close

    func session(for tabID: UUID) -> Session? { sessions[tabID] }
    func isShowing(_ tabID: UUID) -> Bool { sessions[tabID] != nil }
    /// The reader in the tab's card: the one shown, or the one waiting unseen for its page to draw.
    func mounted(for tabID: UUID) -> Session? { sessions[tabID] ?? staged[tabID] }

    /// Waits until a reader's page has drawn its article (`ReaderPage.whenDrawn`); a test puts its own wait here.
    @ObservationIgnored var pageDrawn: @MainActor (ReaderPage) async -> Void = { await $0.whenDrawn() }

    /// The toolbar's colour over a page: the reader theme's while a reader
    /// shows there, else the page's own (NIGHT-1125 bug 6: the strip kept the
    /// site's colour above the reader).
    func toolbarTint(forPage id: UUID?, pageColor: PageColor?, isDark: Bool) -> PageColor? {
        guard let id, isShowing(id) else { return pageColor }
        return look(forReaderOf: id).backgroundColor(isDark: isDark)
    }

    /// Extracts the page's article and opens its reader. `url` is the address
    /// the engine reports, never one the page's script gave. `onLink` gets a
    /// link the person clicked in the reader.
    ///
    /// `askingForLazyPictures` is for the person's own opening of the reader
    /// (`BrowserViewModel.toggleReader`) and for nothing else: the page is
    /// first asked to load the article's pictures it was keeping for later,
    /// and the reader waits a moment for them (`loadLazyPictures`).
    ///
    /// `currentURL` gives the address the page shows now. Reading the article
    /// takes a moment (with pictures to wait for, up to three seconds more): a
    /// page that went somewhere else meanwhile, or whose tab was closed, gets no reader.
    ///
    /// The reader is shown once its own page has drawn the article, not before:
    /// until then it is in the tab's card unseen (`staged`), the tab's page stays
    /// in view, and the reader is still opening (the button pulses). So it opens
    /// straight to its text, never to an empty page. A reader whose page never
    /// gets the article (`ReaderPage.Drawn.never`) is not shown at all: the
    /// opening fails, as it does when the article cannot be read out of the page.
    @MainActor
    @discardableResult
    func open(tabID: UUID, url: URL, engine: any ReaderScriptEvaluating, images: ReaderImageMode,
              askingForLazyPictures: Bool = false, currentURL: (@MainActor () -> URL?)? = nil,
              onLink: @escaping (URL, Bool) -> Void) async throws -> Session {
        guard ReaderURLPolicy.isReadable(url) else { throw OpenError.notReadable }
        if let existing = sessions[tabID] { return existing }
        guard !opening.contains(tabID) else { throw OpenError.alreadyOpening }
        opening.insert(tabID)
        defer { opening.remove(tabID) }
        lastLazyPictureLoad = LazyPictureLoad()
        @MainActor func stillWanted() -> Bool { opening.contains(tabID) && (currentURL.map { $0() == url } ?? true) }
        // A reader that shows no pictures (a private window's, a container's) asks for none.
        if askingForLazyPictures, images == .loadedByPage {
            await loadLazyPictures(engine)
            guard stillWanted() else { throw OpenError.abandoned }
        }
        let json: String
        do {
            json = try await engine.evaluateReaderScript(try ReaderScripts.extraction(), timeoutMS: ReaderScripts.extractionTimeoutMS)
        } catch {
            throw stillWanted() ? OpenError.failed : OpenError.abandoned
        }
        // The answer is the page's that was asked: nothing of it is kept for a page that has gone.
        guard stillWanted() else { throw OpenError.abandoned }
        let article: ReaderArticle
        do {
            article = try ReaderExtraction.article(json: json, pageURL: url, images: images)
        } catch ReaderExtractionError.noArticle {
            answers[tabID] = (url, .notArticle)
            stale.remove(tabID)
            throw OpenError.noArticle
        } catch {
            throw OpenError.failed
        }
        answers[tabID] = (url, .article)
        stale.remove(tabID)
        let session = makeSession(article, tabID: tabID, onLink: onLink)
        staged[tabID] = session
        await pageDrawn(session.page)
        guard staged[tabID]?.id == session.id, stillWanted() else {
            if staged[tabID]?.id == session.id { staged[tabID] = nil }
            discard(session)
            throw OpenError.abandoned
        }
        // Its page never had the article to draw (`ReaderPage.Drawn.never`): an empty reader
        // is not shown. The tab's page, which never left the view, stays.
        guard session.page.drawn != .never else {
            staged[tabID] = nil
            discard(session)
            throw OpenError.failed
        }
        // Shown before it leaves `staged`, in one turn: the card keeps the same reader, now seen.
        sessions[tabID] = session
        staged[tabID] = nil
        return session
    }

    /// What the last opening asked a page for, and how it ended (tests and the self-test).
    struct LazyPictureLoad: Equatable {
        /// Pictures the page was asked to load.
        var asked = 0
        /// Of those, the ones that had not arrived when the reader stopped waiting.
        var leftWaiting = 0
        /// Times the page was asked whether they had arrived.
        var looks = 0
    }

    @ObservationIgnored private(set) var lastLazyPictureLoad = LazyPictureLoad()

    /// Asks the page to load its own lazy article pictures (`ReaderScripts.lazyPicturesSource`),
    /// then waits until they have arrived or failed, `ReaderScripts.lazyPictureWait` at most.
    /// Nothing here can fail an opening: with no answer the reader goes on at once
    /// and shows what the page had loaded, as it always did.
    @MainActor
    private func loadLazyPictures(_ engine: any ReaderScriptEvaluating) async {
        var load = LazyPictureLoad()
        defer { lastLazyPictureLoad = load }
        guard let source = try? ReaderScripts.lazyPictures(),
              let answer = try? await engine.evaluateReaderScript(source, timeoutMS: ReaderScripts.lazyPicturesTimeoutMS) else { return }
        load.asked = ReaderLazyPictures.asked(json: answer)
        guard load.asked > 0 else { return }
        load.leftWaiting = load.asked
        let deadline = ContinuousClock.now + ReaderScripts.lazyPictureWait
        while load.leftWaiting > 0 {
            try? await Task.sleep(for: ReaderScripts.lazyPicturePoll)
            let last = ContinuousClock.now >= deadline
            load.looks += 1
            guard let answer = try? await engine.evaluateReaderScript(ReaderScripts.lazyPicturesWaiting(last: last),
                                                                      timeoutMS: ReaderScripts.lazyPicturePollTimeoutMS) else { return }
            load.leftWaiting = ReaderLazyPictures.waiting(json: answer)
            if last { return }
        }
    }

    /// Shows a reader on an article already made, at once (tests).
    @discardableResult
    func show(_ article: ReaderArticle, tabID: UUID, onLink: @escaping (URL, Bool) -> Void) -> Session {
        let session = makeSession(article, tabID: tabID, onLink: onLink)
        sessions[tabID] = session
        return session
    }

    /// A reader on `article`, its page loading.
    private func makeSession(_ article: ReaderArticle, tabID: UUID, onLink: @escaping (URL, Bool) -> Void) -> Session {
        let page = ReaderPage()
        page.onLink = onLink
        page.show(article, appearance: look(forPageAt: article.sourceURL))
        return Session(tabID: tabID, article: article, page: page)
    }

    private func discard(_ session: Session) {
        session.page.onLink = nil
        session.page.webView.stopLoading()
    }

    /// Leaves the reader. The page underneath was never changed, so it is as it was left.
    func close(tabID: UUID) {
        guard let session = sessions.removeValue(forKey: tabID) else { return }
        discard(session)
    }

    /// The tab shows another address now: its reader, made from the old one, closes.
    func pageChanged(tabID: UUID, url: URL?) {
        guard let session = sessions[tabID], session.article.sourceURL != url else { return }
        close(tabID: tabID)
    }

    /// A tab is gone: its reader and its answer go with it, and so does a reader still being made.
    func forget(tabID: UUID) {
        close(tabID: tabID)
        if let waiting = staged.removeValue(forKey: tabID) { discard(waiting) }
        answers[tabID] = nil
        stale.remove(tabID)
        leftByPerson[tabID] = nil
        asks[tabID] = nil
        // Not reset: a look still running must not match a later one's number.
        looks[tabID, default: 0] += 1
        opening.remove(tabID)
    }
}
