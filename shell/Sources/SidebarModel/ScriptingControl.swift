import Foundation

// Other apps controlling Darni through AppleScript (agent integration step 3;
// security/PRE-agent-integration-applescript.md). Three commands: list spaces,
// focus space, open url … in space. Everything here is the rules; the shell's
// `ScriptingController` applies them to the running browser.

/// Settings › Advanced › "Allow other apps to control Darni". Off by default
/// (ruling 1): while it is off every command fails and nothing is listed.
/// macOS asks the person once for each app that sends the commands (Privacy &
/// Security › Automation); that is the second lock, not the only one.
public enum ScriptingControlPreference {
    public static let key = "ReArcAllowOtherAppsControl"
    public static let defaultValue = false
    public static let label = "Allow other apps to control Darni"
    /// Says what an app the person allows can do, and what may leave the Mac (rulings 1, 2 and run condition 4).
    public static let detail = "Apps you allow in System Settings › Privacy & Security › Automation can list your spaces, "
        + "switch to a space and open a web address in one. They see each space's name and its profile or container's "
        + "name, and an AI agent may send those names to its provider. Allowing Terminal lets every script run in it "
        + "control Darni. Apps never see your tabs, addresses, history or private windows."

    public static func isOn(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: key) == nil ? defaultValue : defaults.bool(forKey: key)
    }
}

/// The commands, as the log and the rate limits name them.
public enum ScriptCommand: String, Sendable, CaseIterable {
    case listSpaces = "list spaces"
    case focusSpace = "focus space"
    case openURL = "open url"
}

/// Why a command did nothing. The message is the AppleScript error's text;
/// `logReason` is the log's short form.
public enum ScriptRefusal: Error, Equatable, Sendable {
    case switchOff
    case unknownSpace
    case notWebAddress
    case userInfo
    case tooLong
    case tooMany
    case personActive
    case questionOpen

    public var message: String {
        switch self {
        case .switchOff:
            return "Darni does not allow other apps to control it. The person can turn on "
                + "Settings › Advanced › \(ScriptingControlPreference.label)."
        case .unknownSpace: return "No such space. Ask \"list spaces\" for the current ids: they change each time Darni starts."
        case .notWebAddress: return "Only http and https addresses can be opened."
        case .userInfo: return "An address with a user name or password in it cannot be opened."
        case .tooLong: return "The address is longer than \(ScriptURLPolicy.maxBytes / 1024) KB."
        case .tooMany: return "Too many requests from this app. Wait a moment and try again."
        case .personActive: return "The person is using Darni. Try again when they have been idle for \(Int(ScriptFocusRule.quietInterval)) seconds."
        case .questionOpen: return "A sheet, prompt or dialog is open in Darni. Try again after the person answers it."
        }
    }

    public var logReason: String {
        switch self {
        case .switchOff: return "switch off"
        case .unknownSpace: return "unknown space"
        case .notWebAddress: return "not http(s)"
        case .userInfo: return "user info in address"
        case .tooLong: return "address too long"
        case .tooMany: return "rate limit"
        case .personActive: return "person active"
        case .questionOpen: return "question open"
        }
    }

    /// A distinct AppleScript error number for each (errOSAGeneralError is -2700; these are Darni's own).
    public var errorNumber: Int {
        switch self {
        case .switchOff: return 1001
        case .unknownSpace: return 1002
        case .notWebAddress: return 1003
        case .userInfo: return 1004
        case .tooLong: return 1005
        case .tooMany: return 1006
        case .personActive: return 1007
        case .questionOpen: return 1008
        }
    }
}

// MARK: - Space ids (ruling 2)

/// A space's id as other apps see it: a random token made the first time the
/// space is listed in this launch, never the sync UUID. A stable id would
/// identify the person's setup across launches to every allowed app and to
/// the model providers its names reach. Never persisted.
public struct ScriptSpaceTokens: Sendable {
    private var spaceByToken: [String: UUID] = [:]
    private var tokenBySpace: [UUID: String] = [:]
    private var random: @Sendable () -> UInt64

    public init(random: @escaping @Sendable () -> UInt64 = { UInt64.random(in: .min ... .max) }) {
        self.random = random
    }

    public mutating func token(for space: UUID) -> String {
        if let token = tokenBySpace[space] { return token }
        var token: String
        repeat {
            token = "space-" + String(random(), radix: 16).leftPadded(to: 16)
        } while spaceByToken[token] != nil
        spaceByToken[token] = space
        tokenBySpace[space] = token
        return token
    }

    public func space(for token: String) -> UUID? {
        spaceByToken[token.trimmingCharacters(in: .whitespacesAndNewlines)]
    }

    /// For the log: a space's token if it has one.
    public func existingToken(for space: UUID) -> String? { tokenBySpace[space] }
}

private extension String {
    func leftPadded(to length: Int) -> String {
        count >= length ? self : String(repeating: "0", count: length - count) + self
    }
}

/// One line of `list spaces`: what an allowed app may know of a space (ruling 2).
public struct ScriptSpaceRow: Equatable, Sendable {
    public enum Kind: String, Sendable {
        case profile
        case container
    }

    public var id: String
    public var name: String
    public var kind: Kind
    /// The profile's display name, or for a container space the container's.
    public var profile: String

    public init(id: String, name: String, kind: Kind, profile: String) {
        self.id = id
        self.name = name
        self.kind = kind
        self.profile = profile
    }

    /// The AppleScript record (`space info` in Darni.sdef).
    public var record: [String: String] {
        ["id": id, "name": name, "kind": kind.rawValue, "profile": profile]
    }
}

public enum ScriptSpaceListing {
    /// Every listed space, by profile in picker order with its containers' spaces
    /// (`listedSpacesByProfile`). Archived spaces are not listed. Private windows
    /// are no spaces and never reach the store. Nothing of tabs, addresses,
    /// titles, Little Darni windows, profile ids, folders or sync state.
    public static func rows(in store: SidebarStore, tokens: inout ScriptSpaceTokens) -> [ScriptSpaceRow] {
        store.listedSpacesByProfile().flatMap { entry in
            entry.spaces.map { space in
                let container = store.isContainer(space.profileID) ? store.profile(withID: space.profileID) : nil
                return ScriptSpaceRow(id: tokens.token(for: space.id), name: space.name,
                                      kind: container == nil ? .profile : .container,
                                      profile: container?.name ?? entry.profile.name)
            }
        }
    }

    /// The space a token names, if it is still listed.
    public static func space(for token: String, in store: SidebarStore, tokens: ScriptSpaceTokens) -> Space? {
        tokens.space(for: token).flatMap(store.listedSpace(withID:))
    }
}

// MARK: - Addresses (ruling 3)

public enum ScriptURLPolicy {
    public static let maxBytes = 8 * 1024
    private static let schemes: Set<String> = ["http", "https"]

    /// An http or https address, as a typed address is read: a full address, or
    /// a bare host that gets https://. Never a search. No user name or password,
    /// at most 8 KB. Loopback and private hosts are allowed (an agent's own dev
    /// server; Launch Services opens them anyway).
    public static func validate(_ text: String) -> Result<URL, ScriptRefusal> {
        guard text.utf8.count <= maxBytes else { return .failure(.tooLong) }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: { $0.isWhitespace || $0.isNewline }) else { return .failure(.notWebAddress) }
        let input: String
        if trimmed.range(of: "^[A-Za-z0-9.-]+:[0-9]+(/.*)?$", options: .regularExpression) != nil {
            // A host and port (`localhost:3000`): not a scheme.
            input = "https://" + trimmed
        } else if trimmed.range(of: "^[A-Za-z][A-Za-z0-9+.-]*:", options: .regularExpression) != nil {
            input = trimmed
        } else if trimmed.contains(".") || trimmed.lowercased().hasPrefix("localhost") {
            input = "https://" + trimmed
        } else {
            return .failure(.notWebAddress)
        }
        let candidate = URL(string: input)
        guard let url = candidate, let scheme = url.scheme?.lowercased(), schemes.contains(scheme),
              let host = url.host, !host.isEmpty, NavigationURLPolicy.allows(url) else {
            return .failure(.notWebAddress)
        }
        if url.user != nil || url.password != nil { return .failure(.userInfo) }
        return .success(url)
    }

    /// What the log keeps of an address: its scheme and host. Never the path or
    /// query, which may carry tokens (ruling 9).
    public static func logForm(_ url: URL?) -> String {
        guard let url, let scheme = url.scheme, let host = url.host else { return "-" }
        return "\(scheme.lowercased())://\(host.lowercased())"
    }
}

// MARK: - The person's typing (ruling 5)

public enum ScriptFocusRule {
    /// How long after the person's last key or click in Darni a script must wait.
    public static let quietInterval: TimeInterval = 2

    /// The person pressed a key or a button in Darni less than 2 s ago.
    public static func personIsActive(lastInput: Date?, now: Date) -> Bool {
        guard let lastInput else { return false }
        // A clock that went back counts as active: the safe side.
        return now.timeIntervalSince(lastInput) < quietInterval
    }

    /// `focus space`: refused while the person is active or a question is open.
    public static func mayFocus(lastInput: Date?, questionOpen: Bool, now: Date) -> ScriptRefusal? {
        if questionOpen { return .questionOpen }
        if personIsActive(lastInput: lastInput, now: now) { return .personActive }
        return nil
    }

    /// `open url`: whether the new tab may be selected. Never while the person is
    /// active or a question is open, and only in the space on screen; otherwise
    /// it is added unselected.
    public static func maySelectOpenedTab(lastInput: Date?, questionOpen: Bool, spaceOnScreen: Bool, now: Date) -> Bool {
        spaceOnScreen && mayFocus(lastInput: lastInput, questionOpen: questionOpen, now: now) == nil
    }
}

// MARK: - Rate limits (ruling 6)

/// Per sending app: `open url` 10 in any 10 s and 60 in any hour, `focus space`
/// once a second, `list spaces` 10 a second. A refused command does nothing,
/// then or later (no queue). Refusals are not counted, so an app that slows
/// down is let in again as soon as its window has room.
public struct ScriptRateLimits: Sendable {
    public struct Limit: Equatable, Sendable {
        public var count: Int
        public var window: TimeInterval
    }

    public static func limits(for command: ScriptCommand) -> [Limit] {
        switch command {
        case .openURL: return [Limit(count: 10, window: 10), Limit(count: 60, window: 3600)]
        case .focusSpace: return [Limit(count: 1, window: 1)]
        case .listSpaces: return [Limit(count: 10, window: 1)]
        }
    }

    public enum Verdict: Equatable, Sendable {
        case allow
        /// `firstOfBurst`: the first refusal since the app was last let in (one toast per burst).
        case refuse(firstOfBurst: Bool)
    }

    private struct Key: Hashable {
        var sender: String
        var command: ScriptCommand
    }

    private var accepted: [Key: [Date]] = [:]
    private var refusing: Set<Key> = []

    public init() {}

    public mutating func ask(_ command: ScriptCommand, by sender: String, at now: Date) -> Verdict {
        let key = Key(sender: sender, command: command)
        let limits = Self.limits(for: command)
        let longest = limits.map(\.window).max() ?? 0
        var times = (accepted[key] ?? []).filter { now.timeIntervalSince($0) < longest && $0 <= now }
        let full = limits.contains { limit in times.filter { now.timeIntervalSince($0) < limit.window }.count >= limit.count }
        if full {
            accepted[key] = times
            return .refuse(firstOfBurst: refusing.insert(key).inserted)
        }
        times.append(now)
        accepted[key] = times
        refusing.remove(key)
        return .allow
    }
}

// MARK: - Log (ruling 9)

public enum ScriptLogLine {
    public enum Outcome: Equatable, Sendable {
        case done(String)
        case refused(ScriptRefusal)
    }

    /// "<sender bundle id> <command> space=<token> url=<scheme://host> <outcome>";
    /// the file writer adds the time. Never a space's name, a path or a query.
    public static func make(sender: String, command: ScriptCommand, spaceToken: String?, url: URL?, outcome: Outcome) -> String {
        let result: String
        switch outcome {
        case .done(let what): result = "done: \(what)"
        case .refused(let refusal): result = "refused: \(refusal.logReason)"
        }
        let safeSender = sender.filter { !$0.isWhitespace && !$0.isNewline }
        let token = (spaceToken ?? "-").filter { $0.isLetter || $0.isNumber || $0 == "-" }.prefix(40)
        return "\(safeSender.isEmpty ? "-" : safeSender) \(command.rawValue) space=\(token.isEmpty ? "-" : String(token)) "
            + "url=\(ScriptURLPolicy.logForm(url)) \(result)"
    }
}
