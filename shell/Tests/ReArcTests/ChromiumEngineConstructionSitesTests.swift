import Foundation
import XCTest

/// Security's condition on the leftover page check (security/MERGE-c2519635d..ae64b9af0-leftover-pages.md):
/// the check closes a page the engine has open when nothing of Darni's holds it, so a page held
/// somewhere the check does not look would be closed under the person. Every place in
/// shell/Sources that makes a `ChromiumEngine` is listed here with what holds the engine it
/// makes, and a new place fails this test until it is listed (and its holder is one the check
/// knows, `BrowserViewModel.pageHolders` or the engine's own exclusions).
final class ChromiumEngineConstructionSitesTests: XCTestCase {
    /// How an engine made at a site is held, as the leftover check sees it.
    enum Holder: String {
        /// The engine host (a tab's, a Peek's, a Little Darni window's, a spare): `pageHolders`.
        case engineHost = "engine host"
        /// A private window's tab list: `pageHolders`.
        case privateWindow = "private window"
        /// Developer Tools: the runtime's frontend and toolbox sets, left out of `livePages`.
        case devTools = "DevTools"
        /// An extension's popup or side panel: `showsExtensionPage`, left out of `livePages`.
        case extensionPage = "extension page (excluded engine-side)"
        /// The self-test's own pages: its model has no `livePages`, so no check runs over them
        /// (its leftover step limits the check to its own page).
        case selfTest = "self-test"
    }

    /// "<file>:<enclosing function>" → (how many constructions there, how the engines are held).
    static let sites: [String: (count: Int, holder: Holder)] = [
        "EngineHost.swift:makeConcreteEngine": (1, .engineHost),
        "ChromiumHost.swift:adopt": (1, .privateWindow),
        "ChromiumHost.swift:adoptChromiumContents": (1, .engineHost),
        "ChromiumHost.swift:adoptChromiumLittleArc": (1, .engineHost),
        "ChromiumExtensionHost.swift:handleTabRequest": (1, .privateWindow),
        "ChromiumExtensionHost.swift:adoptBlankTab": (1, .engineHost),
        "ChromiumExtensionHost.swift:handleLinkOpen": (1, .privateWindow),
        "ChromiumExtensionHost.swift:adopt": (1, .extensionPage),
        "ChromiumSidePanelHost.swift:adopt": (1, .extensionPage),
        "ChromiumDevTools.swift:adopt": (1, .devTools),
        "ChromiumDevTools.swift:adoptToolbox": (1, .devTools),
        "ChromiumSelfTest.swift:run": (1, .selfTest),
        "ChromiumSelfTest.swift:makeEngine": (1, .selfTest),
        "ChromiumSelfTest.swift:vetoedQuitChecks": (1, .selfTest),
    ]

    private static var sourcesRoot: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources", isDirectory: true)
    }

    /// Every `ChromiumEngine(` outside a comment in `files`, by "<file>:<enclosing function>". The
    /// enclosing function is the nearest `func` above it, less indented, that has not closed yet
    /// (its closing brace, at its own indentation, does not come in between).
    static func constructionSites(in files: [(name: String, text: String)]) -> [String: [Int]] {
        let funcLine = try! NSRegularExpression(pattern: #"^( *)(?:[^ /].*?)?\bfunc\s+([A-Za-z_]\w*)"#)
        var sites: [String: [Int]] = [:]
        for (name, text) in files {
            let lines = text.components(separatedBy: "\n")
            for (index, line) in lines.enumerated() {
                let code = line.components(separatedBy: "//").first ?? ""
                guard code.contains("ChromiumEngine(") else { continue }
                let indent = line.prefix { $0 == " " }.count
                var enclosing = "?"
                for above in stride(from: index - 1, through: 0, by: -1) {
                    let candidate = lines[above]
                    let range = NSRange(candidate.startIndex..., in: candidate)
                    guard let match = funcLine.firstMatch(in: candidate, range: range),
                          let spaces = Range(match.range(at: 1), in: candidate),
                          let nameRange = Range(match.range(at: 2), in: candidate) else { continue }
                    let funcIndent = candidate[spaces].count
                    guard funcIndent < indent else { continue }
                    let closing = String(repeating: " ", count: funcIndent) + "}"
                    if lines[(above + 1)..<index].contains(closing) { continue }
                    enclosing = String(candidate[nameRange])
                    break
                }
                sites["\(name):\(enclosing)", default: []].append(index + 1)
            }
        }
        return sites
    }

    private func shellSources() throws -> [(name: String, text: String)] {
        let enumerator = try XCTUnwrap(FileManager.default.enumerator(at: Self.sourcesRoot, includingPropertiesForKeys: nil))
        var files: [(name: String, text: String)] = []
        for case let url as URL in enumerator where url.pathExtension == "swift" {
            files.append((url.lastPathComponent, try String(contentsOf: url, encoding: .utf8)))
        }
        return files
    }

    /// The condition: every construction site is listed with its holder, and none is missing.
    func testEveryChromiumEngineConstructionSiteIsListedWithItsHolder() throws {
        let found = Self.constructionSites(in: try shellSources())
        XCTAssertFalse(found.isEmpty, "no construction found: is \(Self.sourcesRoot.path) the shell's Sources?")
        let unlisted = found.filter { Self.sites[$0.key] == nil }
        XCTAssertTrue(unlisted.isEmpty, "ChromiumEngine made where this list does not say what holds it: "
            + unlisted.map { "\($0.key) (lines \($0.value))" }.sorted().joined(separator: "; ")
            + ". Add it to `sites` with a holder the leftover check knows (BrowserViewModel.pageHolders), or the check may close its page.")
        for (site, expected) in Self.sites {
            XCTAssertEqual(found[site]?.count ?? 0, expected.count, "\(site): \(found[site] ?? []) (\(expected.holder.rawValue))")
        }
    }

    /// The scan itself: a site in a new function fails, and a nested function or one that has
    /// closed above is not taken for the enclosing one.
    func testTheScanNamesTheEnclosingFunctionAndCatchesANewSite() {
        let text = """
        final class Host {
            func made() {
                func inner() -> Bool { true }
                let engine = ChromiumEngine(runtime: runtime)
            }

            func other() {
                // ChromiumEngine( in a comment is no site
                /// nor in a doc comment: ChromiumEngine(
            }
        }
        extension Host {
            private func adoptSomewhereNew(_ event: Event) {
                if true {
                    let stray = ChromiumEngine(runtime: runtime, adopting: event)
                }
            }
        }
        """
        let found = Self.constructionSites(in: [("Host.swift", text)])
        XCTAssertEqual(found, ["Host.swift:made": [4], "Host.swift:adoptSomewhereNew": [15]])
        XCTAssertTrue(found.keys.contains { Self.sites[$0] == nil }, "an unlisted site is caught")
    }
}
