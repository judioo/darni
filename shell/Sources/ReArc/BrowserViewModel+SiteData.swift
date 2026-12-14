import AppKit
import Security
import SecurityInterface
import SidebarModel

/// Engines that can clear one site's cache or its cookies (`SiteDataKind`
/// says exactly what each is): WebKit's data store, and a Chromium engine
/// with `ReArcTabClearSiteData` (ABI 1.83).
@MainActor
protocol SiteDataClearing: AnyObject {
    /// False on an engine that has the type and not the call (a Chromium engine before 1.83).
    var canClearSiteData: Bool { get }
    /// `origin`: the site the panel was drawn for. An engine whose tab is on
    /// another site by now clears nothing and answers `.pageChanged`.
    func clearSiteData(_ kind: SiteDataKind, origin: String) async -> SiteDataClearOutcome
}

/// Clear Cache and Clear Cookies in a release. Every release engine since
/// Chromium 160 (build 2565) has `ReArcTabClearSiteData`; the one before it
/// (ABI 1.82, builds up to 2542) did not, and those builds listed the two rows
/// off (owner's report, 2026-12-14, on 2501). The rows follow the engine and
/// nothing else, so an engine without the call would list them off again
/// with every test passing. So the self-test's step reports the gap as one
/// a release must not have (`abiGap(_:requiredOnRelease:)`, `ABIGap`): on a
/// release verification run an engine that cannot clear fails the run; any
/// other run (a development engine, the parity engine) logs the gap and goes on.
enum SiteDataReleaseRule {
    /// The first C ABI minor with the site data calls (engine patch tab/123), from the capabilities' own table.
    static var firstABIMinor: UInt32 { ChromiumCapabilities.introducedIn[ChromiumCapabilities.siteDataFeature] ?? 0 }

    /// The gap's line, for an engine without the calls.
    static func gap(missingSymbols missing: [String]) -> String {
        "\(ChromiumCapabilities.siteDataFeature) not advertised\(missing.isEmpty ? "" : " (missing \(missing.joined(separator: ", ")))") "
            + "(ABI 1.\(firstABIMinor)): Clear Cache and Clear Cookies are listed off, and Secure shows no certificate"
    }
}

/// A feature the engine under test does not have, in the self-test: an
/// `ABI-GAP` line, and the run goes on. For a feature that must not ship off
/// (`requiredOnRelease`), a release verification run fails instead, so a
/// release cannot be cut on an engine without it. The self-test is not
/// compiled by `swift test`; what it does about a gap is decided here.
enum ABIGap {
    enum Outcome: Equatable {
        case log(String)
        case fail(String)
    }

    static let prefix = "ABI-GAP "

    static func outcome(_ text: String, requiredOnRelease: Bool, environment: [String: String]) -> Outcome {
        requiredOnRelease && EngineLaunchOptions.isReleaseVerificationRun(environment: environment)
            ? .fail("a release engine must not have this gap: \(text)")
            : .log(prefix + text)
    }
}

/// Engines that hand over the page's connection: its certificate chain and,
/// where they know it, the protocol (WebKit's `serverTrust`; Chromium's
/// `ReArcTabGetConnectionInfo`, ABI 1.83).
@MainActor
protocol ConnectionDetailsProviding: AnyObject {
    func connectionDetails() -> SiteConnectionDetails?
}

/// A server certificate as macOS reads it. Nothing here asks the network.
enum SiteCertificate {
    /// Every certificate of a chain, or nil: half a chain is not shown.
    static func certificates(_ chain: [Data]) -> [SecCertificate]? {
        let made = chain.compactMap { SecCertificateCreateWithData(nil, $0 as CFData) }
        return made.count == chain.count && !made.isEmpty ? made : nil
    }

    /// A trust's chain as DER, the site's own first.
    static func chain(of trust: SecTrust) -> [Data] {
        (SecTrustCopyCertificateChain(trust) as? [SecCertificate] ?? []).map { SecCertificateCopyData($0) as Data }
    }

    /// Who the certificate was issued to and by, and until when.
    static func summary(der: Data) -> SiteCertificateSummary? {
        guard let certificate = SecCertificateCreateWithData(nil, der as CFData),
              let subject = SecCertificateCopySubjectSummary(certificate) as String?, !subject.isEmpty else { return nil }
        let keys = [kSecOIDX509V1IssuerName, kSecOIDX509V1ValidityNotAfter] as CFArray
        let values = SecCertificateCopyValues(certificate, keys, nil) as? [CFString: [CFString: Any]] ?? [:]
        var issuer: String?
        if let parts = values[kSecOIDX509V1IssuerName]?[kSecPropertyKeyValue] as? [[CFString: Any]] {
            func part(_ oid: CFString) -> String? {
                parts.first { ($0[kSecPropertyKeyLabel] as? String) == (oid as String) }?[kSecPropertyKeyValue] as? String
            }
            // The organisation ("Let's Encrypt") says more than the issuing certificate's own name ("R11").
            issuer = part(kSecOIDOrganizationName) ?? part(kSecOIDCommonName)
        }
        let expires = (values[kSecOIDX509V1ValidityNotAfter]?[kSecPropertyKeyValue] as? NSNumber)
            .map { Date(timeIntervalSinceReferenceDate: $0.doubleValue) }
        return SiteCertificateSummary(subject: subject, issuer: issuer, expires: expires)
    }

    /// A trust for the system's certificate viewer. The chain is the one the
    /// engine got from the server, so nothing is fetched to complete it.
    static func trust(for chain: [Data], host: String) -> SecTrust? {
        guard let certificates = certificates(chain) else { return nil }
        var trust: SecTrust?
        guard SecTrustCreateWithCertificates(certificates as CFArray, SecPolicyCreateSSL(true, host as CFString), &trust) == errSecSuccess,
              let trust else { return nil }
        SecTrustSetNetworkFetchAllowed(trust, false)
        return trust
    }
}

/// The site controls' ⋯ menu, its two clears, and what the Secure button shows.
extension BrowserViewModel {
    /// Arc's menu, with the rows this page and engine cannot run switched off.
    @MainActor
    func siteControlsMenu(for engine: any WebEngine, site: SiteControlCenter.Site) -> [[SiteControlCenter.MenuEntry]] {
        SiteControlCenter.moreMenu(.init(
            clearsSiteData: (engine as? SiteDataClearing)?.canClearSiteData ?? false,
            boostsEligible: BoostScopeMatcher.urlIsEligibleForBoosts(engine.currentURL ?? URL(string: site.origin)!),
            extensions: extensions.isAvailable,
            siteSettings: BrowserInternalPage.siteSettings.isAvailable(engine: engineHost.navigationSchemes)
        ))
    }

    /// Each item does its own thing; none opens the page another does.
    @MainActor
    func performSiteControlsMenuItem(_ item: SiteControlCenter.MenuItem, engine: any WebEngine, site: SiteControlCenter.Site) {
        switch item {
        case .clearCache: Task { @MainActor in await clearSiteData(.cache, of: engine, site: site) }
        case .clearCookies: Task { @MainActor in await clearSiteData(.cookies, of: engine, site: site) }
        case .manageBoosts: isBoostLibraryPresented = true
        case .newBoost: newBoost()
        case .manageExtensions: openBrowserPage(.extensions)
        case .addExtension: openChromeWebStore()
        case .allSiteSettings: openBrowserPage(.siteSettings)
        }
    }

    /// Clear Cache or Clear Cookies for the site the panel was drawn for:
    /// the engine clears (`SiteDataKind` says what), a toast says what was
    /// cleared and for which site, and the page is reloaded so it shows the
    /// site without it. A tab that has gone to another site meanwhile has
    /// nothing cleared and is not reloaded. Darni's own records (history,
    /// the Archive, the site's permissions and its dark mode) are not touched.
    @MainActor
    @discardableResult
    func clearSiteData(_ kind: SiteDataKind, of engine: any WebEngine, site: SiteControlCenter.Site) async -> SiteDataClearOutcome {
        func isOnSite() -> Bool { SiteControlCenter.site(for: engine.currentURL)?.origin == site.origin }
        let outcome: SiteDataClearOutcome
        if !isOnSite() {
            outcome = .pageChanged
        } else if let clearer = engine as? SiteDataClearing, clearer.canClearSiteData {
            outcome = await clearer.clearSiteData(kind, origin: site.origin)
        } else {
            outcome = .failed
        }
        let toast = SiteControlCenter.siteDataToast(kind, outcome: outcome, host: site.host)
        showToast(toast.message, systemImage: toast.symbol)
        if SiteControlCenter.reloadsAfterClearing(outcome), isOnSite() {
            // After the cache went, nothing the page still holds in memory is used either.
            engine.reload(ignoringCache: kind == .cache)
        }
        return outcome
    }

    /// What the engine says of the page's connection, when it says it of the
    /// site the panel was drawn for.
    @MainActor
    func siteConnectionDetails(for engine: any WebEngine, site: SiteControlCenter.Site) -> SiteConnectionDetails? {
        guard let details = (engine as? ConnectionDetailsProviding)?.connectionDetails(), details.origin == site.origin else { return nil }
        return details
    }

    /// What the Secure button shows: the connection in a sentence, and the
    /// certificate's lines where the engine handed one over.
    @MainActor
    func siteConnectionInfo(for engine: any WebEngine, site: SiteControlCenter.Site, now: Date = Date()) -> SiteControlCenter.ConnectionInfo {
        let details = siteConnectionDetails(for: engine, site: site)
        return SiteControlCenter.connectionInfo(
            siteConnection(of: engine), host: site.host,
            certificate: details?.certificates.first.flatMap(SiteCertificate.summary(der:)),
            protocolName: details?.protocolName,
            hasCertificateError: details?.hasCertificateError ?? false,
            now: now
        )
    }

    /// Show Certificate…: the page's chain in macOS's own certificate
    /// viewer, as a sheet on `window` (Chrome and Arc show the same viewer;
    /// there is no Darni one). False when there is no chain to show.
    @MainActor
    @discardableResult
    func showSiteCertificate(for engine: any WebEngine, site: SiteControlCenter.Site, in window: NSWindow?) -> Bool {
        guard let details = siteConnectionDetails(for: engine, site: site),
              let host = URL(string: site.origin)?.host(),
              let trust = SiteCertificate.trust(for: details.certificates, host: host) else { return false }
        presentCertificate(trust, window)
        return true
    }
}

extension SiteCertificate {
    /// macOS's certificate viewer for `trust`, as a sheet on `window` (or
    /// modal without one): what `BrowserViewModel.presentCertificate` does
    /// unless a test puts its own there.
    @MainActor
    static func present(_ trust: SecTrust, in window: NSWindow?) {
        guard let panel = SFCertificatePanel.shared() else { return }
        if let window {
            panel.beginSheet(for: window, modalDelegate: nil, didEnd: nil, contextInfo: nil, trust: trust, showGroup: true)
        } else {
            panel.runModal(for: trust, showGroup: true)
        }
    }
}
