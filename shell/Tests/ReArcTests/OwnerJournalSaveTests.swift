import SidebarModel
import XCTest
@testable import ReArc

/// Security ruling 2026-12-07 (RC-2026.1207-nightly.md): the person's own Darni saves
/// `sidebar.json` every few minutes with three numbers of its journal moved and nothing else
/// (`lastFlushedSequence`, `journalPersistedTail[].sequence` and `.timestamp`), and writes
/// `History.json` again with the same bytes. The owner-data watch reports exactly that save and
/// fails everything else.
///
/// The rule has two implementations that must never differ: `OwnerJournalSave` here, and the
/// script that decides, `scripts/release/owner-data-watch.py`. Its cases are files, read by this
/// suite and by the script's (`scripts/release/tests/fixtures/owner-journal`, one folder a
/// case), and the two sets of constants are checked against each other here. The files are made
/// up; the real folder is never read here.
final class OwnerJournalSaveTests: XCTestCase {
    private typealias Save = OwnerJournalSave
    private typealias Watch = SelfTestOwnerDataWatch

    // MARK: The shared cases

    private struct Case: Decodable {
        var what: String
        var began: TimeInterval
        var ended: TimeInterval
        var verdict: String
        var fields: String?
        var reason: String?
    }

    /// `shell/`, from this file's own path.
    private static let shellFolder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private static let script = shellFolder.appendingPathComponent("scripts/release/owner-data-watch.py")
    private static let casesFolder = shellFolder.appendingPathComponent("scripts/release/tests/fixtures/owner-journal", isDirectory: true)

    private static func caseNames() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: casesFolder.path).sorted().filter {
            FileManager.default.fileExists(atPath: casesFolder.appendingPathComponent($0).appendingPathComponent("case.json").path)
        }
    }

    private static func caseFile(_ name: String, _ which: String) throws -> Data {
        try Data(contentsOf: casesFolder.appendingPathComponent(name).appendingPathComponent("\(which).json"))
    }

    private static func caseOf(_ name: String) throws -> Case {
        try JSONDecoder().decode(Case.self, from: caseFile(name, "case"))
    }

    /// The save itself, and the pieces of it the watch's tests use.
    private static let save = "save-three-fields"
    private static func before() throws -> Data { try caseFile(save, "before") }
    private static func after() throws -> Data { try caseFile(save, "after") }
    private static let movedFields = "lastFlushedSequence 41 → 42, journalPersistedTail[0].sequence 42 → 43, "
        + "journalPersistedTail[0].timestamp 786890000.5 → 786890300.25"
    private static let stampAfter = 786_890_300.25
    private static let began = stampAfter + Save.timestampEpoch - 100
    private static let ended = stampAfter + Save.timestampEpoch + 200
    private static let window = began...ended
    /// What the made-up files hold that a line must never say.
    private static let secrets = ["Quarterly numbers, do not share", "https://private.example/inbox?id=7781", "private.example",
                                  "00000001-AAAA-4AAA-8AAA-000000000001", "00000003-AAAA-4AAA-8AAA-000000000003",
                                  "10000006-BBBB-4BBB-8BBB-000000000006", "Personal"]

    private func assertNoContents(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
        for secret in Self.secrets { XCTAssertFalse(text.contains(secret), "never a value from the file: \(text)", file: file, line: line) }
    }

    func testThereAreCasesOfBothKindsAndTheSaveIsAmongThem() throws {
        let cases = try Self.caseNames().map { try Self.caseOf($0) }
        XCTAssertGreaterThan(cases.filter { $0.verdict == "journal-save" }.count, 10)
        XCTAssertGreaterThan(cases.filter { $0.verdict == "other" }.count, 100)
        XCTAssertEqual(Set(cases.map(\.verdict)), ["journal-save", "other"])
        let save = try Self.caseOf(Self.save)
        XCTAssertEqual(save.fields, Self.movedFields)
        XCTAssertEqual(save.began...save.ended, Self.window)
        let text = String(decoding: try Self.before(), as: UTF8.self)
        for secret in Self.secrets { XCTAssertTrue(text.contains(secret), "the made-up file no longer holds \(secret)") }
    }

    /// Every case folder through the rule: the script's suite reads the same folders, so a case
    /// the two would answer differently fails one of them.
    func testEveryCaseThroughTheRule() throws {
        for name in try Self.caseNames() {
            let wanted = try Self.caseOf(name)
            let verdict = Save.judge(before: Save.read(try Self.caseFile(name, "before")), after: Save.read(try Self.caseFile(name, "after")),
                                     window: wanted.began...wanted.ended)
            switch verdict {
            case .journalOnly(let fields):
                XCTAssertEqual(wanted.verdict, "journal-save", "\(name) (\(wanted.what)): reported as a journal save")
                XCTAssertEqual(fields, wanted.fields, name)
                assertNoContents(fields)
            case .other(let why):
                XCTAssertEqual(wanted.verdict, "other", "\(name) (\(wanted.what)): refused: \(why)")
                XCTAssertTrue(why.contains(try XCTUnwrap(wanted.reason, name)), "\(name): \(why)")
                assertNoContents(why)
            }
        }
    }

    /// The same cases as files in a folder, looked at twice beside the person's Darni: a journal
    /// save is reported, and anything else fails the run with its reason.
    func testEveryCaseThroughTheWatch() throws {
        let folder = try folder()
        for name in try Self.caseNames() {
            let wanted = try Self.caseOf(name)
            try Self.caseFile(name, "before").write(to: folder.appendingPathComponent("sidebar.json"))
            let world = World(owner: Self.darni)
            world.now = Date(timeIntervalSince1970: wanted.began)
            let watch = watch(folder, world)
            try rewrite("sidebar.json", in: folder, try Self.caseFile(name, "after"))
            world.now = Date(timeIntervalSince1970: wanted.ended)
            let problem = watch.finish()
            if wanted.verdict == "journal-save" {
                XCTAssertNil(problem, name)
                XCTAssertEqual(watch.reported.count, 1, name)
                XCTAssertTrue(watch.reported.first?.contains(", in its journal's numbers only (\(wanted.fields ?? "?")): ") ?? false, "\(name): \(watch.reported)")
            } else {
                let said = try XCTUnwrap(problem, name)
                XCTAssertTrue(said.contains("\"sidebar.json\" has other contents ("), "\(name): \(said)")
                XCTAssertTrue(said.contains("; not the journal save of the person's Darni: "), "\(name): \(said)")
                XCTAssertTrue(said.contains(try XCTUnwrap(wanted.reason, name)), "\(name): \(said)")
                XCTAssertEqual(watch.reported, [], name)
                assertNoContents(said)
            }
        }
    }

    // MARK: One rule, written twice: the script's constants are this type's

    /// What follows `NAME = ` in the script, to the end of the line.
    private static func scriptValue(_ name: String, in text: String) throws -> String {
        let lines = text.components(separatedBy: "\n").filter { $0.hasPrefix("\(name) = ") }
        XCTAssertEqual(lines.count, 1, "\(name) is set \(lines.count) times in the script")
        return String(try XCTUnwrap(lines.first).dropFirst("\(name) = ".count))
    }

    /// The quoted strings of a literal.
    private static func strings(in literal: String) -> [String] {
        literal.components(separatedBy: "\"").enumerated().filter { $0.offset % 2 == 1 }.map(\.element)
    }

    func testTheScriptsConstantsAreThisTypes() throws {
        let text = try String(contentsOf: Self.script, encoding: .utf8)
        // DICTIONARY_KEYS = frozenset(( … )) over several lines.
        let start = try XCTUnwrap(text.range(of: "DICTIONARY_KEYS = frozenset(("))
        let end = try XCTUnwrap(text.range(of: "))", range: start.upperBound..<text.endIndex))
        let keys = Self.strings(in: String(text[start.upperBound..<end.lowerBound]))
        XCTAssertEqual(keys.count, Set(keys).count, "a key twice in the script's list")
        XCTAssertEqual(Set(keys), Save.dictionaryKeys, "the script's DICTIONARY_KEYS and OwnerJournalSave.dictionaryKeys")

        XCTAssertEqual(Double(try Self.scriptValue("SLACK", in: text)), Save.slack)
        XCTAssertEqual(Double(try Self.scriptValue("TIMESTAMP_EPOCH", in: text)), Save.timestampEpoch)
        XCTAssertEqual(Save.timestampEpoch, 978_307_200, "Date is saved as seconds since 2001")
        let limit = try Self.scriptValue("PARSE_LIMIT", in: text).components(separatedBy: " * ").map { try XCTUnwrap(Int($0), "PARSE_LIMIT is no product of whole numbers") }
        XCTAssertEqual(limit.reduce(1, *), Save.sizeLimit)
        XCTAssertEqual(Int(try Self.scriptValue("DEPTH_LIMIT", in: text)), Save.depthLimit)

        let names: [(String, String)] = [
            ("SIDEBAR_FILE", Save.fileName), ("HISTORY_FILE", Watch.historyFileName), ("LAST_FLUSHED_KEY", Save.lastFlushedKey),
            ("TAIL_KEY", Save.tailKey), ("SEQUENCE_KEY", Save.sequenceKey), ("TIMESTAMP_KEY", Save.timestampKey),
            ("PERSONS_APP", Watch.personsApp), ("PERSONS_BUNDLE_ID", Watch.personsBundleIdentifier),
        ]
        for (name, value) in names {
            XCTAssertEqual(Self.strings(in: try Self.scriptValue(name, in: text)), [value], name)
        }
        let running = Self.strings(in: try Self.scriptValue("FILES_OF_A_RUNNING_DARNI", in: text))
        XCTAssertEqual(Set(running), Watch.filesOfARunningDarni)
    }

    /// `dictionaryKeys` against the sidebar file's own type: a snapshot with one entry in each
    /// of its dictionaries keyed by an id, saved as Darni saves it. The keys written as flat
    /// lists `[key, value]` are exactly the set. A dictionary added to the file later fails
    /// here until it has an entry below and a place in both lists.
    func testTheDictionaryKeysAreTheSidebarFilesDictionaries() throws {
        let key = UUID()
        let other = UUID()
        let tab = Tab(id: other, kind: .today, title: "One", url: URL(string: "https://one.example/")!)
        let second = Tab(kind: .today, title: "Two", url: URL(string: "https://two.example/")!)
        let container = ItemContainerRecord(kind: .topApps)
        let snapshot = SidebarSnapshot(
            profiles: [Profile.personalDefault()],
            activeProfileID: other,
            lastActiveSpaceByProfile: [key: other],
            spaces: [],
            activeSpaceID: other,
            selectedItemID: nil,
            selectionBySpace: [key: other],
            topAppsContainer: container,
            spaceContainers: [key: SidebarSnapshot.SpaceContainerBundle(pinned: container, unpinned: container)],
            tabsByID: [key: tab],
            splitsByID: [key: SplitViewItem(orientation: .horizontal, tabs: [tab, second])],
            boostLibrariesByProfileID: [key: ProfileBoostLibrary(profileID: other)],
            easelRefsByID: [key: SidebarEaselRef(easelDocumentID: other)],
            capturesByID: [key: CaptureRecord(sourceURL: nil, sourceTitle: "One", scope: .visible)],
            topAppsContainersByProfileID: [key: container],
            foldersByID: [key: SidebarFolderRecord(id: other, title: "Folder", childIDs: [], sortRank: "a")],
            autoArchiveThresholdByProfile: [key: .oneDay]
        )

        // Every stored dictionary of the type that is keyed by an id has its one entry.
        var keyedByID: Set<String> = []
        for child in Mirror(reflecting: snapshot).children {
            guard let name = child.label, String(describing: type(of: child.value)).hasPrefix("Dictionary<UUID,") else { continue }
            XCTAssertEqual(Mirror(reflecting: child.value).children.count, 1, "\(name) has no entry in this test: give it one, and list it in both dictionary lists")
            keyedByID.insert(name)
        }
        XCTAssertEqual(keyedByID, Save.dictionaryKeys, "SidebarSnapshot's dictionaries keyed by an id")

        // And what the encoder writes for them: a flat list that begins with the key.
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(snapshot)
        let saved = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let flatLists = saved.filter { ($0.value as? [Any])?.first as? String == key.uuidString }
        XCTAssertEqual(Set(flatLists.keys), Save.dictionaryKeys, "the keys written as [key, value, …]")
        for (name, value) in flatLists {
            XCTAssertEqual((value as? [Any])?.count, 2, "\(name): one key and its value")
        }
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("\"\(key.uuidString)\" :"), "no dictionary is written as an object under its key")
        // The rule reads that file, and each of its dictionaries as one.
        guard case .look = Save.read(data) else { return XCTFail("the snapshot's own file is not read: \(Save.read(data))") }
    }

    // MARK: The rule's own reading

    func testThePairsOfANamedDictionaryHaveNoOrder() throws {
        guard case .look(let one) = Save.read(try Self.caseFile("same-data-other-order", "before")),
              case .look(let other) = Save.read(try Self.caseFile("same-data-other-order", "after")) else { return XCTFail("not read") }
        XCTAssertEqual(one.restDigest, other.restDigest)
        XCTAssertNotEqual(one.fileDigest, other.fileDigest)
        XCTAssertEqual(one.lastFlushedSequence, 41)
        XCTAssertEqual(one.tail, [Save.TailEntry(sequence: 42, timestamp: 786_890_000.5)])
    }

    func testALookKeepsNoContents() throws {
        guard case .look(let look) = Save.read(try Self.before()) else { return XCTFail("not read") }
        assertNoContents(String(describing: look))
        XCTAssertEqual(look.fileDigest.count, 64)
        XCTAssertEqual(look.restDigest.count, 64)
    }

    func testWhatIsNotTheSidebarFileSaysWhy() {
        XCTAssertEqual(Save.read(Data("{\"spaces\":[".utf8)), .unreadable("it cannot be read as JSON"))
        XCTAssertEqual(Save.read(Data([0xFF, 0xFE, 0x7B, 0x7D])), .unreadable("it cannot be read as JSON"))
        XCTAssertEqual(Save.read(Data("[1]".utf8)), .unreadable("its JSON is not an object"))
        XCTAssertEqual(Save.read(Data("{\"a\":1,\"a\":1}".utf8)), .unreadable("it has a key twice in one object"))
        XCTAssertEqual(Save.read(Data("{\"a\":1,\"\\u0061\":1}".utf8)), .unreadable("it has a key twice in one object"))
        XCTAssertEqual(Save.read(Data("{\"a\":\"\\ud800\"}".utf8)), .unreadable("it holds text that is not Unicode"))
        XCTAssertEqual(Save.read(Data("{\"a\":1,}".utf8)), .unreadable("it cannot be read as JSON"), "a comma before the brace, which Foundation's parser takes")
        XCTAssertEqual(Save.read(Data("{\"a\":1}".utf8)), .unreadable("it has no lastFlushedSequence that is a whole number"))
        XCTAssertEqual(Save.read(Data("{\"lastFlushedSequence\":1}".utf8)), .unreadable("it has no journalPersistedTail list"))
        guard case .look = Save.read(Data(" {\"lastFlushedSequence\":0,\"journalPersistedTail\":[]}\n".utf8)) else { return XCTFail("the least file") }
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

    /// The real store, journal and file writer. A Darni from before t3/journal-real-changes
    /// journals an `upsertItem` for a tab that is as it was (the person's installed one does,
    /// until it updates): saved again and again, the file differs in the three fields only,
    /// whatever order the encoder gave the dictionaries. One renamed tab does not.
    func testASaveOfTheRealStoreAfterAJournalEntryThatChangedNothingIsTheJournalSave() throws {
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
        // What the older `updateTab` did for a title and address the tab already had.
        let upsertOfAnUnchangedTab = { store.mutationJournal.record(.upsertItem(id: background.id)) }

        // As on the person's Mac: everything before is flushed, and one entry waits in the tail.
        store.mutationJournal.markFlushed(upTo: store.mutationJournal.allEntries().last?.sequence ?? 0)
        upsertOfAnUnchangedTab()
        persistence.flush()
        let began = Date().timeIntervalSince1970
        let first = Save.read(fileAt: file.path)
        guard case .look(let was) = first, was.tail.count == 1 else { return XCTFail("the store's own file is not read with one entry in its tail: \(first)") }
        let saved = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        for name in Save.dictionaryKeys {
            let list = try XCTUnwrap(saved[name] as? [Any], "\(name) is written, as a list")
            XCTAssertEqual(list.count % 2, 0, name)
        }
        XCTAssertFalse((saved["tabsByID"] as? [Any] ?? []).isEmpty)

        var last = was
        for round in 1...6 {
            store.mutationJournal.markFlushed(upTo: last.tail[0].sequence)
            upsertOfAnUnchangedTab()
            persistence.flush()
            let second = Save.read(fileAt: file.path)
            guard case .look(let now) = second, now.tail.count == 1 else { return XCTFail("round \(round): not read with one entry in its tail: \(second)") }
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
        guard case .other(let why) = Save.judge(before: .look(last), after: Save.read(fileAt: file.path), window: began...(Date().timeIntervalSince1970)) else {
            return XCTFail("a renamed tab was taken for a journal save")
        }
        XCTAssertTrue(why.contains("more than lastFlushedSequence"), why)

        // And this Darni: the tab's own title and address journal nothing, so a save after it
        // differs in nothing but bytes, which is no journal save either.
        guard case .look(let renamed) = Save.read(fileAt: file.path) else { return XCTFail("not read") }
        store.updateTab(background.id, title: "Tab 7, renamed", url: background.url)
        persistence.flush()
        guard case .look(let again) = Save.read(fileAt: file.path) else { return XCTFail("not read") }
        XCTAssertEqual(again.restDigest, renamed.restDigest)
        XCTAssertEqual(again.lastFlushedSequence, renamed.lastFlushedSequence)
        XCTAssertEqual(again.tail, renamed.tail)
    }

    // MARK: The watch: whose save, and which files

    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("darni-owner-journal-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url.appendingPathComponent("Chromium/Default", isDirectory: true), withIntermediateDirectories: true)
        try Self.before().write(to: url.appendingPathComponent("sidebar.json"))
        try Data("[{\"url\":\"\(Self.secrets[1])\",\"visits\":3}]".utf8).write(to: url.appendingPathComponent("History.json"))
        try Data("{\"windows\":[]}".utf8).write(to: url.appendingPathComponent("window-session.json"))
        try Data("log\n".utf8).write(to: url.appendingPathComponent("debugger.log"))
        try Data("cookies".utf8).write(to: url.appendingPathComponent("Chromium/Default/Cookies"))
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private final class World {
        var owner: Watch.OwnerProcess?
        var notThePersonsApp: String?
        var personsAppNote: String?
        var now = Date(timeIntervalSince1970: OwnerJournalSaveTests.began)
        init(owner: Watch.OwnerProcess?) { self.owner = owner }
    }

    private static let personsExecutable = "/Applications/ReArc.app/Contents/MacOS/ReArc"
    private static let darni = Watch.OwnerProcess(pid: 5374, started: 1_796_643_393_000_000, executable: personsExecutable)

    private func watch(_ folder: URL, _ world: World) -> Watch {
        Watch(folder: folder, owner: { _ in world.owner }, personsApp: { _ in (world.notThePersonsApp, world.personsAppNote) },
              reads: SelfTestOwnerDataWatchTests.nothingRead, clock: { world.now })
    }

    /// As Darni saves: a new file moved into place.
    private func rewrite(_ name: String, in folder: URL, _ data: Data) throws {
        try data.write(to: folder.appendingPathComponent(name), options: [.atomic])
    }

    /// The run: the first look (at the case's `before`), `change`, the last look.
    private func run(_ folder: URL, _ world: World, _ change: () throws -> Void) throws -> Watch {
        try Self.before().write(to: folder.appendingPathComponent("sidebar.json"))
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
            try rewrite("sidebar.json", in: folder, try Self.after())
            try rewrite("History.json", in: folder, history)
        }
        XCTAssertNil(watch.finish())
        XCTAssertEqual(watch.reported.count, 2)
        XCTAssertTrue(watch.reported[0].hasPrefix("\"History.json\" was written again with the same contents (\(history.count) bytes, at "), watch.reported[0])
        XCTAssertTrue(watch.reported[1].hasPrefix("\"sidebar.json\" has other contents ("), watch.reported[1])
        XCTAssertTrue(watch.reported[1].contains("in its journal's numbers only (\(Self.movedFields)): "
            + "the person's Darni (pid 5374) ran from before the run to after it"), watch.reported[1])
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
        let sidebarOnly = try run(folder, World(owner: Self.darni)) { try rewrite("sidebar.json", in: folder, try Self.after()) }
        XCTAssertNil(sidebarOnly.finish())
        XCTAssertEqual(sidebarOnly.reported.count, 1)
        let historyOnly = try run(folder, World(owner: Self.darni)) { try rewrite("History.json", in: folder, history) }
        XCTAssertNil(historyOnly.finish())
        XCTAssertEqual(historyOnly.reported.count, 1)
        let untouched = try run(folder, World(owner: Self.darni)) {}
        XCTAssertNil(untouched.finish())
        XCTAssertEqual(untouched.reported, [])
        XCTAssertTrue(untouched.summary.contains("4 file(s), all with the same contents"), untouched.summary)
    }

    func testOneChangedTitleFailsTheRunAndSaysWhatMayChange() throws {
        let folder = try folder()
        let watch = try run(folder, World(owner: Self.darni)) { try rewrite("sidebar.json", in: folder, try Self.caseFile("more-title", "after")) }
        let problem = try XCTUnwrap(watch.finish())
        XCTAssertTrue(problem.contains("\"sidebar.json\" has other contents ("), problem)
        XCTAssertTrue(problem.contains("; not the journal save of the person's Darni: more than lastFlushedSequence and journalPersistedTail's "
            + "sequence and timestamp differs in its data"), problem)
        XCTAssertTrue(problem.contains("Only sync-state.json and window-session.json may change, and the sidebar's journal numbers "
            + "(lastFlushedSequence, journalPersistedTail sequence and timestamp) with the history file written again unchanged"), problem)
        XCTAssertFalse(problem.contains("Another"), problem)
        assertNoContents(problem)
        XCTAssertEqual(watch.reported, [])
    }

    func testAHistoryWithOtherBytesFailsTheRun() throws {
        for other in ["[]", "[{\"url\":\"\(Self.secrets[1])\",\"visits\":4}]"] {
            let folder = try folder()
            let watch = try run(folder, World(owner: Self.darni)) {
                try rewrite("sidebar.json", in: folder, try Self.after())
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
            try rewrite("sidebar.json", in: folder, try Self.after())
            try rewrite("debugger.log", in: folder, Data("log\nmore\n".utf8))
        }
        XCTAssertTrue(try XCTUnwrap(appended.finish()).contains("\"debugger.log\" has other contents (4 → 9 bytes"))
        let added = try run(folder, World(owner: Self.darni)) {
            try rewrite("sidebar.json", in: folder, try Self.after())
            try rewrite("scripting.log", in: folder, Data("x".utf8))
        }
        XCTAssertTrue(try XCTUnwrap(added.finish()).contains("\"scripting.log\" is new"))
        // sidebar.json itself written again with the same bytes is not the journal save.
        let again = try run(folder, World(owner: Self.darni)) { try rewrite("sidebar.json", in: folder, try Self.before()) }
        XCTAssertTrue(try XCTUnwrap(again.finish()).contains("\"sidebar.json\" was written again with the same contents"))
        XCTAssertEqual(again.reported, [])
    }

    /// The window is the run's own: from just before the first look to just after the last.
    func testTheSaveStampedOutsideTheWatchsOwnRunFailsIt() throws {
        let folder = try folder()
        let world = World(owner: Self.darni)
        world.now = Date(timeIntervalSince1970: Self.ended + 60)
        let watch = watch(folder, world)
        try rewrite("sidebar.json", in: folder, try Self.after())
        world.now = Date(timeIntervalSince1970: Self.ended + 400)
        XCTAssertTrue(try XCTUnwrap(watch.finish()).contains("s before the run began"))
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
                try rewrite("sidebar.json", in: folder, try Self.after())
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
            try rewrite("sidebar.json", in: folder, try Self.after())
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
            Watch.whyNotThePersonsApp(process, ownBundle: own, bundleIdentifier: isDarni, mainExecutable: { $0 + "/Contents/MacOS/ReArc" },
                                      fileIdentity: { $0 == Self.personsExecutable ? Self.appFile : nil }, cdhashesOnDisk: { _ in [] })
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
        try rewrite("sidebar.json", in: folder, try Self.after())
        let problem = try XCTUnwrap(watch.finish())
        XCTAssertTrue(problem.contains("(pid \(getppid())) does not run from /Applications/ReArc.app"), problem)
    }

    // MARK: The person's Darni on its code-sign clone (the 2819 nightly, GATE-FIX-BRIEF.md)

    private static let clone = SelfTestOwnerDataWatchTests.clone
    private static let cdhash = SelfTestOwnerDataWatchTests.cdhash
    private static let otherCDHash = SelfTestOwnerDataWatchTests.otherCDHash
    private static let appFile = Watch.FileIdentity(device: 16_777_234, number: 4242)
    private static let signed = Watch.OwnerProcess(pid: 5374, started: darni.started, executable: personsExecutable, cdhash: cdhash)
    private static let onClone = Watch.OwnerProcess(pid: 5374, started: darni.started, executable: clone, cdhash: cdhash)

    /// The rule with the files faked: /Applications/ReArc.app's program and its clone are one
    /// file unless `files` says otherwise, and `onDisk` is the CDHash signed into it.
    private func check(_ process: Watch.OwnerProcess?, onDisk: String? = OwnerJournalSaveTests.cdhash,
                       files: [String: Watch.FileIdentity]? = nil, identifier: String? = "com.rearc.browser",
                       own: String = "/tmp/qa/Darni.app") -> (why: String?, note: String?) {
        let files = files ?? [Self.personsExecutable: Self.appFile, Self.clone: Self.appFile]
        return Watch.personsAppCheck(process, ownBundle: own, bundleIdentifier: { _ in identifier },
                                     mainExecutable: { $0 + "/Contents/MacOS/ReArc" }, fileIdentity: { files[$0] },
                                     cdhashesOnDisk: { path in
                                         XCTAssertEqual(path, Self.personsExecutable, "only the app's own program is read")
                                         return onDisk.map { [$0] } ?? []
                                     })
    }

    func testACloneWithTheMatchingCDHashIsThePersonsAppAndSaysSo() throws {
        let (why, note) = check(Self.onClone)
        XCTAssertNil(why)
        let said = try XCTUnwrap(note)
        XCTAssertTrue(said.contains(Self.clone) && said.contains("/Applications/ReArc.app") && said.contains("the same file")
            && said.contains("12021a67…"), said)
        XCTAssertTrue(check(Self.signed) == (nil, nil), "from /Applications itself: nothing to say")
        XCTAssertNil(Watch.whyNotThePersonsApp(Self.onClone, ownBundle: "/tmp/qa/Darni.app", bundleIdentifier: { _ in "com.rearc.browser" },
                                               mainExecutable: { $0 + "/Contents/MacOS/ReArc" }, fileIdentity: { _ in Self.appFile },
                                               cdhashesOnDisk: { _ in [Self.cdhash] }))
    }

    func testACloneWithAnotherCDHashIsRefused() {
        var otherRunning = Self.onClone
        otherRunning.cdhash = Self.otherCDHash
        var noneRunning = Self.onClone
        noneRunning.cdhash = nil
        for (process, onDisk) in [(otherRunning, Self.cdhash), (Self.onClone, Self.otherCDHash), (Self.onClone, nil), (noneRunning, Self.cdhash)] {
            let (why, note) = check(process, onDisk: onDisk)
            XCTAssertTrue(why?.contains("(pid 5374) does not run from /Applications/ReArc.app") == true, why ?? "accepted")
            XCTAssertNil(note)
        }
    }

    /// A copy of the same build (the RC the person updated to) has the same CDHash, and is not
    /// the person's app: the file must be /Applications/ReArc.app's own.
    func testTheSameCodeInAnotherFileIsRefused() {
        let copy = Watch.OwnerProcess(pid: 5374, started: Self.darni.started, executable: "/tmp/qa/Darni.app/Contents/MacOS/ReArc", cdhash: Self.cdhash)
        let elsewhere = Watch.FileIdentity(device: 16_777_234, number: 9)
        XCTAssertTrue(check(copy, files: [Self.personsExecutable: Self.appFile, copy.executable!: elsewhere], own: "/tmp/other.app")
            .why?.contains("does not run from /Applications/ReArc.app") == true)
        XCTAssertTrue(check(Self.onClone, files: [Self.personsExecutable: Self.appFile]).why?.contains("does not run from /Applications/ReArc.app") == true,
                      "a path that names no file")
        XCTAssertTrue(check(Self.onClone, files: [Self.clone: Self.appFile]).why?.contains("does not run from /Applications/ReArc.app") == true,
                      "an app whose program is no file")
        XCTAssertTrue(Watch.personsAppCheck(Self.onClone, bundleIdentifier: { _ in "com.rearc.browser" }, mainExecutable: { _ in nil },
                                            fileIdentity: { _ in Self.appFile }, cdhashesOnDisk: { _ in [Self.cdhash] })
            .why?.contains("does not run from /Applications/ReArc.app") == true, "an app that names no program")
    }

    /// Never by the bundle identifier alone, and never a process of this copy.
    func testTheCopyAndTheBundleIdentifierStillCount() {
        XCTAssertEqual(check(Self.onClone, identifier: "com.example.other").why, "/Applications/ReArc.app does not call itself com.rearc.browser")
        let cloneFolder = "/private/var/folders/77/gm57ynl17sjf45q91d238kk40000gn/X/com.rearc.browser.code_sign_clone/code_sign_clone.dSYpdM"
        XCTAssertTrue(check(Self.onClone, own: cloneFolder).why?.contains("is one of this copy's") == true)
        XCTAssertTrue(check(Self.signed, own: "/Applications/ReArc.app").why?.contains("is one of this copy's") == true)
        XCTAssertTrue(check(Self.onClone, identifier: "com.rearc.browser").why == nil)
    }

    /// The journal save beside the person's Darni that ran from its clone between the looks:
    /// reported, with the clone said in the log; with another CDHash on disk, it fails.
    func testTheJournalSaveBesideThePersonsDarniOnItsClone() throws {
        for (onDisk, passes) in [(Self.cdhash, true), (Self.otherCDHash, false)] {
            let folder = try folder()
            let history = try Data(contentsOf: folder.appendingPathComponent("History.json"))
            try Self.before().write(to: folder.appendingPathComponent("sidebar.json"))
            var owner: Watch.OwnerProcess? = Self.signed
            var now = Date(timeIntervalSince1970: Self.began)
            let reads = Watch.ProcessReads(started: { _ in Self.darni.started }, executable: { _ in Self.clone }, cdhash: { _ in Self.cdhash }, pause: { _ in })
            let watch = Watch(folder: folder, owner: { _ in owner }, personsApp: { self.check($0, onDisk: onDisk) }, reads: reads, clock: { now })
            try rewrite("sidebar.json", in: folder, try Self.after())
            try rewrite("History.json", in: folder, history)
            owner = Self.onClone
            now = Date(timeIntervalSince1970: Self.ended)
            let problem = watch.finish()
            if passes {
                XCTAssertNil(problem)
                XCTAssertEqual(watch.reported.count, 2)
                guard watch.reported.count == 2 else { continue }
                let line = watch.reported[1]
                XCTAssertTrue(line.contains("in its journal's numbers only (\(Self.movedFields))"), line)
                XCTAssertTrue(line.contains("the person's Darni (pid 5374) ran from before the run to after it, running /Applications/ReArc.app's program "
                    + "under another name (\(Self.clone)"), line)
            } else {
                let problem = try XCTUnwrap(problem)
                XCTAssertTrue(problem.contains("not the journal save of the person's Darni: the process that holds the person's engine profile (pid 5374) "
                    + "does not run from /Applications/ReArc.app"), problem)
                XCTAssertTrue(problem.contains("the person's Darni (pid 5374) ran from before the run to after it"), problem)
            }
        }
    }

    /// Real files and a real process: an app whose program is a signed copy of /bin/sleep, run
    /// under a second name that is a hard link of it (as Chromium's code-sign clone is), is that
    /// app; a copy of the same bytes (the same CDHash, another file) run the same way is not.
    func testARealHardLinkOfTheAppsProgramIsTheAppAndACopyIsNot() throws {
        let folder = try folder()
        let app = folder.appendingPathComponent("Fake.app")
        try FileManager.default.createDirectory(at: app.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleExecutable": "sleep", "CFBundleIdentifier": "com.example.fake"],
                                           format: .xml, options: 0).write(to: app.appendingPathComponent("Contents/Info.plist"))
        let program = app.appendingPathComponent("Contents/MacOS/sleep").path
        try FileManager.default.copyItem(atPath: "/bin/sleep", toPath: program)
        let cloneFolder = folder.appendingPathComponent("X/code_sign_clone.abc/Fake.app.bundle/Contents/MacOS")
        try FileManager.default.createDirectory(at: cloneFolder, withIntermediateDirectories: true)
        let clone = cloneFolder.appendingPathComponent("sleep").path
        try FileManager.default.linkItem(atPath: program, toPath: clone)
        let copy = folder.appendingPathComponent("copy-of-sleep").path
        try FileManager.default.copyItem(atPath: program, toPath: copy)

        func running(_ path: String) throws -> (Process, Watch.OwnerProcess) {
            let child = Process()
            child.executableURL = URL(fileURLWithPath: path)
            child.arguments = ["30"]
            try child.run()
            let pid = child.processIdentifier
            return (child, Watch.OwnerProcess(pid: pid, started: try XCTUnwrap(Watch.startTime(of: pid)),
                                              executable: Watch.executable(of: pid), cdhash: Watch.runningCDHash(of: pid)))
        }
        func check(_ process: Watch.OwnerProcess) -> (why: String?, note: String?) {
            Watch.personsAppCheck(process, app: app.path, identifier: "com.example.fake", ownBundle: "/tmp/qa/Darni.app")
        }

        let (fromClone, onClone) = try running(clone)
        defer { fromClone.terminate(); fromClone.waitUntilExit() }
        let (fromCopy, onCopy) = try running(copy)
        defer { fromCopy.terminate(); fromCopy.waitUntilExit() }
        XCTAssertNotNil(onClone.cdhash)
        XCTAssertEqual(onClone.cdhash, onCopy.cdhash, "the same code")
        XCTAssertEqual(Watch.fileIdentity(of: clone), Watch.fileIdentity(of: program))
        XCTAssertNotEqual(Watch.fileIdentity(of: copy), Watch.fileIdentity(of: program))

        let accepted = check(onClone)
        XCTAssertNil(accepted.why)
        XCTAssertTrue(check(onCopy).why?.contains("does not run from \(app.path)") == true, check(onCopy).why ?? "accepted")
        // The system names the program by either name; under the clone's, the CDHash decides.
        let resolved = { (path: String?) in path.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path } }
        XCTAssertTrue([clone, program].map(resolved).contains(resolved(onClone.executable)), onClone.executable ?? "no path")
        let onTheCloneName = Watch.OwnerProcess(pid: onClone.pid, started: onClone.started, executable: clone, cdhash: onClone.cdhash)
        XCTAssertNil(check(onTheCloneName).why)
        XCTAssertTrue(check(onTheCloneName).note?.contains("under another name (\(clone): the same file") == true, check(onTheCloneName).note ?? "no note")
        var otherCode = onTheCloneName
        otherCode.cdhash = SelfTestOwnerDataWatchTests.otherCDHash
        XCTAssertTrue(check(otherCode).why?.contains("does not run from \(app.path)") == true, check(otherCode).why ?? "accepted")
    }

    /// A save between the watch's read of the file and this rule's read of the same look.
    func testAFileThatChangedWhileALookReadItFails() throws {
        let folder = try folder()
        let before = Watch.snapshot(of: folder)
        let sidebarBefore = Watch.journalReading(in: folder, of: before)
        try rewrite("sidebar.json", in: folder, try Self.after())
        let after = Watch.snapshot(of: folder)
        try rewrite("sidebar.json", in: folder, try Self.caseFile("save-two-in-one-run", "after"))
        let looks = Watch.JournalLooks(before: sidebarBefore, after: Watch.journalReading(in: folder, of: after), window: Self.window, notThePersonsApp: nil)
        let verdict = Watch.judge(before: before, after: after, ownerBefore: Self.darni, ownerAfter: Self.darni, journal: looks)
        XCTAssertEqual(verdict.reported, [])
        XCTAssertTrue(try XCTUnwrap(verdict.failures.first).text.hasSuffix("it changed while the last look read it"))
        let unread = Watch.judge(before: before, after: after, ownerBefore: Self.darni, ownerAfter: Self.darni)
        XCTAssertTrue(try XCTUnwrap(unread.failures.first).text.hasSuffix("the file was not read as JSON"))
    }
}
