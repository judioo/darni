import Foundation
import WebKit

/// Removes the on-disk WebKit data stores the WebKit pass makes
/// (`WebKitProfileStores.keepsProfilesOnDisk`), without ever holding a test.
///
/// WebKit removes a store only once no page uses it, and the answer comes from
/// other processes: a closed page's own process has to go before WebKit lets
/// go of its store ("Data store is in use" until then), and the removal itself
/// is answered by the network process. About a second after a page has loaded
/// WebKit puts both under its background assertion (its log, subsystem
/// com.apple.WebKit, category ProcessSuspension), and beside other heavy work
/// they then answer late. Measured on 2026-11-30, four copies of a test side
/// by side under a processor load: a store stayed "in use" for 22 to 59 s
/// after its page, quiet for 10 s, was closed; a removal WebKit had accepted
/// was answered after 84 to 101 s, or not within 300 s. In one such run the
/// network process logged the request 3 min 21 s after it was sent, when the
/// run was stopped, and was idle when sampled in between.
///
/// `try? await WKWebsiteDataStore.remove(forIdentifier:)` in a `tearDown`
/// waited for that answer with no limit: the stalls of 2026-11-30 in
/// `WebKitWindowsAndSharingTests` (a sample of one stalled run shows the test
/// process idle in that `tearDown`). It also asked at once, while the page it
/// had just closed still held the store, so nearly every store was refused
/// and left behind.
///
/// Here a store is asked for and the answer is waited for a short time only. A
/// store WebKit has not let go of yet, or has not answered for, is asked for
/// again after the next test, when its page's process has had time to go.
/// What is still left when the process ends is a folder under the test
/// runner's own `~/Library/WebKit`, as before; no test waits for it.
@MainActor
enum WebKitTestStores {
    /// Still to be removed.
    private static var waiting: Set<UUID> = []
    /// Asked for, and WebKit has not answered yet.
    private static var asked: Set<UUID> = []

    /// Asks WebKit to remove `stores` and those left from earlier tests, and
    /// waits up to `seconds` for it. Release the pages that use them first.
    static func remove(_ stores: some Sequence<UUID>, waitingUpTo seconds: TimeInterval = 2) async {
        waiting.formUnion(stores)
        let deadline = Date().addingTimeInterval(seconds)
        while !waiting.isEmpty {
            for id in waiting.subtracting(asked) {
                asked.insert(id)
                WKWebsiteDataStore.remove(forIdentifier: id) { error in
                    MainActor.assumeIsolated {
                        asked.remove(id)
                        // Refused while a page's process still holds it: asked again on the next round.
                        if error == nil { waiting.remove(id) }
                    }
                }
            }
            guard Date() < deadline else { return }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
    }
}
