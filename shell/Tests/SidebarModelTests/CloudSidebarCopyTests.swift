import XCTest
@testable import SidebarModel

/// "Save a Copy of What's in iCloud" (security/PRE-mac-icloud-save-a-copy.md): the read
/// changes nothing in iCloud, the file is private, three are kept, it is refused while sync
/// is off and in a run that is not the person's, and a sidebar restored from a copy puts
/// iCloud back as the copy has it. Everything runs against `InMemorySyncServer`, never
/// CloudKit, and every file is in a folder of the test's own.
@MainActor
final class CloudSidebarCopyTests: XCTestCase {
    private var server: InMemorySyncServer!
    private var date = Date(timeIntervalSince1970: 1_800_000_000)
    private var folder: URL!
    private var sidebarFile: URL { folder.appendingPathComponent("sidebar.json") }

    override func setUp() {
        server = InMemorySyncServer()
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("cloud-copy-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
    }

    /// Every call a coordinator makes of its transport, by name. `playsThePersonsICloud`:
    /// it does not say it is a stand-in, as CloudKit's transport does not.
    private final class RecordingTransport: SidebarSyncTransport, SidebarCloudEditing, @unchecked Sendable {
        static let writes: Set<String> = ["prepareZone", "modify", "deleteZone", "saveExisting"]

        let inner: InMemorySyncTransport
        let isStandIn: Bool
        private let lock = NSLock()
        private var recorded: [String] = []

        init(_ inner: InMemorySyncTransport, playsThePersonsICloud: Bool = false) {
            self.inner = inner
            isStandIn = !playsThePersonsICloud
        }

        var calls: [String] {
            lock.lock(); defer { lock.unlock() }
            return recorded
        }

        func forget() {
            lock.lock(); defer { lock.unlock() }
            recorded = []
        }

        private func note(_ call: String) {
            lock.lock(); defer { lock.unlock() }
            recorded.append(call)
        }

        func accountStatus() async -> SyncAccountStatus { note("accountStatus"); return await inner.accountStatus() }
        func prepareZone() async throws { note("prepareZone"); try await inner.prepareZone() }
        func fetchChanges(since token: Data?) async throws -> SyncFetchResult { note("fetchChanges"); return try await inner.fetchChanges(since: token) }
        func modify(saving records: [SyncWireRecord], deleting names: [String]) async throws -> SyncModifyResult {
            note("modify")
            return try await inner.modify(saving: records, deleting: names)
        }
        func reset() { note("reset"); inner.reset() }
        func readAllRecords(progress: @escaping @Sendable (Int) -> Void) async throws -> [SyncWireRecord]? {
            note("readAllRecords")
            return try await inner.readAllRecords(progress: progress)
        }
        func deleteZone() async throws { note("deleteZone"); try await inner.deleteZone() }
        func saveExisting(_ records: [SyncWireRecord]) async throws -> SyncModifyResult { note("saveExisting"); return try await inner.saveExisting(records) }
    }

    private typealias Mac = (store: SidebarStore, sync: SidebarSyncCoordinator, transport: RecordingTransport, file: InMemorySyncStateStore)

    private func mac(_ device: String, on: Bool, account: String? = "alice", store: SidebarStore = SidebarStore(),
                     file: InMemorySyncStateStore? = nil, playsThePersonsICloud: Bool = false) -> Mac {
        var state = SidebarSyncState()
        state.enabled = on
        state.decision = on ? .user : nil
        let file = file ?? InMemorySyncStateStore(state)
        let transport = RecordingTransport(server.transport(account: account), playsThePersonsICloud: playsThePersonsICloud)
        let sync = SidebarSyncCoordinator(transport: transport, stateStore: file, deviceID: device, now: { [unowned self] in self.date })
        sync.host = store
        return (store, sync, transport, file)
    }

    private func cycle(_ mac: Mac) async {
        date += 2
        _ = await mac.sync.sync()
    }

    /// This Mac, syncing: Home and Work, three pinned tabs, a folder with a tab, a favorite.
    private func syncingMac(_ device: String = "A", store: SidebarStore = SidebarStore()) async -> Mac {
        let here = mac(device, on: true, store: store)
        let home = here.store.spaces[0].id
        here.store.renameSpace(home, to: "Home")
        let work = here.store.addSpace(name: "Work")
        _ = here.store.addTab(kind: .pinned, title: "Docs", url: URL(string: "https://docs.test")!, in: home)
        _ = here.store.addTab(kind: .pinned, title: "Board", url: URL(string: "https://board.test")!, in: work.id)
        _ = here.store.addTab(kind: .pinned, title: "Mail", url: URL(string: "https://mail.test")!, in: work.id)
        _ = here.store.addTab(kind: .favorite, title: "Calendar", url: URL(string: "https://calendar.test")!)
        await cycle(here)
        return here
    }

    private func copy(_ mac: Mac, file: StaticString = #filePath, line: UInt = #line) async throws -> CloudSidebarCopy {
        let read = await mac.sync.readCloudSidebarCopy()
        guard case .read(let copy) = read else {
            XCTFail("\(read)", file: file, line: line)
            throw CocoaError(.fileReadUnknown)
        }
        return copy
    }

    private func zone() -> [SyncWireRecord] { Array(server.records(account: "alice").values) }

    private func backups() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: SidebarBackup.folder(besides: sidebarFile).path)) ?? []).sorted()
    }

    private func permissions(_ url: URL) throws -> mode_t {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { throw CocoaError(.fileReadNoSuchFile) }
        return info.st_mode & 0o7777
    }

    // MARK: - The read

    func testACopyHoldsEveryRecordAndWritesNothing() async throws {
        let here = await syncingMac()
        let before = server.records(account: "alice")
        let counts = (server.modifyCount, server.existingSaveCount, server.fetchCount, server.zoneCreations, server.zoneDeletions)
        let state = here.sync.state
        let sidebar = here.store.makeSnapshot()
        let saves = here.file.saveCount
        here.transport.forget()
        var steps: [CloudLookProgress] = []

        let read = await here.sync.readCloudSidebarCopy { steps.append($0) }

        guard case .read(let copy) = read else { return XCTFail("\(read)") }
        XCTAssertEqual(here.transport.calls, ["accountStatus", "readAllRecords"], "the look's two reads and nothing else")
        XCTAssertTrue(RecordingTransport.writes.isDisjoint(with: here.transport.calls))
        XCTAssertEqual(server.records(account: "alice"), before, "iCloud is as it was, server tags and all")
        XCTAssertTrue(counts == (server.modifyCount, server.existingSaveCount, server.fetchCount, server.zoneCreations, server.zoneDeletions),
                      "no save, no delete, no zone change, and no sync fetch (which would move this Mac's token)")
        XCTAssertEqual(here.sync.state, state, "this Mac's sync state is untouched")
        XCTAssertEqual(here.file.saveCount, saves, "and not written again")
        XCTAssertNil(here.sync.stagedCloudSidebar, "a copy stages nothing for Use or Replace")
        XCTAssertEqual(here.store.makeSnapshot(), sidebar, "the sidebar is untouched")

        XCTAssertEqual(copy.records, before.values.sorted { $0.recordName < $1.recordName }, "every record as the transport returned it")
        XCTAssertEqual(copy.records.count, before.count)
        XCTAssertFalse(copy.records.contains { $0.serverTag == nil }, "with its server tag")
        XCTAssertEqual(copy.accountID, "alice")
        XCTAssertEqual(copy.savedAt, date)
        XCTAssertEqual(copy.format, CloudSidebarCopy.currentFormat)
        XCTAssertEqual(steps.first, .account)
    }

    /// A look leaves out what a merge would refuse and calls a zone of deletions empty. A
    /// copy is of what is there: the deleted records and the impossible ones too.
    func testACopyKeepsWhatALookLeavesOut() async throws {
        let here = await syncingMac()
        here.store.closeTab(here.store.content(for: here.store.spaces[0].id).pinned[0].id)
        await cycle(here)
        let evil = SyncStamp(millis: .max, counter: .max, device: "evil")
        server.overwrite(account: "alice", record: SyncWireRecord(recordName: SyncRecordKind.space.recordName(for: UUID()),
                                                                  payload: SyncRecordPayload(kind: .space, fields: ["name": SyncField(value: .string("Evil"), stamp: evil)])))
        server.overwrite(account: "alice", record: SyncWireRecord(recordName: "item_not-a-uuid", payload: SyncRecordPayload(kind: .item)))
        let all = server.records(account: "alice")
        XCTAssertTrue(all.values.contains { !$0.payload.isAlive }, "the closed tab is a record marked deleted")

        let looked = await here.sync.detectCloudSidebar()
        XCTAssertEqual(looked.found?.records.count, all.count - 2)
        let copy = try await copy(here)
        XCTAssertEqual(Set(copy.records.map(\.recordName)), Set(all.keys))
        XCTAssertTrue(CloudSidebarCopy.difference(from: CloudSidebarCopy.fingerprints(of: Array(all.values)),
                                                  to: CloudSidebarCopy.fingerprints(of: copy.records)).isNone)
    }

    // MARK: - Refusals

    func testRefusedWhileSyncIsOffWithoutAskingICloudAnything() async throws {
        _ = await syncingMac("B")
        let here = mac("A", on: false)
        let reads = server.readCount
        let read = await here.sync.readCloudSidebarCopy()
        XCTAssertEqual(read, .refused(.syncOff))
        XCTAssertEqual(here.transport.calls, [], "not even the account is asked")
        XCTAssertEqual(server.readCount, reads)
        XCTAssertEqual(CloudSidebarCopyRefusal.syncOff.message, "Turn Sync Sidebar on to save a copy.")
    }

    func testRefusedWhileSignedOut() async throws {
        _ = await syncingMac("B")
        let here = mac("A", on: true, account: nil)
        let read = await here.sync.readCloudSidebarCopy()
        guard case .refused(.signedOut) = read else { return XCTFail("\(read)") }
        XCTAssertEqual(here.transport.calls, ["accountStatus"], "signed out: the zone is not read")
    }

    /// A test is a run that is not the person's own (`ShellDataLocation.isOverridden`). It
    /// copies from the stand-in, and never from a transport that is the person's iCloud.
    func testARunThatIsNotThePersonsNeverReadsTheirICloud() async throws {
        XCTAssertTrue(ShellDataLocation.isOverridden, "a test process is not the person's own run")
        _ = await syncingMac("B")
        let here = mac("A", on: true, playsThePersonsICloud: true)
        XCTAssertFalse(here.sync.isPersonsOwnRun, "from ShellDataLocation, unless a test says otherwise")
        let reads = server.readCount

        let read = await here.sync.readCloudSidebarCopy()
        XCTAssertEqual(read, .refused(.notThePersonsRun))
        XCTAssertEqual(here.transport.calls, [], "nothing is asked of the person's iCloud: not the account, not the zone")
        XCTAssertEqual(server.readCount, reads)

        // The person's own run on their iCloud is what the action is for.
        here.sync.isPersonsOwnRun = true
        let own = await here.sync.readCloudSidebarCopy()
        guard case .read = own else { return XCTFail("\(own)") }
        XCTAssertEqual(here.transport.calls, ["accountStatus", "readAllRecords"])
    }

    func testWhatStopsACopyBeforeReading() {
        typealias Refusal = CloudSidebarCopyRefusal
        XCTAssertNil(Refusal.beforeReading(personsOwnRun: true, standIn: false, syncOn: true), "the person's run on their iCloud, syncing")
        XCTAssertNil(Refusal.beforeReading(personsOwnRun: false, standIn: true, syncOn: true), "a test on the stand-in")
        XCTAssertEqual(Refusal.beforeReading(personsOwnRun: false, standIn: false, syncOn: true), .notThePersonsRun)
        XCTAssertEqual(Refusal.beforeReading(personsOwnRun: false, standIn: false, syncOn: false), .notThePersonsRun, "said first")
        XCTAssertEqual(Refusal.beforeReading(personsOwnRun: true, standIn: false, syncOn: false), .syncOff)
        XCTAssertEqual(Refusal.beforeReading(personsOwnRun: false, standIn: true, syncOn: false), .syncOff)
    }

    func testOutOfReachEmptyAndTooMany() async throws {
        let here = mac("A", on: true)
        var read = await here.sync.readCloudSidebarCopy()
        XCTAssertEqual(read, .refused(.nothingInICloud), "no zone")
        XCTAssertFalse(server.hasZone(account: "alice"), "and the copy made none")

        _ = await syncingMac("B")
        server.fault = .networkUnavailable
        read = await here.sync.readCloudSidebarCopy()
        guard case .refused(.unreachable(let message)) = read else { return XCTFail("\(read)") }
        XCTAssertEqual(message, "Darni can't reach iCloud. Check your connection and try again.")
        server.fault = nil

        // A read that stops at its limit is a part of the zone: never saved as a copy of it.
        here.sync.recordLimit = 3
        read = await here.sync.readCloudSidebarCopy()
        XCTAssertEqual(read, .refused(.tooMany))
        here.sync.recordLimit = server.records(account: "alice").count
        read = await here.sync.readCloudSidebarCopy()
        guard case .read = read else { return XCTFail("\(read)") }
    }

    /// The scheduler reads between cycles, and the read starts none.
    func testTheSchedulerReadsTheCopyWithoutACycle() async throws {
        let here = await syncingMac()
        let scheduler = SidebarSyncScheduler(coordinator: here.sync)
        here.transport.forget()
        let read = await scheduler.readCloudSidebarCopy { _ in }
        guard case .read(let copy) = read else { return XCTFail("\(read)") }
        XCTAssertEqual(copy.records.count, server.records(account: "alice").count)
        XCTAssertEqual(here.transport.calls, ["accountStatus", "readAllRecords"])
    }

    // MARK: - The file

    func testTheFileIsThePersonsAloneWithNoAttributes() async throws {
        let here = await syncingMac()
        date = Date(timeIntervalSince1970: 1_800_003_600)
        let copy = try await copy(here)
        let file = try SidebarBackup.writeCloudCopy(copy, besides: sidebarFile)

        XCTAssertEqual(backups(), [file.url.lastPathComponent], "one file in Backups, and no partial one beside it")
        XCTAssertEqual(file.url.lastPathComponent, "icloud-copy-20270115-090000Z.json")
        XCTAssertEqual(file.url.deletingLastPathComponent().standardizedFileURL, SidebarBackup.folder(besides: sidebarFile).standardizedFileURL)
        XCTAssertEqual(file.savedAt, date)
        XCTAssertEqual(try permissions(file.url), 0o600, "read and written by its owner only")
        let attributes = SidebarBackup.extendedAttributes(of: file.url)
        XCTAssertFalse(attributes.contains("com.apple.quarantine"))
        XCTAssertEqual(Set(attributes).subtracting(SidebarBackup.systemsOwnAttributes), [],
                       "nothing but what macOS adds itself and no app can remove")

        // The shape a restore reads: the records, whole.
        let back = try SidebarBackup.readCloudCopy(at: file.url)
        XCTAssertEqual(back, copy)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file.url)) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["accountID", "format", "records", "savedAt"])
        XCTAssertEqual(object["savedAt"] as? String, "2027-01-15T09:00:00Z")
        let wires = try JSONDecoder().decode([SyncWireRecord].self, from: JSONSerialization.data(withJSONObject: try XCTUnwrap(object["records"])))
        XCTAssertEqual(wires, copy.records, "`records` is the list of wire records a look reads and a profile's delete keeps")
    }

    func testTheFileIsPrivateWhateverTheUmask() async throws {
        let here = await syncingMac()
        let copy = try await copy(here)
        let old = umask(0)
        defer { umask(old) }
        let file = try SidebarBackup.writeCloudCopy(copy, besides: sidebarFile)
        XCTAssertEqual(try permissions(file.url), 0o600)
    }

    func testAnAttributeIsFound() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("marked")
        try Data("x".utf8).write(to: file)
        XCTAssertEqual(setxattr(file.path, "com.darni.test", "1", 1, 0, 0), 0)
        XCTAssertTrue(SidebarBackup.extendedAttributes(of: file).contains("com.darni.test"), "the check sees an attribute when there is one")
    }

    func testANewerFormatIsNotRead() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("newer.json")
        try Data(#"{"accountID":"alice","format":2,"records":[],"savedAt":"2027-01-15T08:00:00Z"}"#.utf8).write(to: file)
        XCTAssertThrowsError(try SidebarBackup.readCloudCopy(at: file))
    }

    func testOnlyTheLastThreeAreKept() async throws {
        let here = await syncingMac()
        // What else lives in Backups is never a copy of iCloud, whatever its name.
        let backupFolder = SidebarBackup.folder(besides: sidebarFile)
        let sidebarCopy = try SidebarBackup.write(here.store.makeSnapshot(), besides: sidebarFile, reason: "before-icloud", now: date)
        let profileCopy = try SidebarBackup.writeCloudRecords(zone(), besides: sidebarFile, now: date)
        let others = ["icloud-copy-notes.json", "icloud-copy-20270115-080000Z.json.txt", "icloud-copy-20270115-080000.json",
                      "icloud-copy-20270115-080000Z-1.json", "icloud-copy-20271315-080000Z.json"]
        for name in others { try Data("mine".utf8).write(to: backupFolder.appendingPathComponent(name)) }
        let linked = backupFolder.appendingPathComponent("icloud-copy-20200101-000000Z.json")
        try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: sidebarCopy)
        XCTAssertEqual(SidebarBackup.cloudCopies(besides: sidebarFile), [], "none of them is listed")

        var saved: [SidebarBackup.CloudCopyFile] = []
        for _ in 0 ..< 5 {
            date += 60
            saved.append(try SidebarBackup.writeCloudCopy(try await copy(here), besides: sidebarFile))
        }
        XCTAssertEqual(SidebarBackup.cloudCopiesKept, 3)
        XCTAssertEqual(SidebarBackup.cloudCopies(besides: sidebarFile), saved.suffix(3).reversed(), "the newest three, newest first")
        for file in saved.prefix(2) { XCTAssertFalse(FileManager.default.fileExists(atPath: file.url.path)) }
        let kept = Set([sidebarCopy.lastPathComponent, profileCopy.lastPathComponent, linked.lastPathComponent] + others
            + saved.suffix(3).map(\.url.lastPathComponent))
        XCTAssertEqual(Set(backups()), kept, "everything else in Backups is as it was")
        XCTAssertTrue(FileManager.default.fileExists(atPath: sidebarCopy.path), "and the link's target")
    }

    /// Two in one second get names of their own, and the later one is the newer. A copy
    /// saved with the clock set back is still kept: the one just made never goes.
    func testCopiesInOneSecondAndAClockSetBack() async throws {
        let here = await syncingMac()
        date = Date(timeIntervalSince1970: 1_800_003_600)
        let made = try await copy(here)
        let first = try SidebarBackup.writeCloudCopy(made, besides: sidebarFile)
        let second = try SidebarBackup.writeCloudCopy(made, besides: sidebarFile)
        let third = try SidebarBackup.writeCloudCopy(made, besides: sidebarFile)
        XCTAssertEqual([first, second, third].map(\.url.lastPathComponent),
                       ["icloud-copy-20270115-090000Z.json", "icloud-copy-20270115-090000Z-2.json", "icloud-copy-20270115-090000Z-3.json"])
        XCTAssertEqual(SidebarBackup.cloudCopies(besides: sidebarFile), [third, second, first])

        date -= 3600
        let earlier = try SidebarBackup.writeCloudCopy(try await copy(here), besides: sidebarFile)
        XCTAssertEqual(SidebarBackup.cloudCopies(besides: sidebarFile), [third, second, earlier], "the oldest of the others went")
    }

    func testDeleteRemovesOneListedCopyAndNothingElse() async throws {
        let here = await syncingMac()
        let first = try SidebarBackup.writeCloudCopy(try await copy(here), besides: sidebarFile)
        date += 60
        let second = try SidebarBackup.writeCloudCopy(try await copy(here), besides: sidebarFile)
        let sidebarCopy = try SidebarBackup.write(here.store.makeSnapshot(), besides: sidebarFile, reason: "before-icloud", now: date)

        XCTAssertTrue(SidebarBackup.deleteCloudCopy(first, besides: sidebarFile))
        XCTAssertEqual(SidebarBackup.cloudCopies(besides: sidebarFile), [second])
        XCTAssertFalse(SidebarBackup.deleteCloudCopy(first, besides: sidebarFile), "already gone")

        // A row that names a file elsewhere, or one that is no copy, deletes nothing.
        let elsewhere = folder.appendingPathComponent(second.url.lastPathComponent)
        try Data("mine".utf8).write(to: elsewhere)
        var forged = second
        forged.url = sidebarCopy
        XCTAssertFalse(SidebarBackup.deleteCloudCopy(forged, besides: sidebarFile))
        forged.url = elsewhere
        XCTAssertTrue(SidebarBackup.deleteCloudCopy(forged, besides: sidebarFile), "by its name: the one in Backups goes")
        XCTAssertTrue(FileManager.default.fileExists(atPath: elsewhere.path), "never the file elsewhere")
        XCTAssertTrue(FileManager.default.fileExists(atPath: sidebarCopy.path))
        XCTAssertEqual(SidebarBackup.cloudCopies(besides: sidebarFile), [])
    }

    /// A test never removes the person's own copies (security QD-01).
    func testATestNeverRemovesThePersonsOwnCopies() {
        let own = ShellDataLocation.defaultRoot.appendingPathComponent("sidebar.json")
        XCTAssertTrue(SidebarBackup.isThePersonsFolderInATest(own))
        XCTAssertFalse(SidebarBackup.isThePersonsFolderInATest(sidebarFile))
        XCTAssertEqual(SidebarBackup.pruneCloudCopies(besides: own), [])
        let file = SidebarBackup.CloudCopyFile(url: SidebarBackup.folder(besides: own).appendingPathComponent("icloud-copy-20270115-080000Z.json"),
                                               savedAt: date, ordinal: 1)
        XCTAssertFalse(SidebarBackup.deleteCloudCopy(file, besides: own))
    }

    // MARK: - What it says

    func testItSaysACountAndNothingOfTheSidebar() {
        XCTAssertEqual(CloudSidebarCopy.savedText(1234), "Saved a copy of 1,234 items from iCloud.")
        XCTAssertEqual(CloudSidebarCopy.savedText(1), "Saved a copy of 1 item from iCloud.")
        XCTAssertEqual(CloudSidebarCopy.readingText(nil), "Reading iCloud…")
        XCTAssertEqual(CloudSidebarCopy.readingText(1200), "Reading iCloud… 1,200 items")
        XCTAssertEqual(CloudSidebarCopy.keptText(backupFolder: "ReArc › Backups in your Application Support folder"),
                       "Saving a copy changes nothing in iCloud. Copies stay on this Mac, in ReArc › Backups in your Application Support folder, and Darni keeps the last 3.")
        XCTAssertEqual(CloudSidebarCopy.Difference(same: 12, changed: 1, missing: 0, added: 2).description,
                       "12 the same, 1 changed, 0 missing, 2 added")
    }

    func testFingerprintsTellRecordsApartWithoutTheirContents() async throws {
        let here = await syncingMac()
        let before = zone()
        let exact = CloudSidebarCopy.fingerprints(of: before)
        let live = CloudSidebarCopy.liveFingerprints(of: before)
        XCTAssertEqual(exact.count, before.count)
        XCTAssertEqual(Set(live.keys), Set(before.filter(\.payload.isAlive).map(\.recordName)))
        for hash in Array(exact.values) + Array(live.values) {
            XCTAssertEqual(hash.count, 64)
            XCTAssertTrue(hash.allSatisfy(\.isHexDigit), "a hash, nothing of the record")
        }

        // A rename changes one record; a close marks one deleted; a new tab adds one.
        let home = here.store.spaces[0].id
        here.store.renameSpace(home, to: "House")
        here.store.closeTab(here.store.content(for: home).pinned[0].id)
        _ = here.store.addTab(kind: .pinned, title: "News", url: URL(string: "https://news.test")!, in: home)
        await cycle(here)
        let after = zone()
        XCTAssertEqual(CloudSidebarCopy.difference(from: live, to: CloudSidebarCopy.liveFingerprints(of: after)),
                       CloudSidebarCopy.Difference(same: live.count - 2, changed: 1, missing: 1, added: 1))
        let all = CloudSidebarCopy.difference(from: exact, to: CloudSidebarCopy.fingerprints(of: after))
        XCTAssertEqual(all.missing, 0, "a deleted record is still there, marked")
        XCTAssertEqual(all.added, 1)
        XCTAssertGreaterThanOrEqual(all.changed, 2)
    }

    // MARK: - Copy, then restore

    /// What the other Mac does to iCloud between the copy and the restore: a rename, a
    /// closed tab, a new tab, a deleted space and a new one.
    private func changeTheZone(from other: Mac) async {
        await cycle(other)
        let home = other.store.spaces[0].id
        other.store.renameSpace(home, to: "Changed")
        other.store.closeTab(other.store.content(for: home).pinned[0].id)
        _ = other.store.addTab(kind: .pinned, title: "Added later", url: URL(string: "https://later.test")!, in: home)
        if let work = other.store.spaces.first(where: { $0.name == "Work" }) { other.store.removeSpace(work.id) }
        _ = other.store.addSpace(name: "Made later")
        await cycle(other)
    }

    /// Sync on from a Mac with sync off: the look, then "Replace What's in iCloud with This
    /// Mac's Sidebar", then its cycle.
    private func replaceICloud(from mac: Mac) async throws {
        let detected = await mac.sync.detectCloudSidebar()
        mac.sync.apply(.replaceCloud, from: try XCTUnwrap(detected.found))
        await cycle(mac)
        XCTAssertEqual(mac.sync.state.pendingCount, 0)
    }

    private func assertTheZoneIsAsCopied(_ copy: CloudSidebarCopy, file: StaticString = #filePath, line: UInt = #line) {
        let difference = CloudSidebarCopy.difference(from: CloudSidebarCopy.liveFingerprints(of: copy.records),
                                                     to: CloudSidebarCopy.liveFingerprints(of: zone()))
        XCTAssertTrue(difference.isNone, "the zone against the copy, by record name and hash: \(difference)", file: file, line: line)
        XCTAssertGreaterThan(difference.same, 0, file: file, line: line)
    }

    /// A sidebar as a launch loads it from sidebar.json, so its rows have the ranks a file has.
    private func loaded(_ snapshot: SidebarSnapshot) -> SidebarStore {
        let store = SidebarStore()
        store.applySnapshot(snapshot)
        return store
    }

    /// The written restore path (docs/IOS-SYNC.md) on a Mac that syncs `store`: a copy and
    /// the sidebar file are kept, another Mac changes iCloud, then sync off, the backed-up
    /// sidebar.json put back, sync on, Replace. Returns the copy as read back from its file,
    /// the sidebar file's contents, and the other Mac after its next sync.
    private func restoreByTheWrittenPath(_ store: SidebarStore) async throws -> (copied: CloudSidebarCopy, sidebarFile: SidebarSnapshot, other: Mac) {
        let here = await syncingMac("A", store: store)
        let sidebarBackup = here.store.makeSnapshot()
        let saved = try SidebarBackup.writeCloudCopy(try await copy(here), besides: sidebarFile)

        let other = mac("B", on: false)
        let found = await other.sync.detectCloudSidebar()
        other.sync.apply(.useCloud, from: try XCTUnwrap(found.found))
        await changeTheZone(from: other)
        await cycle(here)
        let copied = try SidebarBackup.readCloudCopy(at: saved.url)
        let changed = CloudSidebarCopy.difference(from: CloudSidebarCopy.liveFingerprints(of: copied.records),
                                                  to: CloudSidebarCopy.liveFingerprints(of: zone()))
        XCTAssertFalse(changed.isNone, "the zone has moved on: \(changed)")
        XCTAssertTrue(here.store.spaces.contains { $0.name == "Changed" }, "and so has this Mac")

        // Sync off and quit; sidebar.json put back; the sync state kept, which says off.
        here.sync.setEnabled(false)
        let restored = mac("A", on: false, store: loaded(sidebarBackup), file: here.file)
        XCTAssertFalse(restored.sync.isEnabled)
        try await replaceICloud(from: restored)
        await cycle(other)
        return (copied, sidebarBackup, other)
    }

    /// iCloud then holds what the copy holds, record for record, and the other Mac shows the
    /// restored sidebar. The Mac here has been opened before, as the owner's has: its sidebar
    /// is one a launch loaded.
    func testTheSidebarFilePutBackThenReplaceGivesTheCopiedZone() async throws {
        let store = SidebarStore()
        let restore = try await restoreByTheWrittenPath(loaded(store.makeSnapshot()))
        assertTheZoneIsAsCopied(restore.copied)
        XCTAssertEqual(SidebarSyncProjection.extract(restore.other.store.makeSnapshot()), SidebarSyncProjection.extract(restore.sidebarFile),
                       "the other Mac has the restored sidebar: its edits are gone")
    }

    /// Known, and not this feature's: on a Mac still in its first run since install, the
    /// first space has no rank of its own until a launch loads the file. Sync uploads it as
    /// one rank (`SyncRanks.normalized`), and the next launch gives it another
    /// (`SidebarSnapshot`'s repair). So a restore on such a Mac puts everything back but that
    /// one rank: the comparison says "1 changed", with the spaces in the same order. When the
    /// two repairs agree this is "0 changed", and this test goes.
    func testOnAFirstRunMacTheRestoreDiffersInTheFirstSpacesRankOnly() async throws {
        let restore = try await restoreByTheWrittenPath(SidebarStore())
        let live = CloudSidebarCopy.liveFingerprints(of: restore.copied.records)
        let difference = CloudSidebarCopy.difference(from: live, to: CloudSidebarCopy.liveFingerprints(of: zone()))
        XCTAssertEqual(difference, CloudSidebarCopy.Difference(same: live.count - 1, changed: 1, missing: 0, added: 0))

        let before = Dictionary(uniqueKeysWithValues: restore.copied.records.map { ($0.recordName, $0.payload) })
        let differing = zone().filter { $0.payload.isAlive && $0.payload.values != before[$0.recordName]?.values }
        XCTAssertEqual(differing.map(\.payload.kind), [.space])
        let now = try XCTUnwrap(differing.first)
        let was = try XCTUnwrap(before[now.recordName])
        XCTAssertEqual(now.payload.values.filter { $0.value != was.values[$0.key] }.map(\.key), ["sortRank"], "its rank, and nothing else of it")
        func order(_ records: [SyncRecordPayload]) -> [String] {
            records.filter { $0.kind == .space && $0.isAlive }.sorted { ($0.values["sortRank"]?.stringValue ?? "") < ($1.values["sortRank"]?.stringValue ?? "") }
                .compactMap { $0.values["name"]?.stringValue }
        }
        XCTAssertEqual(order(zone().map(\.payload)), order(Array(before.values)), "the spaces are in the order they were")
        XCTAssertEqual(order(zone().map(\.payload)), ["Home", "Work"])
    }

    /// The copy alone is enough: a sidebar rebuilt from its records (what "Use the iCloud
    /// Sidebar" does with a look's), on a Mac that has never synced, then Replace.
    func testASidebarRebuiltFromTheCopyThenReplaceGivesTheCopiedZone() async throws {
        let first = await syncingMac("A")
        let saved = try SidebarBackup.writeCloudCopy(try await copy(first), besides: sidebarFile)
        await changeTheZone(from: first)

        let copied = try SidebarBackup.readCloudCopy(at: saved.url)
        let fresh = mac("C", on: false)
        let payloads = Dictionary(uniqueKeysWithValues: copied.records.map { ($0.recordName, $0.payload) })
        fresh.store.applySnapshot(SidebarSyncProjection.apply(payloads, onto: fresh.store.makeSnapshot(), now: date))
        XCTAssertEqual(Set(fresh.store.spaces.map(\.name)), ["Home", "Work"])
        try await replaceICloud(from: fresh)

        assertTheZoneIsAsCopied(copied)
        await cycle(first)
        XCTAssertEqual(Set(first.store.spaces.map(\.name)), ["Home", "Work"], "the first Mac is back to the copied sidebar")
    }
}
