import SidebarModel
import XCTest
@testable import ReArc

/// Security ruling 2026-12-07 (RC-2026.1207-nightly.md): the person's own Darni saves
/// `sidebar.json` every few minutes with three numbers of its journal moved and nothing else
/// (`lastFlushedSequence`, `journalPersistedTail[].sequence` and `.timestamp`), and writes
/// `History.json` again with the same bytes. The owner-data watch reports exactly that save and
/// fails everything else. These tests use files of their own in Darni's shape; the real folder
/// is never read here.
final class OwnerJournalSaveTests: XCTestCase {
    private typealias Save = OwnerJournalSave
    private typealias Watch = SelfTestOwnerDataWatch

    // MARK: A sidebar file in the shape Darni saves

    private static let tab1 = "00000001-AAAA-4AAA-8AAA-000000000001"
    private static let tab2 = "00000002-AAAA-4AAA-8AAA-000000000002"
    private static let tab3 = "00000003-AAAA-4AAA-8AAA-000000000003"
    private static let tab4 = "00000004-AAAA-4AAA-8AAA-000000000004"
    private static let space = "10000001-BBBB-4BBB-8BBB-000000000001"
    private static let folder1 = "10000002-BBBB-4BBB-8BBB-000000000002"
    private static let folder2 = "10000003-BBBB-4BBB-8BBB-000000000003"
    private static let split = "10000004-BBBB-4BBB-8BBB-000000000004"
    private static let profile = "10000005-BBBB-4BBB-8BBB-000000000005"
    private static let device = "10000006-BBBB-4BBB-8BBB-000000000006"
    private static let secretTitle = "Quarterly numbers, do not share"
    private static let secretAddress = "https://private.example/inbox?id=7781"
    private static let secrets = [secretTitle, secretAddress, "private.example", tab1, tab3, device, "Personal"]

    /// A save stamped 300 s after the one before it, in a run that began 100 s before it and
    /// ended 200 s after.
    private static let stampBefore = 786_890_000.5
    private static let stampAfter = 786_890_300.25
    private static let began = stampAfter + Save.timestampEpoch - 100
    private static let ended = stampAfter + Save.timestampEpoch + 200
    private static let window = began...ended

    /// A Swift dictionary keyed by an id as JSONEncoder writes it: `[key, value, key, value, …]`,
    /// in an order that is not fixed (`order` turns the pairs).
    private static func flat(_ pairs: [(String, Any)], order: Int) -> [Any] {
        guard !pairs.isEmpty else { return [] }
        let turn = order % pairs.count
        return (pairs[turn...] + pairs[..<turn]).flatMap { [$0.0, $0.1] as [Any] }
    }

    /// Pretty printed with sorted keys, as Darni saves. `edit` changes the data before it is written.
    private static func sidebar(flushed: Any = 41, tail: [(Any, Any)] = [(42, stampBefore)], order: Int = 0, pretty: Bool = true,
                                edit: ((NSMutableDictionary) -> Void)? = nil) -> Data {
        let tabs: [(String, Any)] = [
            (tab1, ["id": tab1, "title": secretTitle, "url": secretAddress, "lastActiveAt": 786_889_000.125]),
            (tab2, ["id": tab2, "title": "Two", "url": "https://two.example/"]),
            (tab3, ["id": tab3, "title": "Three", "url": "https://three.example/"]),
            (tab4, ["id": tab4, "title": "Four", "url": "https://four.example/"]),
        ]
        let data: [String: Any] = [
            "schemaVersion": 10,
            "lastFlushedSequence": flushed,
            "journalPersistedTail": tail.map { ["deviceID": device, "mutation": ["upsertItem": ["id": tab3]], "sequence": $0.0, "timestamp": $0.1] as [String: Any] },
            "activeSpaceID": space,
            "selectedItemID": tab1,
            "spaces": [["id": space, "name": "Personal", "arcImportedItemIDs": [tab1, tab2, tab3, tab4]] as [String: Any]],
            "expandedFolderIDs": [folder1, folder2],
            "tabsByID": flat(tabs, order: order),
            "foldersByID": flat([(folder1, ["title": "Work", "childIDs": [tab1, tab2]] as [String: Any]),
                                 (folder2, ["title": "Home", "childIDs": [String]()] as [String: Any])], order: order),
            "spaceContainers": flat([(space, ["pinned": ["childIDs": [folder1, folder2]], "unpinned": ["childIDs": [tab3, tab4]]])], order: order),
            "splitsByID": flat([(split, ["id": split, "widthFactors": [tab1, 0.5, tab2, 0.5] as [Any]] as [String: Any])], order: order),
            "lastActiveSpaceByProfile": flat([(profile, space)], order: order),
            "closedTabStack": ["entries": [String]()],
            "commandBarUsageBumps": ["two.example": 3],
        ]
        var object: Any = data
        if let edit {
            let plain = try! JSONSerialization.data(withJSONObject: data)
            let root = try! JSONSerialization.jsonObject(with: plain, options: [.mutableContainers]) as! NSMutableDictionary
            edit(root)
            object = root
        }
        return try! JSONSerialization.data(withJSONObject: object, options: pretty ? [.prettyPrinted, .sortedKeys] : [.sortedKeys])
    }

    /// The save as it is on the person's Mac: the three numbers, and the dictionaries' pairs turned.
    private static func journalOnly() -> Data { sidebar(flushed: 42, tail: [(43, stampAfter)], order: 1) }

    /// The value under `key` in the dictionary `name`, wherever its pair stands.
    private static func value(_ root: NSMutableDictionary, _ name: String, _ key: String) -> NSMutableDictionary {
        let list = root[name] as! NSMutableArray
        return list[list.index(of: key) + 1] as! NSMutableDictionary
    }

    private static func entry(_ root: NSMutableDictionary, _ index: Int = 0) -> NSMutableDictionary {
        (root["journalPersistedTail"] as! NSMutableArray)[index] as! NSMutableDictionary
    }

    private func judged(_ after: Data, before: Data = OwnerJournalSaveTests.sidebar(), window: ClosedRange<TimeInterval> = OwnerJournalSaveTests.window) -> Save.Verdict {
        Save.judge(before: Save.read(before), after: Save.read(after), window: window)
    }

    private func assertOther(_ verdict: Save.Verdict, _ said: String? = nil, file: StaticString = #filePath, line: UInt = #line) {
        guard case .other(let why) = verdict else { return XCTFail("not a failure: \(verdict)", file: file, line: line) }
        if let said { XCTAssertTrue(why.contains(said), why, file: file, line: line) }
        assertNoContents(why, file: file, line: line)
    }

    private func assertNoContents(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
        for secret in Self.secrets { XCTAssertFalse(text.contains(secret), "never a value from the file: \(text)", file: file, line: line) }
    }

    // MARK: The save itself

    func testTheThreeFieldsAloneAreTheJournalSave() {
        XCTAssertEqual(judged(Self.journalOnly()), .journalOnly(fields:
            "lastFlushedSequence 41 → 42, journalPersistedTail[0].sequence 42 → 43, journalPersistedTail[0].timestamp 786890000.5 → 786890300.25"))
    }

    func testTwoSavesInOneRunAndAFlushAlone() {
        XCTAssertEqual(judged(Self.sidebar(flushed: 43, tail: [(44, Self.stampAfter)], order: 2)), .journalOnly(fields:
            "lastFlushedSequence 41 → 43, journalPersistedTail[0].sequence 42 → 44, journalPersistedTail[0].timestamp 786890000.5 → 786890300.25"))
        XCTAssertEqual(judged(Self.sidebar(flushed: 42, tail: [], order: 1), before: Self.sidebar(flushed: 41, tail: [])),
                       .journalOnly(fields: "lastFlushedSequence 41 → 42"))
    }

    /// Each dictionary keyed by an id is the same data whatever order its pairs are written in.
    func testThePairsOfANamedDictionaryHaveNoOrder() throws {
        guard case .look(let one) = Save.read(Self.sidebar(order: 0)), case .look(let other) = Save.read(Self.sidebar(order: 3)) else { return XCTFail("not read") }
        XCTAssertEqual(one.restDigest, other.restDigest)
        XCTAssertNotEqual(one.fileDigest, other.fileDigest)
        XCTAssertEqual(one.lastFlushedSequence, 41)
        XCTAssertEqual(one.tail, [Save.TailEntry(sequence: 42, timestamp: Self.stampBefore)])
    }

    // MARK: One thing more

    func testOneMoreFieldIsNotTheJournalSave() {
        let edits: [(String, (NSMutableDictionary) -> Void)] = [
            ("title", { Self.value($0, "tabsByID", Self.tab1)["title"] = "Another" }),
            ("address", { Self.value($0, "tabsByID", Self.tab1)["url"] = "https://elsewhere.example/" }),
            ("one byte more", { Self.value($0, "tabsByID", Self.tab2)["title"] = "Two!" }),
            ("number", { Self.value($0, "tabsByID", Self.tab1)["lastActiveAt"] = 786_889_000.126 }),
            ("selection", { $0["selectedItemID"] = Self.tab2 }),
            ("added key", { Self.value($0, "tabsByID", Self.tab2)["isUnread"] = true }),
            ("removed key", { Self.value($0, "tabsByID", Self.tab2).removeObject(forKey: "url") }),
            ("added top key", { $0["archivedTabs"] = [String]() }),
            ("added tab", { ($0["tabsByID"] as! NSMutableArray).addObjects(from: ["00000009-AAAA-4AAA-8AAA-000000000009", ["title": "New"]] as [Any]) }),
            ("removed tab", { ($0["tabsByID"] as! NSMutableArray).removeObjects(in: NSRange(location: 6, length: 2)) }),
            ("true for one", { ($0["commandBarUsageBumps"] as! NSMutableDictionary)["two.example"] = true }),
            ("text for a number", { $0["schemaVersion"] = "10" }),
            ("version", { $0["schemaVersion"] = 11 }),
            ("null", { $0["selectedItemID"] = NSNull() }),
        ]
        for (name, edit) in edits {
            XCTContext.runActivity(named: name) { _ in
                assertOther(judged(Self.sidebar(flushed: 42, tail: [(43, Self.stampAfter)], order: 1, edit: edit)),
                            "more than lastFlushedSequence and journalPersistedTail's sequence and timestamp differs in its data")
            }
        }
    }

    func testTheOrderOfAListIsData() {
        let edits: [(NSMutableDictionary) -> Void] = [
            { (Self.value($0, "spaceContainers", Self.space)["unpinned"] as! NSMutableDictionary)["childIDs"] = [Self.tab4, Self.tab3] },
            { Self.value($0, "foldersByID", Self.folder1)["childIDs"] = [Self.tab2, Self.tab1] },
            { $0["expandedFolderIDs"] = [Self.folder2, Self.folder1] },
            { (($0["spaces"] as! NSMutableArray)[0] as! NSMutableDictionary)["arcImportedItemIDs"] = [Self.tab3, Self.tab4, Self.tab1, Self.tab2] },
            // A dictionary inside a value is not one of the named top-level ones: its order counts.
            { Self.value($0, "splitsByID", Self.split)["widthFactors"] = [Self.tab2, 0.5, Self.tab1, 0.5] as [Any] },
            // A pair of a named dictionary whose value went to another key is other data, not another order.
            { let tabs = $0["tabsByID"] as! NSMutableArray; tabs.exchangeObject(at: 1, withObjectAt: 3) },
        ]
        for edit in edits {
            assertOther(judged(Self.sidebar(flushed: 42, tail: [(43, Self.stampAfter)], edit: edit)), "more than lastFlushedSequence")
        }
    }

    func testAJournalEntryThatChangedIsNotTheJournalSave() {
        let edits: [(NSMutableDictionary) -> Void] = [
            { Self.entry($0)["mutation"] = ["upsertItem": ["id": Self.tab4]] },
            { Self.entry($0)["mutation"] = ["deleteItem": ["id": Self.tab3]] },
            { Self.entry($0)["deviceID"] = Self.profile },
            { Self.entry($0)["note"] = 1 },
        ]
        for edit in edits {
            assertOther(judged(Self.sidebar(flushed: 42, tail: [(43, Self.stampAfter)], order: 1, edit: edit)), "more than lastFlushedSequence")
        }
        // One entry more, or one fewer.
        assertOther(judged(Self.sidebar(flushed: 42, tail: [(43, Self.stampAfter), (44, Self.stampAfter)])), "more than lastFlushedSequence")
        assertOther(judged(Self.sidebar(flushed: 42, tail: [])), "more than lastFlushedSequence")
    }

    // MARK: The three fields themselves

    func testASequenceThatFellIsNotTheJournalSave() {
        assertOther(judged(Self.sidebar(flushed: 40, tail: [(43, Self.stampAfter)])), "lastFlushedSequence fell (41 → 40)")
        assertOther(judged(Self.sidebar(flushed: 42, tail: [(41, Self.stampAfter)])), "journalPersistedTail[0].sequence fell (42 → 41)")
    }

    func testATimestampOutsideTheRunIsNotTheJournalSave() {
        let early = Self.stampAfter - 100 - Save.slack - 1
        let late = Self.stampAfter + 200 + Save.slack + 1
        assertOther(judged(Self.sidebar(flushed: 42, tail: [(43, early)])), "s before the run began")
        assertOther(judged(Self.sidebar(flushed: 42, tail: [(43, late)])), "s after the run ended")
        // The entry of the save before: its sequence rose and its time did not.
        assertOther(judged(Self.sidebar(flushed: 42, tail: [(43, Self.stampBefore)])), "s before the run began")
        // A time that moved under the same sequence is not a new entry.
        assertOther(judged(Self.sidebar(flushed: 42, tail: [(42, Self.stampAfter)])), "under the same sequence (42)")
        for stamp in [Self.stampAfter - 100 - Save.slack + 1, Self.stampAfter + 200 + Save.slack - 1] {
            guard case .journalOnly = judged(Self.sidebar(flushed: 42, tail: [(43, stamp)])) else { return XCTFail("a few seconds either side") }
        }
        XCTAssertEqual(Save.slack, 5)
        XCTAssertEqual(Save.timestampEpoch, 978_307_200, "Date is saved as seconds since 2001")
    }

    func testTheThreeFieldsMustBeNumbers() {
        let edits: [(NSMutableDictionary) -> Void] = [
            { Self.entry($0)["sequence"] = "43" },
            { $0["lastFlushedSequence"] = "42" },
            { $0["lastFlushedSequence"] = true },
            { $0["lastFlushedSequence"] = 42.5 },
            { $0["lastFlushedSequence"] = -1 },
            { Self.entry($0)["sequence"] = 43.5 },
            { Self.entry($0)["sequence"] = false },
            { Self.entry($0)["timestamp"] = "786890300.25" },
            { Self.entry($0)["timestamp"] = true },
            { Self.entry($0)["timestamp"] = NSNull() },
            { Self.entry($0).removeObject(forKey: "timestamp") },
            { Self.entry($0).removeObject(forKey: "sequence") },
            { $0.removeObject(forKey: "lastFlushedSequence") },
            { $0.removeObject(forKey: "journalPersistedTail") },
            { $0["journalPersistedTail"] = ["sequence": 43, "timestamp": Self.stampAfter] as [String: Any] },
            { ($0["journalPersistedTail"] as! NSMutableArray)[0] = [43, Self.stampAfter] as [Any] },
        ]
        for edit in edits {
            let broken = Self.sidebar(flushed: 42, tail: [(43, Self.stampAfter)], edit: edit)
            assertOther(judged(broken), "at the last look ")
            // A file that was not right before is not made right by the save.
            assertOther(judged(Self.journalOnly(), before: broken), "at the first look ")
        }
        XCTAssertEqual(Save.sequence(NSNumber(value: 7)), 7)
        XCTAssertEqual(Save.sequence(NSNumber(value: UInt64.max)), UInt64.max)
        XCTAssertNil(Save.sequence(NSNumber(value: 7.0)), "a whole number is written with no fraction")
        XCTAssertNil(Save.sequence(NSNumber(value: true)))
        XCTAssertNil(Save.number(NSNumber(value: false)))
        XCTAssertEqual(Save.number(NSNumber(value: 7)), 7)
    }

    func testAFileThatIsNotJSONIsNotTheJournalSave() {
        let good = String(decoding: Self.journalOnly(), as: UTF8.self)
        let texts = [String(good.dropLast()), good + "x", "", "[]", "7", "\"text\"", good.replacingOccurrences(of: "\"schemaVersion\" : 10", with: "\"schemaVersion\" : NaN")]
        XCTAssertNotEqual(texts.last, good, "the fixture's spelling of the key")
        for text in texts {
            assertOther(judged(Data(text.utf8)), "at the last look ")
            assertOther(judged(Self.journalOnly(), before: Data(text.utf8)), "at the first look ")
        }
        XCTAssertEqual(Save.read(Data("{\"spaces\":[".utf8)), .unreadable("it cannot be read as JSON"))
        XCTAssertEqual(Save.read(Data([0xFF, 0xFE, 0x7B, 0x7D])), .unreadable("it cannot be read as JSON"))
        XCTAssertEqual(Save.read(Data("[1]".utf8)), .unreadable("its JSON is not an object"))
        // A named dictionary that is no list of pairs, or has a key twice, is not the file this rule knows.
        let edits: [(NSMutableDictionary) -> Void] = [
            { ($0["tabsByID"] as! NSMutableArray).add(Self.tab1) },
            { ($0["tabsByID"] as! NSMutableArray).addObjects(from: [Self.tab1, [String: Any]()] as [Any]) },
            { $0["foldersByID"] = [String: Any]() },
            { ($0["splitsByID"] as! NSMutableArray)[0] = 7 },
        ]
        for edit in edits {
            assertOther(judged(Self.sidebar(flushed: 42, tail: [(43, Self.stampAfter)], edit: edit)), "at the last look ")
        }
    }

    func testBytesThatDifferWithNoSequenceRisenAreNotTheJournalSave() {
        assertOther(judged(Self.sidebar(order: 1)), "no sequence rose")
        assertOther(judged(Self.sidebar(pretty: false)), "no sequence rose")
    }

    /// The rule compares the files as JSON (the ruling's condition 1): the same save printed with
    /// other spacing is the same data.
    func testSpacesBetweenTokensAreNotData() {
        guard case .journalOnly = judged(Self.sidebar(flushed: 42, tail: [(43, Self.stampAfter)], pretty: false)) else { return XCTFail("the same data") }
    }

    func testALookKeepsNoContents() {
        guard case .look(let look) = Save.read(Self.sidebar()) else { return XCTFail("not read") }
        assertNoContents(String(describing: look))
        XCTAssertEqual(look.fileDigest.count, 64)
        XCTAssertEqual(look.restDigest.count, 64)
    }

    func testAFileIsReadThroughNoLinkAndOnlyWhenPlain() throws {
        let folder = try folder()
        let file = folder.appendingPathComponent("sidebar.json")
        guard case .look(let look) = Save.read(fileAt: file.path) else { return XCTFail("not read") }
        XCTAssertEqual(look.fileDigest, Watch.digest(ofFileAt: file.path), "the same bytes as the watch's own digest")
        let link = folder.appendingPathComponent("linked.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        XCTAssertEqual(Save.read(fileAt: link.path), .unreadable("it cannot be opened"))
        XCTAssertEqual(Save.read(fileAt: folder.appendingPathComponent("none.json").path), .unreadable("it cannot be opened"))
        XCTAssertEqual(Save.read(fileAt: folder.appendingPathComponent("Chromium").path), .unreadable("it is no plain file"))
    }

    // MARK: What Darni itself saves

    /// The real store, journal and file writer: an `upsertItem` that changes nothing, saved
    /// twice, differs in the three fields only, whatever order the encoder gave the
    /// dictionaries; a change to one title does not.
    func testASaveOfTheRealStoreAfterAnUpsertThatChangedNothingIsTheJournalSave() throws {
        let folder = try folder()
        let file = folder.appendingPathComponent("real-sidebar.json")
        let store = SidebarStore()
        let space = store.spaces[0].id
        let work = store.addSpace(name: "Work")
        var tabs: [SidebarModel.Tab] = []
        for index in 0..<40 {
            tabs.append(store.addTab(kind: index % 4 == 0 ? .pinned : .today, title: "Tab \(index)", url: URL(string: "https://site\(index).example/")!,
                                     in: index % 3 == 0 ? work.id : space))
        }
        _ = store.createFolder(title: "Reading", in: space)
        _ = store.createFolder(title: "Later", in: work.id)
        let persistence = SidebarFilePersistence(fileURL: file, debounceInterval: 0)
        persistence.start(autoSave: store)
        defer { persistence.stop() }
        let background = tabs[7]

        // As on the person's Mac: everything before is flushed, and one entry waits in the tail.
        store.mutationJournal.markFlushed(upTo: store.mutationJournal.allEntries().last?.sequence ?? 0)
        store.updateTab(background.id, title: background.title, url: background.url)
        persistence.flush()
        let began = Date().timeIntervalSince1970
        let first = Save.read(fileAt: file.path)
        guard case .look(let was) = first else { return XCTFail("the store's own file is not read: \(first)") }
        XCTAssertEqual(was.tail.count, 1)
        let saved = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        for name in Save.dictionaryKeys {
            let list = try XCTUnwrap(saved[name] as? [Any], "\(name) is written, as a list")
            XCTAssertEqual(list.count % 2, 0, name)
        }
        XCTAssertFalse((saved["tabsByID"] as? [Any] ?? []).isEmpty)

        var last = was
        for round in 1...6 {
            store.mutationJournal.markFlushed(upTo: last.tail[0].sequence)
            store.updateTab(background.id, title: background.title, url: background.url)
            persistence.flush()
            let second = Save.read(fileAt: file.path)
            guard case .look(let now) = second else { return XCTFail("round \(round): not read: \(second)") }
            let verdict = Save.judge(before: .look(last), after: second, window: began...(Date().timeIntervalSince1970))
            XCTAssertEqual(verdict, .journalOnly(fields: "lastFlushedSequence \(last.lastFlushedSequence) → \(now.lastFlushedSequence), "
                + "journalPersistedTail[0].sequence \(last.tail[0].sequence) → \(now.tail[0].sequence), "
                + "journalPersistedTail[0].timestamp \(last.tail[0].timestamp) → \(now.tail[0].timestamp)"), "round \(round)")
            XCTAssertEqual(now.lastFlushedSequence, last.lastFlushedSequence + 1)
            XCTAssertEqual(now.tail[0].sequence, last.tail[0].sequence + 1)
            XCTAssertNotEqual(now.fileDigest, last.fileDigest)
            last = now
        }

        store.mutationJournal.markFlushed(upTo: last.tail[0].sequence)
        store.updateTab(background.id, title: "Tab 7, renamed")
        persistence.flush()
        assertOther(Save.judge(before: .look(last), after: Save.read(fileAt: file.path), window: began...(Date().timeIntervalSince1970)),
                    "more than lastFlushedSequence")
    }

    // MARK: The watch: whose save, and which files

    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("darni-owner-journal-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url.appendingPathComponent("Chromium/Default", isDirectory: true), withIntermediateDirectories: true)
        try Self.sidebar().write(to: url.appendingPathComponent("sidebar.json"))
        try Data("[{\"url\":\"\(Self.secretAddress)\",\"visits\":3}]".utf8).write(to: url.appendingPathComponent("History.json"))
        try Data("{\"windows\":[]}".utf8).write(to: url.appendingPathComponent("window-session.json"))
        try Data("log\n".utf8).write(to: url.appendingPathComponent("debugger.log"))
        try Data("cookies".utf8).write(to: url.appendingPathComponent("Chromium/Default/Cookies"))
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private final class World {
        var owner: Watch.OwnerProcess?
        var notThePersonsApp: String?
        var now = Date(timeIntervalSince1970: OwnerJournalSaveTests.began)
        init(owner: Watch.OwnerProcess?) { self.owner = owner }
    }

    private static let personsExecutable = "/Applications/ReArc.app/Contents/MacOS/ReArc"
    private static let darni = Watch.OwnerProcess(pid: 5374, started: 1_796_643_393_000_000, executable: personsExecutable)

    private func watch(_ folder: URL, _ world: World) -> Watch {
        Watch(folder: folder, owner: { _ in world.owner }, personsApp: { _ in world.notThePersonsApp }, clock: { world.now })
    }

    /// As Darni saves: a new file moved into place.
    private func rewrite(_ name: String, in folder: URL, _ data: Data) throws {
        try data.write(to: folder.appendingPathComponent(name), options: [.atomic])
    }

    /// The run: the first look, `change`, the last look.
    private func run(_ folder: URL, _ world: World, _ change: () throws -> Void) rethrows -> Watch {
        world.now = Date(timeIntervalSince1970: Self.began)
        let watch = watch(folder, world)
        try change()
        world.now = Date(timeIntervalSince1970: Self.ended)
        return watch
    }

    func testTheJournalSaveBesideThePersonsDarniIsReportedNotFailed() throws {
        let folder = try folder()
        let history = try Data(contentsOf: folder.appendingPathComponent("History.json"))
        let watch = try run(folder, World(owner: Self.darni)) {
            try rewrite("sidebar.json", in: folder, Self.journalOnly())
            try rewrite("History.json", in: folder, history)
        }
        XCTAssertNil(watch.finish())
        XCTAssertEqual(watch.reported.count, 2)
        XCTAssertTrue(watch.reported[0].hasPrefix("\"History.json\" was written again with the same contents (\(history.count) bytes, at "), watch.reported[0])
        XCTAssertTrue(watch.reported[1].hasPrefix("\"sidebar.json\" has other contents ("), watch.reported[1])
        XCTAssertTrue(watch.reported[1].contains("in its journal's numbers only (lastFlushedSequence 41 → 42, journalPersistedTail[0].sequence 42 → 43, "
            + "journalPersistedTail[0].timestamp 786890000.5 → 786890300.25): the person's Darni (pid 5374) ran from before the run to after it"), watch.reported[1])
        for line in watch.reported {
            XCTAssertTrue(line.hasSuffix("which saves that file by itself"), line)
            assertNoContents(line)
        }
        XCTAssertTrue(watch.summary.contains("4 file(s), 2 of them with the same contents"), watch.summary)
    }

    /// The two files have two writers, in either order: one of them alone is the same save.
    func testEitherFileAloneIsReported() throws {
        let folder = try folder()
        let history = try Data(contentsOf: folder.appendingPathComponent("History.json"))
        let sidebarOnly = try run(folder, World(owner: Self.darni)) { try rewrite("sidebar.json", in: folder, Self.journalOnly()) }
        XCTAssertNil(sidebarOnly.finish())
        XCTAssertEqual(sidebarOnly.reported.count, 1)
        let historyOnly = try run(folder, World(owner: Self.darni)) { try rewrite("History.json", in: folder, history) }
        XCTAssertNil(historyOnly.finish())
        XCTAssertEqual(historyOnly.reported.count, 1)
        let untouched = run(folder, World(owner: Self.darni)) {}
        XCTAssertNil(untouched.finish())
        XCTAssertEqual(untouched.reported, [])
        XCTAssertTrue(untouched.summary.contains("4 file(s), all with the same contents"), untouched.summary)
    }

    func testOneChangedTitleFailsTheRunAndSaysNoContents() throws {
        let edits: [(NSMutableDictionary) -> Void] = [
            { Self.value($0, "tabsByID", Self.tab1)["title"] = "Another secret" },
            { Self.value($0, "tabsByID", Self.tab1)["url"] = "https://elsewhere.example/" },
            { Self.value($0, "tabsByID", Self.tab2)["title"] = "Two!" },
            { Self.entry($0)["mutation"] = ["upsertItem": ["id": Self.tab4]] },
        ]
        for edit in edits {
            let folder = try folder()
            let watch = try run(folder, World(owner: Self.darni)) {
                try rewrite("sidebar.json", in: folder, Self.sidebar(flushed: 42, tail: [(43, Self.stampAfter)], order: 1, edit: edit))
            }
            let problem = try XCTUnwrap(watch.finish())
            XCTAssertTrue(problem.contains("\"sidebar.json\" has other contents ("), problem)
            XCTAssertTrue(problem.contains("; not the journal save of the person's Darni: more than lastFlushedSequence and journalPersistedTail's "
                + "sequence and timestamp differs in its data"), problem)
            XCTAssertTrue(problem.contains("Only sync-state.json and window-session.json may change, and the sidebar's journal numbers "
                + "(lastFlushedSequence, journalPersistedTail sequence and timestamp) with the history file written again unchanged"), problem)
            XCTAssertFalse(problem.contains("Another secret") || problem.contains("elsewhere.example"), problem)
            assertNoContents(problem)
            XCTAssertEqual(watch.reported, [])
        }
    }

    func testAHistoryWithOtherBytesFailsTheRun() throws {
        for other in ["[]", "[{\"url\":\"\(Self.secretAddress)\",\"visits\":4}]"] {
            let folder = try folder()
            let watch = try run(folder, World(owner: Self.darni)) {
                try rewrite("sidebar.json", in: folder, Self.journalOnly())
                try rewrite("History.json", in: folder, Data(other.utf8))
            }
            let problem = try XCTUnwrap(watch.finish())
            XCTAssertTrue(problem.contains("\"History.json\" has other contents ("), problem)
            XCTAssertFalse(problem.contains("\"sidebar.json\""), "not among the failures: \(problem)")
            XCTAssertEqual(watch.reported.count, 1, "the sidebar's own save is still only said")
        }
    }

    func testAnotherFileChangedFailsTheRun() throws {
        let folder = try folder()
        let appended = try run(folder, World(owner: Self.darni)) {
            try rewrite("sidebar.json", in: folder, Self.journalOnly())
            try rewrite("debugger.log", in: folder, Data("log\nmore\n".utf8))
        }
        XCTAssertTrue(try XCTUnwrap(appended.finish()).contains("\"debugger.log\" has other contents (4 → 9 bytes"))
        let added = try run(folder, World(owner: Self.darni)) {
            try rewrite("sidebar.json", in: folder, Self.sidebar(flushed: 43, tail: [(44, Self.stampAfter)]))
            try rewrite("scripting.log", in: folder, Data("x".utf8))
        }
        XCTAssertTrue(try XCTUnwrap(added.finish()).contains("\"scripting.log\" is new"))
        // sidebar.json itself written again with the same bytes is not the journal save.
        let same = try Data(contentsOf: folder.appendingPathComponent("sidebar.json"))
        let again = try run(folder, World(owner: Self.darni)) { try rewrite("sidebar.json", in: folder, same) }
        XCTAssertTrue(try XCTUnwrap(again.finish()).contains("\"sidebar.json\" was written again with the same contents"))
        XCTAssertEqual(again.reported, [])
    }

    func testAFallingSequenceAndATimeOutsideTheRunFailTheRun() throws {
        let cases: [(Data, String)] = [
            (Self.sidebar(flushed: 40, tail: [(43, Self.stampAfter)]), "lastFlushedSequence fell (41 → 40)"),
            (Self.sidebar(flushed: 42, tail: [(41, Self.stampAfter)]), "journalPersistedTail[0].sequence fell (42 → 41)"),
            (Self.sidebar(flushed: 42, tail: [(43, Self.stampAfter - 106)]), "is 6.0 s before the run began"),
            (Self.sidebar(flushed: 42, tail: [(43, Self.stampAfter + 206)]), "is 6.0 s after the run ended"),
            (Data("{\"spaces\":[1]}".utf8), "at the last look it has no lastFlushedSequence that is a whole number"),
            (Data("{\"lastFlushedSequence\":42,".utf8), "at the last look it cannot be read as JSON"),
        ]
        for (after, said) in cases {
            let folder = try folder()
            let watch = try run(folder, World(owner: Self.darni)) { try rewrite("sidebar.json", in: folder, after) }
            let problem = try XCTUnwrap(watch.finish(), said)
            XCTAssertTrue(problem.contains("; not the journal save of the person's Darni: ") && problem.contains(said), problem)
            XCTAssertEqual(watch.reported, [])
        }
    }

    func testAFileThatWasNotJSONAtTheFirstLookFailsTheRun() throws {
        let folder = try folder()
        try rewrite("sidebar.json", in: folder, Data(String(decoding: Self.sidebar(), as: UTF8.self).dropLast().utf8))
        let watch = try run(folder, World(owner: Self.darni)) { try rewrite("sidebar.json", in: folder, Self.journalOnly()) }
        XCTAssertTrue(try XCTUnwrap(watch.finish()).contains("at the first look it cannot be read as JSON"))
    }

    func testTheSameSaveWithNoDarniOfThePersonsFailsTheRun() throws {
        let again = Watch.OwnerProcess(pid: 5374, started: Self.darni.started + 60_000_000, executable: Self.personsExecutable)
        let other = Watch.OwnerProcess(pid: 4711, started: Self.darni.started, executable: Self.personsExecutable)
        let cases: [(Watch.OwnerProcess?, Watch.OwnerProcess?, String)] = [
            (nil, nil, "no Darni of the person's was running, before or after"),
            (Self.darni, nil, "the person's Darni (pid 5374) ended during the run"),
            (nil, Self.darni, "a Darni of the person's (pid 5374) started during the run"),
            (Self.darni, again, "the person's Darni was started again during the run (pid 5374, then 5374)"),
            (Self.darni, other, "the person's Darni was started again during the run (pid 5374, then 4711)"),
        ]
        for (before, after, said) in cases {
            let folder = try folder()
            let history = try Data(contentsOf: folder.appendingPathComponent("History.json"))
            let world = World(owner: before)
            let watch = try run(folder, world) {
                try rewrite("sidebar.json", in: folder, Self.journalOnly())
                try rewrite("History.json", in: folder, history)
                world.owner = after
            }
            let problem = try XCTUnwrap(watch.finish(), said)
            XCTAssertTrue(problem.contains("\"History.json\" was written again with the same contents"), problem)
            XCTAssertTrue(problem.contains("\"sidebar.json\" has other contents") && problem.contains("no Darni of the person's ran from before the run to after it"), problem)
            XCTAssertTrue(problem.contains(said), problem)
            XCTAssertEqual(watch.reported, [])
        }
    }

    func testTheSameSaveBesideAProcessThatIsNotThePersonsAppFailsTheRun() throws {
        let folder = try folder()
        let history = try Data(contentsOf: folder.appendingPathComponent("History.json"))
        let world = World(owner: Self.darni)
        world.notThePersonsApp = "the process that holds the person's engine profile (pid 5374) does not run from /Applications/ReArc.app"
        let watch = try run(folder, world) {
            try rewrite("sidebar.json", in: folder, Self.journalOnly())
            try rewrite("History.json", in: folder, history)
            try rewrite("window-session.json", in: folder, Data("{\"windows\":[1]}".utf8))
        }
        let problem = try XCTUnwrap(watch.finish())
        XCTAssertTrue(problem.contains("\"History.json\" was written again with the same contents"), problem)
        XCTAssertTrue(problem.contains("not the journal save of the person's Darni: the process that holds the person's engine profile (pid 5374) "
            + "does not run from /Applications/ReArc.app"), problem)
        XCTAssertEqual(watch.reported.count, 1, "the two files of 12-04 keep their own rule")
        XCTAssertTrue(watch.reported[0].hasPrefix("\"window-session.json\" has other contents"), watch.reported[0])
    }

    func testThePersonsAppIsTheOneInApplicationsAndNotThisCopy() {
        let isDarni: (String) -> String? = { $0 == "/Applications/ReArc.app" ? "com.rearc.browser" : nil }
        func why(_ process: Watch.OwnerProcess?, own: String = "/tmp/qa/Darni.app") -> String? {
            Watch.whyNotThePersonsApp(process, ownBundle: own, bundleIdentifier: isDarni)
        }
        XCTAssertNil(why(Self.darni))
        XCTAssertEqual(why(nil), "no process holds the person's engine profile")
        XCTAssertTrue(try XCTUnwrap(why(Watch.OwnerProcess(pid: 5374, started: 1))).contains("does not say what it runs"))
        for path in ["/tmp/qa/Darni.app/Contents/MacOS/ReArc", "/Applications/ReArc.app.old/Contents/MacOS/ReArc",
                     "/Applications/ReArc.app/Contents/Frameworks/Helper", "/Users/x/Applications/ReArc.app/Contents/MacOS/ReArc",
                     "/Applications/Darni.app/Contents/MacOS/ReArc", "/usr/bin/python3"] {
            let said = why(Watch.OwnerProcess(pid: 5374, started: 1, executable: path))
            XCTAssertTrue(try XCTUnwrap(said).contains("(pid 5374) does not run from /Applications/ReArc.app"), path)
        }
        XCTAssertTrue(try XCTUnwrap(why(Self.darni, own: "/Applications/ReArc.app")).contains("is one of this copy's"))
        XCTAssertTrue(try XCTUnwrap(why(Self.darni, own: "/Applications/ReArc.app/")).contains("is one of this copy's"))
        XCTAssertEqual(Watch.whyNotThePersonsApp(Self.darni, ownBundle: "/tmp/qa/Darni.app", bundleIdentifier: { _ in "com.example.other" }),
                       "/Applications/ReArc.app does not call itself com.rearc.browser")
        XCTAssertEqual(Watch.whyNotThePersonsApp(Self.darni, ownBundle: "/tmp/qa/Darni.app", bundleIdentifier: { _ in nil }),
                       "/Applications/ReArc.app does not call itself com.rearc.browser")
        XCTAssertEqual(Watch.personsApp, "/Applications/ReArc.app")
        XCTAssertEqual(Watch.personsBundleIdentifier, "com.rearc.browser")
        XCTAssertEqual(Watch.historyFileName, "History.json")
        XCTAssertNil(Watch.bundleIdentifier(ofAppAt: "/nonexistent/None.app"))
    }

    func testTheProcessThatHoldsTheProfileSaysWhatItRuns() throws {
        let folder = try folder()
        let lock = folder.appendingPathComponent("Chromium/SingletonLock")
        try FileManager.default.createSymbolicLink(atPath: lock.path, withDestinationPath: "MacBook-Pro.local-5374")
        XCTAssertEqual(Watch.ownerProcess(of: folder, own: 1, started: { _ in 42 }, executable: { _ in Self.personsExecutable }),
                       Watch.OwnerProcess(pid: 5374, started: 42, executable: Self.personsExecutable))
        // A real process: this one's parent. The file it runs, as the system says it.
        let path = try XCTUnwrap(Watch.executable(of: getppid()))
        XCTAssertTrue(path.hasPrefix("/") && FileManager.default.fileExists(atPath: path), path)
        XCTAssertNil(Watch.executable(of: 0x3FFF_FFF0), "no such process")
        // A test's own process is not the person's app: nothing put in by a test here.
        try FileManager.default.removeItem(at: lock)
        try FileManager.default.createSymbolicLink(atPath: lock.path, withDestinationPath: "host-\(getppid())")
        let parent = try XCTUnwrap(Watch.ownerProcess(of: folder))
        XCTAssertTrue(try XCTUnwrap(Watch.whyNotThePersonsApp(parent)).contains("does not run from /Applications/ReArc.app"))
        let watch = Watch(folder: folder)
        try rewrite("sidebar.json", in: folder, Self.sidebar(flushed: 42, tail: [(43, Date().timeIntervalSince1970 - Save.timestampEpoch)], order: 1))
        let problem = try XCTUnwrap(watch.finish())
        XCTAssertTrue(problem.contains("(pid \(getppid())) does not run from /Applications/ReArc.app"), problem)
    }

    /// A save between the watch's read of the file and this rule's read of the same look.
    func testAFileThatChangedWhileALookReadItFails() throws {
        let folder = try folder()
        let before = Watch.snapshot(of: folder)
        let sidebarBefore = Watch.journalReading(in: folder, of: before)
        try rewrite("sidebar.json", in: folder, Self.journalOnly())
        let after = Watch.snapshot(of: folder)
        try rewrite("sidebar.json", in: folder, Self.sidebar(flushed: 43, tail: [(44, Self.stampAfter)]))
        let looks = Watch.JournalLooks(before: sidebarBefore, after: Watch.journalReading(in: folder, of: after), window: Self.window, notThePersonsApp: nil)
        let verdict = Watch.judge(before: before, after: after, ownerBefore: Self.darni, ownerAfter: Self.darni, journal: looks)
        XCTAssertEqual(verdict.reported, [])
        XCTAssertTrue(try XCTUnwrap(verdict.failures.first).text.hasSuffix("it changed while the last look read it"))
        let unread = Watch.judge(before: before, after: after, ownerBefore: Self.darni, ownerAfter: Self.darni)
        XCTAssertTrue(try XCTUnwrap(unread.failures.first).text.hasSuffix("the file was not read as JSON"))
    }
}
