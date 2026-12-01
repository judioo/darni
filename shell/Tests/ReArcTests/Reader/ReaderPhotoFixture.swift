import AppKit
import Foundation

/// Pages for the reader's photo and hidden-text rules (`ReaderScripts.reading`),
/// each modelled on how a real site builds its articles. The structure and the
/// class names that matter are the sites'; every word and picture is ours.
///
/// - `leadBesidePath`: the lead photo is a bare `<img>` beside the article's
///   block, its caption in a block after it (a magazine's WordPress theme).
/// - `wideFiguresPath`: the text is in narrow columns and each wide photo is in
///   a wrapper of its own between two columns; every photo's zoom control
///   carries a label for screen readers, clipped to nothing (a publishing
///   platform's article).
/// - `bannerClassPath`: the article is its photo, in a figure whose class name
///   holds "cover-wrapper", inside a link to the picture file (an agency's
///   image article).
/// - `notTheArticlesPath`: large pictures that are not the article's.
/// - `declaredLeadPath`: a lead straight under `<body>`, which the page names in `og:image`.
/// - `screenReaderTextPath`: the ways a page keeps text for screen readers alone.
/// - `outlineHeadingsPath`: a magazine's feature whose sections each carry a
///   heading for the outline that the style sheet hides, whose title names the
///   site after a bar, and whose headline stands again in the article.
enum ReaderPhotoFixture {
    static let leadBesidePath = "/reader/photos/lead-beside"
    static let wideFiguresPath = "/reader/photos/wide-figures"
    static let bannerClassPath = "/reader/photos/banner-class"
    static let notTheArticlesPath = "/reader/photos/not-the-articles"
    static let declaredLeadPath = "/reader/photos/declared-lead"
    static let screenReaderTextPath = "/reader/photos/screen-reader-text"
    static let outlineHeadingsPath = "/reader/photos/outline-headings"
    static let pages = [leadBesidePath, wideFiguresPath, bannerClassPath, notTheArticlesPath, declaredLeadPath, screenReaderTextPath,
                        outlineHeadingsPath]

    /// Every picture is under this path; its name gives its size: `/reader/photo/<name>-<width>x<height>.png`.
    static let picturePrefix = "/reader/photo/"
    static func picture(_ name: String, _ width: Int, _ height: Int) -> String { "\(picturePrefix)\(name)-\(width)x\(height).png" }

    static let title = "The Tide Mill"
    static let site = "The Coastal Review"
    /// The label a zoom control carries for screen readers: never reader text.
    static let zoomLabel = "Press enter or click to view image in full size"

    static let text = [
        "The mill at Carrow stands where the river meets the tide, and for two hundred years it ground corn twice a day, when the falling water turned the wheel. The miller kept no clock. He kept a tide table, pinned by the door, and he slept when the sea told him to.",
        "A tide mill is a patient machine. The pond fills on the flood through a gate that the water itself pushes open, and the same water holds the gate shut when the tide turns. Nothing is pumped and nothing is burned. The work is done by waiting for the right hour.",
        "The last miller left in the winter of 1934. His daughter remembered the sound more than the sight: the slow knock of the wheel, the stones running, and under it all the pond draining through the race like a long breath let out.",
        "The wheel was mended in the 1990s by people who had never seen it turn. They worked from a drawing, three photographs and the memory of one old man. On the first day it ran, he stood on the bank and said only that it was a little fast.",
        "Today the mill grinds on open days, when the tide allows. The flour is sold at the door in paper bags, stamped with the hour of the tide that made it, and the visitors are asked to come back in six hours if they want to see the wheel stop.",
    ]

    /// Every picture the pages name.
    static var allPictures: [String] {
        [leadPicture, streamPicture, relatedPicture, logoPicture, avatarPicture, firstWidePicture, secondWidePicture, insetPicture,
         lazyWidePicture, coverPicture, coverFullPicture, profilePicture, heroPicture] + notMinePictures
    }

    /// More of the article, for a page whose longest column must be much the longest.
    static let moreText = [
        "The pond holds four hours of work, no more. When it is down to the sill the stones slow, the hopper is shut, and the miller walks the bank to see what the tide has left: weed on the grating, a crab in the race, once a rowing boat with nobody in it.",
        "Corn came by water, in barges that sat on the mud at low tide and floated off at high. The bargemen were paid in flour and in beer, and they knew the mill's hours better than its owner did, since a barge that missed the tide lay a day in the creek.",
        "There were once two hundred such mills on these coasts, from the estuaries of the south to the sea lochs of the north. Steam closed most of them, and the railway the rest, for a mill that works only when the moon allows cannot promise a delivery.",
        "What is left is mostly stone: a wall with an arch in it, a pond gone to reeds, a lane called Mill Lane that ends at a marsh. Carrow kept its roof because a boatbuilder used it as a store, and kept its wheel because nobody wanted the iron.",
        "The society that mended it has forty members, a tide table of its own, and a rule that the wheel is never run for visitors alone. It turns when there is corn to grind, they say, or it is a fairground ride, and the building would know the difference.",
        "On the longest tides of spring the pond fills to the top of the wall and the mill can run for five hours. Those are the days the old hands keep for themselves, with the doors shut, to hear what the place sounded like when it was only at work.",
    ]

    // MARK: Pictures

    private static let lock = NSLock()
    nonisolated(unsafe) private static var pictures: [String: Data] = [:]

    /// A PNG of one colour, `width` × `height` pixels.
    static func png(width: Int, height: Int) -> Data {
        let key = "\(width)x\(height)"
        if let made = lock.withLock({ pictures[key] }) { return made }
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
                                      hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        if let pixels = bitmap.bitmapData {
            for index in 0..<(width * height) {
                pixels[index * 4] = 0x5B
                pixels[index * 4 + 1] = 0x7C
                pixels[index * 4 + 2] = 0x99
                pixels[index * 4 + 3] = 0xFF
            }
        }
        let data = bitmap.representation(using: .png, properties: [:]) ?? Data()
        lock.withLock { pictures[key] = data }
        return data
    }

    /// The body for one of this fixture's paths; nil for any other path.
    static func response(forPath path: String) -> (body: Data, type: String)? {
        if path.hasPrefix(picturePrefix), path.hasSuffix(".png") {
            let size = path.dropLast(4).split(separator: "-").last.map { $0.split(separator: "x").compactMap { Int($0) } } ?? []
            guard size.count == 2, (1...4000).contains(size[0]), (1...4000).contains(size[1]) else { return nil }
            return (png(width: size[0], height: size[1]), "image/png")
        }
        let html: String
        switch path {
        case leadBesidePath: html = leadBesideHTML
        case wideFiguresPath: html = wideFiguresHTML
        case bannerClassPath: html = bannerClassHTML
        case notTheArticlesPath: html = notTheArticlesHTML
        case declaredLeadPath: html = declaredLeadHTML
        case screenReaderTextPath: html = screenReaderTextHTML
        case outlineHeadingsPath: html = outlineHeadingsHTML
        default: return nil
        }
        return (Data(html.utf8), "text/html; charset=utf-8")
    }

    // MARK: Pages

    private static func head(_ extra: String = "") -> String {
        """
        <!doctype html><html lang="en"><head><meta charset="utf-8"><title>\(title) | \(site)</title>
        <meta property="og:site_name" content="\(site)"><meta property="og:title" content="\(title)">
        <style>body { margin: 0; font: 16px/1.5 Georgia, serif; } img { max-width: 100%; height: auto; } .far { height: 9000px; }
        .sr { position: absolute; width: 1px; height: 1px; overflow: hidden; clip: rect(0px, 0px, 0px, 0px); white-space: nowrap; }
        \(extra)</style>
        """
    }

    static let leadPicture = picture("lead", 1280, 640)
    static let streamPicture = picture("stream", 1200, 900)
    static let relatedPicture = picture("related", 565, 274)
    static let logoPicture = picture("logo", 288, 150)
    static let leadCaption = "The mill at Carrow at low water, with the pond gate open. Photo by A. Tidewater"

    /// The lead photo and its caption are children of `<main>`, beside the `<article>`.
    static let leadBesideHTML = """
    \(head(".singlepostthumb { display: block; width: 100%; } .maincontent { max-width: 1160px; margin: 0 auto; }"))</head>
    <body class="single">
    <header class="mainnav"><section class="header row"><a id="HomeLinkLogo" href="/"><img class="logo" src="\(logoPicture)" width="130" height="68" alt="\(site)"></a></section>
    <nav><a href="/features">Features</a> <a href="/news">News</a></nav></header>
    <main>
    <img width="1280" height="640" src="\(leadPicture)" class="singlepostthumb wp-post-image" alt="The mill from the sea wall" decoding="async" fetchpriority="high">
    <div class="post-thumbnail-caption">\(leadCaption)</div>
    <article class="main container col4">
    <header><h1>\(title)</h1><p class="excerpt">A mill that keeps the sea's hours, and the people who would not let it stop.</p></header>
    <section class="maincontent singlepagecontainer">
    <p>\(text[0])</p>
    <p>\(text[1])</p>
    <div id="attachment_1" class="wp-caption alignnone"><a href="\(streamPicture)"><img class="size-large" src="\(streamPicture)" width="1200" height="900" alt="The mill race"></a><p class="wp-caption-text">The race below the wheel. Photo by A. Tidewater</p></div>
    <p>\(text[2])</p>
    <p>\(text[3])</p>
    <p>\(text[4])</p>
    </section></article>
    <aside class="main relatedcontent"><div class="container col2"><article class="col rotator"><a id="Related_article_1" href="/features/another"><img class="insidepagethumb wp-post-image" src="\(relatedPicture)" width="565" height="274" alt="Another story"></a><h3>The Lighthouse Ledgers</h3></article></div></aside>
    </main>
    <footer><p>Copyright \(site).</p></footer></body></html>
    """

    static let avatarPicture = picture("avatar", 64, 64)
    static let firstWidePicture = picture("wide-first", 1000, 650)
    static let secondWidePicture = picture("wide-second", 700, 560)
    static let insetPicture = picture("inset", 700, 880)
    static let lazyWidePicture = picture("wide-lazy", 1000, 760)
    static let wideCaptions = ["A pair of gates hold the pond.", "The wheel, mended.", "The tide table by the door.", "Flour, stamped with its tide."]

    private static func zoomFigure(_ picture: String, width: Int, height: Int, alt: String, caption: String, lazy: Bool = false) -> String {
        """
        <figure class="qh qi paragraph-image"><div role="button" tabindex="0" class="qo qp"><span class="sr speechify-ignore">\(zoomLabel)</span>\
        <div class="qe qf"><picture><img alt="\(alt)" class="cr ep" width="\(width)" height="\(height)" loading="\(lazy ? "lazy" : "eager")" role="presentation" src="\(picture)"></picture></div></div>\
        <figcaption class="rk rl">\(caption)</figcaption></figure>
        """
    }

    /// The text is in narrow columns (`.am.et`, all children of one block), and a wide photo is
    /// in a wrapper of its own (`.py`) between two columns, with no text but its caption.
    /// Readability takes the column with the most text and, of that column's siblings, those
    /// with text enough or with the column's own class name: the columns, and no wrapper.
    static let wideFiguresHTML: String = {
        func column(_ inner: String) -> String { "<div class=\"am et\"><div class=\"fa cr iw\">\(inner)</div></div>" }
        func wide(_ figure: String) -> String { "<div class=\"py\"><div class=\"am et\"><div class=\"pa pz pb\">\(figure)</div></div></div>" }
        func paragraph(_ index: Int) -> String { "<p class=\"pw-post-body-paragraph\">\(text[index])</p>" }
        let more = moreText.map { "<p class=\"pw-post-body-paragraph\">\($0)</p>" }.joined()
        let top = """
        <h1 class="pw-post-title">\(title)</h1><h2 class="pw-subtitle-paragraph">A mill that keeps the sea's hours</h2>
        <div class="am j md"><a href="/@review"><div class="e dk"><img alt="\(site)" class="e bs" src="\(avatarPicture)" width="32" height="32"></div></a><span>\(site)</span> <span>10 min read</span></div>
        """
        return """
        \(head(".fa { max-width: 680px; margin: 0 auto; } .pa { max-width: 1000px; margin: 0 auto; } figure { margin: 40px 0; }"))</head>
        <body><div id="root"><div class="a b c">
        <div class="i j k"><div class="e"><button class="cf dx"><div class="e dk"><img alt="Unknown user" class="e bs" src="\(avatarPicture)" width="32" height="32"></div></button></div></div>
        <article><div class="l"><div class="l"><section><div><div class="iq jt ju">
        \(column(top))
        \(wide(zoomFigure(firstWidePicture, width: 1000, height: 650, alt: "The pond gates", caption: wideCaptions[0])))
        \(column(paragraph(0)))
        \(wide(zoomFigure(secondWidePicture, width: 700, height: 560, alt: "The mended wheel", caption: wideCaptions[1])))
        \(column(paragraph(1) + paragraph(2) + zoomFigure(insetPicture, width: 700, height: 880, alt: "The tide table", caption: wideCaptions[2]) + paragraph(3) + more))
        <div class="far"></div>
        \(wide(zoomFigure(lazyWidePicture, width: 1000, height: 760, alt: "Bags of flour", caption: wideCaptions[3], lazy: true)))
        \(column(paragraph(4)))
        </div></div></section></div></div></article>
        </div></div></body></html>
        """
    }()

    static let coverPicture = picture("cover", 1280, 853)
    static let coverFullPicture = picture("cover-full", 2048, 1365)
    static let profilePicture = picture("profile", 150, 150)

    /// The article's one photo is in `figure.hds-cover-wrapper`: a class name Readability takes for a banner's.
    static let bannerClassHTML = """
    \(head(".grid-row { display: flex; } .meta { width: 25%; } .usa-article-content { width: 75%; }"))</head>
    <body class="single"><header class="usa-header"><nav><a href="/">Home</a> <a href="/missions">Missions</a></nav></header>
    <main id="primary" class="site-main"><article id="post-1" class="image-article type-image-article">
    <section class="p-0"><div class="grid-container grid-row">
    <div class="meta"><div class="article-meta-item"><div class="circle-6 thumbnail"><img class="avatar photo thumbnail-lg" src="\(profilePicture)" width="48" height="48" alt="Profile image for the web team"></div>
    <span>Web Team</span> <span>Nov 25, 2026</span></div></div>
    <div class="usa-article-content"><div class="entry-content">
    <div class="hds-media hds-module wp-block-image"><div class="margin-left-auto margin-right-auto"><div class="hds-media-wrapper">\
    <figure class="hds-media-inner hds-cover-wrapper hds-media-ratio-none"><a href="\(coverFullPicture)"><img fetchpriority="high" width="2048" height="1365" src="\(coverPicture)" class="attachment-2048x2048" alt="The mill and its pond, seen from above" loading="eager" decoding="async"></a></figure>\
    </div></div></div>
    <p>\(text[0])</p>
    <p>\(text[1])</p>
    <p>Image credit: \(site)/A. Tidewater</p>
    </div></div>
    </div></section></article></main>
    <footer class="usa-footer"><p>Copyright \(site).</p></footer></body></html>
    """

    static let notMinePictures = ["banner", "menu", "card", "aside", "veiled", "after", "small"].map { picture("not-\($0)", $0 == "small" ? 120 : 900, $0 == "small" ? 120 : 600) }

    /// Large pictures that are not the article's: a bare one straight under `<body>` that the
    /// page does not name, one in the menu, a card for another page, one in an `<aside>`, one
    /// kept from sight, one after the article's end, and a small one. Each sits where
    /// Readability leaves it out.
    static let notTheArticlesHTML: String = {
        let p = notMinePictures
        return """
        \(head())</head>
        <body>
        <img src="\(p[0])" width="900" height="600" alt="A banner">
        <nav><a href="/">Home</a><figure><img src="\(p[1])" width="900" height="600" alt="In the menu"></figure></nav>
        <div class="page"><div class="post-content">
        <h1>\(title)</h1>
        <p>\(text[0])</p>
        <figure class="related-story"><a href="/features/another"><img src="\(p[2])" width="900" height="600" alt="Another story"></a><figcaption>Read next: The Lighthouse Ledgers</figcaption></figure>
        <p>\(text[1])</p>
        <aside class="pullout"><figure><img src="\(p[3])" width="900" height="600" alt="A promotion"></figure></aside>
        <p>\(text[2])</p>
        <div class="sponsor-box" aria-hidden="true"><figure><img src="\(p[4])" width="900" height="600" alt="Kept from sight"></figure></div>
        <p>\(text[3])</p>
        <figure class="social-share"><img src="\(p[6])" width="120" height="120" alt="A small one"></figure>
        <p>\(text[4])</p>
        </div></div>
        <div class="more-to-read"><figure><img src="\(p[5])" width="900" height="600" alt="After the end"></figure></div>
        <footer><p>Copyright \(site).</p></footer></body></html>
        """
    }()

    static let heroPicture = picture("hero", 1100, 620)

    /// The lead is straight under `<body>`, so it shares no block with the article; the page
    /// names it in `og:image`: the same file, where the page shows a rendition named by its size.
    static let declaredLeadHTML = """
    \(head())<meta property="og:image" content="https://cdn.example/uploads/2026/11/hero.png?fit=crop&amp;w=1200"></head>
    <body>
    <nav><a href="/">Home</a> <a href="/features">Features</a></nav>
    <img src="\(heroPicture)" width="1100" height="620" alt="The mill at dusk">
    <div class="post-content"><h1>\(title)</h1>
    <p>\(text[0])</p><p>\(text[1])</p><p>\(text[2])</p><p>\(text[3])</p>
    </div>
    <footer><p>Copyright \(site).</p></footer></body></html>
    """

    /// Text kept for screen readers alone, each way a page does it, each naming itself.
    static let screenReaderLabels = ["clipped-rect", "clipped-path", "one-pixel", "far-left", "far-above"]
    /// Text the reader keeps: it is on the page for everyone.
    static let seenMarkers = ["seen-by-everyone", "folded-away-text"]

    private static let screenReaderStyles = """
    .by-rect { position: absolute; clip: rect(1px, 1px, 1px, 1px); height: 1px; width: 1px; overflow: hidden; }
    .by-path { position: absolute; clip-path: inset(50%); height: 1px; width: 1px; overflow: hidden; }
    .by-size { position: absolute; width: 1px; height: 1px; margin: -1px; padding: 0; overflow: hidden; border: 0; }
    .by-left { position: absolute; left: -999em; }
    .by-top { position: absolute; top: -9999px; left: 0; }
    .folded { display: none; }
    """

    static let screenReaderTextHTML = """
    \(head(screenReaderStyles))</head>
    <body><nav><a href="/">Home</a></nav>
    <article><h1>\(title)</h1>
    <p>\(text[0]) <span class="by-rect">clipped-rect label</span></p>
    <p><span class="by-path">clipped-path label</span>\(text[1])</p>
    <p>\(text[2]) <a href="/features/another">the ledgers<span class="by-size"> one-pixel label (opens in new tab)</span></a>.</p>
    <p><span class="by-left">far-left label</span><span class="by-top">far-above label</span>\(text[3]) <span>seen-by-everyone</span></p>
    <p class="folded">folded-away-text: a page folds real text away like this, and it stays the article's.</p>
    <p>\(text[4])</p>
    </article><footer><p>Copyright \(site).</p></footer></body></html>
    """

    // MARK: Headings for the outline, the site's name in the title, the headline twice

    /// Headings the page hides, each way a style sheet does it, each naming itself: never reader text.
    static let unseenHeadings = ["Authored by", "Article body copy", "Pushed off the page", "Hidden by the sheet", "Without a size",
                                 "In a hidden wrapper", "A role of heading"]
    /// Headings the reader keeps: one everyone sees, one that is see-through until it is
    /// scrolled to, and one folded away with its text.
    static let seenHeadings = ["The last miller", "See-through until scrolled to", "Folded away with its text"]
    static let outlineByline = "by A. Tidewater"
    static let outlineDeck = "A mill that keeps the sea's hours, and the people who would not let it stop."

    private static let outlineStyles = """
    .singlepostthumb { display: block; width: 100%; } .maincontent { max-width: 1160px; margin: 0 auto; }
    .outline { display: none; }
    .assistive { height: 0; margin: 0; overflow: hidden; }
    .offpage { text-indent: -9999px; white-space: nowrap; }
    .sheet-hidden { visibility: hidden; }
    .nosize { font-size: 0; }
    .wrap-hidden { display: none; }
    .reveal { opacity: 0; }
    .folded { display: none; }
    """

    /// The lead-beside page again (`leadBesideHTML`), as the magazine's features really are:
    ///
    /// - The page's own title for itself (`og:title`) ends with a bar and the site's name.
    /// - The site's header shows the story's headline in a bar of its own, so Readability
    ///   takes that one for the title's double and leaves the article's own `<h1>` in.
    /// - Each section starts with a heading written for the document's outline, which the
    ///   style sheet hides. Readability has no style sheet: it kept them as the article's.
    static let outlineHeadingsHTML = """
    <!doctype html><html lang="en"><head><meta charset="utf-8"><title>\(title) | \(site)</title>
    <meta property="og:site_name" content="\(site)"><meta property="og:title" content="\(title) | \(site)">
    <style>body { margin: 0; font: 16px/1.5 Georgia, serif; } img { max-width: 100%; height: auto; }
    \(outlineStyles)</style></head>
    <body class="single">
    <header class="mainnav"><h1 class="outline">\(site)</h1><section class="row"><a id="HomeLinkLogo" href="/"><img class="logo" src="\(logoPicture)" width="130" height="68" alt="\(site)"></a>
    <h2 class="nowreading">\(title)</h2></section>
    <nav><a href="/features">Features</a> <a href="/news">News</a></nav></header>
    <main>
    <img width="1280" height="640" src="\(leadPicture)" class="singlepostthumb wp-post-image" alt="The mill from the sea wall" decoding="async" fetchpriority="high">
    <div class="post-thumbnail-caption">\(leadCaption)</div>
    <article class="main container col4">
    <header><h1>\(title)</h1><p class="excerpt">\(outlineDeck)</p></header>
    <section class="credit"><h2 class="outline">Authored by</h2><p>\(outlineByline)</p></section>
    <section class="maincontent singlepagecontainer"><h2 class="assistive">Article body copy</h2>
    <p>\(text[0])</p>
    <p>\(text[1])</p>
    <h2>The last miller</h2>
    <p>\(text[2])</p>
    <h3 class="offpage">Pushed off the page</h3>
    <h3 class="sheet-hidden">Hidden by the sheet</h3>
    <h3 class="nosize">Without a size</h3>
    <div class="wrap-hidden"><h3>In a hidden wrapper</h3></div>
    <div class="outline" role="heading" aria-level="3">A role of heading</div>
    <h3 class="reveal">See-through until scrolled to</h3>
    <p>\(text[3])</p>
    <div class="folded"><h3>Folded away with its text</h3><p>folded-away-text: a page folds real text away like this, heading and all, and it stays the article's.</p></div>
    <p>\(text[4])</p>
    </section></article>
    </main>
    <footer><p>Copyright \(site).</p></footer></body></html>
    """
}
