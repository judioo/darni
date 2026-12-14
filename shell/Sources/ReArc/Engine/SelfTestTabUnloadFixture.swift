import Foundation

/// The self-test's page for the automatic unload of a page the engine will
/// not discard (docs/releases/next/tab-unload-fix.md): a page with a handler
/// for leaving it, as mail, documents and feeds have, that holds memory the
/// step can see come back.
///
/// It is served on the closed-tab step's plain host
/// (`SelfTestClosedTabFixture.plainHost`): a site of its own, so no other
/// page of the run shares its renderer and the process ends with the page,
/// and a name the self-test's resolver rules already answer from loopback.
/// That step has closed its own page of the host by the time this one runs.
///
/// Here, outside `REARC_CHROMIUM`, so the unit tests can load the page.
enum SelfTestTabUnloadFixture {
    static let host = SelfTestClosedTabFixture.plainHost
    static let appPath = "/tab-unload/app"

    /// The page's title until its memory is written, and after.
    static let startingTitle = "Tab unload app page: starting"
    static let readyTitle = "Tab unload app page"

    /// What the page holds: `blockCount` blocks of `blockBytes`, each written through.
    static let blockCount = 24
    static let blockBytes = 4 * 1024 * 1024
    static var heldBytes: UInt64 { UInt64(blockCount * blockBytes) }

    static func url(base: String) -> URL? {
        SelfTestClosedTabFixture.url(base: base, host: host, path: appPath)
    }

    static func response(forPath path: String) -> (body: Data, type: String)? {
        path == appPath ? (Data(appHTML.utf8), "text/html; charset=utf-8") : nil
    }

    /// The handler does nothing, and nothing is unsaved: having it is what
    /// makes Chromium refuse to discard the page (`ReArcTabDiscard` answers
    /// "invalid state" for a page with a beforeunload, unload or pagehide
    /// handler in any frame). The blocks are written so that they are really
    /// in memory, with bytes that differ so that they are not shared.
    static let appScript = """
    window.addEventListener('pagehide', function () {});
    window.held = [];
    for (let i = 0; i < \(blockCount); i++) {
      const block = new Uint8Array(\(blockBytes));
      for (let j = 0; j < block.length; j += 1024) block[j] = (i * 31 + j / 1024) & 255;
      window.held.push(block);
    }
    document.title = '\(readyTitle)';
    """

    static let appHTML = """
    <!doctype html><html><head><title>\(startingTitle)</title></head>
    <body><p>A page with a handler for leaving it, holding \(blockCount * blockBytes / (1024 * 1024)) MB.</p><script>
    \(appScript)
    </script></body></html>
    """
}
