import Foundation

/// "Always use Reader on <site>" (orchestrator's decision for the owner's
/// request, 2026-12-07): a site the person chose opens in Reader whenever
/// one of its pages reads as an article, with a reader look of its own.
///
/// Rule-based: the person's own list of sites, nothing guessed. Kept per
/// Mac in the app's defaults, with no sync record (as Keep from
/// Auto-Archive). These are the only reader settings that name a site, so
/// the list is shown in Settings and each site can be taken off there or
/// from Reader's own menu. A private window never adds a site.
public struct ReaderSiteRules: Equatable, Sendable {
    /// Each site's look, by `siteKey`.
    public private(set) var looks: [String: ReaderAppearance]

    public init(looks: [String: ReaderAppearance] = [:]) {
        var kept: [String: ReaderAppearance] = [:]
        for (site, look) in looks {
            if let key = Self.siteKey(forHost: site) { kept[key] = look }
        }
        self.looks = kept
    }

    /// The site a page is on: its host in lower case, without `www.` and
    /// without a port. Only http and https pages have one. A rule for
    /// example.com covers www.example.com, not blog.example.com.
    public static func siteKey(for url: URL?) -> String? {
        guard let url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
        return siteKey(forHost: url.host())
    }

    static func siteKey(forHost host: String?) -> String? {
        guard var host = host?.lowercased().trimmingCharacters(in: .whitespaces), !host.isEmpty else { return nil }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        guard !host.isEmpty, host.count <= 253,
              host.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) || ".-:[]".unicodeScalars.contains($0) })
        else { return nil }
        return host
    }

    /// The sites with the rule on, in order for a list.
    public var sites: [String] { looks.keys.sorted() }

    public var isEmpty: Bool { looks.isEmpty }

    public func isOn(for url: URL?) -> Bool { look(for: url) != nil }

    public func look(for url: URL?) -> ReaderAppearance? {
        Self.siteKey(for: url).flatMap { looks[$0] }
    }

    /// Turns the rule on for the page's site, starting from the look the reader shows now.
    @discardableResult
    public mutating func turnOn(for url: URL?, look: ReaderAppearance) -> Bool {
        guard let key = Self.siteKey(for: url) else { return false }
        looks[key] = look
        return true
    }

    public mutating func turnOff(site: String) {
        guard let key = Self.siteKey(forHost: site) else { return }
        looks[key] = nil
    }

    public mutating func turnOff(for url: URL?) {
        guard let key = Self.siteKey(for: url) else { return }
        looks[key] = nil
    }

    /// A new look for a site that has the rule; a site without it is left as it is.
    public mutating func setLook(_ look: ReaderAppearance, for url: URL?) {
        guard let key = Self.siteKey(for: url), looks[key] != nil else { return }
        looks[key] = look
    }
}

/// Reads and writes the rules in the app's defaults: one dictionary, site to
/// its look's four values. A look value this build does not know reads as
/// that setting's default; an entry that is not a site is dropped.
public struct ReaderSiteRuleStore {
    public static let key = "rearc.reader.alwaysSites"

    public let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func load() -> ReaderSiteRules {
        guard let stored = defaults.dictionary(forKey: Self.key) else { return ReaderSiteRules() }
        var looks: [String: ReaderAppearance] = [:]
        let standard = ReaderAppearance()
        for (site, value) in stored {
            guard let fields = value as? [String: Any] else { continue }
            let size = (fields["size"] as? Int).flatMap { ReaderAppearance.sizeRange.contains($0) ? $0 : nil }
            looks[site] = ReaderAppearance(
                font: (fields["font"] as? String).flatMap(ReaderAppearance.Font.init(rawValue:)) ?? standard.font,
                size: size ?? standard.size,
                width: (fields["width"] as? String).flatMap(ReaderAppearance.Width.init(rawValue:)) ?? standard.width,
                theme: (fields["theme"] as? String).flatMap(ReaderAppearance.Theme.init(rawValue:)) ?? standard.theme
            )
        }
        return ReaderSiteRules(looks: looks)
    }

    public func save(_ rules: ReaderSiteRules) {
        if rules.isEmpty {
            defaults.removeObject(forKey: Self.key)
            return
        }
        var stored: [String: Any] = [:]
        for (site, look) in rules.looks {
            stored[site] = ["font": look.font.rawValue, "size": look.size, "width": look.width.rawValue, "theme": look.theme.rawValue]
        }
        defaults.set(stored, forKey: Self.key)
    }
}

/// The one-time hint that shows where Reader is: the first time a page that
/// reads as an article is shown, and never again on this Mac.
public struct ReaderButtonHintStore {
    public static let key = "rearc.reader.buttonHintShown"

    public let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var wasShown: Bool { defaults.bool(forKey: Self.key) }

    public func markShown() { defaults.set(true, forKey: Self.key) }
}
