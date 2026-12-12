import Foundation

// The site controls' Clear Cache and Clear Cookies, and what the Secure
// button shows (the owner, 2026-12-07). The engine does the clearing and
// hands over the certificate; what is here is what the shell says about it.

// MARK: - Clear Cache, Clear Cookies

/// What one of the two ⋯ menu items clears. Each clears one thing, for the
/// page's site only, in the storage the tab uses (its profile, its container,
/// or its private window's session), and nothing else:
///
/// - `cache`: the HTTP cache's entries for addresses on the site, so the
///   next load fetches them again. Not cookies, not what the site stored
///   itself (local storage, IndexedDB, its service worker's caches), not
///   history, not passwords.
/// - `cookies`: the cookies of the site. Not its other storage, not the
///   cache, not history, not saved passwords, not its permissions.
///
/// The site is the registrable domain of the page's host with every host
/// under it (`mail.example.com` clears for `example.com`), as cookies are
/// kept: a cookie set for `.example.com` belongs to no one host. A host
/// with no registrable domain (an IP address, `localhost`) is its own site.
public enum SiteDataKind: String, CaseIterable, Sendable {
    case cache, cookies

    /// The engine's number for it (`REARC_SITE_DATA_CACHE`, `REARC_SITE_DATA_COOKIES`).
    public var engineValue: UInt32 {
        switch self {
        case .cache: return 1
        case .cookies: return 2
        }
    }

    public init?(engineValue: UInt32) {
        guard let kind = Self.allCases.first(where: { $0.engineValue == engineValue }) else { return nil }
        self = kind
    }
}

/// How a clear ended.
public enum SiteDataClearOutcome: Equatable, Sendable {
    /// `site`: the name the engine cleared for (the registrable domain).
    /// `removed`: how many cookies went; nil where nothing is counted (the cache).
    case cleared(site: String, removed: Int?)
    /// The tab was on another site by the time the engine was asked. Nothing was cleared.
    case pageChanged
    /// The engine cannot, or refused. Nothing is known to be cleared.
    case failed
}

extension SiteDataClearOutcome {
    /// The engine's statuses this reads (`ReArcStatus`).
    public static let engineOK: Int32 = 0
    public static let engineInvalidState: Int32 = 7

    /// A clear that went through, with the site as the engine named it. The
    /// name is shown to the person, so it is taken only when it is a host
    /// and the page's own host is it or a host under it; any other name
    /// (none, a longer one, another site's) is replaced by the page's host.
    public static func cleared(reportedSite: String, origin: String, removed: Int?) -> SiteDataClearOutcome {
        let host = URL(string: origin)?.host()?.lowercased() ?? ""
        let reported = reportedSite.lowercased()
        let fits = ContentBlockingHost.isHost(reported) && !host.isEmpty && (host == reported || host.hasSuffix("." + reported))
        return .cleared(site: fits ? reported : host, removed: removed)
    }

    /// The engine's answer to `ReArcTabClearSiteData`, from its status at
    /// the call or in its completion. `invalid_state`: the tab was on another
    /// site by then, and nothing was cleared. A kind the shell does not know
    /// is no answer.
    public static func engineAnswer(status: Int32, kind: UInt32, site: String, removed: UInt32, origin: String) -> SiteDataClearOutcome {
        switch status {
        case engineOK:
            guard let kind = SiteDataKind(engineValue: kind) else { return .failed }
            return .cleared(reportedSite: site, origin: origin, removed: kind == .cookies ? Int(removed) : nil)
        case engineInvalidState:
            return .pageChanged
        default:
            return .failed
        }
    }
}

extension SiteControlCenter {
    /// The toast after Clear Cache or Clear Cookies: what was cleared and for
    /// which site, or that nothing was. `host` names the site when the
    /// engine named none.
    public static func siteDataToast(_ kind: SiteDataKind, outcome: SiteDataClearOutcome, host: String) -> (message: String, symbol: String) {
        switch (kind, outcome) {
        case (.cache, .cleared(let site, _)):
            return ("Cleared cached images and files for \(site)", "internaldrive")
        case (.cookies, .cleared(let site, let removed)):
            switch removed {
            case 0?: return ("\(site) had no cookies to clear", "checkmark.circle")
            case 1?: return ("Cleared 1 cookie for \(site). You may need to sign in again.", "checkmark.circle")
            case let count?: return ("Cleared \(count) cookies for \(site). You may need to sign in again.", "checkmark.circle")
            case nil: return ("Cleared cookies for \(site). You may need to sign in again.", "checkmark.circle")
            }
        case (.cache, .pageChanged):
            return ("The page changed before its cache was cleared. Nothing was cleared.", "exclamationmark.triangle")
        case (.cookies, .pageChanged):
            return ("The page changed before its cookies were cleared. Nothing was cleared.", "exclamationmark.triangle")
        case (.cache, .failed):
            return ("Could not clear the cache for \(host)", "exclamationmark.triangle")
        case (.cookies, .failed):
            return ("Could not clear cookies for \(host)", "exclamationmark.triangle")
        }
    }

    /// Whether the page is reloaded after a clear: only when something was
    /// cleared, so the page shows the site as it is without it.
    public static func reloadsAfterClearing(_ outcome: SiteDataClearOutcome) -> Bool {
        if case .cleared = outcome { return true }
        return false
    }

    /// Whether a cookie's domain (as a cookie store has it, with or without
    /// a leading dot) is of the site `site` (a registrable domain, or a host
    /// that is its own site): the site itself or a host under it.
    public static func cookieDomain(_ domain: String, isOfSite site: String) -> Bool {
        let name = domain.lowercased().drop { $0 == "." }
        let site = site.lowercased()
        guard !name.isEmpty, !site.isEmpty else { return false }
        return name == site || name.hasSuffix("." + site)
    }
}

// MARK: - The connection

/// What an engine says of the page's connection, as the Chromium engine
/// hands it over (`ReArcTabGetConnectionInfo`, ABI 1.83) and as WebKit's
/// `serverTrust` gives it.
public struct SiteConnectionDetails: Equatable, Sendable {
    /// The page's origin, serialized. The shell shows the details only for
    /// the site its panel was drawn for.
    public var origin: String
    /// The server's certificate chain, DER, the site's own first. Empty
    /// without one (a page over http).
    public var certificates: [Data]
    /// "TLS 1.3"; nil when the engine does not say.
    public var protocolName: String?
    /// The engine found fault with the certificate (and the person went on
    /// past its warning).
    public var hasCertificateError: Bool

    /// More than this many certificates, or one longer than this, is not a chain a server sends.
    public static let maxCertificates = 16
    public static let maxCertificateBytes = 64 * 1024

    public init(origin: String, certificates: [Data] = [], protocolName: String? = nil, hasCertificateError: Bool = false) {
        self.origin = origin
        self.certificates = certificates
        self.protocolName = protocolName
        self.hasCertificateError = hasCertificateError
    }

    /// The engine's JSON: `origin`, `certificates` (base64 DER, the site's
    /// first), `protocol`, `certificate_error`. Keys it does not know are
    /// ignored. Nil for what is not that object, for a page without an
    /// origin, and for a chain no server sends (too many, too long, not
    /// base64): half a chain is not shown.
    public init?(json: String) {
        guard let object = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any],
              let origin = object["origin"] as? String, !origin.isEmpty else { return nil }
        let encoded = object["certificates"] as? [String] ?? []
        guard encoded.count <= Self.maxCertificates else { return nil }
        var certificates: [Data] = []
        for text in encoded {
            guard let der = Data(base64Encoded: text), !der.isEmpty, der.count <= Self.maxCertificateBytes else { return nil }
            certificates.append(der)
        }
        let name = (object["protocol"] as? String).flatMap { Self.isProtocolName($0) ? $0 : nil }
        self.init(origin: origin, certificates: certificates, protocolName: name,
                  hasCertificateError: object["certificate_error"] as? Bool ?? false)
    }

    /// A protocol's name is shown as the engine wrote it, so only what such
    /// a name can be is taken: short, letters, digits, spaces, dots.
    static func isProtocolName(_ name: String) -> Bool {
        !name.isEmpty && name.utf8.count <= 16 && name.unicodeScalars.allSatisfy {
            ($0.isASCII && $0.properties.isAlphabetic) || ("0"..."9").contains($0) || $0 == " " || $0 == "."
        }
    }
}

/// What a certificate says of itself, for the panel's lines.
public struct SiteCertificateSummary: Equatable, Sendable {
    /// Who it was issued to (its subject's name, or the first of its names).
    public var subject: String
    public var issuer: String?
    public var expires: Date?

    public init(subject: String, issuer: String? = nil, expires: Date? = nil) {
        self.subject = subject
        self.issuer = issuer
        self.expires = expires
    }
}

extension SiteControlCenter {
    /// What the Secure button opens: the connection in a sentence, then the
    /// certificate's lines when the engine handed one over.
    public struct ConnectionInfo: Equatable, Sendable {
        public struct Line: Equatable, Identifiable, Sendable {
            public var label: String
            public var value: String
            public var isWarning = false
            public var id: String { label }
        }

        public var title: String
        public var detail: String
        public var symbol: String
        public var isWarning: Bool
        public var lines: [Line]
        /// There is a certificate to show (Show Certificate…).
        public var hasCertificate: Bool
        /// The engine found fault with the certificate: said above Show
        /// Certificate…, whose viewer shows macOS's own check (security C2).
        public var certificateWarning: String?
    }

    public static let certificateErrorWarning = "Darni did not accept this site’s certificate, and you went on past its warning. "
        + "The certificate viewer shows macOS’s own check, which can say otherwise."

    /// The connection as Darni shows it: the engine's verdict, and never
    /// better than Dangerous when the engine found fault with the
    /// certificate (security C2, 2026-12-07: Chromium's verdict first, so a
    /// page past a certificate warning is never called Secure).
    public static func connection(_ engineVerdict: Connection, certificateError: Bool) -> Connection {
        certificateError ? .dangerous : engineVerdict
    }

    public static let showCertificateTitle = "Show Certificate…"

    /// `certificate`: the site's own, when the engine handed the chain over
    /// for this site. `protocolName`: "TLS 1.3".
    public static func connectionInfo(_ connection: Connection, host: String, certificate: SiteCertificateSummary? = nil,
                                      protocolName: String? = nil, hasCertificateError: Bool = false,
                                      now: Date = Date(), locale: Locale = .current, timeZone: TimeZone = .current) -> ConnectionInfo {
        let connection = self.connection(connection, certificateError: hasCertificateError)
        let title: String
        let detail: String
        let symbol = footer(connection).symbol
        switch connection {
        case .secure:
            title = "Connection is secure"
            detail = "What you send to \(host) and what it sends you is encrypted. Nobody between you and the site can read or change it."
        case .insecure:
            title = "Connection is not secure"
            detail = "Others on the network can read or change what you send to \(host). Do not enter passwords or card numbers on this page."
        case .dangerous:
            title = "This site is not safe"
            detail = hasCertificateError
                ? "\(host) did not prove who it is: its certificate was not accepted. Do not enter anything private on this page."
                : "\(host) was reported as harmful, or its connection cannot be trusted. Do not enter anything private on this page."
        case .unknown:
            title = "No connection details"
            detail = "Darni has no connection details for this page yet."
        }
        var lines: [ConnectionInfo.Line] = []
        if let certificate {
            lines.append(.init(label: "Issued to", value: certificate.subject))
            if let issuer = certificate.issuer, !issuer.isEmpty { lines.append(.init(label: "Issued by", value: issuer)) }
            if let expires = certificate.expires {
                let formatter = DateFormatter()
                formatter.locale = locale
                formatter.timeZone = timeZone
                formatter.dateStyle = .medium
                formatter.timeStyle = .none
                let expired = expires < now
                lines.append(.init(label: expired ? "Expired" : "Expires", value: formatter.string(from: expires), isWarning: expired))
            }
        }
        if let protocolName, !protocolName.isEmpty { lines.append(.init(label: "Protocol", value: protocolName)) }
        return ConnectionInfo(title: title, detail: detail, symbol: symbol, isWarning: footer(connection).isWarning,
                              lines: lines, hasCertificate: certificate != nil,
                              certificateWarning: hasCertificateError ? certificateErrorWarning : nil)
    }
}
