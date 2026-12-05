import XCTest
@testable import SidebarModel

/// Links from other apps, the parts the Mac and iOS share (security ruling 2026-12-05): which
/// links may open, the flood guard and its counting, and when a link's address becomes its tab's.
final class IncomingLinksModelTests: XCTestCase {
    private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

    // MARK: - SlidingWindowCount

    func testTheCountKeepsOnlyTheWindowAndTheNewestLimit() {
        var count = SlidingWindowCount(limit: 3, window: 10)
        XCTAssertEqual(count.count(at: start), 0)
        for second in 0 ..< 5 { count.record(at: start.addingTimeInterval(Double(second))) }
        XCTAssertEqual(count.times.count, 3, "never more than the limit is kept")
        XCTAssertEqual(count.times.first, start.addingTimeInterval(2), "the oldest go first")
        XCTAssertTrue(count.isFull(at: start.addingTimeInterval(5)))
        XCTAssertEqual(count.count(at: start.addingTimeInterval(12.5)), 2, "a time 10 s old has left the window")
        XCTAssertFalse(count.isFull(at: start.addingTimeInterval(12.5)))
        XCTAssertEqual(count.count(at: start.addingTimeInterval(14)), 0)
        XCTAssertEqual(count.latest, nil)
    }

    func testATimeLaterThanNowDoesNotCount() {
        var count = SlidingWindowCount(limit: 2, window: 10)
        count.record(at: start.addingTimeInterval(60))
        XCTAssertEqual(count.count(at: start), 0, "a clock set back does not hold the count full")
        count.record(at: start)
        count.reset()
        XCTAssertEqual(count.count(at: start), 0)
    }

    /// The extension cap now counts with the same helper: 10 open, the 11th is declined, the
    /// declined ones count (a client that keeps retrying stays declined), and it is let in again
    /// once it has been quiet for the window.
    func testTheExtensionTabCapKeepsItsRulesOnTheSharedCount() {
        var rate = ExtensionTabRate()
        let profile = UUID()
        for second in 0 ..< ExtensionTabRate.limit {
            XCTAssertEqual(rate.ask(by: "x", in: profile, at: start.addingTimeInterval(Double(second) * 0.1)), .open)
        }
        XCTAssertEqual(rate.ask(by: "x", in: profile, at: start.addingTimeInterval(1)), .decline(firstOfBurst: true))
        XCTAssertEqual(rate.ask(by: "x", in: profile, at: start.addingTimeInterval(9)), .decline(firstOfBurst: false))
        XCTAssertEqual(rate.ask(by: "y", in: profile, at: start.addingTimeInterval(9)), .open, "another extension has its own count")
        // Retrying ten times a second keeps it declined: the declined requests fill the window as
        // the first ones leave it.
        for step in 1 ... 50 {
            XCTAssertEqual(rate.ask(by: "x", in: profile, at: start.addingTimeInterval(9 + Double(step) * 0.1)), .decline(firstOfBurst: false),
                           "retry \(step)")
        }
        XCTAssertEqual(rate.ask(by: "x", in: profile, at: start.addingTimeInterval(30)), .open, "quiet for the window: let in again")
    }

    // MARK: - Which links open

    func testOnlyWebLinksWithAHostAndTheMacsFilesAreAdmitted() throws {
        func url(_ text: String) throws -> URL { try XCTUnwrap(URL(string: text)) }
        XCTAssertTrue(ExternalLinkRouting.admits(try url("https://example.com/a"), allowsFiles: true))
        XCTAssertTrue(ExternalLinkRouting.admits(try url("HTTP://example.com"), allowsFiles: false))
        XCTAssertFalse(ExternalLinkRouting.admits(try url("http:example"), allowsFiles: true), "no host")
        XCTAssertFalse(ExternalLinkRouting.admits(try url("https://"), allowsFiles: true), "no host")
        XCTAssertTrue(ExternalLinkRouting.admits(URL(fileURLWithPath: "/tmp/page.html"), allowsFiles: true), "the Mac opens its file types")
        XCTAssertFalse(ExternalLinkRouting.admits(URL(fileURLWithPath: "/tmp/page.html"), allowsFiles: false), "iOS opens no files")
        for text in ["javascript:alert(1)", "data:text/html,hi", "ftp://example.com/", "mailto:a@example.com", "about:blank",
                     "chrome://settings", "darni://x"] {
            XCTAssertFalse(ExternalLinkRouting.admits(try url(text), engine: [.trustedWebUI, .viewSource, .dailyWebUI], allowsFiles: true), text)
        }
        XCTAssertEqual(ExternalLinkRouting.refusedNotice, "Darni only opens web links")
    }

    func testARefusedLinkRoutesNowhere() throws {
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        let route = ExternalLinkRouting.route(try XCTUnwrap(URL(string: "http:example")), destination: .activeSpace, in: store)
        XCTAssertEqual(route, .rejected)
    }

    /// The same link again while its window or tab still waits for the page: that one is
    /// focused, not a second one made (its saved address is still the empty page).
    func testTheSameLinkAgainFocusesTheWindowOrTabWaitingForIt() throws {
        let store = SidebarStore(spaces: [Space(name: "Main", sortRank: "a")])
        let link = try XCTUnwrap(URL(string: "https://example.com/news"))
        let window = store.createLittleArcWindow(url: IncomingLinkCommit.noPageYet, title: "Little Darni")
        XCTAssertEqual(ExternalLinkRouting.route(link, destination: .littleArc, in: store), .littleArc(link, profileID: store.activeProfileID))
        XCTAssertEqual(ExternalLinkRouting.route(link, destination: .littleArc, in: store, waitingLinks: [window.id: link]),
                       .focusLittleArc(window.id))

        let tab = store.addTab(kind: .today, title: IncomingLinkCommit.tabTitle, url: IncomingLinkCommit.noPageYet)
        XCTAssertEqual(ExternalLinkRouting.route(link, destination: .activeSpace, in: store), .newTab(link, spaceID: store.activeSpaceID))
        XCTAssertEqual(ExternalLinkRouting.route(link, destination: .activeSpace, in: store, waitingLinks: [tab.id: link]), .focusTab(tab.id))
        let other = try XCTUnwrap(URL(string: "https://example.com/other"))
        XCTAssertEqual(ExternalLinkRouting.route(other, destination: .activeSpace, in: store, waitingLinks: [tab.id: link]),
                       .newTab(other, spaceID: store.activeSpaceID))
    }

    // MARK: - The flood guard

    private func links(_ count: Int, from first: Int = 0) -> [URL] {
        (first ..< first + count).map { URL(string: "https://example.com/\($0)")! }
    }

    func testFiveLinksOpenAndTheNextWaitsForTheQuestion() {
        var flood = ExternalLinkFlood()
        for link in links(ExternalLinkFlood.limit) { XCTAssertEqual(flood.admit(link, at: start), .open) }
        XCTAssertNil(flood.held)
        let sixth = links(1, from: 5)[0]
        XCTAssertEqual(flood.admit(sixth, at: start.addingTimeInterval(9)), .held)
        XCTAssertEqual(flood.held?.urls, [sixth])
        XCTAssertEqual(flood.held?.title, "Open 1 more link?")
        XCTAssertEqual(flood.admit(links(1, from: 6)[0], at: start.addingTimeInterval(30)), .held,
                       "while the question waits every link joins it, however late")
        XCTAssertEqual(flood.held?.title, "Open 2 more links?")
    }

    func testFiveLinksTenSecondsApartAllOpen() {
        var flood = ExternalLinkFlood()
        for (index, link) in links(12).enumerated() {
            XCTAssertEqual(flood.admit(link, at: start.addingTimeInterval(Double(index) * 2.5)), .open, "link \(index)")
        }
    }

    func testAtMostFiftyWaitAndLaterOnesAreDropped() {
        var flood = ExternalLinkFlood()
        var admissions: [ExternalLinkFlood.Admission] = []
        for link in links(60) { admissions.append(flood.admit(link, at: start)) }
        XCTAssertEqual(admissions.filter { $0 == .open }.count, 5)
        XCTAssertEqual(admissions.filter { $0 == .held }.count, ExternalLinkFlood.mostHeld)
        XCTAssertEqual(admissions.filter { $0 == .dropped }.count, 5)
        XCTAssertEqual(flood.held?.urls, Array(links(50, from: 5)), "the first fifty after the five, in order")
        XCTAssertEqual(flood.held?.title, "Open 50 more links?")
    }

    func testOpenOpensEveryHeldLinkAndStartsTheCountAgain() {
        var flood = ExternalLinkFlood()
        for link in links(8) { _ = flood.admit(link, at: start) }
        let id = flood.held?.id
        XCTAssertNotNil(id)
        XCTAssertEqual(flood.takeHeld(open: true), links(3, from: 5))
        XCTAssertNil(flood.held)
        XCTAssertEqual(flood.takeHeld(open: true), [], "answered once")
        for link in links(5, from: 20) { XCTAssertEqual(flood.admit(link, at: start.addingTimeInterval(1)), .open) }
        XCTAssertEqual(flood.admit(links(1, from: 30)[0], at: start.addingTimeInterval(1)), .held)
        XCTAssertNotEqual(flood.held?.id, id, "a new burst is a new question")
    }

    func testDontOpenDropsTheHeldLinksAndTheBurstAsksAgain() {
        var flood = ExternalLinkFlood()
        for link in links(7) { _ = flood.admit(link, at: start) }
        XCTAssertEqual(flood.takeHeld(open: false), [])
        XCTAssertNil(flood.held)
        XCTAssertEqual(flood.admit(links(1, from: 9)[0], at: start.addingTimeInterval(2)), .held, "the same burst asks again")
        _ = flood.takeHeld(open: false)
        XCTAssertEqual(flood.admit(links(1, from: 10)[0], at: start.addingTimeInterval(11)), .open, "the burst is over")
    }

    func testTheBurstCountsWhatItDropped() {
        var flood = ExternalLinkFlood()
        for link in links(60) { _ = flood.admit(link, at: start) }
        XCTAssertEqual(flood.held?.urls.count, 50)
        XCTAssertEqual(flood.held?.dropped, 5)
        XCTAssertEqual(flood.held?.notOpened, 55)
        XCTAssertEqual(ExternalLinkFlood.Held.notOpenedNotice(55), "55 links weren't opened")
        XCTAssertEqual(ExternalLinkFlood.Held.notOpenedNotice(1), "1 link wasn't opened")
    }

    func testTheQuestionsWords() {
        XCTAssertEqual(ExternalLinkFlood.Held.message, "Another app is sending a lot of links. Darni held these back.")
        XCTAssertEqual(ExternalLinkFlood.Held.openTitle, "Open")
        XCTAssertEqual(ExternalLinkFlood.Held.dontOpenTitle, "Don't Open")
    }

    // MARK: - The address at commit

    func testALinksAddressIsTakenOnlyFromItsPagesCommit() throws {
        let link = try XCTUnwrap(URL(string: "https://example.com/a"))
        let final = try XCTUnwrap(URL(string: "https://example.com/final"))
        let blank = IncomingLinkCommit.noPageYet
        XCTAssertEqual(blank.absoluteString, "about:blank")
        XCTAssertEqual(IncomingLinkCommit.tabTitle, "New Tab")

        XCTAssertEqual(IncomingLinkCommit.decide(link: nil, saved: blank, committed: link, isErrorPage: false), .notWaiting)
        XCTAssertEqual(IncomingLinkCommit.decide(link: link, saved: blank, committed: nil, isErrorPage: false), .keepWaiting)
        XCTAssertEqual(IncomingLinkCommit.decide(link: link, saved: blank, committed: blank, isErrorPage: false), .keepWaiting,
                       "the empty first document, or a load that ended with no page")
        XCTAssertEqual(IncomingLinkCommit.decide(link: link, saved: blank, committed: link, isErrorPage: true), .keepWaiting,
                       "an error page at the link's address saves nothing")
        XCTAssertEqual(IncomingLinkCommit.decide(link: link, saved: blank, committed: link, isErrorPage: false), .takeAddress)
        XCTAssertEqual(IncomingLinkCommit.decide(link: link, saved: blank, committed: final, isErrorPage: false), .takeAddress,
                       "a redirect: the page it ends on")
        XCTAssertEqual(IncomingLinkCommit.decide(link: link, saved: final, committed: link, isErrorPage: true), .notWaiting,
                       "the tab took another address since (the person typed one): no longer the link's")
    }
}
