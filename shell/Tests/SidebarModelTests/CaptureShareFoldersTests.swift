import XCTest
@testable import SidebarModel

/// Day-old copies handed to Messages or Markup go (security's should, review
/// of aac560107..381302a90). A fake clock and a scratch root: nothing in the
/// person's temporary folder is read or touched.
final class CaptureShareFoldersTests: XCTestCase {
    private var scratch: URL!
    private var root: URL!
    private let fm = FileManager.default
    /// The fake clock's "now".
    private let now = Date(timeIntervalSince1970: 1_796_639_732)

    override func setUpWithError() throws {
        scratch = fm.temporaryDirectory.appendingPathComponent("darni-share-sweep-\(UUID().uuidString)", isDirectory: true)
        root = scratch.appendingPathComponent(CaptureShareFolders.folderName, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? fm.removeItem(at: scratch)
        super.tearDown()
    }

    /// A folder with one file, both last changed `age` seconds before now.
    @discardableResult
    private func folder(_ name: String, in parent: URL? = nil, age: TimeInterval, fileAge: TimeInterval? = nil) throws -> URL {
        let folder = (parent ?? root).appendingPathComponent(name, isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("capture.png")
        try Data([1, 2, 3]).write(to: file)
        try fm.setAttributes([.modificationDate: now.addingTimeInterval(-(fileAge ?? age))], ofItemAtPath: file.path)
        try fm.setAttributes([.modificationDate: now.addingTimeInterval(-age)], ofItemAtPath: folder.path)
        return folder
    }

    private func exists(_ url: URL) -> Bool { fm.fileExists(atPath: url.path) }

    func testAFreshFolderStaysAndADayOldOneGoes() throws {
        let fresh = try folder(UUID().uuidString, age: 60 * 60)
        let almost = try folder(UUID().uuidString, age: CaptureShareFolders.maximumAge - 60)
        let old = try folder(UUID().uuidString, age: CaptureShareFolders.maximumAge + 60)
        let removed = CaptureShareFolders.sweep(root: root, now: now)
        XCTAssertEqual(removed.map(\.lastPathComponent), [old.lastPathComponent])
        XCTAssertFalse(exists(old))
        XCTAssertTrue(exists(fresh))
        XCTAssertTrue(exists(almost), "under a day: it stays")
        XCTAssertTrue(exists(root), "the root itself stays")
    }

    func testAnOldFolderWhoseCopyMarkupJustSavedStays() throws {
        let edited = try folder(UUID().uuidString, age: 3 * CaptureShareFolders.maximumAge, fileAge: 60)
        XCTAssertTrue(CaptureShareFolders.sweep(root: root, now: now).isEmpty)
        XCTAssertTrue(exists(edited), "the newest change inside counts")
    }

    func testNothingButCaptureFoldersInTheRootIsTouched() throws {
        let old = 5 * CaptureShareFolders.maximumAge
        // Outside the root: a folder beside it and an old file beside it.
        let beside = try folder(UUID().uuidString, in: scratch, age: old)
        let besideFile = scratch.appendingPathComponent("notes.txt")
        try Data("keep".utf8).write(to: besideFile)
        try fm.setAttributes([.modificationDate: now.addingTimeInterval(-old)], ofItemAtPath: besideFile.path)
        // In the root but not a capture's: another name, a plain file, and a link to the folder outside.
        let named = try folder("Something else", age: old)
        let looseFile = root.appendingPathComponent(UUID().uuidString)
        try Data("file".utf8).write(to: looseFile)
        try fm.setAttributes([.modificationDate: now.addingTimeInterval(-old)], ofItemAtPath: looseFile.path)
        let link = root.appendingPathComponent(UUID().uuidString)
        try fm.createSymbolicLink(at: link, withDestinationURL: beside)

        XCTAssertTrue(CaptureShareFolders.sweep(root: root, now: now).isEmpty)
        for kept in [beside, besideFile, named, looseFile, beside.appendingPathComponent("capture.png")] {
            XCTAssertTrue(exists(kept), kept.lastPathComponent)
        }
        XCTAssertNotNil(try? fm.destinationOfSymbolicLink(atPath: link.path), "the link is not followed or removed")
    }

    func testAMissingRootIsNothingToDo() {
        XCTAssertTrue(CaptureShareFolders.sweep(root: scratch.appendingPathComponent("none"), now: now).isEmpty)
    }

    func testATestOrSelfTestLaunchKeepsItsCopiesInItsOwnDataRoot() {
        XCTAssertTrue(ShellDataLocation.isOverridden, "a test process is not the person's launch")
        let root = CaptureShareFolders.defaultRoot
        XCTAssertTrue(root.path.hasPrefix(ShellDataLocation.root.path + "/"), "never the person's temporary folder: \(root.path)")
        XCTAssertEqual(root.lastPathComponent, "Darni-Capture")
        let id = UUID()
        XCTAssertEqual(CaptureShareFolders.folder(for: id, root: root), root.appendingPathComponent(id.uuidString, isDirectory: true))
    }
}
