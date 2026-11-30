import CryptoKit
import Foundation
import SidebarModel

/// The reader's two page scripts, built around the pinned Readability.js in
/// the app's resources (Resources/Reader/README.md). Both run in an isolated
/// world of the page and answer with JSON text, which `ReaderExtraction` checks.
enum ReaderScripts {
    /// What is vendored. The hashes are checked before a file is used.
    static let upstreamVersion = "0.6.0"
    static let upstreamRevision = "d7949dc47dd9ed9ee1d3b34ffdcf3bce28cde435"
    static let readabilityFile = "Readability.js"
    static let readabilitySHA256 = "e9330028c8a5a4aa7d75147be2605d520f7f213c7b28474947dc0e9c984e9bed"
    static let readerableFile = "Readability-readerable.js"
    static let readerableSHA256 = "e73600367067be2da322c0f26be9c4ec7759cd01b630dbb57278c326e5b5aba8"

    /// The isolated world the scripts run in: the reader's own, shared with
    /// no boost and not the boost editor's (`ChromiumScriptWorld.boost`).
    static let worldID = UUID(uuidString: "5EADE200-0D1E-4A11-9E0A-52EAD3B00001")!
    static let detectionTimeoutMS: UInt32 = 3000
    /// A page that did not answer in time is asked again with this long.
    static let detectionRetryTimeoutMS: UInt32 = 8000
    /// The most times one address is asked when it does not answer.
    static let detectionMaxAsks = 3
    static let extractionTimeoutMS: UInt32 = 12000
    /// Readability gives up on a document with more elements than this.
    static let maxElements = 40_000
    /// The most pictures one opening asks the page to load (`lazyPicturesSource`).
    static let maxLazyPictures = ReaderLazyPictures.maxAsked
    /// How long the reader waits for those pictures before it shows what has loaded.
    static let lazyPictureWait: Duration = .seconds(3)
    /// The page's time to answer which pictures it was asked for. Short: a page
    /// too busy to say is not waited on twice, and the reader goes on without.
    static let lazyPicturesTimeoutMS: UInt32 = 5000
    /// How often the page is asked whether they have loaded.
    static let lazyPicturePoll: Duration = .milliseconds(100)
    static let lazyPicturePollTimeoutMS: UInt32 = 1000
    /// Where the pictures asked for are kept between the reader's scripts: a
    /// name in the reader's own isolated world, which the page cannot see. It
    /// is gone with the document.
    static let lazyPicturesName = "darniReaderLazyPictures"

    enum LoadError: Error, Equatable {
        case missing(String)
        case hashMismatch(String)
    }

    /// The target's resource bundle (as `SunriseScore.resourceBundle` finds
    /// its own): Contents/Resources in the app, next to the binary for
    /// `swift run`, next to the test bundle for `swift test`.
    static let resourceBundle: Bundle? = {
        let name = "ReArcShell_ReArc.bundle"
        let code = Bundle(for: BundleFinder.self)
        let roots = [Bundle.main.resourceURL, Bundle.main.bundleURL, code.resourceURL,
                     code.bundleURL.deletingLastPathComponent(), Bundle.main.executableURL?.deletingLastPathComponent()]
        return roots.lazy.compactMap { $0.flatMap { Bundle(url: $0.appendingPathComponent(name)) } }.first
    }()

    private final class BundleFinder {}

    static func resourceURL(_ file: String) -> URL? {
        resourceBundle?.resourceURL?.appendingPathComponent("Reader").appendingPathComponent(file)
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// A vendored file's text, only if its bytes are the pinned ones.
    static func vendored(_ file: String, sha256 expected: String) throws -> String {
        guard let url = resourceURL(file), let data = try? Data(contentsOf: url) else { throw LoadError.missing(file) }
        guard sha256(data) == expected, let text = String(data: data, encoding: .utf8) else { throw LoadError.hashMismatch(file) }
        return text
    }

    private static let loaded: Result<(detection: String, extraction: String, lazyPictures: String), LoadError> = {
        do {
            let readability = try vendored(readabilityFile, sha256: readabilitySHA256)
            let readerable = try vendored(readerableFile, sha256: readerableSHA256)
            return .success((detectionSource(readerable: readerable), extractionSource(readability: readability),
                             lazyPicturesSource(readability: readability)))
        } catch let error as LoadError {
            return .failure(error)
        } catch {
            return .failure(.missing(readabilityFile))
        }
    }()

    /// "Does this page look like an article?" Answers `{"article": Bool}`.
    static func detection() throws -> String { try loaded.get().detection }
    /// Extracts the article. Answers `{"ok": false}` or the article (`ReaderExtraction.article`).
    static func extraction() throws -> String { try loaded.get().extraction }
    /// Asks the page to load its own lazy article pictures. Answers `{"asked": Int}`.
    static func lazyPictures() throws -> String { try loaded.get().lazyPictures }

    /// `var module` hides a page element named "module" from upstream's
    /// CommonJS export check, so nothing is written on a page object.
    static func detectionSource(readerable: String) -> String {
        """
        (function () {
        var module;
        \(readerable)
        try {
          if (location.protocol !== "http:" && location.protocol !== "https:") return JSON.stringify({article: false});
          return JSON.stringify({article: isProbablyReaderable(document) === true});
        } catch (error) {
          return JSON.stringify({article: false});
        }
        })()
        """
    }

    /// Walks a DOM element into the plain tree `ReaderSanitiser` reads, with
    /// the DOM's own accessors taken from the prototypes, so a page element
    /// named "attributes" or "firstChild" cannot stand in for them.
    static let walker = """
    var HTML = "http://www.w3.org/1999/xhtml";
    function getter(proto, name) { return Object.getOwnPropertyDescriptor(proto, name).get; }
    var nodeType = getter(Node.prototype, "nodeType"), nodeValue = getter(Node.prototype, "nodeValue");
    var firstChild = getter(Node.prototype, "firstChild"), nextSibling = getter(Node.prototype, "nextSibling");
    var localName = getter(Element.prototype, "localName"), namespaceURI = getter(Element.prototype, "namespaceURI");
    var attributeNames = Element.prototype.getAttributeNames, attribute = Element.prototype.getAttribute;
    var setAttribute = Element.prototype.setAttribute, hasAttribute = Element.prototype.hasAttribute;
    var budget = 60000;
    // The URLs the page itself showed for the copy's <img> elements (each one's
    // `currentSrc`, chosen from a <picture>'s <source> or a srcset). A copy's
    // <img> is tied to its URL by a mark: an attribute named with a number only
    // this run knows, whose value is the URL's place in `shownSources`. An
    // attribute, not the element itself, because Readability reads the copy a
    // second time from its own HTML when a first reading finds too little, and
    // that makes new elements: an attribute comes through, an element does not.
    // The mark is never written out, and the URL is given apart from the
    // attributes ("cs", not "a"), so no attribute a page writes can stand in
    // for it: a page cannot know the mark's name, and the copy it is set on is
    // made before the name is.
    var shownSources = [], shownMark = null;
    if (typeof crypto === "object" && crypto && typeof crypto.getRandomValues === "function") {
      shownMark = \(randomMark("data-darni-shown-"));
    }
    function markShown(image, url) {
      if (!shownMark) return;
      setAttribute.call(image, shownMark, String(shownSources.push(url) - 1));
      // An <img> with no src of its own (a <picture>'s, fed by its <source>) is
      // one Readability removes as an empty placeholder: it gets the URL the page showed.
      if (!hasAttribute.call(image, "src")) setAttribute.call(image, "src", url);
    }
    function walk(node, depth) {
      if (budget-- <= 0 || depth > 250) return null;
      var type = nodeType.call(node);
      if (type === 3) return String(nodeValue.call(node));
      if (type !== 1) return null;
      var out = {t: String(localName.call(node))};
      var ns = namespaceURI.call(node);
      if (ns !== HTML) out.ns = String(ns);
      var names = attributeNames.call(node), a = {}, count = 0;
      for (var i = 0; i < names.length && count < 40; i++) {
        if (names[i] === shownMark) continue;
        var value = attribute.call(node, names[i]);
        if (typeof value === "string" && value.length <= 8192) { a[String(names[i])] = value; count++; }
      }
      if (count) out.a = a;
      var mark = shownMark && out.t === "img" ? attribute.call(node, shownMark) : null;
      var shown = typeof mark === "string" && /^[0-9]{1,5}$/.test(mark) ? shownSources[Number(mark)] : null;
      if (typeof shown === "string" && shown.length <= 8192) out.cs = shown;
      var c = [];
      for (var child = firstChild.call(node); child; child = nextSibling.call(child)) {
        var walked = walk(child, depth + 1);
        if (walked !== null) c.push(walked);
      }
      if (c.length) out.c = c;
      return out;
    }
    """

    /// Readability works on a copy of the document (a copy has no browsing
    /// context: nothing in it loads or runs), so the page itself is not
    /// changed. Its result element is walked into plain data (`walker`).
    static func extractionSource(readability: String) -> String {
        """
        (function () {
        var module;
        \(readability)
        \(walker)
        try {
          if (location.protocol !== "http:" && location.protocol !== "https:") return JSON.stringify({ok: false, reason: "scheme"});
          // The images the page itself has loaded: the only ones the reader may show.
          // A copy keeps the document's tree order, so the copy's n-th <img> is the
          // page's n-th: it is marked with the URL the page showed (`markShown`).
          var byTag = Document.prototype.getElementsByTagName;
          var copy = document.cloneNode(true);
          var loaded = [], images = byTag.call(document, "img"), copies = byTag.call(copy, "img");
          var paired = copies.length === images.length;
          for (var i = 0; i < images.length && loaded.length < 2000; i++) {
            var image = images[i];
            if (image.complete && image.naturalWidth > 1 && image.naturalHeight > 1 && typeof image.currentSrc === "string" && image.currentSrc) {
              loaded.push(image.currentSrc);
              if (paired) markShown(copies[i], image.currentSrc);
            }
          }
          var article = new Readability(copy, {
            maxElemsToParse: \(maxElements),
            serializer: function (element) { return element; }
          }).parse();
          if (!article || !article.content) return JSON.stringify({ok: false, reason: "no-article"});
          function text(value) { return typeof value === "string" ? value.slice(0, 2000) : null; }
          return JSON.stringify({
            ok: true,
            title: text(article.title),
            byline: text(article.byline),
            siteName: text(article.siteName),
            lang: text(article.lang),
            dir: text(article.dir),
            content: walk(article.content, 0),
            loaded: loaded
          });
        } catch (error) {
          return JSON.stringify({ok: false, reason: "error"});
        }
        })()
        """
    }

    /// A JavaScript expression: an attribute name, `prefix` and 32 hex digits
    /// from `crypto.getRandomValues`, that only this run knows. The page cannot
    /// guess it, so a mark it names cannot be one the page wrote. The caller
    /// checks `crypto` first. The extraction's shown mark and the lazy
    /// pictures' mark are both made here.
    static func randomMark(_ prefix: String) -> String {
        "\"\(prefix)\" + Array.prototype.map.call(crypto.getRandomValues(new Uint8Array(16)), function (byte) { "
            + "return (byte < 16 ? \"0\" : \"\") + byte.toString(16); }).join(\"\")"
    }

    // MARK: The page's own lazy pictures

    /// When the person opens the reader, the page is asked to load the article's
    /// pictures it was keeping for later (security's conditions:
    /// security/MERGE-7e6ad206..4283bc78.md, "Pre-read"). Answers `{"asked": n}`.
    ///
    /// What is asked for, and nothing else:
    ///
    /// - An `<img>` of the page's own document with the browser's own
    ///   `loading="lazy"`, a `src` or `srcset` the page wrote, and no picture
    ///   yet. Its `loading` attribute is set to `eager`, which starts the request
    ///   the page had already asked for, and at once back to what it was. No
    ///   other attribute is read into a URL (never `data-src` and the like), no
    ///   URL is made here, nothing scrolls, and nothing is added to the page.
    ///   A page that watches its attributes can see the two changes.
    /// - Only images inside the article, as Readability finds it. Readability
    ///   reads a copy; a copy's `<img>` is tied to the page's by a mark on the
    ///   copy alone (as `markShown` ties a shown URL), named with a number only
    ///   this run knows. A mark can only name one of the page's own images, which
    ///   must still pass the checks above.
    /// - At most `maxLazyPictures`, in the article's order.
    ///
    /// The request is the page's own: it leaves from the tab, in the tab's
    /// profile, through its content blocker, with the page's own headers.
    /// Frames, video, sound and background images are never touched: the
    /// script sets one attribute, on `<img>` elements of the main document.
    ///
    /// A page with no such image is not read at all (no copy, no Readability).
    static func lazyPicturesSource(readability: String) -> String {
        """
        (function () {
        var module;
        function answer(asked) { return JSON.stringify({asked: asked}); }
        try {
          // A list an earlier opening left (its last look never came) is not this opening's.
          delete globalThis.\(lazyPicturesName);
          if (location.protocol !== "http:" && location.protocol !== "https:") return answer(0);
          var byTag = Document.prototype.getElementsByTagName, inElement = Element.prototype.getElementsByTagName;
          var attribute = Element.prototype.getAttribute, setAttribute = Element.prototype.setAttribute;
          var complete = Object.getOwnPropertyDescriptor(HTMLImageElement.prototype, "complete").get;
          function written(image, name) {
            var value = attribute.call(image, name);
            return typeof value === "string" ? value.trim() : "";
          }
          // The browser's own lazy loading, a URL the page wrote, and no picture yet.
          function waits(image) {
            if (!(image instanceof HTMLImageElement) || complete.call(image)) return false;
            var loading = attribute.call(image, "loading");
            if (typeof loading !== "string" || loading.toLowerCase() !== "lazy") return false;
            if (written(image, "srcset")) return true;
            var src = written(image, "src");
            return src !== "" && !/^(data|blob|about|javascript):/i.test(src);
          }
          var images = Array.prototype.slice.call(byTag.call(document, "img")), waiting = [];
          for (var i = 0; i < images.length; i++) { if (waits(images[i])) waiting.push(i); }
          if (!waiting.length) return answer(0);
          if (typeof crypto !== "object" || !crypto || typeof crypto.getRandomValues !== "function") return answer(0);
          var mark = \(randomMark("data-darni-waits-"));
          var copy = document.cloneNode(true), copies = byTag.call(copy, "img");
          if (copies.length !== images.length) return answer(0);
          for (var w = 0; w < waiting.length; w++) setAttribute.call(copies[waiting[w]], mark, String(waiting[w]));
          var article = (function () {
            \(readability)
            return new Readability(copy, {
              maxElemsToParse: \(maxElements),
              serializer: function (element) { return element; }
            }).parse();
          })();
          if (!article || !article.content || typeof article.content !== "object") return answer(0);
          var kept = inElement.call(article.content, "img"), asked = [];
          for (var k = 0; k < kept.length && asked.length < \(maxLazyPictures); k++) {
            var place = attribute.call(kept[k], mark);
            if (typeof place !== "string" || !/^[0-9]{1,7}$/.test(place)) continue;
            var image = images[Number(place)];
            if (!image || asked.indexOf(image) >= 0 || !waits(image)) continue;
            var was = attribute.call(image, "loading");
            // Eager starts the request the page had asked for; then the attribute is as the page wrote it.
            setAttribute.call(image, "loading", "eager");
            setAttribute.call(image, "loading", was);
            asked.push(image);
          }
          if (asked.length) globalThis.\(lazyPicturesName) = asked;
          return answer(asked.length);
        } catch (error) {
          return answer(0);
        }
        })()
        """
    }

    /// How many of the pictures asked for are still on their way: `{"waiting": n}`.
    /// A picture that failed (or was blocked) is not waited for. The list is
    /// dropped when none is left, and at the `last` asking whatever is left.
    static func lazyPicturesWaiting(last: Bool) -> String {
        """
        (function () {
        try {
          var asked = globalThis.\(lazyPicturesName), waiting = 0;
          if (!Array.isArray(asked)) return JSON.stringify({waiting: 0});
          var complete = Object.getOwnPropertyDescriptor(HTMLImageElement.prototype, "complete").get;
          for (var i = 0; i < asked.length; i++) { if (!complete.call(asked[i])) waiting++; }
          if (!waiting || \(last ? "true" : "false")) delete globalThis.\(lazyPicturesName);
          return JSON.stringify({waiting: waiting});
        } catch (error) {
          return JSON.stringify({waiting: 0});
        }
        })()
        """
    }
}
