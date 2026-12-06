import Foundation

/// "On for new installs, offered once to existing ones" (consistency's should 2 on iOS
/// suggestions-on-default): the rule and its crash safety in one place.
///
/// - `install`: whether the install was new or existing, decided once, at the first launch of
///   the build that has the feature, and kept.
/// - `offerShown`: marked BEFORE the offer first shows, on show and not on answer, so a crash
///   while it is on screen can't show it a second time.
///
/// It is `ContentBlockingRollout`'s shape without blocking's words. iOS's search suggestions
/// use it. Content blocking keeps its own type for now: its rollout is decoded inside the
/// sidebar file's `contentBlocking` key, and moving that is its own change.
public struct FeatureRollout: Equatable, Codable, Sendable {
    public enum Install: String, Codable, Sendable {
        /// No data before that launch: the feature starts on.
        case new
        /// From before the feature: it stays as it was, and is offered once.
        case existing
    }

    /// Nil until the first launch of the build that has the feature.
    public var install: Install?
    /// Set before the offer first shows.
    public var offerShown: Bool

    public init(install: Install? = nil, offerShown: Bool = false) {
        self.install = install
        self.offerShown = offerShown
    }

    public var isDecided: Bool { install != nil }
    /// The offer has yet to be shown.
    public var isOfferDue: Bool { install == .existing && !offerShown }

    /// Decides the install once. Later calls change nothing. Returns whether it decided now.
    @discardableResult
    public mutating func decide(isNewInstall: Bool) -> Bool {
        guard install == nil else { return false }
        install = isNewInstall ? .new : .existing
        return true
    }

    /// Marks the offer shown. Call it before the offer goes on screen.
    public mutating func markOfferShown() {
        offerShown = true
    }

    enum CodingKeys: String, CodingKey { case install, offerShown }

    /// Total. A value this build can't read counts as an existing install whose offer was
    /// shown: the feature then stays as it is and no offer comes, as content blocking's does.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if c.contains(.install) {
            install = (try? c.decode(Install.self, forKey: .install)) ?? .existing
            offerShown = (try? c.decodeIfPresent(Bool.self, forKey: .offerShown)) ?? true
        } else {
            install = nil
            offerShown = false
        }
    }

    // MARK: - In defaults

    /// The rollout kept under `key`, as JSON. Nil when nothing is kept. A value that is there
    /// but can't be read is an existing install whose offer was shown.
    public static func load(from defaults: UserDefaults, key: String) -> FeatureRollout? {
        guard let stored = defaults.object(forKey: key) else { return nil }
        guard let data = stored as? Data, let rollout = try? JSONDecoder().decode(FeatureRollout.self, from: data) else {
            return FeatureRollout(install: .existing, offerShown: true)
        }
        return rollout
    }

    public func save(to defaults: UserDefaults, key: String) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: key)
    }
}
