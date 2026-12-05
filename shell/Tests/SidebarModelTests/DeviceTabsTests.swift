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

    private static func tab(_ address: String, _ title: String = "T", pinned: Bool = false) -> DeviceTabs.Tab {
        DeviceTabs.Tab(url: URL(string: address)!, title: title, pinned: pinned)
    }

    private static func tabs(device: String = "mac-a", kind: SyncDevice = .mac, space: UUID = space,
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
        let payload = SyncRecordPayload(kind: .deviceTabs, fields: written.values.mapValues { SyncField(value: $0, stamp: SyncStamp(millis: 1, device: "mac-a")) })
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
        let payload = SyncRecordPayload(kind: .deviceTabs, fields: record.values.mapValues { SyncField(value: $0, stamp: SyncStamp(millis: 1, device: "mac-a")) })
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
        let payload = SyncRecordPayload(kind: .deviceTabs, fields: record.values.mapValues { SyncField(value: $0, stamp: SyncStamp(millis: 1, device: "mac-a")) })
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
        let mac = Device(server, id: "mac-a") { clock }
        let phone = Device(server, id: "phone-b") { clock }
        _ = await mac.coordinator.sync()
        _ = await phone.coordinator.sync()

        let macTabs = Self.tabs(device: "mac-a", [Self.tab("https://a.example/", "A")], at: clock)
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
        phone.coordinator.publishDeviceTabs([Self.tabs(device: "mac-a", [Self.tab("https://evil.example/")], at: clock)])
        #expect(await phone.coordinator.sync().error == nil)
        #expect(DeviceTabs(recordName: macTabs.recordName, payload: server.records(account: "acct")[macTabs.recordName]!.payload) == macTabs)

        // Replaced on change; a space gone is deleted; switched off deletes all of its own, and
        // only its own.
        let otherSpace = UUID()
        clock = clock.addingTimeInterval(60)
        let changed = Self.tabs(device: "mac-a", [Self.tab("https://b.example/", "B")], at: clock)
        let second = Self.tabs(device: "mac-a", space: otherSpace, [Self.tab("https://c.example/")], at: clock)
        mac.coordinator.publishDeviceTabs([changed, second])
        #expect(await mac.coordinator.sync().error == nil)
        #expect(await phone.coordinator.sync().error == nil)
        #expect(Set(phone.coordinator.otherDevicesTabs().map(\.recordName)) == [changed.recordName, second.recordName])
        #expect(phone.coordinator.otherDevicesTabs().first { $0.space == Self.space }?.tabs.map(\.title) == ["B"])

        mac.coordinator.publishDeviceTabs([second])
        #expect(await mac.coordinator.sync().error == nil)
        #expect(await phone.coordinator.sync().error == nil)
        #expect(phone.coordinator.otherDevicesTabs().map(\.recordName) == [second.recordName], "a space it no longer has goes")

        let phoneTabs = Self.tabs(device: "phone-b", kind: .phone, [Self.tab("https://p.example/")], at: clock)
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
        let mac = Device(server, id: "mac-a") { clock }
        let phone = Device(server, id: "phone-b") { clock }
        _ = await mac.coordinator.sync()
        let old = Self.tabs(device: "mac-a", [Self.tab("https://a.example/")], at: clock)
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
        let mac = Device(server, id: "mac-a") { clock }
        _ = await mac.coordinator.sync()
        mac.coordinator.publishDeviceTabs([Self.tabs(device: "mac-a", [Self.tab("https://a.example/")], at: clock)])
        _ = await mac.coordinator.sync()
        #expect(mac.coordinator.state.pendingCount == 0)
        clock = clock.addingTimeInterval(3600)
        mac.coordinator.publishDeviceTabs([Self.tabs(device: "mac-a", [Self.tab("https://a.example/")], at: clock)])
        #expect(mac.coordinator.state.pendingCount == 0, "an hour later, the same tabs: nothing to send")
        clock = clock.addingTimeInterval(SidebarSyncCoordinator.deviceTabsRefresh)
        mac.coordinator.publishDeviceTabs([Self.tabs(device: "mac-a", [Self.tab("https://a.example/")], at: clock)])
        #expect(mac.coordinator.state.pendingCount == 1, "a day on, sent again so it never looks stale")
    }

    @Test func publishingDoesNothingWhileSyncIsOff() {
        let coordinator = SidebarSyncCoordinator(transport: InMemorySyncServer().transport(account: "a"), stateStore: InMemorySyncStateStore(), deviceID: "mac-a")
        coordinator.publishDeviceTabs([Self.tabs([Self.tab("https://a.example/")])])
        #expect(coordinator.state.records.isEmpty)
    }

    @Test func theSidebarProjectionNeverShowsThem() {
        let record = Self.tabs([Self.tab("https://a.example/", "A")])
        let payload = SyncRecordPayload(kind: .deviceTabs, fields: record.values.mapValues { SyncField(value: $0, stamp: SyncStamp(millis: 1, device: "mac-a")) })
        #expect(!SidebarSyncProjection.canMaterialize(record.recordName, payload))
        let store = SidebarStore()
        let before = store.makeSnapshot()
        let after = SidebarSyncProjection.apply([record.recordName: payload], onto: before)
        #expect(after.tabsByID.values.allSatisfy { $0.url.host != "a.example" })
    }
}
