// What to try next when a Photon game still cannot get online after a correct install.
//
// A fix can be right and the network still refuse it: OnlineFix's master hosts two
// apps and each has a player cap, so an app that is full turns players away with
// `MaxCCUReached` while the other one has room. A master that rejects an app id it does
// not host (`InvalidRegion`) says the app ids are not the ones to use. Both answers are
// about *which* app and *which* server, not about the files, so the retry is a different
// pair of ids or a different server, and never a different fix.
//
// Three plans exist for a game the fix put on OnlineFix's apps:
//
//   shared         their realtime app, on their master - what an install writes
//   sharedSwapped  the same two apps exchanged, for a cap on the first one
//   own            the game's own app, on Photon's own network, restored from the
//                  backups the id swap kept
//
// `own` asks a different question altogether: whether Photon's cloud will take the
// game's own app for an account that does not own it. It is tried last, and only when
// the swap left a backup to go back to.
import Foundation

enum PhotonLadder {

    enum Plan: String, Sendable, Equatable, CaseIterable {
        case shared
        case sharedSwapped
        case own

        var title: String {
            switch self {
            case .shared: return "OnlineFix's first app on their master"
            case .sharedSwapped: return "OnlineFix's second app on their master"
            case .own: return "the game's own app on Photon's network"
            }
        }

        /// The pair to write, or nil for "put the game's own files back".
        var ids: (realtime: String, voice: String)? {
            switch self {
            case .shared: return (PhotonIDs.realtime, PhotonIDs.voice)
            case .sharedSwapped: return (PhotonIDs.voice, PhotonIDs.realtime)
            case .own: return nil
            }
        }

        /// True when Photon is reached through OnlineFix's master rather than
        /// Photon's own network. Their apps only exist there.
        var usesMaster: Bool { self != .own }
    }

    /// Where the game sits now, read from its files rather than from a record.
    struct Current: Sendable, Equatable {
        /// One of OnlineFix's ids is in the game's files.
        var onSharedIDs = false
        /// The swapped order is the one in place, so the first app was already tried.
        var onSwappedIDs = false
        /// The master address file is written.
        var usesMaster = false
        /// The id swap kept the game's untouched copy, so `own` is reachable.
        var canRestoreOwn = false
    }

    /// Reads the current state from a game folder.
    static func current(in folder: URL, candidates: [PhotonPatch.Candidate]) -> Current {
        var side = Current()
        let ids = candidates.map { $0.id.lowercased() }
        let shared = ids.filter { id in
            PhotonIDs.shared.contains { $0.lowercased() == id }
        }
        side.onSharedIDs = !shared.isEmpty
        // The swap is what makes the two apps interchangeable: whichever of the pair
        // sits in the realtime field is the app being used.
        side.onSwappedIDs = ids.contains(PhotonIDs.voice.lowercased())
            && !ids.contains(PhotonIDs.realtime.lowercased())
        side.usesMaster = PhotonMaster.address(in: folder) != nil
        side.canRestoreOwn = PhotonIDs.hasBackup(gameFolder: folder)
        return side
    }

    /// The plan to try after a refusal, skipping the ones already recorded as tried.
    /// Nil when there is nothing left that the last answer argues for.
    static func next(after failure: PhotonLog.Evidence.Failure, current: Current,
                     tried: Set<Plan>) -> Plan? {
        let order: [Plan]
        switch failure {
        case .capacityReached:
            // A cap belongs to one app: the other app is the answer before anything
            // about the network changes.
            order = [.sharedSwapped, .own]
        case .regionRefused, .appIDRefused, .authTypeRefused:
            // The master does not take these ids, or the app does not take this auth:
            // both are satisfied by the game's own app on Photon's own network.
            order = [.own]
        case .ticketRejected:
            // The ticket is asked for by an app that wants Steam: OnlineFix's own apps
            // take custom auth instead, which is the shared plan.
            order = [.shared]
        case .authRefused, .none:
            order = []
        }
        return order.first { plan in
            guard !tried.contains(plan) else { return false }
            switch plan {
            case .shared, .sharedSwapped:
                // Both are only reachable when the game is meant to sit on their apps.
                return current.onSharedIDs || plan == .shared
            case .own:
                // Going back to the game's own app needs the copy the swap kept, and it
                // is pointless when the game was never swapped.
                return current.canRestoreOwn && current.onSharedIDs
            }
        }
    }

    /// A plan, written into the fix's notes so a later run knows what has been tried.
    static let notePrefix = "Photon plan: "

    static func note(for plan: Plan) -> String { notePrefix + plan.rawValue }

    static func tried(in notes: [String]) -> Set<Plan> {
        var tried: Set<Plan> = []
        for note in notes where note.hasPrefix(notePrefix) {
            let name = String(note.dropFirst(notePrefix.count))
                .components(separatedBy: CharacterSet(charactersIn: " —-("))
                .first ?? ""
            if let plan = Plan(rawValue: name) { tried.insert(plan) }
        }
        return tried
    }

    /// What the player is told when this plan is the change that made it work.
    static func explanation(_ plan: Plan) -> String {
        switch plan {
        case .shared:
            return "Photon is reached through OnlineFix's own master server; its apps do not "
                + "exist on Photon's network."
        case .sharedSwapped:
            return "OnlineFix's master hosts two apps and each has its own player cap, so the "
                + "game was moved to the other of the two."
        case .own:
            return "The game goes back to its own Photon app on Photon's own network, with "
                + "none of OnlineFix's ids."
        }
    }
}
