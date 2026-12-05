import Foundation

/// A tab with no page: its saved address and its title. One place for what a new tab, a tab
/// waiting for a link's page (`IncomingLinkCommit`) and a tab taken off one of Chromium's AI
/// pages (`NavigationURLPolicy.isRefusedAIPage`) are saved as (consistency, could 3 of the
/// next-nightly review).
public enum BlankTab {
    public static let url = URL(string: "about:blank")!
    public static let title = "New Tab"

    /// Whether `url` is the blank page.
    public static func isBlank(_ url: URL?) -> Bool {
        url?.absoluteString == BlankTab.url.absoluteString
    }
}
