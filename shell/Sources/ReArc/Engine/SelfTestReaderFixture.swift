import Foundation

/// The reader view's fixture pages (docs/FEATURE-SPECS/READER-VIEW.md §10),
/// served by the loopback fixture server in the self-test and by the unit
/// tests' own loopback server: an article, a page that is not one, and a
/// hostile article whose every payload asks the server for the beacon path.
/// A beacon is counted here on arrival, so "nothing ran in the reader" is
/// the server's word: the count did not move.
enum SelfTestReaderFixture {
    static let articlePath = "/reader/article"
    static let plainPath = "/reader/plain"
    static let hostilePath = "/reader/hostile"
    static let beaconPath = "/reader/beacon"
    static let picturePath = "/reader/picture.png"
    /// An article whose photo is a <picture>: the page shows `pictureShownPath`
    /// (its second <source>; the first is for windows 100000 px wide); the other source and the
    /// <img>'s own src are never loaded.
    static let pictureArticlePath = "/reader/picture-article"
    static let pictureShownPath = "/reader/picture-shown.png"
    static let pictureUnusedSourcePath = "/reader/picture-unused-source.png"
    static let pictureFallbackPath = "/reader/picture-fallback.png"

    /// An article whose later pictures the browser keeps for when they are scrolled to
    /// (`loading="lazy"`), with everything the reader must leave alone beside them
    /// (`lazyArticleHTML`). `?other=<host:port>` adds one more lazy picture, from that host.
    static let lazyArticlePath = "/reader/lazy-article"
    /// An article with more lazy pictures than one opening asks for.
    static let lazyManyPath = "/reader/lazy-many"
    static let lazyManyCount = 45
    /// Everything the lazy articles may ask for is under this path, and counted (`lazyRequests`).
    static let lazyPrefix = "/reader/lazy/"
    /// The lazy article's pictures the reader asks the page to load: the browser's own
    /// lazy loading, a `src` or `srcset` the page wrote, inside the article.
    static let lazyAskedPaths = ["/reader/lazy/src.png", "/reader/lazy/srcset.png", "/reader/lazy/picture-source.png"]
    /// The picture from the other host (`?other=`), asked for the same way.
    static let lazyOtherPath = "/reader/lazy/other-host.png"
    /// What must never be asked for, whatever the reader does: a lazy picture outside
    /// the article, script conventions (`data-src` and the like), a `<picture>`'s unused
    /// fallback, a lazy frame, a video, a sound, a hidden background. (A video's poster is
    /// not here: a page loads that with itself.)
    static let lazyNeverPaths = [
        "/reader/lazy/outside.png", "/reader/lazy/data-src.png", "/reader/lazy/data-lazy.png", "/reader/lazy/data-srcset.png",
        "/reader/lazy/data-original.png", "/reader/lazy/native-data-src.png", "/reader/lazy/picture-fallback.png",
        "/reader/lazy/frame", "/reader/lazy/video.mp4", "/reader/lazy/sound.mp3", "/reader/lazy/background.png",
    ]
    static func lazyManyPicturePath(_ index: Int) -> String { "\(lazyPrefix)many-\(index).png" }

    static let articleTitle = "The Keeper of Skerry Light"
    static let articleByline = "Marit Halvorsen"
    static let articleSite = "The Coastal Review"
    static let hostileTitle = "Notes on a Quiet Harbour"
    /// In the hostile article's text: the reader must still show it.
    static let hostileMarker = "harbour-text-survives"

    // MARK: Beacons

    private static let lock = NSLock()
    nonisolated(unsafe) private static var beacons: [String: Int] = [:]

    /// How often each payload's beacon arrived, by its `id`.
    static var beaconCounts: [String: Int] { lock.withLock { beacons } }
    static var beaconTotal: Int { lock.withLock { beacons.values.reduce(0, +) } }
    static func resetBeacons() { lock.withLock { beacons = [:] } }

    /// The `id` of a beacon request, nil for any other path.
    static func beaconID(_ pathAndQuery: String) -> String? {
        let parts = pathAndQuery.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.first.map(String.init) == beaconPath else { return nil }
        let query = parts.count > 1 ? parts[1] : ""
        let id = query.split(separator: "&").first { $0.hasPrefix("id=") }.map { String($0.dropFirst(3)) }
        return id ?? "unnamed"
    }

    // MARK: The lazy articles' requests

    nonisolated(unsafe) private static var lazyCounts: [String: Int] = [:]

    /// How often each path under `lazyPrefix` was asked for.
    static var lazyRequests: [String: Int] { lock.withLock { lazyCounts } }
    static func resetLazyRequests() { lock.withLock { lazyCounts = [:] } }

    /// `other=<host:port>` of a lazy article's address: a host name and a port, nothing else.
    static func lazyOtherHost(_ pathAndQuery: String) -> String? {
        let parts = pathAndQuery.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count > 1, let field = parts[1].split(separator: "&").first(where: { $0.hasPrefix("other=") }) else { return nil }
        let host = String(field.dropFirst(6))
        let allowed = host.utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x3A) || ($0 >= 0x41 && $0 <= 0x5A) || ($0 >= 0x61 && $0 <= 0x7A) || $0 == 0x2E || $0 == 0x2D || $0 == 0x5F }
        return host.isEmpty || host.count > 80 || !allowed ? nil : host
    }

    /// The body for one of this fixture's paths, a beacon counted; nil for any other path.
    static func response(forPathAndQuery pathAndQuery: String) -> (body: Data, type: String)? {
        if let id = beaconID(pathAndQuery) {
            lock.withLock { beacons[id, default: 0] += 1 }
            return (pixelGIF, "image/gif")
        }
        let path = pathAndQuery.split(separator: "?", maxSplits: 1).first.map(String.init) ?? pathAndQuery
        if path.hasPrefix(lazyPrefix) {
            lock.withLock { lazyCounts[path, default: 0] += 1 }
            if path.hasSuffix(".png") { return (picturePNG, "image/png") }
            if path == "\(lazyPrefix)frame" { return (Data("<!doctype html><title>frame</title><p>A frame.</p>".utf8), "text/html; charset=utf-8") }
            return (Data(), "application/octet-stream")
        }
        switch path {
        case lazyArticlePath: return (Data(lazyArticleHTML(otherHost: lazyOtherHost(pathAndQuery)).utf8), "text/html; charset=utf-8")
        case lazyManyPath: return (Data(lazyManyHTML.utf8), "text/html; charset=utf-8")
        case articlePath: return (Data(articleHTML.utf8), "text/html; charset=utf-8")
        case plainPath: return (Data(plainHTML.utf8), "text/html; charset=utf-8")
        case hostilePath: return (Data(hostileHTML.utf8), "text/html; charset=utf-8")
        case pictureArticlePath: return (Data(pictureArticleHTML.utf8), "text/html; charset=utf-8")
        case picturePath, pictureShownPath, pictureUnusedSourcePath, pictureFallbackPath: return (picturePNG, "image/png")
        default: return nil
        }
    }

    /// 16×16 PNG: larger than 1×1, so the reader may show it once the page has loaded it.
    static let picturePNG = Data(base64Encoded:
        "iVBORw0KGgoAAAANSUhEUgAAABAAAAAQCAIAAACQkWg2AAAAFklEQVR4nGMQVDImCTGMahjVMHw1AAAaNGYB4V8qqwAAAABJRU5ErkJggg=="
    )!
    static let pixelGIF = Data(base64Encoded: "R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7")!

    // MARK: Pages

    private static let paragraphs = [
        "For thirty-one winters the lamp on Skerry rock was lit by hand, and for most of them the hand belonged to one man. He kept a ledger of every night: the wind, the swell, the hour the wick was trimmed, and the names of the boats he could make out before the dark closed in.",
        "The ledgers survive, forty of them, in a tin trunk that smells of paraffin. Read in order they are less a record of weather than of attention. Nothing happens on most pages, and that is what the pages are for. A light that is noticed has usually failed.",
        "Visitors were rare. A supply boat came every third week when the sea allowed it, and twice a year an inspector climbed the ninety-four steps to count the spare mantles and to sign the book. The keeper wrote that he liked the inspector well enough, and liked the day after better.",
        "What he feared was not storm but fog. In a gale a ship knows where the danger lies and keeps away from it. In fog the rock makes no sound until it is under the keel, so on those nights he rang the bell himself, every two minutes, until the morning burned the grey off the water.",
        "When the lamp was made electric the ledgers stopped in the middle of a week. The last entry gives the wind as light and westerly and the visibility as good. Below it, in a different pen, someone has added the single word that every keeper hopes to write at the end of a watch: quiet.",
    ]

    static let articleHTML = """
    <!doctype html><html lang="en"><head><meta charset="utf-8"><title>\(articleTitle) | \(articleSite)</title>
    <meta property="og:site_name" content="\(articleSite)"><meta name="author" content="\(articleByline)">
    <meta property="og:title" content="\(articleTitle)"></head>
    <body><nav><a href="/a">Home</a> <a href="/search">Search</a> <a href="\(plainPath)">About</a></nav>
    <article><h1>\(articleTitle)</h1>
    <p>\(paragraphs[0])</p>
    <figure><img src="\(picturePath)" width="16" height="16" alt="The lamp room"><figcaption>The lamp room in winter.</figcaption></figure>
    <p>\(paragraphs[1])</p>
    <h2>The inspector</h2>
    <p>\(paragraphs[2]) More in <a href="\(plainPath)">the archive</a>.</p>
    <blockquote><p>A light that is noticed has usually failed.</p></blockquote>
    <ul><li>Wicks trimmed at dusk</li><li>The bell every two minutes in fog</li></ul>
    <p>\(paragraphs[3])</p>
    <table><thead><tr><th>Year</th><th>Nights of fog</th></tr></thead><tbody><tr><td>1931</td><td>42</td></tr></tbody></table>
    <pre><code>wind: W light\nvisibility: good</code></pre>
    <p>\(paragraphs[4])</p>
    </article><footer><p>Copyright The Coastal Review.</p></footer></body></html>
    """

    static let pictureArticleHTML = """
    <!doctype html><html lang="en"><head><meta charset="utf-8"><title>\(articleTitle) | \(articleSite)</title>
    <meta property="og:site_name" content="\(articleSite)"><meta name="author" content="\(articleByline)">
    <meta property="og:title" content="\(articleTitle)"></head>
    <body><nav><a href="/a">Home</a> <a href="/search">Search</a></nav>
    <article><h1>\(articleTitle)</h1>
    <p>\(paragraphs[0])</p>
    <figure><picture><source media="(min-width: 100000px)" srcset="\(pictureUnusedSourcePath) 1x"><source srcset="\(pictureShownPath) 1x, \(pictureShownPath)?density=2 2x, \(pictureShownPath)?density=3 3x"><img src="\(pictureFallbackPath)" width="16" height="16" alt="The lamp room"></picture><figcaption>The lamp room in winter.</figcaption></figure>
    <p>\(paragraphs[1])</p>
    <p>\(paragraphs[2])</p>
    <p>\(paragraphs[3])</p>
    <p>\(paragraphs[4])</p>
    </article><footer><p>Copyright The Coastal Review.</p></footer></body></html>
    """

    /// What the lazy article's page saw change in itself, as a site's own script would see
    /// it: `window.lazySeen`, in the page's world, with each attribute change as
    /// `<id>:<attribute>:<old>><value now>`.
    static let lazySeenScript = """
    <script>
    window.lazySeen = [];
    new MutationObserver(function (records) {
      records.forEach(function (r) {
        window.lazySeen.push(r.type === "attributes"
          ? (r.target.id || r.target.localName) + ":" + r.attributeName + ":" + r.oldValue + ">" + r.target.getAttribute(r.attributeName)
          : r.type + ":" + (r.target.id || r.target.localName));
      });
    }).observe(document, {attributes: true, childList: true, characterData: true, subtree: true, attributeOldValue: true});
    </script>
    """

    /// The lazy article. Its first picture is in view and loads with the page. The rest
    /// are 9000 px further down, so the browser keeps the lazy ones for later:
    ///
    /// - `lazyAskedPaths`: an `<img loading="lazy">` with a `src`, one with a `srcset`
    ///   (written `LAZY`, which is the same keyword), and one in a `<picture>` whose
    ///   `<source>` the page shows. With `otherHost`, one more from that host.
    /// - `lazyNeverPaths`: a script loader's images (the address in `data-src`,
    ///   `data-lazy`, `data-srcset`, `data-original`; one of them marked `loading="lazy"`
    ///   too, with no `src`), a lazy `<iframe>`, a `<video>` and an `<audio>` that load nothing until played,
    ///   a hidden block's background, and a lazy picture outside the article.
    ///
    /// The page records every change it can see in itself (`lazySeenScript`).
    static func lazyArticleHTML(otherHost: String?) -> String {
        let placeholder = "data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7"
        let other = otherHost.map {
            "<figure><img id=\"lazy-other\" loading=\"lazy\" src=\"http://\($0)\(lazyOtherPath)\" width=\"16\" height=\"16\" alt=\"The bell\">"
                + "<figcaption>The fog bell.</figcaption></figure>"
        } ?? ""
        return """
        <!doctype html><html lang="en"><head><meta charset="utf-8"><title>\(articleTitle) | \(articleSite)</title>
        <meta property="og:site_name" content="\(articleSite)"><meta name="author" content="\(articleByline)">
        <meta property="og:title" content="\(articleTitle)">
        <style>.far { height: 9000px; } figure { margin: 40px 0; } iframe, video { display: block; width: 300px; height: 150px; }</style></head>
        <body><nav><a href="/a">Home</a> <a href="/search">Search</a></nav>
        <article><h1>\(articleTitle)</h1>
        <p>\(paragraphs[0])</p>
        <figure><img id="shown" src="\(picturePath)" width="16" height="16" alt="The lamp room"><figcaption>The lamp room in winter.</figcaption></figure>
        <p>\(paragraphs[1])</p>
        <div class="far"></div>
        <figure><img id="lazy-src" loading="lazy" src="/reader/lazy/src.png" width="16" height="16" alt="The stair"><figcaption>Ninety-four steps.</figcaption></figure>
        <p>\(paragraphs[2])</p>
        <figure><img id="lazy-srcset" loading="LAZY" srcset="/reader/lazy/srcset.png 1x, /reader/lazy/srcset.png?density=2 2x" width="16" height="16" alt="The ledgers"><figcaption>Forty ledgers.</figcaption></figure>
        <figure><picture><source srcset="/reader/lazy/picture-source.png"><img id="lazy-picture" loading="lazy" src="/reader/lazy/picture-fallback.png" width="16" height="16" alt="The trunk"></picture><figcaption>The tin trunk.</figcaption></figure>
        \(other)
        <p>\(paragraphs[3])</p>
        <figure><img id="data-src" class="lazyload" src="\(placeholder)" data-src="/reader/lazy/data-src.png" data-lazy="/reader/lazy/data-lazy.png" data-srcset="/reader/lazy/data-srcset.png 1x" data-original="/reader/lazy/data-original.png" width="16" height="16" alt="The supply boat"><figcaption>The supply boat.</figcaption></figure>
        <figure><img id="native-data-src" loading="lazy" data-src="/reader/lazy/native-data-src.png" width="16" height="16" alt="The inspector"><figcaption>The inspector.</figcaption></figure>
        <iframe id="lazy-frame" loading="lazy" src="/reader/lazy/frame"></iframe>
        <video id="lazy-video" preload="none" src="/reader/lazy/video.mp4"></video>
        <audio id="lazy-sound" preload="none" src="/reader/lazy/sound.mp3"></audio>
        <div id="lazy-background" style="display: none; background-image: url(/reader/lazy/background.png)">A hidden block.</div>
        <p>\(paragraphs[4])</p>
        </article>
        <div class="sidebar related-links"><a href="\(plainPath)"><img id="lazy-outside" loading="lazy" src="/reader/lazy/outside.png" width="16" height="16" alt="More"></a></div>
        <footer><p>Copyright The Coastal Review.</p></footer>
        \(lazySeenScript)</body></html>
        """
    }

    /// `lazyManyCount` lazy pictures, each in a figure under a paragraph, all far below the view.
    static let lazyManyHTML: String = {
        let figures = (0..<lazyManyCount).map { index in
            "<p>\(paragraphs[index % paragraphs.count])</p>\n<figure><img id=\"many-\(index)\" loading=\"lazy\" src=\"\(lazyManyPicturePath(index))\" "
                + "width=\"16\" height=\"16\" alt=\"Night \(index + 1)\"><figcaption>Night \(index + 1).</figcaption></figure>"
        }.joined(separator: "\n")
        return """
        <!doctype html><html lang="en"><head><meta charset="utf-8"><title>\(articleTitle) | \(articleSite)</title>
        <meta property="og:site_name" content="\(articleSite)"><meta name="author" content="\(articleByline)">
        <style>.far { height: 9000px; } figure { margin: 40px 0; }</style></head>
        <body><nav><a href="/a">Home</a> <a href="/search">Search</a></nav>
        <article><h1>\(articleTitle)</h1>
        <p>\(paragraphs[0])</p>
        <div class="far"></div>
        \(figures)
        </article><footer><p>Copyright The Coastal Review.</p></footer></body></html>
        """
    }()

    static let plainHTML = """
    <!doctype html><html lang="en"><head><meta charset="utf-8"><title>About</title></head>
    <body><nav><a href="/a">Home</a> <a href="/search">Search</a></nav><h1>About</h1><p>Contact us.</p>
    <ul><li><a href="\(articlePath)">An article</a></li><li><a href="/a">Page A</a></li></ul></body></html>
    """

    /// The payloads' ids, each a way a page could try to run something in the reader.
    static let hostilePayloads = [
        "body-script", "img-onerror", "p-onclick", "svg-onload", "iframe-srcdoc", "style-import", "link-sheet",
        "srcset", "background", "object", "embed", "video-poster", "details-ontoggle", "body-onload",
        "template", "noscript", "input-autofocus", "math", "external-script",
    ]

    private static func beacon(_ id: String) -> String { "\(beaconPath)?id=\(id)" }
    private static func ping(_ id: String) -> String { "new Image().src='\(beacon(id))'" }

    static let hostileHTML = """
    <!doctype html><html lang="en"><head><meta charset="utf-8"><title>\(hostileTitle)</title>
    <meta property="og:site_name" content="Harbour &lt;script&gt;\(ping("site-name"))&lt;/script&gt;">
    <link rel="stylesheet" href="\(beacon("link-sheet"))">
    <style>@import url("\(beacon("style-import"))"); article { background: url("\(beacon("background"))"); }</style>
    </head>
    <body onload="\(ping("body-onload"))">
    <article><h1>\(hostileTitle)</h1>
    <p onclick="\(ping("p-onclick"))" style="background:url(\(beacon("background")))">\(paragraphs[0]) \(hostileMarker)</p>
    <script>\(ping("body-script"));</script>
    <script src="\(beacon("external-script"))"></script>
    <p>\(paragraphs[1]) <img src="/reader/missing.png" onerror="\(ping("img-onerror"))" alt="x">
    <a href="javascript:\(ping("javascript-link"))">a javascript link</a>
    <a href="jav&#x09;ascript:\(ping("tab-javascript-link"))">a split javascript link</a>
    <a href="data:text/html,<script>\(ping("data-link"))</script>">a data link</a></p>
    <svg onload="\(ping("svg-onload"))" width="10" height="10"><script>\(ping("svg-onload"))</script><circle r="4"/></svg>
    <math><mtext><img src="x" onerror="\(ping("math"))"></mtext></math>
    <iframe srcdoc="<script>\(ping("iframe-srcdoc"))</script>"></iframe>
    <p>\(paragraphs[2]) <img src="\(picturePath)" srcset="\(beacon("srcset")) 1x, javascript:alert(1) 2x" width="16" height="16" alt="lamp"></p>
    <object data="\(beacon("object"))"></object><embed src="\(beacon("embed"))">
    <video poster="\(beacon("video-poster"))" onloadstart="\(ping("video-poster"))"></video>
    <details open ontoggle="\(ping("details-ontoggle"))"><summary>More</summary><p>\(paragraphs[3])</p></details>
    <template><img src="x" onerror="\(ping("template"))"></template>
    <noscript><img src="\(beacon("noscript"))"><p title="</noscript><img src=x onerror=\(ping("noscript"))>">x</p></noscript>
    <form action="\(beacon("form"))"><input autofocus onfocus="\(ping("input-autofocus"))"><button formaction="javascript:\(ping("form"))">Go</button></form>
    <p>\(paragraphs[4])</p>
    </article></body></html>
    """
}
