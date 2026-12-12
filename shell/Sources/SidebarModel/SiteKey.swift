import Foundation

/// "This site", one meaning on the Mac (consistency's review of the Reader
/// range, 2026-12-07), the same as iOS's (7i, security C5.4, and 7e's site
/// settings): a page's exact host without `www.`, through the shared host
/// rules (`ContentBlockingHost`). `www.example.com` and `example.com` are one
/// site; `blog.example.com` is another, so a choice stays narrow.
///
/// Darni's own per-site choices use it: "Always use Reader" and dark mode on
/// a site. Not the engine's own per-site state, which keeps Chromium's rules:
/// page zoom (by whole host) and permissions (by origin, `PageOrigin`).
///
/// The host is lower case and in its ASCII (punycode) form, with no port. An
/// IPv6 literal keeps its brackets (the shared host rule has no IPv6, and
/// dark mode kept such sites before).
public enum SiteKey {
    /// The site of a web page; nil for a page that is no site (about:, file:,
    /// the engine's own pages, an extension's).
    public static func of(_ url: URL?) -> String? {
        if let host = ContentBlockingHost.pageHost(url) { return of(host: host) }
        guard let url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = URLComponents(url: url, resolvingAgainstBaseURL: false)?.encodedHost?.lowercased() else { return nil }
        // The parser may give an IPv6 host with or without its brackets.
        return ipv6Literal(host) ?? ipv6Literal("[" + host + "]")
    }

    /// The site of a host as stored (a choice an older build kept, a name
    /// typed): the same rule, or nil when it is no host.
    public static func of(host: String) -> String? {
        let text = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let literal = ipv6Literal(text) { return literal }
        return ContentBlockingHost.normalized(text)
    }

    /// The hosts a page of the site may have, for an engine that matches a
    /// page's host whole (`ReArcProfileSetWebsiteDarkMode`): the site and its
    /// `www.` form. An IP address has no `www.` form.
    public static func pageHosts(of key: String) -> [String] {
        guard !isIPAddress(key) else { return [key] }
        let www = "www." + key
        return www.utf8.count <= 253 ? [key, www] : [key]
    }

    static func isIPAddress(_ key: String) -> Bool {
        if ipv6Literal(key) != nil { return true }
        let parts = key.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts.allSatisfy { part in UInt8(part) != nil }
    }

    /// "[::1]" as written in a URL's host.
    static func ipv6Literal(_ host: String) -> String? {
        guard host.hasPrefix("["), host.hasSuffix("]"), host.count > 2, host.utf8.count <= 64 else { return nil }
        let inner = host.dropFirst().dropLast()
        guard inner.contains(":"),
              inner.unicodeScalars.allSatisfy({ CharacterSet(charactersIn: "0123456789abcdef:.").contains($0) }) else { return nil }
        return host
    }
}
