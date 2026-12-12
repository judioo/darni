#if canImport(CloudKit)
import CloudKit
#endif
import Foundation
import Testing
@testable import SidebarModel

/// `SidebarDeviceTabsRecord` (`DeviceTabs`), security's iOS 5b PRE (C2): each rule of the
/// shared contract the Mac's and the phone's writers and readers build on.
@MainActor
struct DeviceTabsTests {
    private static let space = UUID(uuidString: "11111111-2222-4333-8444-555555555555")!
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)
    /// Sync ids as `SyncDeviceIdentity` makes them: random UUIDs, lowercased.
    private static let macID = "0a1b2c3d-4e5f-4a6b-8c7d-9e0f1a2b3c4d"
    private static let phoneID = "5f6e7d8c-9b0a-4f1e-8d2c-3b4a5f6e7d8c"

    private static func tab(_ address: String, _ title: String = "T", pinned: Bool = false) -> DeviceTabs.Tab {
        DeviceTabs.Tab(url: URL(string: address)!, title: title, pinned: pinned)
    }

    private static func tabs(device: String = Self.macID, kind: SyncDevice = .mac, space: UUID = space,
                             _ list: [DeviceTabs.Tab], at: Date = now) -> DeviceTabs {
        DeviceTabs(device: device, deviceKind: kind, space: space, tabs: list, updatedAt: at)
    }

    // MARK: - The record

    @Test func itIsANewKindOfItsOwnWithTheFourFields() {
        #expect(SyncRecordKind.deviceTabs.rawValue == "SidebarDeviceTabsRecord")
        #expect(SyncRecordKind.parse(recordName: Self.tabs([]).recordName)?.kind == .deviceTabs)
        #expect(Self.tabs([]).recordName.hasPrefix("devicetabs_"))
        #expect(!Self.tabs([]).recordName.hasPrefix("tabgroup"), "no other prefix matches it")
        #expect(Set(Self.tabs([]).values.keys) == ["version", "device", "deviceKind", "space", "updatedAt", "tabs"])
    }

    @Test func oneRecordPerDeviceAndSpace() {
        let other = UUID()
        #expect(DeviceTabs.recordName(device: "a", space: Self.space) == DeviceTabs.recordName(device: "a", space: Self.space), "stable")
        #expect(DeviceTabs.recordName(device: "a", space: Self.space) != DeviceTabs.recordName(device: "b", space: Self.space))
        #expect(DeviceTabs.recordName(device: "a", space: Self.space) != DeviceTabs.recordName(device: "a", space: other))
    }

    @Test func itReadsBackAsWritten() throws {
        let written = Self.tabs([Self.tab("https://a.example/one", "One", pinned: true), Self.tab("https://b.example/two?q=1", "Two")])
        let payload = SyncRecordPayload(kind: .deviceTabs, fields: written.values.mapValues { SyncField(value: $0, stamp: SyncStamp(millis: 1, device: Self.macID)) })
        let read = try #require(DeviceTabs(recordName: written.recordName, payload: try SyncRecordPayload.decode(payload.encoded())))
        #expect(read == written)
        #expect(read.tabs.map(\.url.absoluteString) == ["https://a.example/one", "https://b.example/two?q=1"])
        #expect(read.tabs.map(\.pinned) == [true, false])
        #expect(read.deviceKind == .mac)
    }

    @Test func aRecordNotNamedForItsOwnDeviceAndSpaceIsNotRead() {
        let written = Self.tabs([Self.tab("https://a.example/")])
        let payload = SyncRecordPayload(kind: .deviceTabs, fields: written.values.mapValues { SyncField(value: $0, stamp: SyncStamp(millis: 1, device: "x")) })
        #expect(DeviceTabs(recordName: written.recordName, payload: payload) != nil)
        #expect(DeviceTabs(recordName: DeviceTabs.recordName(device: "someone-else", space: Self.space), payload: payload) == nil,
                "a record can't speak for another device")
        var deleted = payload
        deleted.tombstone = SyncStamp(millis: 2, device: "x")
        #expect(DeviceTabs(recordName: written.recordName, payload: deleted) == nil, "a deleted record is nothing")
    }

    @Test func aNewerVersionIsIgnored() {
        let written = Self.tabs([Self.tab("https://a.example/")])
        var values = written.values
        values["version"] = .number(Double(DeviceTabs.version + 1))
        let payload = SyncRecordPayload(kind: .deviceTabs, fields: values.mapValues { SyncField(value: $0, stamp: SyncStamp(millis: 1, device: "x")) })
        #expect(DeviceTabs(recordName: written.recordName, payload: payload) == nil)
        values["version"] = .string("1")
        #expect(DeviceTabs(recordName: written.recordName,
                           payload: SyncRecordPayload(kind: .deviceTabs, fields: values.mapValues { SyncField(value: $0, stamp: SyncStamp(millis: 1, device: "x")) })) == nil,
                "a version that doesn't read is not 1")
    }

    @Test func anOlderBuildCannotReadAKindItDoesNotKnow() {
        // An older build's `SyncRecordKind` has no case for a newer kind: its payload doesn't
        // decode, so the transport drops the record (as for `tabgroupsplit_`).
        let future = #"{"fields":{},"kind":"SidebarSomethingNewerRecord"}"#
        #expect((try? SyncRecordPayload.decode(Data(future.utf8))) == nil)
    }

    // MARK: - Addresses

    @Test func addressesAreCleaned() {
        #expect(DeviceTabs.cleaned(URL(string: "https://user:secret@a.example/p?x=1#frag")!)?.absoluteString == "https://a.example/p?x=1")
        #expect(DeviceTabs.cleaned(URL(string: "https://a.example/p?utm_source=news&id=7")!)?.absoluteString == "https://a.example/p?id=7",
                "the trackers LinkCleaner removes, as Share does")
        #expect(DeviceTabs.cleaned(URL(string: "HTTP://A.example/")!) != nil)
        for refused in ["ftp://a.example/", "file:///Users/x/secret.txt", "about:blank", "javascript:alert(1)", "data:text/html,hi", "https:///nohost"] {
            #expect(DeviceTabs.cleaned(URL(string: refused)!) == nil, "\(refused)")
        }
        let long = "https://a.example/" + String(repeating: "x", count: DeviceTabs.maxAddressLength)
        #expect(DeviceTabs.cleaned(URL(string: long)!) == nil, "too long to be worth a record's room")
    }

    @Test func onlyWebPagesAreKeptAndTitlesAreCut() {
        let record = Self.tabs([Self.tab("https://a:b@a.example/#x", String(repeating: "t", count: 1000)),
                                Self.tab("file:///etc/passwd"), Self.tab("https://b.example/")])
        #expect(record.tabs.map(\.url.absoluteString) == ["https://a.example/", "https://b.example/"])
        #expect(record.tabs[0].title.count == DeviceTabs.maxTitleLength)
    }

    @Test func aRecordFromAnotherDeviceIsCleanedAgainWhenRead() {
        let written = Self.tabs([Self.tab("https://a.example/")])
        var values = written.values
        values["tabs"] = .array([.object(["url": .string("https://u:p@a.example/x#y"), "title": .string("T"), "pinned": .bool(false)]),
                                 .object(["url": .string("file:///etc/passwd"), "title": .string("T"), "pinned": .bool(false)])])
        let payload = SyncRecordPayload(kind: .deviceTabs, fields: values.mapValues { SyncField(value: $0, stamp: SyncStamp(millis: 1, device: "x")) })
        #expect(DeviceTabs(recordName: written.recordName, payload: payload)?.tabs.map(\.url.absoluteString) == ["https://a.example/x"])
    }

    // MARK: - Limits

    @Test func atMost500Tabs() {
        let many = (0 ..< 700).map { Self.tab("https://a.example/\($0)") }
        let record = Self.tabs(many)
        #expect(record.tabs.count == DeviceTabs.maxTabs)
        #expect(record.tabs.first?.url.absoluteString == "https://a.example/0", "the first ones, in the writer's order")
        #expect(record.tabs.last?.url.absoluteString == "https://a.example/499")
    }

    @Test func aRecordStaysSmallEnoughForCloudKit() throws {
        let fat = (0 ..< 500).map { Self.tab("https://a.example/" + String(repeating: "p", count: 1900) + "\($0)", String(repeating: "t", count: 300)) }
        let record = Self.tabs(fat)
        #expect(record.tabs.count < 500, "cut to fit")
        let payload = SyncRecordPayload(kind: .deviceTabs, fields: record.values.mapValues { SyncField(value: $0, stamp: SyncStamp(millis: 1, device: Self.macID)) })
        #expect(try payload.encoded().count < 1 << 20, "under CloudKit's 1 MB, which the transport also checks")
    }

    // MARK: - Lifetime

    @Test func staleAfter30Days() {
        let record = Self.tabs([Self.tab("https://a.example/")])
        #expect(!record.isStale(now: Self.now.addingTimeInterval(29 * 24 * 3600)))
        #expect(record.isStale(now: Self.now.addingTimeInterval(31 * 24 * 3600)))
    }

    // MARK: - Encrypted on the wire

    #if canImport(CloudKit)
    @Test func noAddressOrTitleIsInAPlainField() throws {
        let record = Self.tabs([Self.tab("https://secret-host.example/private-path", "Secret Title")])
        let payload = SyncRecordPayload(kind: .deviceTabs, fields: record.values.mapValues { SyncField(value: $0, stamp: SyncStamp(millis: 1, device: Self.macID)) })
        let ck = CKRecord(recordType: SyncRecordKind.deviceTabs.rawValue,
                          recordID: CKRecord.ID(recordName: record.recordName,
                                                zoneID: CKRecordZone.ID(zoneName: CloudKitSyncTransport.zoneName, ownerName: CKCurrentUserDefaultName)))
        CloudKitSyncTransport.fill(ck, with: payload)
        // `allKeys()` lists the encrypted keys too: the plain ones are the rest.
        let plainKeys = Set(ck.allKeys()).subtracting(ck.encryptedValues.allKeys())
        #expect(plainKeys == ["isDeleted", "schemaVersion", "clientTimestamp"], "the plain fields are the three counters")
        for key in plainKeys {
            let plain = "\(ck[key] as Any)"
            #expect(!plain.contains("secret-host") && !plain.contains("Secret Title"), "\(key)")
        }
        #expect(ck.encryptedValues.allKeys() == ["payload"])
        let wire = try #require(CloudKitSyncTransport.wire(from: ck))
        #expect(DeviceTabs(recordName: wire.recordName, payload: wire.payload) == record, "and it reads back through the transport")
    }
    #endif

    // MARK: - Through sync: each device writes only its own

    private final class Device {
        let store = SidebarStore()
        let coordinator: SidebarSyncCoordinator

        @MainActor init(_ server: InMemorySyncServer, id: String, now: @escaping () -> Date) {
            coordinator = SidebarSyncCoordinator(transport: server.transport(account: "acct"), stateStore: InMemorySyncStateStore(),
                                                 deviceID: id, now: now)
            coordinator.host = store
            coordinator.setEnabled(true)
        }
    }

    @Test func eachDeviceWritesItsOwnAndReadsTheOthers() async throws {
        let server = InMemorySyncServer()
        var clock = Self.now
        let mac = Device(server, id: Self.macID) { clock }
        let phone = Device(server, id: Self.phoneID) { clock }
        _ = await mac.coordinator.sync()
        _ = await phone.coordinator.sync()

        let macTabs = Self.tabs(device: Self.macID, [Self.tab("https://a.example/", "A")], at: clock)
        mac.coordinator.publishDeviceTabs([macTabs])
        #expect(await mac.coordinator.sync().error == nil)
        #expect(await phone.coordinator.sync().error == nil)
        #expect(phone.coordinator.otherDevicesTabs() == [macTabs], "the phone reads the Mac's")
        #expect(mac.coordinator.otherDevicesTabs().isEmpty, "a device never lists its own")

        // Never part of the sidebar: the phone's sidebar has no such row, and its next capture
        // doesn't delete the Mac's record for being absent from it.
        #expect(phone.store.makeSnapshot().tabsByID.values.allSatisfy { $0.url.host != "a.example" })
        _ = phone.store.addSpace(name: "Phone edit")
        #expect(await phone.coordinator.sync().error == nil)
        #expect(server.records(account: "acct")[macTabs.recordName]?.payload.isAlive == true)

        // A device can't publish for another.
        phone.coordinator.publishDeviceTabs([Self.tabs(device: Self.macID, [Self.tab("https://evil.example/")], at: clock)])
        #expect(await phone.coordinator.sync().error == nil)
        #expect(DeviceTabs(recordName: macTabs.recordName, payload: server.records(account: "acct")[macTabs.recordName]!.payload) == macTabs)

        // Replaced on change; a space gone is deleted; switched off deletes all of its own, and
        // only its own.
        let otherSpace = UUID()
        clock = clock.addingTimeInterval(60)
        let changed = Self.tabs(device: Self.macID, [Self.tab("https://b.example/", "B")], at: clock)
        let second = Self.tabs(device: Self.macID, space: otherSpace, [Self.tab("https://c.example/")], at: clock)
        mac.coordinator.publishDeviceTabs([changed, second])
        #expect(await mac.coordinator.sync().error == nil)
        #expect(await phone.coordinator.sync().error == nil)
        #expect(Set(phone.coordinator.otherDevicesTabs().map(\.recordName)) == [changed.recordName, second.recordName])
        #expect(phone.coordinator.otherDevicesTabs().first { $0.space == Self.space }?.tabs.map(\.title) == ["B"])

        mac.coordinator.publishDeviceTabs([second])
        #expect(await mac.coordinator.sync().error == nil)
        #expect(await phone.coordinator.sync().error == nil)
        #expect(phone.coordinator.otherDevicesTabs().map(\.recordName) == [second.recordName], "a space it no longer has goes")

        let phoneTabs = Self.tabs(device: Self.phoneID, kind: .phone, [Self.tab("https://p.example/")], at: clock)
        phone.coordinator.publishDeviceTabs([phoneTabs])
        #expect(await phone.coordinator.sync().error == nil)
        mac.coordinator.publishDeviceTabs([])
        #expect(await mac.coordinator.sync().error == nil)
        #expect(await phone.coordinator.sync().error == nil)
        #expect(phone.coordinator.otherDevicesTabs().isEmpty, "the Mac switched off: its records are gone")
        #expect(mac.coordinator.otherDevicesTabs() == [phoneTabs], "and the phone's is untouched")
    }

    @Test func aStaleRecordIsIgnoredAndCleanedUpByItsOwnDevice() async throws {
        let server = InMemorySyncServer()
        var clock = Self.now
        let mac = Device(server, id: Self.macID) { clock }
        let phone = Device(server, id: Self.phoneID) { clock }
        _ = await mac.coordinator.sync()
        let old = Self.tabs(device: Self.macID, [Self.tab("https://a.example/")], at: clock)
        mac.coordinator.publishDeviceTabs([old])
        _ = await mac.coordinator.sync()
        clock = clock.addingTimeInterval(31 * 24 * 3600)
        _ = await phone.coordinator.sync()
        #expect(phone.coordinator.otherDevicesTabs().isEmpty, "older than 30 days: ignored")
        // Its own device, still using the space, publishes it fresh; one that no longer has it deletes it.
        mac.coordinator.publishDeviceTabs([])
        _ = await mac.coordinator.sync()
        #expect(server.records(account: "acct")[old.recordName]?.payload.isAlive == false)
    }

    @Test func theSameTabsAreNotUploadedAgainUntilADayLater() async {
        let server = InMemorySyncServer()
        var clock = Self.now
        let mac = Device(server, id: Self.macID) { clock }
        _ = await mac.coordinator.sync()
        mac.coordinator.publishDeviceTabs([Self.tabs(device: Self.macID, [Self.tab("https://a.example/")], at: clock)])
        _ = await mac.coordinator.sync()
        #expect(mac.coordinator.state.pendingCount == 0)
        clock = clock.addingTimeInterval(3600)
        mac.coordinator.publishDeviceTabs([Self.tabs(device: Self.macID, [Self.tab("https://a.example/")], at: clock)])
        #expect(mac.coordinator.state.pendingCount == 0, "an hour later, the same tabs: nothing to send")
        clock = clock.addingTimeInterval(SidebarSyncCoordinator.deviceTabsRefresh)
        mac.coordinator.publishDeviceTabs([Self.tabs(device: Self.macID, [Self.tab("https://a.example/")], at: clock)])
        #expect(mac.coordinator.state.pendingCount == 1, "a day on, sent again so it never looks stale")
    }

    @Test func publishingDoesNothingWhileSyncIsOff() {
        let coordinator = SidebarSyncCoordinator(transport: InMemorySyncServer().transport(account: "a"), stateStore: InMemorySyncStateStore(), deviceID: Self.macID)
        coordinator.publishDeviceTabs([Self.tabs([Self.tab("https://a.example/")])])
        #expect(coordinator.state.records.isEmpty)
    }

    @Test func theSidebarProjectionNeverShowsThem() {
        let record = Self.tabs([Self.tab("https://a.example/", "A")])
        let payload = SyncRecordPayload(kind: .deviceTabs, fields: record.values.mapValues { SyncField(value: $0, stamp: SyncStamp(millis: 1, device: Self.macID)) })
        #expect(!SidebarSyncProjection.canMaterialize(record.recordName, payload))
        let store = SidebarStore()
        let before = store.makeSnapshot()
        let after = SidebarSyncProjection.apply([record.recordName: payload], onto: before)
        #expect(after.tabsByID.values.allSatisfy { $0.url.host != "a.example" })
    }

    // MARK: - Security's three points on the contract

    /// 1. The device is the random sync id, never a name, a host name or a hardware id.
    @Test func theDeviceIsTheRandomSyncIDAndNeverAName() {
        let persisted = SyncDeviceIdentity.deviceID(storage: UserDefaults(suiteName: "DeviceTabsTests-\(UUID().uuidString)")!)
        #expect(DeviceTabs.isSyncDeviceID(persisted.uuidString.lowercased()), "what SyncDeviceIdentity makes, as the coordinator holds it")
        for name in ["Jane's MacBook Air", "janes-mbp.local", "MacBookAir10,1", "C02XL0GZJGH5", "", Self.macID.uppercased()] {
            #expect(!DeviceTabs.isSyncDeviceID(name), "\(name)")
        }
        // A record naming a device by name is not read.
        let named = DeviceTabs(device: "Jane's MacBook Air", deviceKind: .mac, space: Self.space, tabs: [Self.tab("https://a.example/")], updatedAt: Self.now)
        let payload = SyncRecordPayload(kind: .deviceTabs, fields: named.values.mapValues { SyncField(value: $0, stamp: SyncStamp(millis: 1, device: "x")) })
        #expect(DeviceTabs(recordName: named.recordName, payload: payload) == nil)
        // A coordinator whose device isn't a sync id publishes nothing.
        let coordinator = SidebarSyncCoordinator(transport: InMemorySyncServer().transport(account: "a"), stateStore: InMemorySyncStateStore(), deviceID: "Jane's MacBook Air")
        coordinator.setEnabled(true)
        coordinator.publishDeviceTabs([named])
        #expect(coordinator.state.records.isEmpty)
        // Readers label by kind alone: nothing in the record names the device but its id.
        #expect(Set(Self.tabs([]).values.keys).isDisjoint(with: ["name", "deviceName", "host", "hostname", "model", "serial"]))
    }

    /// 2. A reader never writes another device's records, but for the person's "Remove" of a
    /// device whose every record is stale.
    @Test func onlyTheRemoveOfAStaleDeviceWritesAnotherDevicesRecords() async throws {
        let server = InMemorySyncServer()
        var clock = Self.now
        let mac = Device(server, id: Self.macID) { clock }
        let phone = Device(server, id: Self.phoneID) { clock }
        _ = await mac.coordinator.sync()
        let first = Self.tabs(device: Self.macID, [Self.tab("https://a.example/")], at: clock)
        let second = Self.tabs(device: Self.macID, space: UUID(), [Self.tab("https://b.example/")], at: clock)
        mac.coordinator.publishDeviceTabs([first, second])
        _ = await mac.coordinator.sync()
        _ = await phone.coordinator.sync()
        let before = server.records(account: "acct")

        // Everything else the phone does leaves the Mac's records as they are.
        phone.coordinator.publishDeviceTabs([])
        phone.coordinator.publishDeviceTabs([Self.tabs(device: Self.phoneID, kind: .phone, [Self.tab("https://p.example/")], at: clock)])
        _ = phone.store.addSpace(name: "Edit")
        _ = await phone.coordinator.sync()
        for name in [first.recordName, second.recordName] {
            #expect(server.records(account: "acct")[name]?.payload == before[name]?.payload, "untouched: \(name)")
        }

        // Remove is refused while a record is fresh, for this device itself, and for a device with none.
        #expect(!phone.coordinator.removeStaleDevice(Self.macID))
        #expect(!phone.coordinator.removeStaleDevice(Self.phoneID))
        #expect(!phone.coordinator.removeStaleDevice("9a8b7c6d-5e4f-4a3b-8c2d-1e0f9a8b7c6d"))
        // One record still fresh: still refused.
        clock = clock.addingTimeInterval(20 * 24 * 3600)
        mac.coordinator.publishDeviceTabs([first, Self.tabs(device: Self.macID, space: second.space, [Self.tab("https://c.example/")], at: clock)])
        _ = await mac.coordinator.sync()
        _ = await phone.coordinator.sync()
        clock = clock.addingTimeInterval(15 * 24 * 3600)
        #expect(!phone.coordinator.removeStaleDevice(Self.macID), "one of its records is 15 days old")
        #expect(phone.coordinator.staleDevices().isEmpty, "not listed while one record is fresh")

        // Every record stale: removed, and only that device's.
        clock = clock.addingTimeInterval(20 * 24 * 3600)
        let listed = phone.coordinator.staleDevices()
        #expect(listed.map(\.device) == [Self.macID], "listed once every record is stale, never the phone itself")
        #expect(listed.first?.kind == .mac)
        #expect(!mac.coordinator.staleDevices().contains { $0.device == Self.macID }, "the Mac never lists itself")
        #expect(phone.coordinator.removeStaleDevice(Self.macID))
        #expect(phone.coordinator.staleDevices().isEmpty, "gone once removed")
        _ = await phone.coordinator.sync()
        #expect(server.records(account: "acct")[first.recordName]?.payload.isAlive == false)
        #expect(server.records(account: "acct")[second.recordName]?.payload.isAlive == false)
        let phoneRecord = DeviceTabs.recordName(device: Self.phoneID, space: Self.space)
        #expect(server.records(account: "acct")[phoneRecord]?.payload.isAlive == true, "the phone's own is untouched")
    }

    /// 3. Control characters are taken out of titles, on write and on read.
    @Test func controlCharactersAreTakenOutOfTitles() {
        #expect(DeviceTabs.cleanedTitle("Bank\u{0007}\u{001B}[31m Login\n\tPage\r") == "Bank [31m Login Page")
        #expect(DeviceTabs.cleanedTitle("\u{0000}\u{0085}Inbox") == "Inbox")
        #expect(DeviceTabs.cleanedTitle("Café 東京 🙂") == "Café 東京 🙂", "nothing else changes")
        let written = Self.tabs([Self.tab("https://a.example/", "One\u{0008}Two")])
        #expect(written.tabs.first?.title == "One Two", "on write")
        var values = written.values
        values["tabs"] = .array([.object(["url": .string("https://a.example/"), "title": .string("Evil\u{001B}]0;x\u{0007}Title"), "pinned": .bool(false)])])
        let payload = SyncRecordPayload(kind: .deviceTabs, fields: values.mapValues { SyncField(value: $0, stamp: SyncStamp(millis: 1, device: "x")) })
        let read = DeviceTabs(recordName: written.recordName, payload: payload)
        #expect(read?.tabs.first?.title == "Evil ]0;x Title", "on read, from another device")
        #expect(read?.tabs.first?.title.unicodeScalars.contains { $0.properties.generalCategory == .control } == false)
    }

    // MARK: - Deleted records keep no address or title

    /// The text of a store's whole state, as sync-state.json would hold it.
    private static func stateText(_ coordinator: SidebarSyncCoordinator) throws -> String {
        String(decoding: try JSONEncoder().encode(coordinator.state), as: UTF8.self)
    }

    @Test func aDeletedRecordCarriesNoAddressOrTitleForTheWriterOrTheReader() async throws {
        let server = InMemorySyncServer()
        let clock = Self.now
        let macState = InMemorySyncStateStore()
        let mac = SidebarSyncCoordinator(transport: server.transport(account: "acct"), stateStore: macState, deviceID: Self.macID, now: { clock })
        let macStore = SidebarStore()
        mac.host = macStore
        mac.setEnabled(true)
        let phone = Device(server, id: Self.phoneID) { clock }
        _ = await mac.sync()
        let record = Self.tabs(device: Self.macID, [Self.tab("https://secret-host.example/a", "Secret Title")], at: clock)
        mac.publishDeviceTabs([record])
        _ = await mac.sync()
        _ = await phone.coordinator.sync()
        #expect(try Self.stateText(phone.coordinator).contains("secret-host"), "the reader holds it while it is alive")

        // The writer deletes it: blanked before the tombstone, in its state and in iCloud.
        mac.publishDeviceTabs([])
        let writerText = try Self.stateText(mac)
        #expect(!writerText.contains("secret-host") && !writerText.contains("Secret Title"))
        _ = await mac.sync()
        let wire = try #require(server.records(account: "acct")[record.recordName])
        #expect(!wire.payload.isAlive)
        let cloudText = String(decoding: try wire.payload.encoded(), as: UTF8.self)
        #expect(!cloudText.contains("secret-host") && !cloudText.contains("Secret Title"), "iCloud's copy too")
        #expect(!String(decoding: try SyncCoding.encoder.encode(macState.state), as: UTF8.self).contains("secret-host"), "the saved state")

        // The reader drops the tabs the moment it reads the tombstone, without writing anything.
        let modifies = server.modifyCount
        _ = await phone.coordinator.sync()
        let readerText = try Self.stateText(phone.coordinator)
        #expect(!readerText.contains("secret-host") && !readerText.contains("Secret Title"))
        #expect(phone.coordinator.state.records[record.recordName]?.pending == false, "a reader never writes the Mac's record")
        #expect(server.modifyCount == modifies)
    }

    @Test func aReaderDropsTheTabsOfATombstoneThatStillCarriesThem() async throws {
        // A tombstone written by a writer that didn't blank (say an older build): the reader
        // still keeps no address or title from it.
        let server = InMemorySyncServer()
        let phone = Device(server, id: Self.phoneID) { Self.now }
        _ = await phone.coordinator.sync()
        let record = Self.tabs(device: Self.macID, [Self.tab("https://secret-host.example/a", "Secret Title")], at: Self.now)
        var payload = SyncRecordPayload(kind: .deviceTabs, fields: record.values.mapValues { SyncField(value: $0, stamp: SyncStamp(millis: 1, device: Self.macID)) })
        payload.tombstone = SyncStamp(millis: 2, device: Self.macID)
        server.overwrite(account: "acct", record: SyncWireRecord(recordName: record.recordName, payload: payload))
        let modifies = server.modifyCount
        _ = await phone.coordinator.sync()
        #expect(!(try Self.stateText(phone.coordinator).contains("secret-host")))
        #expect(phone.coordinator.state.records[record.recordName]?.pending == false)
        #expect(server.modifyCount == modifies, "nothing sent")
    }

    // MARK: - At most 500 tabs per device

    @Test func atMost500TabsPerDeviceAcrossItsSpaces() async throws {
        let spaces = (0 ..< 4).map { _ in UUID() }
        // Each space: 50 pinned then 100 Today = 600 tabs in all, 100 over.
        let records = spaces.enumerated().map { index, space in
            Self.tabs(device: Self.macID, space: space,
                      (0 ..< 50).map { Self.tab("https://s\(index).example/pinned\($0)", pinned: true) }
                      + (0 ..< 100).map { Self.tab("https://s\(index).example/today\($0)") })
        }
        let capped = DeviceTabs.cappedPerDevice(records)
        #expect(capped.reduce(0) { $0 + $1.tabs.count } == 500)
        // Keep order: every space's Today (400 tabs), then the pinned of space 1, 2, 3, 4. The first
        // 500 are kept: all Today, space 1's and space 2's pinned; spaces 3 and 4 lose their pinned.
        #expect(capped.map { $0.tabs.filter { !$0.pinned }.count } == [100, 100, 100, 100], "every Today tab is kept")
        #expect(capped.map { $0.tabs.filter(\.pinned).count } == [50, 50, 0, 0], "the last spaces' pinned tabs went first")
        #expect(capped[0].tabs.first?.url.absoluteString == "https://s0.example/pinned0", "each record keeps its own order")

        // Cut partway through a space's list: from the end of it.
        let partway = DeviceTabs.cappedPerDevice(spaces.enumerated().map { index, space in
            Self.tabs(device: Self.macID, space: space,
                      (0 ..< 30).map { Self.tab("https://s\(index).example/pinned\($0)", pinned: true) }
                      + (0 ..< 100).map { Self.tab("https://s\(index).example/today\($0)") })
        })
        // 400 Today + 120 pinned = 520: the last 20 of space 4's 30 pinned go.
        #expect(partway.map { $0.tabs.filter(\.pinned).count } == [30, 30, 30, 10])
        #expect(partway[3].tabs.filter(\.pinned).map(\.url.absoluteString) == (0 ..< 10).map { "https://s3.example/pinned\($0)" },
                "the first of its list stay")

        // More Today than 500: Today of the earlier spaces is kept, no pinned at all.
        let tooMany = DeviceTabs.cappedPerDevice(spaces.enumerated().map { index, space in
            Self.tabs(device: Self.macID, space: space,
                      [Self.tab("https://s\(index).example/pin", pinned: true)] + (0 ..< 200).map { Self.tab("https://s\(index).example/t\($0)") })
        })
        #expect(tooMany.map(\.tabs.count) == [200, 200, 100, 0])
        #expect(tooMany.allSatisfy { $0.tabs.allSatisfy { !$0.pinned } })
        #expect(tooMany[2].tabs.last?.url.absoluteString == "https://s2.example/t99")

        // Through publish: no record over, the device's total at 500, an emptied space not sent.
        let server = InMemorySyncServer()
        let mac = Device(server, id: Self.macID) { Self.now }
        _ = await mac.coordinator.sync()
        mac.coordinator.publishDeviceTabs(spaces.enumerated().map { index, space in
            Self.tabs(device: Self.macID, space: space, (0 ..< 200).map { Self.tab("https://s\(index).example/p\($0)", pinned: true) }, at: Self.now)
        })
        _ = await mac.coordinator.sync()
        let sent = server.records(account: "acct").compactMap { DeviceTabs(recordName: $0.key, payload: $0.value.payload) }
        #expect(sent.reduce(0) { $0 + $1.tabs.count } == 500)
        #expect(sent.allSatisfy { $0.tabs.count <= DeviceTabs.maxTabs })
        #expect(sent.count == 3, "the space left with no tab has no record")
        #expect(sent.map(\.tabs.count).sorted() == [100, 200, 200], "spaces 1 and 2 whole, space 3 cut, space 4 none")
    }

    // MARK: - Sync off: the final push of this device's deletions

    /// The fake server's transport, slowed down on every save.
    private final class SlowTransport: SidebarSyncTransport, SidebarCloudReading, @unchecked Sendable {
        let inner: InMemorySyncTransport
        let delay: TimeInterval
        private let lock = NSLock()
        private var active = 0
        private(set) var maxActive = 0
        private(set) var saves = 0
        private(set) var savedNames: [String] = []
        var activeNow: Int { lock.lock(); defer { lock.unlock() }; return active }
        init(_ inner: InMemorySyncTransport, delay: TimeInterval) { self.inner = inner; self.delay = delay }
        func accountStatus() async -> SyncAccountStatus { await inner.accountStatus() }
        func prepareZone() async throws { try await inner.prepareZone() }
        func fetchChanges(since token: Data?) async throws -> SyncFetchResult { try await inner.fetchChanges(since: token) }
        func modify(saving records: [SyncWireRecord], deleting names: [String]) async throws -> SyncModifyResult {
            lock.lock(); active += 1; saves += 1; maxActive = max(maxActive, active); savedNames += records.map(\.recordName); lock.unlock()
            defer { lock.lock(); active -= 1; lock.unlock() }
            try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            return try await inner.modify(saving: records, deleting: names)
        }
        func readAllRecords(progress: @escaping @Sendable (Int) -> Void) async throws -> [SyncWireRecord]? { try await inner.readAllRecords(progress: progress) }
        func deleteZone() async throws { try await inner.deleteZone() }
    }

    @Test func syncOffPushesThisDevicesDeletionsFirst() async throws {
        let server = InMemorySyncServer()
        let mac = Device(server, id: Self.macID) { Self.now }
        _ = await mac.coordinator.sync()
        let record = Self.tabs(device: Self.macID, [Self.tab("https://a.example/")], at: Self.now)
        mac.coordinator.publishDeviceTabs([record])
        _ = await mac.coordinator.sync()
        #expect(await mac.coordinator.finalPushThenOff())
        #expect(!mac.coordinator.isEnabled, "off")
        #expect(server.records(account: "acct")[record.recordName]?.payload.isAlive == false, "deleted in iCloud")
        #expect(await mac.coordinator.finalPushThenOff(), "already off: nothing to do")
    }

    @Test func syncOffStillTurnsOffWhenItCannotReachICloud() async throws {
        // Offline.
        let server = InMemorySyncServer()
        let mac = Device(server, id: Self.macID) { Self.now }
        _ = await mac.coordinator.sync()
        let record = Self.tabs(device: Self.macID, [Self.tab("https://a.example/")], at: Self.now)
        mac.coordinator.publishDeviceTabs([record])
        _ = await mac.coordinator.sync()
        server.fault = .networkUnavailable
        #expect(await mac.coordinator.finalPushThenOff() == false, "reported")
        #expect(!mac.coordinator.isEnabled, "off anyway")
        #expect(server.records(account: "acct")[record.recordName]?.payload.isAlive == true, "still in iCloud")
        #expect(mac.coordinator.state.records[record.recordName]?.pending == true, "the deletion waits for the next time sync is on")
        #expect(mac.coordinator.state.records[record.recordName]?.payload.values["tabs"] == .array([]), "and holds no address here")

        // Signed out.
        let signedOut = SidebarSyncCoordinator(transport: InMemorySyncServer().transport(account: nil), stateStore: InMemorySyncStateStore(), deviceID: Self.macID)
        signedOut.host = Self.host()
        signedOut.setEnabled(true)
        signedOut.publishDeviceTabs([record])
        #expect(await signedOut.finalPushThenOff() == false)
        #expect(!signedOut.isEnabled)
        #expect(SyncCloudText.openTabsStay(for: .phone) == "This device's open tabs stay in iCloud until it's back online, or for up to 30 days.",
                "security's words, fixed")
        #expect(SyncCloudText.openTabsStay(for: .mac) == "This Mac's open tabs stay in iCloud until it's back online, or for up to 30 days.")
    }

    @Test func syncOffWaitsForItsLastCycleOnlySoLong() async throws {
        let server = InMemorySyncServer()
        let slow = SlowTransport(server.transport(account: "acct"), delay: 5)
        let mac = SidebarSyncCoordinator(transport: slow, stateStore: InMemorySyncStateStore(), deviceID: Self.macID, now: { Self.now })
        mac.host = Self.host()
        mac.setEnabled(true)
        mac.publishDeviceTabs([Self.tabs(device: Self.macID, [Self.tab("https://a.example/")], at: Self.now)])
        let started = Date()
        #expect(await mac.finalPushThenOff(timeout: 0.5) == false, "too slow: reported as not reached")
        let took = Date().timeIntervalSince(started)
        #expect(took < 3, "bounded: \(took) s")
        #expect(!mac.isEnabled)
        #expect(SidebarSyncCoordinator.finalPushTimeout == 10)
    }

    // MARK: - Sync off through the scheduler, and after a crash

    /// A scheduler whose own timers never fire in a test: cycles run only when the test asks.
    /// The sidebars the coordinators sync, kept alive here: a coordinator holds its host weakly.
    private static var hosts: [SidebarStore] = []

    private static func host() -> SidebarStore {
        let store = SidebarStore()
        hosts.append(store)
        return store
    }

    private func quietScheduler(_ transport: SidebarSyncTransport, store: InMemorySyncStateStore) -> SidebarSyncScheduler {
        let coordinator = SidebarSyncCoordinator(transport: transport, stateStore: store, deviceID: Self.macID, now: { Self.now })
        coordinator.host = Self.host()
        coordinator.setEnabled(true)
        let scheduler = SidebarSyncScheduler(coordinator: coordinator)
        scheduler.sleeper = { _ in try? await Task.sleep(nanoseconds: 600_000_000_000) }
        scheduler.start()
        return scheduler
    }

    @Test func syncOffThroughTheSchedulerWaitsForACycleInFlightAndNeverRunsBesideIt() async throws {
        let server = InMemorySyncServer()
        let slow = SlowTransport(server.transport(account: "acct"), delay: 0.6)
        let scheduler = quietScheduler(slow, store: InMemorySyncStateStore())
        let record = Self.tabs(device: Self.macID, [Self.tab("https://a.example/")], at: Self.now)
        scheduler.coordinator.publishDeviceTabs([record])
        let inFlight = Task { await scheduler.runCycle() }
        while slow.activeNow == 0 { try await Task.sleep(nanoseconds: 10_000_000) }
        let reached = await scheduler.finalPushThenOff(timeout: 10)
        await inFlight.value
        #expect(reached)
        #expect(slow.maxActive == 1, "its last cycle never ran beside the one in flight")
        #expect(!scheduler.coordinator.isEnabled)
        #expect(server.records(account: "acct")[record.recordName]?.payload.isAlive == false)
    }

    @Test func syncOffThroughTheSchedulerIsBoundedWhileACycleIsStuck() async throws {
        let server = InMemorySyncServer()
        let slow = SlowTransport(server.transport(account: "acct"), delay: 4)
        let scheduler = quietScheduler(slow, store: InMemorySyncStateStore())
        let record = Self.tabs(device: Self.macID, [Self.tab("https://a.example/")], at: Self.now)
        scheduler.coordinator.publishDeviceTabs([record])
        let inFlight = Task { await scheduler.runCycle() }
        while slow.activeNow == 0 { try await Task.sleep(nanoseconds: 10_000_000) }
        let started = Date()
        #expect(await scheduler.finalPushThenOff(timeout: 0.5) == false)
        #expect(Date().timeIntervalSince(started) < 2, "bounded, the wait included")
        #expect(slow.maxActive == 1, "no last cycle beside the stuck one")
        #expect(!scheduler.coordinator.isEnabled, "off anyway")
        let own = scheduler.coordinator.state.records[record.recordName]
        #expect(own?.payload.isAlive == false && own?.pending == true, "the deletion is queued")
        inFlight.cancel()
    }

    @Test func turningOffIsRecordedBeforeTheWait() async throws {
        let server = InMemorySyncServer()
        let slow = SlowTransport(server.transport(account: "acct"), delay: 0.8)
        let store = InMemorySyncStateStore()
        let coordinator = SidebarSyncCoordinator(transport: slow, stateStore: store, deviceID: Self.macID, now: { Self.now })
        coordinator.host = Self.host()
        coordinator.setEnabled(true)
        coordinator.publishDeviceTabs([Self.tabs(device: Self.macID, [Self.tab("https://a.example/")], at: Self.now)])
        let off = Task { await coordinator.finalPushThenOff(timeout: 5) }
        while slow.activeNow == 0 { try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(store.state.turningOff == true, "saved before the wait")
        _ = await off.value
        #expect(store.state.turningOff == nil, "cleared once off")
        #expect(!store.state.enabled)
    }

    @Test func aLaunchThatFindsTurningOffFinishesItBeforeAnyCycle() async throws {
        let server = InMemorySyncServer()
        let store = InMemorySyncStateStore()
        let first = SidebarSyncCoordinator(transport: server.transport(account: "acct"), stateStore: store, deviceID: Self.macID, now: { Self.now })
        first.host = Self.host()
        first.setEnabled(true)
        let record = Self.tabs(device: Self.macID, [Self.tab("https://secret-host.example/")], at: Self.now)
        first.publishDeviceTabs([record])
        _ = await first.sync()
        #expect(server.records(account: "acct")[record.recordName]?.payload.isAlive == true)
        // The app ended in the wait: the flag is saved, sync still on.
        var saved = store.state
        saved.turningOff = true
        store.save(saved)

        let modifies = server.modifyCount
        let relaunched = SidebarSyncCoordinator(transport: server.transport(account: "acct"), stateStore: store, deviceID: Self.macID, now: { Self.now })
        relaunched.host = Self.host()
        #expect(!relaunched.isEnabled, "off, before anything runs")
        #expect(store.state.turningOff == nil)
        let own = try #require(relaunched.state.records[record.recordName])
        #expect(!own.payload.isAlive && own.pending, "its open tabs deleted, the deletion kept queued")
        #expect(own.payload.values["tabs"] == .array([]), "with no address left")
        #expect(await relaunched.sync().skipped, "no cycle")
        #expect(server.modifyCount == modifies)
        // An old state file has no flag, and decodes as before.
        let old = try SyncCoding.decoder.decode(SidebarSyncState.self, from: Data(#"{"version":1,"enabled":true,"decision":"user","joined":false,"zoneReady":false,"records":{}}"#.utf8))
        #expect(old.turningOff == nil)
    }

    // MARK: - The final push is push-only

    @Test func theFinalPushSendsOnlyThisDevicesDeletionsAndFetchesNothing() async throws {
        let server = InMemorySyncServer()
        let recording = SlowTransport(server.transport(account: "acct"), delay: 0)
        let host = Self.host()
        let mac = SidebarSyncCoordinator(transport: recording, stateStore: InMemorySyncStateStore(), deviceID: Self.macID, now: { Self.now })
        mac.host = host
        mac.setEnabled(true)
        _ = await mac.sync()
        let record = Self.tabs(device: Self.macID, [Self.tab("https://a.example/")], at: Self.now)
        mac.publishDeviceTabs([record])
        _ = await mac.sync()

        // Another kind waits in the queue: a new space, captured but not yet sent.
        let space = host.addSpace(name: "Not sent by the final push")
        mac.captureLocalChanges()
        let spaceName = SyncRecordKind.space.recordName(for: space.id)
        #expect(mac.state.records[spaceName]?.pending == true)
        // And another device changed something in iCloud.
        let other = Self.tabs(device: Self.phoneID, kind: .phone, [Self.tab("https://phone.example/")], at: Self.now)
        server.overwrite(account: "acct", record: SyncWireRecord(
            recordName: other.recordName,
            payload: SyncRecordPayload(kind: .deviceTabs, fields: other.values.mapValues { SyncField(value: $0, stamp: SyncStamp(millis: 5, device: Self.phoneID)) })))

        let fetches = server.fetchCount
        let readsBefore = server.readCount
        let savedBefore = recording.savedNames.count
        #expect(await mac.finalPushThenOff())
        let sent = Array(recording.savedNames.dropFirst(savedBefore))
        #expect(sent == [record.recordName], "only this device's deleted open tabs: \(sent)")
        #expect(server.records(account: "acct")[spaceName] == nil, "another kind's pending edit was not uploaded")
        #expect(mac.state.records[spaceName]?.pending == true, "and it waits for the next time sync is on")
        #expect(server.fetchCount == fetches && server.readCount == readsBefore, "nothing fetched")
        #expect(mac.state.records[other.recordName] == nil, "no remote change applied")
        #expect(server.records(account: "acct")[record.recordName]?.payload.isAlive == false)
        #expect(!mac.isEnabled)
    }

    @Test func aFinalPushThatAnswersAfterTheTimeChangesNothing() async throws {
        let server = InMemorySyncServer()
        let slow = SlowTransport(server.transport(account: "acct"), delay: 1.2)
        let host = Self.host()
        let store = InMemorySyncStateStore()
        let coordinator = SidebarSyncCoordinator(transport: slow, stateStore: store, deviceID: Self.macID, now: { Self.now })
        coordinator.host = host
        coordinator.setEnabled(true)
        coordinator.publishDeviceTabs([Self.tabs(device: Self.macID, [Self.tab("https://a.example/")], at: Self.now)])
        // The first save is slow too: give it time to land, so the record has its server tag.
        _ = await coordinator.sync()
        let record = Self.tabs(device: Self.macID, [Self.tab("https://a.example/")], at: Self.now).recordName

        let started = Date()
        #expect(await coordinator.finalPushThenOff(timeout: 0.2) == false, "too slow")
        #expect(Date().timeIntervalSince(started) < 1, "cancelled at the time")
        let stateAfter = coordinator.state
        let savedAfter = store.state
        let journalAfter = host.mutationJournal.allEntries()
        try await Task.sleep(nanoseconds: 1_800_000_000)
        #expect(coordinator.state == stateAfter, "nothing that came back later was applied")
        #expect(store.state == savedAfter, "or saved")
        #expect(host.mutationJournal.allEntries() == journalAfter, "or journaled")
        #expect(coordinator.state.records[record]?.pending == true, "the deletion is still queued")
        #expect(coordinator.state.turningOff == nil && !coordinator.isEnabled)
    }
}
