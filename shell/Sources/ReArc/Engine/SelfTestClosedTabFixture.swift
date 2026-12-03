import Foundation

/// The self-test's pages for what a closed tab leaves running
/// (docs/releases/next/task-manager-closed-tabs.md): a plain page, whose
/// renderer must end as its tab closes, and a page whose service worker
/// keeps the renderer after the close, which the Task Manager then lists as
/// "Closed tab: <title>, still running".
///
/// Each page has a host of its own under `.localhost`. A host of its own is a
/// site of its own, so no other page of the run shares the renderer, and a
/// service worker is allowed there (a `.localhost` origin counts as secure).
/// The self-test's resolver rules fail every name but the loopback ones, so
/// the two hosts have rules of their own (`resolverRules`) that answer them
/// with 127.0.0.1, where the fixture server listens. Nothing leaves the Mac.
///
/// Here, outside `REARC_CHROMIUM`, so the unit tests can load the pages.
enum SelfTestClosedTabFixture {
    static let plainHost = "closed-tab-plain.localhost"
    static let workerHost = "closed-tab-worker.localhost"

    /// `--host-resolver-rules` entries that answer the two hosts with the
    /// loopback address. They go before the rule that fails every other name
    /// (`ChromiumLaunchArguments.selfTestNoOutsideNetworkSwitches`).
    static let resolverRules = "MAP \(plainHost) 127.0.0.1, MAP \(workerHost) 127.0.0.1"

    static let plainPath = "/closed-tab/plain"
    static let workerPath = "/closed-tab/worker"
    /// The worker's script. Its scope is its folder, so a page of the host at another path is not the worker's.
    static let workerScriptPath = "/closed-tab/sw.js"

    static let plainTitle = "Closed tab plain page"
    /// The worker page's title once its service worker has answered a message: the worker runs.
    static let workerTitle = "Closed tab worker page"
    static let workerPendingTitle = "Closed tab worker page: starting"
    /// Followed by the error: the worker did not register or did not answer.
    static let workerFailedPrefix = "Closed tab worker page: failed"

    /// `path` on `host`, at the fixture server's port (`base` is its origin, "http://127.0.0.1:<port>").
    static func url(base: String, host: String, path: String) -> URL? {
        guard var parts = URLComponents(string: base), parts.host != nil else { return nil }
        parts.host = host
        parts.path = path
        return parts.url
    }

    static func response(forPath path: String) -> (body: Data, type: String)? {
        switch path {
        case plainPath: return (Data(plainHTML.utf8), "text/html; charset=utf-8")
        case workerPath: return (Data(workerHTML.utf8), "text/html; charset=utf-8")
        case workerScriptPath: return (Data(workerScript.utf8), "text/javascript; charset=utf-8")
        default: return nil
        }
    }

    static let plainHTML = """
    <!doctype html><html><head><title>\(plainTitle)</title></head>
    <body><p>A page with no worker: its process ends when its tab closes.</p></body></html>
    """

    /// Registers the worker, waits until it is active, and asks it for an
    /// answer: a worker registered by an earlier run is not started by the
    /// page's load alone (it has no fetch handler), a message starts it.
    static let workerHTML = """
    <!doctype html><html><head><title>\(workerPendingTitle)</title></head>
    <body><p>A page with a service worker: the worker keeps the process after the tab closes.</p><script>
    (async () => {
      try {
        await navigator.serviceWorker.register('\(workerScriptPath)');
        const registration = await navigator.serviceWorker.ready;
        const answered = new Promise((resolve, reject) => {
          navigator.serviceWorker.addEventListener('message', event => { if (event.data === 'pong') resolve(); });
          setTimeout(() => reject(new Error('the worker did not answer')), 8000);
        });
        registration.active.postMessage('ping');
        await answered;
        document.title = '\(workerTitle)';
      } catch (error) {
        document.title = '\(workerFailedPrefix): ' + error;
      }
    })();
    </script></body></html>
    """

    static let workerScript = """
    self.addEventListener('install', () => self.skipWaiting());
    self.addEventListener('activate', event => event.waitUntil(self.clients.claim()));
    self.addEventListener('message', event => { if (event.data === 'ping') event.source.postMessage('pong'); });
    """
}
