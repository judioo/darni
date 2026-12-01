import XCTest
@testable import SidebarModel

/// The reader's header says the title and the site once each (1615 clips, on a
/// magazine's feature): no site's name after the title, no second headline in
/// the article, no caption that only repeats it.
final class ReaderTidyTests: XCTestCase {
    private func p(_ text: String) -> ReaderNode { .element(ReaderElement(.p, children: [.text(text)])) }
    private func h(_ tag: ReaderTag, _ text: String) -> ReaderNode { .element(ReaderElement(tag, children: [.text(text)])) }
    private func figure(caption: String?) -> ReaderNode {
        var image = ReaderElement(.img)
        image.src = "https://pictures.example/mill.png"
        var children: [ReaderNode] = [.element(image)]
        if let caption { children.append(.element(ReaderElement(.figcaption, children: [.text(caption)]))) }
        return .element(ReaderElement(.figure, children: children))
    }

    // MARK: The site's name after the title

    func testTheSitesNameAfterABarIsLeftOffTheTitle() {
        XCTAssertEqual(ReaderTidy.headline("The Tide Mill | The Coastal Review", siteName: "The Coastal Review", host: "coastalreview.example"), "The Tide Mill")
        // Case, spacing and punctuation of the name do not matter.
        XCTAssertEqual(ReaderTidy.headline("The Tide Mill  |  the coastal-review", siteName: "The Coastal Review", host: nil), "The Tide Mill")
    }

    func testOtherSeparatorsCount() {
        for separator in ["-", "–", "—", "·", "•", "»", "::", "/"] {
            XCTAssertEqual(ReaderTidy.headline("The Tide Mill \(separator) The Coastal Review", siteName: "The Coastal Review", host: nil), "The Tide Mill",
                           "after \(separator)")
        }
    }

    /// A hyphen inside the title is not a separator, and the title's own words are kept.
    func testATitleWithItsOwnHyphensKeepsThem() {
        XCTAssertEqual(ReaderTidy.headline("The Fleet-Winged Ghosts of the North | The Coastal Review", siteName: "The Coastal Review", host: nil),
                       "The Fleet-Winged Ghosts of the North")
        XCTAssertEqual(ReaderTidy.headline("Sense - and Sensibility", siteName: "The Coastal Review", host: nil), "Sense - and Sensibility")
    }

    func testASuffixThatIsNotTheSitesNameStays() {
        XCTAssertEqual(ReaderTidy.headline("The Tide Mill | Part Two", siteName: "The Coastal Review", host: "coastalreview.example"), "The Tide Mill | Part Two")
        XCTAssertEqual(ReaderTidy.headline("The Tide Mill", siteName: "The Coastal Review", host: nil), "The Tide Mill")
        XCTAssertEqual(ReaderTidy.headline("The Tide Mill | The Coastal Review", siteName: nil, host: nil), "The Tide Mill | The Coastal Review")
    }

    /// Without a name from the page, the host's own name counts.
    func testTheHostsNameCountsAsTheSites() {
        XCTAssertEqual(ReaderTidy.headline("The Tide Mill | Coastal Review", siteName: nil, host: "www.coastalreview.org"), "The Tide Mill")
        XCTAssertEqual(ReaderTidy.headline("The Tide Mill - coastalreview.org", siteName: nil, host: "coastalreview.org"), "The Tide Mill")
        XCTAssertEqual(ReaderTidy.headline("The Tide Mill | Coastal Review", siteName: nil, host: "other.example"), "The Tide Mill | Coastal Review")
    }

    func testATitleThatIsOnlyTheSitesNameStays() {
        XCTAssertEqual(ReaderTidy.headline("The Coastal Review", siteName: "The Coastal Review", host: nil), "The Coastal Review")
        XCTAssertEqual(ReaderTidy.headline(" | The Coastal Review", siteName: "The Coastal Review", host: nil), " | The Coastal Review")
    }

    /// A site's name with a separator of its own is matched whole.
    func testASitesNameWithABarInIt() {
        XCTAssertEqual(ReaderTidy.headline("The Tide Mill | News | Views", siteName: "News | Views", host: nil), "The Tide Mill")
        XCTAssertEqual(ReaderTidy.headline("The Tide Mill | Features | The Coastal Review", siteName: "The Coastal Review", host: nil),
                       "The Tide Mill | Features")
    }

    // MARK: The headline said again

    func testAHeadingThatRepeatsTheTitleNearTheTopIsLeftOut() {
        let body = [figure(caption: "The mill at low water."), p("The mill at low water. Photo by A. Tidewater"), h(.h2, "The Tide Mill"),
                    p("A mill that keeps the sea's hours."), p("The mill at Carrow stands where the river meets the tide.")]
        let tidy = ReaderTidy.withoutRepeatedHeadline(body, title: "The Tide Mill")
        XCTAssertEqual(tidy.count, body.count - 1)
        XCTAssertFalse(ReaderHTML.fragment(for: tidy).contains("<h2>"))
        XCTAssertTrue(ReaderHTML.fragment(for: tidy).contains("A mill that keeps the sea"))
    }

    func testCaseSpacingAndPunctuationDoNotHideARepeat() {
        let body = [h(.h2, "  the tide-mill.  "), p("Text.")]
        XCTAssertEqual(ReaderTidy.withoutRepeatedHeadline(body, title: "The Tide Mill"), [p("Text.")])
        let paragraph = [p("The Tide Mill"), p("Text.")]
        XCTAssertEqual(ReaderTidy.withoutRepeatedHeadline(paragraph, title: "The Tide Mill"), [p("Text.")])
    }

    func testACaptionThatOnlyRepeatsTheHeadlineIsLeftOutAndItsPictureStays() {
        let body = [figure(caption: "The Tide Mill"), p("Text.")]
        let tidy = ReaderTidy.withoutRepeatedHeadline(body, title: "The Tide Mill")
        XCTAssertEqual(tidy, [figure(caption: nil), p("Text.")])
        // Wherever the figure is.
        let late = (0..<12).map { p("Paragraph \($0).") } + [figure(caption: "The Tide Mill")]
        XCTAssertEqual(ReaderTidy.withoutRepeatedHeadline(late, title: "The Tide Mill").last, figure(caption: nil))
    }

    func testAHeadingOrCaptionWithMoreToSayStays() {
        let body = [figure(caption: "The Tide Mill at low water"), h(.h2, "The Tide Mill, again"), p("The Tide Mill is old."), p("Text.")]
        XCTAssertEqual(ReaderTidy.withoutRepeatedHeadline(body, title: "The Tide Mill"), body)
    }

    /// Far into the article a heading that is the title's words is a section of its own.
    func testARepeatFarIntoTheArticleStays() {
        let body = (0..<ReaderTidy.leadingBlocks).map { p("Paragraph \($0).") } + [h(.h2, "The Tide Mill"), p("Text.")]
        XCTAssertEqual(ReaderTidy.withoutRepeatedHeadline(body, title: "The Tide Mill"), body)
    }

    func testATitleTooShortToCompareLeavesTheArticleAlone() {
        let body = [h(.h2, "Go"), p("Text.")]
        XCTAssertEqual(ReaderTidy.withoutRepeatedHeadline(body, title: "Go"), body)
        XCTAssertEqual(ReaderTidy.withoutRepeatedHeadline(body, title: "—"), body)
    }

    // MARK: Through the extraction

    private func answer(title: String, siteName: String?, content: [Any]) -> String {
        var object: [String: Any] = ["ok": true, "title": title, "content": ["t": "div", "c": content], "loaded": []]
        if let siteName { object["siteName"] = siteName }
        return String(data: try! JSONSerialization.data(withJSONObject: object), encoding: .utf8)!
    }

    func testTheExtractionGivesTheHeadlineOnceAndTheSiteOnce() throws {
        let text = String(repeating: "The mill at Carrow stands where the river meets the tide. ", count: 6)
        let json = answer(title: "The Tide Mill | The Coastal Review", siteName: "The Coastal Review", content: [
            ["t": "p", "c": ["The mill at low water. Photo by A. Tidewater"]],
            ["t": "h1", "c": ["The Tide Mill"]],
            ["t": "p", "c": ["A mill that keeps the sea's hours."]],
            ["t": "p", "c": [text]],
        ])
        let article = try ReaderExtraction.article(json: json, pageURL: URL(string: "https://coastalreview.example/features/the-tide-mill/")!, images: .off)
        XCTAssertEqual(article.title, "The Tide Mill")
        XCTAssertEqual(article.siteName, "The Coastal Review")
        let body = ReaderHTML.fragment(for: article.body)
        XCTAssertFalse(body.contains("<h2>"), body)
        XCTAssertTrue(body.hasPrefix("<p>The mill at low water."), body)
        let page = ReaderHTML.document(for: article, appearance: ReaderAppearance())
        XCTAssertTrue(page.contains("<h1>The Tide Mill</h1>"))
        XCTAssertFalse(page.contains("| The Coastal Review"))
    }

    /// With no name from the page the header names the host, and the title loses the host's name.
    func testTheExtractionUsesTheHostWhenThePageNamesNoSite() throws {
        let text = String(repeating: "The mill at Carrow stands where the river meets the tide. ", count: 6)
        let json = answer(title: "The Tide Mill - Coastal Review", siteName: nil, content: [["t": "p", "c": [text]]])
        let article = try ReaderExtraction.article(json: json, pageURL: URL(string: "https://www.coastalreview.org/the-tide-mill")!, images: .off)
        XCTAssertEqual(article.title, "The Tide Mill")
        XCTAssertEqual(article.siteName, "coastalreview.org")
    }
}
