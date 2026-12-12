import Foundation

/// Whether a host is on this device or its network, not a public site: the one rule for it,
/// beside `ContentBlockingHost` (consistency's could on iOS 7d). iOS's Summaries from Google
/// never sends such an address (`GoogleSummary.address`); the Mac can ask the same question.
public enum LocalHost {
    /// localhost and its names, `.local`, `.internal`, `.home.arpa`, `.lan`, `.intranet`, any IP
    /// address (which covers the private ranges), and a host of one word. Lower case and
    /// trailing dots don't matter.
    public static func isLocal(_ host: String) -> Bool {
        var name = host.lowercased()
        while name.hasSuffix(".") { name.removeLast() }
        if name.hasPrefix("[") || name.contains(":") { return true }
        if name == "localhost" || name.hasSuffix(".localhost") { return true }
        for suffix in [".local", ".internal", ".home.arpa", ".lan", ".intranet"] where name.hasSuffix(suffix) { return true }
        if !name.contains(".") { return true }
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        if parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }) { return true }
        if name.hasPrefix("0x") || parts.last?.allSatisfy(\.isNumber) == true { return true }
        return false
    }
}
