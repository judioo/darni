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

    /// The site a page is on: Darni's one meaning of "this site" (`SiteKey`,
    /// as iOS 7i): the exact host without `www.`, lower case, no port. Only
    /// http and https pages have one. A rule for example.com covers
    /// www.example.com, not blog.example.com.
    public static func siteKey(for url: URL?) -> String? {
        SiteKey.of(url)
    }

    static func siteKey(forHost host: String?) -> String? {
        host.flatMap(SiteKey.of(host:))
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
        for (site, value) in stored {
            guard let fields = value as? [String: Any] else { continue }
            looks[site] = ReaderAppearance(stored: fields)
        }
        return ReaderSiteRules(looks: looks)
    }

    public func save(_ rules: ReaderSiteRules) {
        if rules.isEmpty {
            defaults.removeObject(forKey: Self.key)
            return
        }
        var stored: [String: Any] = [:]
        for (site, look) in rules.looks { stored[site] = look.stored }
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
