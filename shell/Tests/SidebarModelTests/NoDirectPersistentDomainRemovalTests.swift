import Foundation
import XCTest

/// Security QD-06: every removal of a whole defaults domain goes through
/// `ScratchDefaults.remove(named:)`, which refuses the person's `com.rearc.browser` and the app's
/// own bundle ID. A direct call anywhere else in shell/Sources, shell/Tests, ios/Sources or ios/Tests
/// fails here: one typo in a fixed scratch name would otherwise empty the owner's settings. The iOS
/// folders are scanned from here (consistency 12-19) so one Mac-side scan, run at every gate, holds
/// the one rule; DarniMobileKitTests has no copy of it.
final class NoDirectPersistentDomainRemovalTests: XCTestCase {
    /// The one file allowed to call it.
    static let helper = "Sources/SidebarModel/ScratchDefaults.swift"
    /// Built so this file doesn't name the call itself.
    static let call = "removePersistent" + "Domain("

    static var shell: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    func testNoCodeOrTestRemovesADefaultsDomainDirectly() throws {
        let shell = Self.shell
        let repo = shell.deletingLastPathComponent()
        var found: [String] = []
        for folder in ["shell/Sources", "shell/Tests", "ios/Sources", "ios/Tests"] {
            let root = repo.appendingPathComponent(folder)
            let files = try XCTUnwrap(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil), folder)
            for case let file as URL in files where file.pathExtension == "swift" {
                let path = String(file.path.dropFirst(repo.path.count + 1))
                let relative = path.hasPrefix("shell/") ? String(path.dropFirst("shell/".count)) : path
                guard relative != Self.helper else { continue }
                let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
                for (index, line) in lines.enumerated() where line.contains(Self.call) {
                    found.append("\(relative):\(index + 1)")
                }
            }
        }
        XCTAssertEqual(found, [], "use ScratchDefaults.remove(named:from:) (\(found.count) direct call(s))")
    }

    func testTheHelperIsWhereTheScanExpectsIt() throws {
        let text = try String(contentsOf: Self.shell.appendingPathComponent(Self.helper), encoding: .utf8)
        XCTAssertTrue(text.contains(Self.call), "the helper is the one place that removes a domain")
    }
}
