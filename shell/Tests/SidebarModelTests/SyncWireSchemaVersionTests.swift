#if canImport(CloudKit)
import CloudKit
#endif
import Foundation
import Testing
@testable import SidebarModel

/// A record's `schemaVersion` reaches the sync code as read from the server, for the iOS app's
/// "never older than the Mac" rule (security, milestone 5 PRE, item 2). Nothing else changes:
/// what is written, the payload, and the wire record's old encoding.
struct SyncWireSchemaVersionTests {
    private static func payload() -> SyncRecordPayload {
        SyncRecordPayload(kind: .space, fields: ["name": SyncField(value: .string("Work"), stamp: SyncStamp(millis: 1, device: "a"))])
    }

    #if canImport(CloudKit)
    @Test func aReadRecordCarriesItsSchemaVersion() throws {
        let id = CKRecord.ID(recordName: "space_" + UUID().uuidString.lowercased(),
                             zoneID: CKRecordZone.ID(zoneName: CloudKitSyncTransport.zoneName, ownerName: CKCurrentUserDefaultName))
        let record = CKRecord(recordType: SyncRecordKind.space.rawValue, recordID: id)
        record.encryptedValues["payload"] = try Self.payload().encoded()
        record["schemaVersion"] = Int64(2)
        let wire = try #require(CloudKitSyncTransport.wire(from: record))
        #expect(wire.schemaVersion == 2)
        #expect(wire.payload == Self.payload())
        record["schemaVersion"] = nil
        #expect(CloudKitSyncTransport.wire(from: record)?.schemaVersion == nil, "no field: not known")
    }
    #endif

    @Test func aWireRecordFromBeforeTheFieldStillDecodesAndASentOneHasNone() throws {
        let sent = SyncWireRecord(recordName: "space_x", payload: Self.payload())
        #expect(sent.schemaVersion == nil)
        let encoded = try JSONEncoder().encode(sent)
        #expect(!String(decoding: encoded, as: UTF8.self).contains("schemaVersion"), "nil is not written")
        let decoded = try JSONDecoder().decode(SyncWireRecord.self, from: encoded)
        #expect(decoded == sent)
    }
}
