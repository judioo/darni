import Foundation
import SidebarModel

/// The reader's two page scripts, built around the pinned Readability.js in
/// the app's resources (Resources/Reader/README.md). Both run in an isolated
/// world of the page and answer with JSON text, which `ReaderExtraction` checks.
enum ReaderScripts {
    /// What is vendored. The hashes are checked before a file is used.
    static let upstreamVersion = ReaderPageScripts.upstreamVersion
    static let upstreamRevision = ReaderPageScripts.upstreamRevision
    static let readabilityFile = ReaderPageScripts.readabilityFile
    static let readabilitySHA256 = ReaderPageScripts.readabilitySHA256
    static let readerableFile = ReaderPageScripts.readerableFile
    static let readerableSHA256 = ReaderPageScripts.readerableSHA256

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
    static let maxElements = ReaderPageScripts.maxElements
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
        ReaderPageScripts.sha256(data)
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

    /// The page scripts' text is shared with iOS (`ReaderPageScripts`, in SidebarModel).
    static func detectionSource(readerable: String) -> String { ReaderPageScripts.detectionSource(readerable: readerable) }
    static let walker = ReaderPageScripts.walker
    static let maxPhotosPutBack = ReaderPageScripts.maxPhotosPutBack
    static let reading = ReaderPageScripts.reading
    static func extractionSource(readability: String) -> String { ReaderPageScripts.extractionSource(readability: readability) }
    static func randomMark(_ prefix: String) -> String { ReaderPageScripts.randomMark(prefix) }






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
