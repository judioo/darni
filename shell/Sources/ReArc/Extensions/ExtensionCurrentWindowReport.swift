import Foundation

/// What the self-test's popup fixture says an extension is given as its
/// current window (engine tab/110, feature `extension_current_window_incognito`):
/// `tabs.query({active: true, currentWindow: true})` and `windows.getCurrent()`
/// as its action popup gets them and as its service worker gets them, and how
/// many off-the-record tabs `tabs.query({})` shows it. The popup appends it to
/// its title as JSON (`titlePrefix`), where the self-test reads it: the engine
/// evaluates no script in an extension's page.
struct ExtensionCurrentWindowReport: Decodable, Equatable {
    struct TabRef: Decodable, Equatable {
        /// Chromium's extension tab ID (`ReArcExtensionTabState.tab_id`).
        var id: Int32
        var windowId: Int32
        var incognito: Bool
    }

    struct WindowRef: Decodable, Equatable {
        var id: Int32?
        var incognito: Bool?
        var focused: Bool?
        /// `windows.getCurrent()` failed with this.
        var error: String?
    }

    /// One caller's view: the popup's, or the service worker's.
    struct View: Decodable, Equatable {
        var tabs: [TabRef]?
        var window: WindowRef?
        /// The service worker did not answer.
        var error: String?

        /// The current window is `window`, off the record, and its active tab is `tab` and nothing else.
        func isExactly(tab: Int32, window: Int32) -> Bool {
            guard let tabs, tabs.count == 1, let only = tabs.first else { return false }
            return only.id == tab && only.windowId == window && only.incognito
                && self.window?.id == window && self.window?.incognito == true
        }

        /// Neither the private tab, nor its window, nor anything off the record.
        func namesNothingPrivate(tab: Int32, window: Int32) -> Bool {
            let tabs = tabs ?? []
            return !tabs.contains { $0.id == tab || $0.windowId == window || $0.incognito }
                && self.window?.id != window && self.window?.incognito != true
        }
    }

    var popup: View
    var worker: View
    /// Off-the-record tabs in `tabs.query({})`.
    var incognitoTabs: Int

    /// The fixture's title before its report: the popup's own view count.
    static let titlePrefix = "popup:1 "

    /// From the popup's title; nil while it holds no report (the popup has not
    /// asked yet, or it had nothing to say: `SelfTestExtensionFixture`).
    init?(popupTitle: String?) {
        guard let title = popupTitle, title.hasPrefix(Self.titlePrefix),
              let report = try? JSONDecoder().decode(Self.self, from: Data(title.dropFirst(Self.titlePrefix.count).utf8)) else { return nil }
        self = report
    }
}
