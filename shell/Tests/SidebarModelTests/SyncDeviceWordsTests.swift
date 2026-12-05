import Foundation
import Testing
@testable import SidebarModel

/// The sync's words name the device they are shown on (`SyncDevice`). The Mac's words are the
/// ones Settings has always had: each is pinned here to its exact text from before the device
/// noun came in. The phone's never name a Mac as "this Mac".
struct SyncDeviceWordsTests {
    /// The Mac's words, as they were (main 0da306857, before `SyncDevice`).
    @Test func theMacsWordsAreExactlyAsTheyWere() {
        #expect(SyncCloudText.sheetWarning == "Using it can replace or change what is on this Mac, including what you just imported. Sites may ask you to sign in again on this Mac.")
        #expect(SyncCloudText.title(.useCloud) == "Use the iCloud Sidebar on This Mac")
        #expect(SyncCloudText.title(.replaceCloud) == "Replace What's in iCloud with This Mac's Sidebar")
        #expect(SyncCloudText.title(.merge) == "Merge Both")
        #expect(SyncCloudText.consequence(.useCloud, backupFolder: "F") == "This Mac's sidebar is replaced. A copy of it is saved first in F.")
        #expect(SyncCloudText.consequence(.replaceCloud, backupFolder: "F") == "iCloud's sidebar is replaced with this one, and your other Macs get this Mac's sidebar.")
        #expect(SyncCloudText.consequence(.merge, backupFolder: "F") == "Both come together. Each Arc space appears once; where both have an item, iCloud's version is kept.")
        #expect(SyncCloudText.cancelConsequence == "Nothing changes here or in iCloud, and Sync Sidebar stays off.")

        #expect(SyncStatusDetails(phase: .off, account: .noAccount).accountDescription == "No iCloud account on this Mac")
        #expect(SyncStatusDetails(phase: .off, account: .restricted).accountDescription == "iCloud is restricted on this Mac")
        #expect(SyncStatusDetails(phase: .off, account: .available(userID: "u")).accountDescription == "Signed in to iCloud")
        #expect(SyncSettingsPresentation(details: SyncStatusDetails(phase: .off, account: .noAccount), enabled: false).accountText == "No iCloud account on this Mac")
        #expect(SyncStatusPresentation(.local).help == "Sidebar sync: off, changes stay on this Mac")

        #expect(SyncTransportError.serverRecordChanged(server: SyncWireRecord(recordName: "space_x", payload: SyncRecordPayload(kind: .space))).userMessage
                == "A change from another Mac is being merged.")
        #expect(SyncTransportError.userDeletedZone.userMessage == "Darni's iCloud data was deleted. Turn sync on again to upload this Mac's sidebar.")
        #expect(SyncTransportError.schemaNotDeployed("x").userMessage
                == "iCloud can't accept some changes from this version of Darni yet. They're kept on this Mac and upload once it can.")
        #expect(SyncTransportError.other("x").userMessage == "Sync isn't available right now. Your sidebar is safe on this Mac and will sync when it is.")
        #expect(SyncTransportError.networkUnavailable.userMessage == "No network connection. Changes are queued.")

        #expect(ProfileCloudText.inICloud == "On this Mac and in iCloud")
        #expect(ProfileCloudText.onlyHere == "Only on this Mac")
        #expect(ProfileCloudText.syncOffNote == "Sync Sidebar is off, so changes here don't reach iCloud and iCloud's don't reach this Mac.")
        #expect(ProfileCloudText.cloudOnlyNote == "Not on this Mac. Its Spaces, pinned tabs and favorites are in iCloud, from another Mac or an earlier install.")
        #expect(ProfileCloudText.deleteFromThisMac == "Delete from This Mac")
        #expect(ProfileCloudText.deleteFromBoth == "Delete from This Mac and iCloud")
        #expect(ProfileCloudText.thisMacConsequence == "Its Spaces and their tabs go from this Mac. iCloud keeps it.")
        #expect(ProfileCloudText.deleteFromICloudDetail == "Removes it, its spaces and what is in them from iCloud. This Mac is not changed.")
        #expect(ProfileCloudText.status(.inICloud) == "On this Mac and in iCloud")
        #expect(ProfileCloudText.status(.onlyHere) == "Only on this Mac")
        #expect(ProfileCloudText.note(.inICloud, syncOn: false) == "Sync Sidebar is off, so changes here don't reach iCloud and iCloud's don't reach this Mac.")
        #expect(ProfileCloudText.noLongerACopy("A", of: "B")
                == "“A” in iCloud now holds spaces that are not in this Mac’s “B”, so it is a profile of its own. Nothing was deleted. It is listed under In iCloud only.")
        #expect(ProfileCloudText.localDeleteMessage(.looking(nil), syncOn: false)
                == "Its spaces and their tabs are deleted too. This can't be undone. iCloud is still being checked, so only this Mac changes.")
        #expect(ProfileCloudText.localDeleteMessage(.unknown("x"), syncOn: false)
                == "Its spaces and their tabs are deleted too. This can't be undone. Darni couldn't check iCloud, so only this Mac changes.")
        #expect(ProfileCloudText.localDeleteMessage(.onlyHere, syncOn: true)
                == "Its spaces and their tabs are deleted too. This can't be undone. Sync Sidebar is on, so it is also deleted from iCloud and other Macs that sync.")
        #expect(ProfileCloudText.syncSwitchNote(on: false)
                == "Off for every profile: nothing on this Mac goes to iCloud. Turning it on looks at iCloud first. The addresses of tabs in a tab group sync as they change.")
        #expect(ProfileCloudText.deleted("A", fromThisMacToo: true, queued: false, backupFolder: "F")
                == "“A” was deleted from this Mac and iCloud. A copy of what was deleted from iCloud is in F.")
    }

    /// Each text's Mac form is the device-free name's: nothing on the Mac changes.
    @Test func theMacFormIsTheOldName() {
        #expect(SyncCloudText.warning(for: .mac) == SyncCloudText.sheetWarning)
        #expect(SyncCloudText.cancelLine(for: .mac) == SyncCloudText.cancelConsequence)
        for choice in CloudSidebarChoice.allCases {
            #expect(SyncCloudText.title(choice, for: .mac) == SyncCloudText.title(choice))
            #expect(SyncCloudText.consequence(choice, backupFolder: "F", for: .mac) == SyncCloudText.consequence(choice, backupFolder: "F"))
        }
        for error in [SyncTransportError.userDeletedZone, .schemaNotDeployed("x"), .other("x"), .quotaExceeded, .notAuthenticated] {
            #expect(error.message(for: .mac) == error.userMessage)
        }
        #expect(ProfileCloudText.inICloudLine(for: .mac) == ProfileCloudText.inICloud)
        #expect(ProfileCloudText.deleteFromICloudLine(for: .mac) == ProfileCloudText.deleteFromICloudDetail)
    }

    /// The phone's words say "this device" and never "this Mac", in any case.
    @Test func thePhonesWordsNeverSayThisMac() {
        var texts = [SyncCloudText.warning(for: .phone), SyncCloudText.cancelLine(for: .phone), SyncCloudText.whatSyncs(for: .phone),
                     SyncStatusDetails(phase: .off, account: .noAccount).accountText(for: .phone),
                     SyncStatusDetails(phase: .off, account: .restricted).accountText(for: .phone),
                     SyncStatusPresentation(.local, device: .phone).help,
                     ProfileCloudText.inICloudLine(for: .phone), ProfileCloudText.onlyHereLine(for: .phone),
                     ProfileCloudText.syncOffLine(for: .phone), ProfileCloudText.cloudOnlyLine(for: .phone),
                     ProfileCloudText.deleteFromThisDevice(for: .phone), ProfileCloudText.deleteFromBothTitle(for: .phone),
                     ProfileCloudText.thisDeviceConsequence(for: .phone), ProfileCloudText.deleteFromICloudLine(for: .phone),
                     ProfileCloudText.localDeleteMessage(.looking(nil), syncOn: false, device: .phone),
                     ProfileCloudText.syncSwitchNote(on: false, device: .phone),
                     ProfileCloudText.deleted("A", fromThisMacToo: true, queued: false, backupFolder: "F", device: .phone)]
        for choice in CloudSidebarChoice.allCases {
            texts += [SyncCloudText.title(choice, for: .phone), SyncCloudText.consequence(choice, backupFolder: "F", for: .phone)]
        }
        for error in [SyncTransportError.userDeletedZone, .schemaNotDeployed("x"), .other("x"),
                      .serverRecordChanged(server: SyncWireRecord(recordName: "space_x", payload: SyncRecordPayload(kind: .space)))] {
            texts.append(error.message(for: .phone))
        }
        for text in texts {
            #expect(!text.localizedCaseInsensitiveContains("this Mac"), "\(text)")
            #expect(!text.localizedCaseInsensitiveContains("another Mac"), "\(text)")
            #expect(!text.contains("—") && !text.contains(";") || text.contains("Each Arc space"), "\(text)")
        }
        #expect(SyncCloudText.title(.useCloud, for: .phone) == "Use the sidebar from iCloud", "the words security's ruling names")
        #expect(SyncCloudText.whatSyncs(for: .phone)
                == "Uses your iCloud. Spaces, pinned tabs, folders and Favourites match your Mac. Off until you turn it on.",
                "the owner's Settings design, word for word")
        #expect(SyncStatusDetails(phase: .off, account: .restricted).accountText(for: .phone) == "iCloud is restricted on this device")
        #expect(SyncTransportError.other("x").message(for: .phone) == "Sync isn't available right now. Your sidebar is safe on this device and will sync when it is.")
    }

    /// A coordinator told it runs on the phone says the phone's words in what it reports.
    @MainActor @Test func theCoordinatorSaysItsDevicesWords() async {
        let server = InMemorySyncServer()
        let transport = server.transport(account: nil)
        let coordinator = SidebarSyncCoordinator(transport: transport, stateStore: InMemorySyncStateStore(), deviceID: "phone")
        coordinator.device = .phone
        let detection = await coordinator.detectCloudSidebar()
        guard case .signedOut(let message) = detection else { Issue.record("\(detection)"); return }
        #expect(message == "Sign in to iCloud in the Settings app to sync your sidebar.")
        let mac = SidebarSyncCoordinator(transport: transport, stateStore: InMemorySyncStateStore(), deviceID: "mac")
        guard case .signedOut(let macMessage) = await mac.detectCloudSidebar() else { Issue.record("mac"); return }
        #expect(macMessage == "Sign in to iCloud in System Settings to sync your sidebar.")
    }
}
