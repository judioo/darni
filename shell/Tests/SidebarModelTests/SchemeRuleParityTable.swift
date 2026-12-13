import Foundation

/// The one table of typed text and what it is, for the Mac's command bar and the address field
/// of the iPhone and iPad apps: security's ruling on CB-02 of 2026-12-14
/// (`security/RULING-CB-02-shared-scheme-rule.md`), with its examples and the rows of
/// consistency's review (`docs/consistency/REVIEW-b4af06f56-a3d39b1fb.md`).
///
/// This file is in three test targets, as one file: it lives in `shell/Tests/SidebarModelTests`,
/// and `shell/Tests/ReArcTests` and `ios/Tests/DarniMobileKitTests` hold a link to it. So a row
/// changed here changes what the Mac and iOS are both held to. It imports nothing but
/// Foundation.
///
/// The rule itself is `URLEntry.scheme(of:)` in SidebarModel. The two apps differ only in which
/// addresses they open: the Mac opens `file:` and `data:` and a path; iOS opens none of them.
enum SchemeRuleParity {
    /// What typed text is.
    enum Answer: Equatable {
        /// An address Darni opens: this one.
        case address(String)
        /// Words: a search for the text, with the profile's engine.
        case search
        /// An address with this scheme, which Darni does not open: the row that does nothing,
        /// the search offered below it, Return or Go doing nothing, nothing sent for suggestions.
        case refused(String)
        /// Nothing to open and nothing to search.
        case nothing
    }

    struct Case {
        let typed: String
        /// The step of the ruling that decides (1 to 6).
        let rule: Int
        /// What `URLEntry.scheme(of:)` gives, on both apps.
        let scheme: String?
        let mac: Answer
        let ios: Answer

        init(_ typed: String, rule: Int, scheme: String?, _ both: Answer) {
            self.init(typed, rule: rule, scheme: scheme, mac: both, ios: both)
        }

        init(_ typed: String, rule: Int, scheme: String?, mac: Answer, ios: Answer) {
            self.typed = typed
            self.rule = rule
            self.scheme = scheme
            self.mac = mac
            self.ios = ios
        }
    }

    static let cases: [Case] = [
        // 1. name:// is a scheme, whatever the name.
        Case("https://example.com/a?b=1", rule: 1, scheme: "https", .address("https://example.com/a?b=1")),
        Case("someapp://x", rule: 1, scheme: "someapp", .refused("someapp")),
        Case("webcal://example.com/team.ics", rule: 1, scheme: "webcal", .refused("webcal")),
        Case("site://example.com", rule: 1, scheme: "site", .refused("site")),
        Case("file:///Users/someone/My Documents/contract.pdf", rule: 1, scheme: "file",
             mac: .address("file:///Users/someone/My%20Documents/contract.pdf"), ios: .refused("file")),

        // 2. A known scheme and a colon is a scheme, with or without whitespace.
        Case("file:/Users/someone/My Documents/x", rule: 2, scheme: "file",
             mac: .address("file:/Users/someone/My%20Documents/x"), ios: .refused("file")),
        Case("data:text/html,<p>Hello world</p>", rule: 2, scheme: "data",
             mac: .address("data:text/html,%3Cp%3EHello%20world%3C/p%3E"), ios: .refused("data")),
        Case("mailto:someone@example.com?subject=Contract draft", rule: 2, scheme: "mailto", .refused("mailto")),
        Case("mailto:a@b.c", rule: 2, scheme: "mailto", .refused("mailto")),
        Case("javascript:alert(document.cookie) // test", rule: 2, scheme: "javascript", .refused("javascript")),
        Case("tel:+1555", rule: 2, scheme: "tel", .refused("tel")),
        Case("tel: 555 1234", rule: 2, scheme: "tel", .refused("tel")),
        // A tab or a line break inside the text hides no scheme: both apps read the text
        // without them, as a browser reads an address (consistency's should 1, 2026-12-14).
        Case("java\tscript:alert(1)", rule: 2, scheme: "javascript", .refused("javascript")),
        Case("mailto:a@b.c\n?subject=x", rule: 2, scheme: "mailto", .refused("mailto")),
        // Step 2 comes before step 4: a known scheme and digits is not a host and a port.
        Case("tel:5551234", rule: 2, scheme: "tel", .refused("tel")),
        Case("sms:5551234", rule: 2, scheme: "sms", .refused("sms")),
        Case("skype:12345", rule: 2, scheme: "skype", .refused("skype")),
        // The contact and app links (CB-02): never a search.
        Case("facetime:+15550100", rule: 2, scheme: "facetime", .refused("facetime")),
        Case("FaceTime:someone@example.com", rule: 2, scheme: "facetime", .refused("facetime")),
        Case("facetime-audio:+15550100", rule: 2, scheme: "facetime-audio", .refused("facetime-audio")),
        Case("callto:+15550100", rule: 2, scheme: "callto", .refused("callto")),
        Case("skype:someone?call", rule: 2, scheme: "skype", .refused("skype")),
        Case("webcal:example.com/team.ics", rule: 2, scheme: "webcal", .refused("webcal")),
        Case("magnet:?xt=urn:btih:c12fe1c06bba254a9dc9f519b335aa7c1367a88a", rule: 2, scheme: "magnet", .refused("magnet")),
        Case("geo:25.1972,55.2744", rule: 2, scheme: "geo", .refused("geo")),
        Case("maps:?q=Dubai Mall", rule: 2, scheme: "maps", .refused("maps")),
        Case("itms-apps:apps.apple.com/app/id1", rule: 2, scheme: "itms-apps", .refused("itms-apps")),
        Case("itms-services:?action=download-manifest", rule: 2, scheme: "itms-services", .refused("itms-services")),
        Case("x-apple.systempreferences:com.apple.preference.security", rule: 2, scheme: "x-apple.systempreferences",
             .refused("x-apple.systempreferences")),

        // 3. A search operator and a colon is words, with or without a space.
        Case("define:fennel", rule: 3, scheme: nil, .search),
        Case("define: fennel", rule: 3, scheme: nil, .search),
        Case("site:example.com swift", rule: 3, scheme: nil, .search),
        Case("filetype:pdf tax", rule: 3, scheme: nil, .search),
        Case("intitle:fennel", rule: 3, scheme: nil, .search),
        Case("weather:dubai", rule: 3, scheme: nil, .search),

        // 4. A name, a colon and a port is a host with a port: an address.
        Case("localhost:3000", rule: 4, scheme: nil, .address("http://localhost:3000")),
        Case("nas:8080/files", rule: 4, scheme: nil, .address("http://nas:8080/files")),
        Case("example.com:8443", rule: 4, scheme: nil, .address("http://example.com:8443")),
        Case("nas:8080?dir=films", rule: 4, scheme: nil, .address("http://nas:8080?dir=films")),

        // 5. Any other name:rest is a scheme only when the whole text has no whitespace.
        Case("someapp:x", rule: 5, scheme: "someapp", .refused("someapp")),
        Case("zoommtg:join", rule: 5, scheme: "zoommtg", .refused("zoommtg")),
        // Not a port (too big), so not step 4.
        Case("someapp:99999", rule: 5, scheme: "someapp", .refused("someapp")),
        // A user name and a password before a host: refused, and never sent for suggestions.
        Case("user:secret@host", rule: 5, scheme: "user", .refused("user")),
        // A name and two colons is code, not an address (security's answer on step 5, 2026-12-14).
        Case("std::vector", rule: 5, scheme: nil, .search),
        Case("note: buy milk", rule: 5, scheme: nil, .search),
        Case("todo:call mum tomorrow", rule: 5, scheme: nil, .search),
        // Text with no scheme is searched as typed, its tabs and line breaks kept: they are
        // dropped only to read the scheme (security on (d), 2026-12-14).
        Case("note:\tbuy milk", rule: 5, scheme: nil, .search),

        // 6. Everything else: the address and word rules there were.
        Case("example.com", rule: 6, scheme: nil, .address("https://example.com")),
        Case("192.168.1.10:8080/admin", rule: 6, scheme: nil, .address("http://192.168.1.10:8080/admin")),
        Case("fennel seeds", rule: 6, scheme: nil, .search),
        Case("fennel\tseeds\nand dill", rule: 6, scheme: nil, .search),
        Case("3:30 pm", rule: 6, scheme: nil, .search),
        // A path: the Mac opens the file, iOS opens no file. Never a search.
        Case("/etc/hosts", rule: 6, scheme: nil, mac: .address("file:///etc/hosts"), ios: .nothing),
        Case("   ", rule: 6, scheme: nil, .nothing),
    ]

    /// The names of step 2, as ruled: the Mac's list as it was, then the contact and app links.
    static let knownSchemes = [
        "http", "https", "file", "data", "about", "blob", "view-source", "javascript", "mailto", "tel", "sms", "ftp",
        "ws", "wss", "chrome", "chrome-untrusted", "chrome-extension", "devtools",
        "facetime", "facetime-audio", "callto", "skype", "webcal", "magnet", "geo", "maps", "itms-apps", "itms-services",
        "x-apple.systempreferences",
    ]

    /// The names of step 3, as ruled.
    static let searchOperators = [
        "site", "define", "intitle", "allintitle", "inurl", "allinurl", "intext", "filetype", "ext", "related", "cache",
        "before", "after", "inanchor", "source", "weather", "stocks", "movie",
    ]

    /// The text of every row an app refuses.
    static func refused(_ answer: KeyPath<Case, Answer>) -> [String] {
        cases.compactMap { row in
            if case .refused = row[keyPath: answer] { return row.typed }
            return nil
        }
    }
}
