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
    /// The most times one address is asked in one look when it does not answer.
    static let detectionMaxAsks = 3
    /// A page that answered none of a look's asks is looked at again after each of these,
    /// while it is the page shown (`BrowserViewModel.keepLookingForReaderArticle`).
    static let lookAgainAfter: [Duration] = [.seconds(4), .seconds(10), .seconds(20)]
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
    var parentNode = getter(Node.prototype, "parentNode");
    var localName = getter(Element.prototype, "localName"), namespaceURI = getter(Element.prototype, "namespaceURI");
    var attributeNames = Element.prototype.getAttributeNames, attribute = Element.prototype.getAttribute;
    var setAttribute = Element.prototype.setAttribute, hasAttribute = Element.prototype.hasAttribute;
    var budget = 60000;
    // Each element of the copy Readability reads is tied to the page's own
    // element by a mark: an attribute named with a number only this run knows,
    // whose value is the element's place among the page's elements. An
    // attribute, not the element itself, because Readability reads the copy a
    // second time from its own HTML when a first reading finds too little, and
    // that makes new elements: an attribute comes through, an element does not.
    // The mark is never written out. The URL the page itself showed for an
    // <img> (its `currentSrc`, chosen from a <picture>'s <source> or a srcset)
    // is kept by place (`shownAt`) and given apart from the attributes ("cs",
    // not "a"), so no attribute a page writes can stand in for it: a page
    // cannot know the mark's name, and the copy it is set on is made before the
    // name is.
    var nodeMark = null, shownAt = [];
    if (typeof crypto === "object" && crypto && typeof crypto.getRandomValues === "function") {
      nodeMark = \(randomMark("data-darni-node-"));
    }
    // An element's place among the page's elements, from its mark; -1 without one.
    function placeOf(element) {
      if (!nodeMark) return -1;
      var value = attribute.call(element, nodeMark);
      return typeof value === "string" && /^[0-9]{1,7}$/.test(value) ? Number(value) : -1;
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
        if (names[i] === nodeMark) continue;
        var value = attribute.call(node, names[i]);
        if (typeof value === "string" && value.length <= 8192) { a[String(names[i])] = value; count++; }
      }
      if (count) out.a = a;
      var place = out.t === "img" ? placeOf(node) : -1;
      var shown = place >= 0 ? shownAt[place] : null;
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

    /// The most photos one reading puts back into an article (`reading`).
    static let maxPhotosPutBack = 24

    /// Reads the article out of the page: `read(parse)`, for the extraction and
    /// the lazy pictures scripts (after `walker`, whose accessors it uses).
    /// `parse` is given a copy of the document and runs Readability on it. A
    /// copy has no browsing context, so nothing in it loads or runs, and the
    /// page itself is not changed: it is only read (its tree, its computed
    /// styles, where its pictures are laid out).
    ///
    /// Readability alone is not the whole reading. Two things are done around it.
    ///
    /// **Text for screen readers alone is left out** (`forScreenReadersOnly`):
    /// a label the page lays out where nobody sees it (clipped to nothing, one
    /// pixel large, or far off the page's edge) is removed from the copy before
    /// Readability reads it. Readability has no style sheet to go by, so
    /// Medium's "Press enter or click to view image in full size" came out as a
    /// line of the article above each photo. An element with `display: none` is
    /// not this rule's: a page folds real text away like that.
    ///
    /// **A heading the page does not show is left out** (`unseenHeading`): the
    /// headings a page writes for its outline or for screen readers and hides in
    /// its style sheet ("Authored by", "Article body copy" on Hakai's features;
    /// 1615 clips). Readability kept them, and the reader printed them as
    /// headings of the article. A heading counts as hidden when it, or a wrapper
    /// that holds nothing else, is not displayed, is hidden by a style sheet's
    /// rule, has no size to be read in (a font of size 0, a box cut to nothing),
    /// or is pushed off the page. A see-through heading stays: a page fades its
    /// headings in as they are scrolled to.
    ///
    /// **The article's photos Readability left out are put back** (`putBackPhotos`).
    /// It scores blocks by their text, so a photo can fall out with no text
    /// around it: a lead photo beside the article's block (Hakai), a wide
    /// figure in a wrapper of its own between the text columns (Medium), a
    /// figure whose class name looks like a banner's (NASA's "cover-wrapper").
    /// A photo is put back, at its own place in the article's order, when it is
    ///
    /// - large on the page (200 × 100 points at least, and 300 × 150 pixels of
    ///   its own once loaded), so no avatar, icon or tracking pixel;
    /// - in nothing that is not the article's: no `nav`, `aside`, `footer`,
    ///   `form`, `button` or `dialog`, no such ARIA role, nothing hidden, no
    ///   site header, and no link, but a link to a picture file (a link to
    ///   another page makes it a card for that page);
    /// - in a `<figure>`, and inside something Readability kept or between two
    ///   things it kept; or
    /// - the lead: nothing of the article comes before it. A lead must be
    ///   vouched for: it is inside something Readability kept, or shares a
    ///   block smaller than the whole page with the article's first kept part,
    ///   or is the picture the page names as its own (`og:image`,
    ///   `twitter:image`, by file name). A lead outside a figure is one image
    ///   at most, the largest.
    ///
    /// A photo after everything Readability kept, and in nothing it kept, is
    /// left out: that is where a page keeps what to read next. What is put
    /// back is a copy of the page's own element, made in the copy's document,
    /// marked as the rest is, and it goes through `ReaderSanitiser` as
    /// everything else does: a picture the page had not loaded is not shown and
    /// is counted in the reader's note.
    static let reading = """
    var byTag = Document.prototype.getElementsByTagName, inElement = Element.prototype.getElementsByTagName;
    var slice = Array.prototype.slice, contains = Node.prototype.contains;
    var removeChild = Node.prototype.removeChild, insertBefore = Node.prototype.insertBefore, appendChild = Node.prototype.appendChild;
    var importNode = Document.prototype.importNode, createElement = Document.prototype.createElement;
    var boundingRect = Element.prototype.getBoundingClientRect;
    var MARKED = " img picture figure figcaption p div section article main header h1 h2 h3 h4 h5 h6 ul ol li blockquote pre table dl ";
    var BLOCKS = " div section article main header ";
    var UNSTYLED = " html head body script style link meta title base br hr img source track wbr ";
    function named(list, element) { return list.indexOf(" " + String(localName.call(element)) + " ") >= 0; }
    function isElement(node) { return !!node && nodeType.call(node) === 1; }
    // The URL the page shows for an image it has loaded, larger than 1 x 1; else "".
    function pictureOf(image) {
      return image.complete && image.naturalWidth > 1 && image.naturalHeight > 1 && typeof image.currentSrc === "string" ? image.currentSrc : "";
    }
    // Text the page keeps for screen readers alone: laid out where nobody sees it.
    function forScreenReadersOnly(element) {
      var style = getComputedStyle(element);
      if (!style || style.display === "none") return false;
      if (style.position !== "absolute" && style.position !== "fixed") return false;
      var clip = /^rect\\(\\s*(-?[\\d.]+)px[,\\s]+(-?[\\d.]+)px[,\\s]+(-?[\\d.]+)px[,\\s]+(-?[\\d.]+)px\\s*\\)$/.exec(style.clip || "");
      var clipped = clip !== null && (Number(clip[2]) - Number(clip[4]) <= 1 || Number(clip[3]) - Number(clip[1]) <= 1);
      var cut = /^(inset\\(\\s*(50|100)%|circle\\(\\s*0(px|%)?[\\s)])/.test(style.clipPath || "");
      var box = boundingRect.call(element);
      var tiny = box.width <= 1 && box.height <= 1 && style.overflowX !== "visible" && style.overflowY !== "visible";
      var away = box.right < -500 || box.bottom + window.scrollY < -500;
      if (!clipped && !cut && !tiny && !away) return false;
      // Text alone: a picture or a film kept out of sight this way is not a label.
      return !inElement.call(element, "img").length && !inElement.call(element, "picture").length
        && !inElement.call(element, "video").length && !inElement.call(element, "iframe").length;
    }
    // A heading the page does not show: one written for the document's outline or for screen
    // readers ("Authored by" and "Article body copy" on a magazine's feature), hidden by any of
    // the ways a style sheet hides a line. Asked of headings only, and of a short one that is
    // text alone. A heading inside something folded away (a closed panel) is not this rule's:
    // it is not hidden by itself, and it goes or stays with the text it heads.
    var textOf = getter(Node.prototype, "textContent"), clientRects = Element.prototype.getClientRects;
    function hides(element) {
      var style = getComputedStyle(element);
      if (!style) return false;
      if (style.display === "none") return true;
      // Hidden by a rule of its own, not with everything around it (Readability's own rule
      // for an element's own style, here for a style sheet's too).
      if (style.visibility === "hidden" || style.visibility === "collapse") {
        var up = parentNode.call(element), above = isElement(up) ? getComputedStyle(up) : null;
        if (!above || above.visibility === "visible") return true;
      }
      if (parseFloat(style.fontSize) === 0 || parseFloat(style.textIndent) <= -500) return true;
      if (/^(inset\\(\\s*(50|100)%|circle\\(\\s*0(px|%)?[\\s)])/.test(style.clipPath || "")) return true;
      // Laid out (something folded away has no box at all), and cut to nothing or far off the page.
      if (!clientRects.call(element).length) return false;
      var box = boundingRect.call(element);
      if ((box.width <= 1 && style.overflowX !== "visible") || (box.height <= 1 && style.overflowY !== "visible")) return true;
      return box.right < -500 || box.bottom + window.scrollY < -500;
    }
    function unseenHeading(element) {
      if (!named(" h1 h2 h3 h4 h5 h6 ", element) && attribute.call(element, "role") !== "heading") return false;
      var text = String(textOf.call(element) || "").trim();
      if (!text || text.length > 160) return false;
      if (inElement.call(element, "img").length || inElement.call(element, "picture").length) return false;
      if (hides(element)) return true;
      // A wrapper that holds the heading and nothing else may be what is hidden.
      var up = parentNode.call(element);
      return isElement(up) && !named(" body html ", up) && String(textOf.call(up) || "").trim() === text && hides(up);
    }
    // Not drawn at all. Only asked of what is put back: a page folds real text away like this,
    // and Readability's own reading keeps it; in a photo's figure it is the other caption or
    // picture, for a narrower or wider window.
    function notDrawn(element) {
      var style = getComputedStyle(element);
      return !!style && (style.display === "none" || style.visibility === "hidden" || style.visibility === "collapse");
    }
    function remove(nodes) {
      for (var i = 0; i < nodes.length; i++) {
        var parent = parentNode.call(nodes[i]);
        if (parent) removeChild.call(parent, nodes[i]);
      }
    }
    // The article: {article: Readability's, lives: the page's elements by place, loaded: the URLs
    // of the pictures the page has loaded}; null when there is none.
    function read(parse) {
      var copy = document.cloneNode(true);
      var lives = slice.call(byTag.call(document, "*")), copies = slice.call(byTag.call(copy, "*"));
      // A copy keeps the document's tree order, so its n-th element is the page's n-th.
      var paired = nodeMark !== null && lives.length === copies.length, loaded = [], unseen = [];
      for (var i = 0; i < lives.length; i++) {
        var live = lives[i], isImage = String(localName.call(live)) === "img";
        var url = isImage ? pictureOf(live) : "";
        if (url && loaded.length < 2000) loaded.push(url);
        if (!paired) continue;
        if (named(MARKED, live)) setAttribute.call(copies[i], nodeMark, String(i));
        if (url) {
          shownAt[i] = url;
          // An <img> with no src of its own (a <picture>'s, fed by its <source>) is
          // one Readability removes as an empty placeholder: it gets the URL the page showed.
          if (!hasAttribute.call(copies[i], "src")) setAttribute.call(copies[i], "src", url);
        }
        if (!named(UNSTYLED, live) && (forScreenReadersOnly(live) || unseenHeading(live))) unseen.push(copies[i]);
      }
      remove(unseen);
      var article = parse(copy);
      if (!article || !article.content || typeof article.content !== "object") return null;
      if (paired) putBackPhotos(article.content, lives, copy);
      return {article: article, lives: lives, loaded: loaded};
    }
    function putBackPhotos(content, lives, copy) {
      var placeOfLive = new Map();
      for (var i = 0; i < lives.length; i++) placeOfLive.set(lives[i], i);
      // Readability's article as it stands: each marked element and its place, in the article's order.
      function keptNow() {
        var list = [], inside = inElement.call(content, "*");
        for (var i = 0; i < inside.length; i++) {
          var place = placeOf(inside[i]);
          if (place >= 0 && place < lives.length) list.push({element: inside[i], place: place});
        }
        return list;
      }
      var kept = keptNow(), has = {};
      if (!kept.length) return;
      for (var k = 0; k < kept.length; k++) has[kept[k].place] = true;
      function bigEnough(image) {
        var box = boundingRect.call(image);
        if (box.width < 200 || box.height < 100) return false;
        return !image.complete || !(image.naturalWidth > 0) || (image.naturalWidth >= 300 && image.naturalHeight >= 150);
      }
      function ancestor(element, name) {
        for (var up = parentNode.call(element); isElement(up); up = parentNode.call(up)) {
          if (String(localName.call(up)) === name && namespaceURI.call(up) === HTML) return up;
        }
        return null;
      }
      function linksToPicture(link) {
        var href = attribute.call(link, "href");
        return typeof href === "string" && /\\.(jpe?g|png|gif|webp|avif)$/i.test(href.split("#")[0].split("?")[0]);
      }
      // In something that is not the article's.
      function apart(image) {
        for (var e = image; isElement(e); e = parentNode.call(e)) {
          var name = String(localName.call(e));
          if (hasAttribute.call(e, "hidden") || attribute.call(e, "aria-hidden") === "true") return true;
          if (e === image) continue;
          if (" nav aside footer form button dialog menu noscript template ".indexOf(" " + name + " ") >= 0) return true;
          var role = attribute.call(e, "role");
          if (typeof role === "string"
              && " navigation complementary contentinfo banner search dialog alertdialog menu menubar toolbar tablist ".indexOf(" " + role.trim().toLowerCase() + " ") >= 0) return true;
          if (name === "a" && hasAttribute.call(e, "href") && !linksToPicture(e)) return true;
          if (name === "header" && !ancestor(e, "article") && !ancestor(e, "main")) return true;
        }
        return false;
      }
      // Nothing Readability kept comes before it but what it is inside.
      function leads(live, place) {
        for (var k = 0; k < kept.length; k++) {
          if (kept[k].place < place && !contains.call(lives[kept[k].place], live)) return false;
        }
        return true;
      }
      function fileKey(url) {
        if (typeof url !== "string" || !url) return "";
        var path = url.split("#")[0].split("?")[0], name = path.slice(path.lastIndexOf("/") + 1).toLowerCase();
        return name.replace(/-\\d+x\\d+(?=\\.[a-z0-9]+$)/, "").replace(/-scaled(?=\\.[a-z0-9]+$)/, "");
      }
      // The picture the page names as its own.
      function declared(image) {
        var keys = [fileKey(image.currentSrc), fileKey(attribute.call(image, "src"))], metas = byTag.call(document, "meta");
        for (var m = 0; m < metas.length; m++) {
          var which = attribute.call(metas[m], "property") || attribute.call(metas[m], "name");
          which = typeof which === "string" ? which.trim().toLowerCase() : "";
          if (" og:image og:image:url og:image:secure_url twitter:image twitter:image:src ".indexOf(" " + which + " ") < 0 || !which) continue;
          var key = fileKey(attribute.call(metas[m], "content"));
          if (key.length >= 5 && keys.indexOf(key) >= 0) return true;
        }
        return false;
      }
      // A lead is the article's when it is inside something kept, or shares a block
      // smaller than the whole page with the first thing kept, or the page names it.
      function vouched(live, image) {
        var first = null;
        for (var k = 0; k < kept.length && !first; k++) {
          if (!contains.call(lives[kept[k].place], live)) first = lives[kept[k].place];
        }
        for (var up = parentNode.call(live); isElement(up); up = parentNode.call(up)) {
          if (has[placeOfLive.get(up)]) return true;
          if (first && contains.call(up, first)) {
            var name = String(localName.call(up));
            if (name !== "body" && name !== "html") return true;
            break;
          }
        }
        return declared(image);
      }
      function area(image) { var box = boundingRect.call(image); return box.width * box.height; }
      var units = [], figures = [], lead = null;
      for (var i = 0; i < lives.length && units.length < \(maxPhotosPutBack); i++) {
        var image = lives[i];
        if (String(localName.call(image)) !== "img" || namespaceURI.call(image) !== HTML || has[i]) continue;
        if (!bigEnough(image) || apart(image)) continue;
        var figure = ancestor(image, "figure");
        if (figure) {
          var at = placeOfLive.get(figure);
          if (has[at] || figures.indexOf(figure) >= 0) continue;
          figures.push(figure);
          if (leads(figure, at) && !vouched(figure, image)) continue;
          units.push({live: figure, place: at});
        } else if (leads(image, i) && vouched(image, image) && (!lead || area(image) > area(lead.live))) {
          lead = {live: image, place: i};
        }
      }
      if (lead) units.push(lead);
      units.sort(function (a, b) { return a.place - b.place; });
      function holds(element, place, later) {
        var own = placeOf(element);
        if (own >= 0 && (later ? own > place : own < place)) return true;
        var inside = inElement.call(element, "*");
        for (var i = 0; i < inside.length; i++) {
          var p = placeOf(inside[i]);
          if (p >= 0 && (later ? p > place : p < place)) return true;
        }
        return false;
      }
      function putBack(unit) {
        var clone = importNode.call(copy, unit.live, true);
        var from = [unit.live].concat(slice.call(inElement.call(unit.live, "*")));
        var to = [clone].concat(slice.call(inElement.call(clone, "*"))), unseen = [];
        if (from.length !== to.length) return;
        for (var i = 0; i < from.length; i++) {
          var place = placeOfLive.get(from[i]);
          if (typeof place !== "number") continue;
          if (named(MARKED, from[i])) setAttribute.call(to[i], nodeMark, String(place));
          if (typeof shownAt[place] === "string" && !hasAttribute.call(to[i], "src")) setAttribute.call(to[i], "src", shownAt[place]);
          if (i === 0) continue;
          var isImage = String(localName.call(from[i])) === "img";
          if (isImage ? notDrawn(from[i]) : !named(UNSTYLED, from[i]) && (notDrawn(from[i]) || forScreenReadersOnly(from[i]) || unseenHeading(from[i]))) unseen.push(to[i]);
        }
        remove(unseen);
        var holder = clone;
        if (String(localName.call(clone)) === "img") {
          holder = createElement.call(copy, "figure");
          appendChild.call(holder, clone);
        }
        var list = keptNow(), byPlace = {};
        for (var k = 0; k < list.length; k++) { if (!(list[k].place in byPlace)) byPlace[list[k].place] = list[k].element; }
        // Inside the nearest block Readability kept around it: before that block's first part that holds something later.
        for (var up = parentNode.call(unit.live); isElement(up); up = parentNode.call(up)) {
          var block = byPlace[placeOfLive.get(up)];
          if (!block || !named(BLOCKS, block)) continue;
          for (var child = firstChild.call(block); child; child = nextSibling.call(child)) {
            if (isElement(child) && holds(child, unit.place, true)) { insertBefore.call(block, holder, child); return; }
          }
          appendChild.call(block, holder);
          return;
        }
        // Else before the first thing kept that comes later, as far up as nothing earlier is inside.
        var next = null;
        for (var n = 0; n < list.length && !next; n++) { if (list[n].place > unit.place) next = list[n].element; }
        if (!next) return;
        for (var parent = parentNode.call(next); parent && parent !== content; parent = parentNode.call(next)) {
          if (named(BLOCKS, parent) && holds(parent, unit.place, false)) break;
          next = parent;
        }
        insertBefore.call(parentNode.call(next), holder, next);
      }
      for (var u = 0; u < units.length; u++) putBack(units[u]);
    }
    """

    /// Readability works on a copy of the document (a copy has no browsing
    /// context: nothing in it loads or runs), so the page itself is not
    /// changed. Its result element is walked into plain data (`walker`), with
    /// the article's photos it left out put back and the page's text for
    /// screen readers alone left out (`reading`).
    static func extractionSource(readability: String) -> String {
        """
        (function () {
        var module;
        \(readability)
        \(walker)
        \(reading)
        try {
          if (location.protocol !== "http:" && location.protocol !== "https:") return JSON.stringify({ok: false, reason: "scheme"});
          // `loaded` is the images the page itself has loaded: the only ones the reader may show.
          var found = read(function (copy) {
            return new Readability(copy, {
              maxElemsToParse: \(maxElements),
              serializer: function (element) { return element; }
            }).parse();
          });
          if (!found) return JSON.stringify({ok: false, reason: "no-article"});
          var article = found.article;
          function text(value) { return typeof value === "string" ? value.slice(0, 2000) : null; }
          return JSON.stringify({
            ok: true,
            title: text(article.title),
            byline: text(article.byline),
            siteName: text(article.siteName),
            lang: text(article.lang),
            dir: text(article.dir),
            content: walk(article.content, 0),
            loaded: found.loaded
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
    /// - Only images inside the article, as the reader reads it (`reading`):
    ///   Readability's own reading of a copy, with the article's photos it left
    ///   out put back. A copy's `<img>` is tied to the page's by a mark on the
    ///   copy alone, named with a number only this run knows. A mark can only
    ///   name one of the page's own images, which must still pass the checks above.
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
        \(walker)
        \(reading)
        try {
          // A list an earlier opening left (its last look never came) is not this opening's.
          delete globalThis.\(lazyPicturesName);
          if (location.protocol !== "http:" && location.protocol !== "https:") return answer(0);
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
          var images = byTag.call(document, "img"), any = false;
          for (var i = 0; i < images.length && !any; i++) any = waits(images[i]);
          if (!any || !nodeMark) return answer(0);
          var found = read(function (copy) {
            \(readability)
            return new Readability(copy, {
              maxElemsToParse: \(maxElements),
              serializer: function (element) { return element; }
            }).parse();
          });
          if (!found) return answer(0);
          var kept = inElement.call(found.article.content, "img"), asked = [];
          for (var k = 0; k < kept.length && asked.length < \(maxLazyPictures); k++) {
            var place = placeOf(kept[k]);
            if (place < 0) continue;
            var image = found.lives[place];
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
