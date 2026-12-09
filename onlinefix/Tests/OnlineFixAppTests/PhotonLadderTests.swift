// The retry ladder: what a refusal argues for, and what it must not argue for.
//
// A cap is a property of one app, so the other app of the same pair answers it. A
// master that does not host the id, or an app that wants another auth type, argues for
// leaving their network altogether and going back to the game's own app - which only
// exists when the id swap kept the copy to go back to. A refused ticket argues for the
// opposite direction, since OnlineFix's apps ask for custom auth and never see a ticket.
import Foundation
import Testing
@testable import OnlineFixApp

@Suite("PhotonLadder")
struct PhotonLadderTests {

    private func side(onShared: Bool = true, swapped: Bool = false,
                      master: Bool = true, restore: Bool = true) -> PhotonLadder.Current {
        PhotonLadder.Current(onSharedIDs: onShared, onSwappedIDs: swapped,
                             usesMaster: master, canRestoreOwn: restore)
    }

    @Test
    func aFullAppMovesToTheOtherOne() {
        let plan = PhotonLadder.next(after: .capacityReached, current: side(), tried: [])
        #expect(plan == .sharedSwapped)
        #expect(plan?.ids?.realtime == PhotonIDs.voice)
        #expect(plan?.ids?.voice == PhotonIDs.realtime)
        #expect(plan?.usesMaster == true)
    }

    @Test
    func aSecondCapFallsBackToTheGamesOwnApp() {
        let plan = PhotonLadder.next(after: .capacityReached, current: side(), tried: [.sharedSwapped])
        #expect(plan == .own)
        #expect(plan?.ids == nil)
        #expect(plan?.usesMaster == false)
    }

    @Test
    func aRegionRefusalLeavesTheirNetwork() {
        let plan = PhotonLadder.next(after: .regionRefused, current: side(), tried: [])
        #expect(plan == .own)
    }

    @Test
    func aWrongAuthTypeLeavesTheirNetwork() {
        #expect(PhotonLadder.next(after: .authTypeRefused, current: side(), tried: [])
                == .own)
    }

    @Test
    func aRefusedTicketArguesForTheirApp() {
        let plan = PhotonLadder.next(after: .ticketRejected, current: side(onShared: false),
                                     tried: [])
        #expect(plan == .shared)
    }

    @Test
    func goingBackNeedsTheUntouchedCopy() {
        // Nothing was swapped, so there is nothing to restore and the game's own app is
        // not a state this fix can reach.
        let plan = PhotonLadder.next(after: .capacityReached,
                                     current: side(restore: false), tried: [.sharedSwapped])
        #expect(plan == nil)
    }

    @Test
    func aGameOnItsOwnAppIsNotOfferedTheirSecondOne() {
        let current = side(onShared: false, master: false, restore: false)
        #expect(PhotonLadder.next(after: .capacityReached, current: current, tried: []) == nil)
        #expect(PhotonLadder.next(after: .regionRefused, current: current, tried: []) == nil)
    }

    @Test
    func nothingIsProposedWhenPhotonDidNotRefuse() {
        #expect(PhotonLadder.next(after: .none, current: side(), tried: []) == nil)
        #expect(PhotonLadder.next(after: .authRefused, current: side(), tried: []) == nil)
    }

    @Test
    func notesRememberWhatWasTried() {
        let notes = [PhotonLadder.note(for: .shared), "something else",
                     PhotonLadder.note(for: .own) + " — explained"]
        let tried = PhotonLadder.tried(in: notes)
        #expect(tried == [.shared, .own])
    }

    @Test
    func currentStateIsReadFromTheFiles() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("ladder-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let shared = PhotonPatch.Candidate(file: folder.appendingPathComponent("resources.assets"),
                                           id: PhotonIDs.realtime, kind: .guid)
        var state = PhotonLadder.current(in: folder, candidates: [shared])
        #expect(state.onSharedIDs)
        #expect(!state.onSwappedIDs)
        #expect(!state.usesMaster)
        #expect(!state.canRestoreOwn)

        PhotonMaster.apply(in: folder)
        try Data("original".utf8).write(to: folder.appendingPathComponent(
            "resources.assets.onlinefix-photon-backup"))
        state = PhotonLadder.current(in: folder, candidates: [shared])
        #expect(state.usesMaster)
        #expect(state.canRestoreOwn)

        let swapped = PhotonPatch.Candidate(file: folder.appendingPathComponent("resources.assets"),
                                            id: PhotonIDs.voice, kind: .guid)
        #expect(PhotonLadder.current(in: folder, candidates: [swapped]).onSwappedIDs)
    }
}
