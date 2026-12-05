import Foundation

/// A page that did not load on a WebKit engine, as Darni tells the person: what happened, in one
/// plain sentence, and for which site. Shared by the iPhone and iPad app (`MobileWebKitEngine`)
/// and the Mac's WebKit engine (`WKEngine`); moved here from the iOS app (consistency,
/// REVIEW-5f7a44b76-6c061d7f5, should 2). Chromium draws its own error pages.
///
/// Darni draws this itself over the page. Nothing is put into the web view, so a failed load
/// never has a document of Darni's making that a site could reach or imitate, and the address
/// is never the tab's saved one.
public struct LoadFailure: Equatable, Sendable {
    public enum Kind: Equatable, Sendable, CaseIterable {
        /// The device has no connection.
        case offline
        /// No site has this name.
        case siteNotFound
        /// The site did not take the connection, or dropped it.
        case cannotReach
        case tookTooLong
        /// The site's certificate or its secure connection was refused. There is no way past it.
        case notSecure
        /// The address is plain http, and the system only lets the app load https (iOS).
        case needsSecureConnection
        case tooManyRedirects
        /// The page's web process ended, twice in a row (iOS).
        case pageStopped
    }

    /// The page whose load failed: a tab, or on the Mac a Little Darni window (the engine's
    /// `shellID`).
    public let pageID: UUID
    /// The address that failed. Try Again loads this one.
    public let url: URL
    public let kind: Kind

    public init(pageID: UUID, url: URL, kind: Kind) {
        self.pageID = pageID
        self.url = url
        self.kind = kind
    }

    /// The iOS app's names for the same thing (on iOS every failing page is a tab), kept until its
    /// call sites switch to `pageID`.
    public init(tabID: Tab.ID, url: URL, kind: Kind) {
        self.init(pageID: tabID, url: url, kind: kind)
    }

    public var tabID: Tab.ID { pageID }

    /// What happened, in one plain sentence.
    public var message: String {
        switch kind {
        case .offline: return "You're not connected to the internet."
        case .siteNotFound: return "Darni can't find this site."
        case .cannotReach: return "Darni can't reach this site."
        case .tookTooLong: return "This site took too long to answer."
        case .notSecure: return "Darni can't make a secure connection to this site."
        case .needsSecureConnection: return "This site has no secure connection."
        case .tooManyRedirects: return "This site redirected too many times."
        case .pageStopped: return "This page stopped working."
        }
    }

    /// The site's name, shown under the message: the host without `www.`, cut from the left when
    /// long so its registrable domain always shows (`PageOrigin.shortenedHost`, security N-06).
    /// A local file's name on the Mac. Empty when the address has neither.
    public var host: String {
        if url.isFileURL { return url.lastPathComponent }
        guard let host = url.host(), !host.isEmpty else { return "" }
        return PageOrigin.shortenedHost(host.hasPrefix("www.") ? String(host.dropFirst(4)) : host)
    }

    /// What to show for `error`, or nil when there is nothing to tell the person:
    /// - a load that was stopped, by the person or by a newer load;
    /// - a load Darni's own rules cancelled (`NavigationPolicy`, `ResponsePolicy`), or one turned
    ///   into a download, which WebKit reports as "frame load interrupted" (102);
    /// - a response that WebKit handed to its media player (204: a video link).
    public static func kind(for error: Error) -> Kind? {
        let error = error as NSError
        if error.domain == webKitErrorDomain {
            return quietWebKitCodes.contains(error.code) ? nil : .cannotReach
        }
        guard error.domain == NSURLErrorDomain else { return .cannotReach }
        switch error.code {
        case NSURLErrorCancelled:
            return nil
        case NSURLErrorNotConnectedToInternet, NSURLErrorDataNotAllowed, NSURLErrorInternationalRoamingOff,
             NSURLErrorCallIsActive:
            return .offline
        case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed:
            return .siteNotFound
        case NSURLErrorTimedOut:
            return .tookTooLong
        case NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateHasBadDate, NSURLErrorServerCertificateUntrusted,
             NSURLErrorServerCertificateHasUnknownRoot, NSURLErrorServerCertificateNotYetValid,
             NSURLErrorClientCertificateRejected, NSURLErrorClientCertificateRequired:
            return .notSecure
        case NSURLErrorAppTransportSecurityRequiresSecureConnection:
            return .needsSecureConnection
        case NSURLErrorHTTPTooManyRedirects, NSURLErrorRedirectToNonExistentLocation:
            return .tooManyRedirects
        default:
            return .cannotReach
        }
    }

    /// The address `error` says failed, when it names one: the URL key, else the string key.
    public static func failingURL(of error: Error) -> URL? {
        let info = (error as NSError).userInfo
        if let url = info[NSURLErrorFailingURLErrorKey] as? URL { return url }
        return (info[NSURLErrorFailingURLStringErrorKey] as? String).flatMap(URL.init(string:))
    }

    public static let webKitErrorDomain = "WebKitErrorDomain"
    /// 102: a frame load interrupted by a policy change (or a download). 204: the media player took the load.
    public static let quietWebKitCodes: Set<Int> = [102, 204]
}
