// Photon is not one network: OnlineFix runs its own master server, and its Photon apps
// only exist there.
//
// Their plugin patches `LoadBalancingClient.get_NameServerAddress` to return
// `photonmaster.online-fix.me:5058`, so the client's "name server" *is* their master.
// Without it the game talks to Photon's public name server, authenticates, and is
// refused — `CustomAuthenticationFailed` — because the shared app id means nothing
// there.
//
// The region is theirs too, and no game sets one: their master answers the region-list
// request with two names, `99515094-…` and `dfc40a01-…`, which are its own two apps
// rather than places. A client that names one of them and authenticates as that same
// app id is let in; a client that names the game's own app id is refused with
// `InvalidRegion`. That is why the app ids and the address belong together.
//
// It is applied as a setting instead of another byte patch: PUN2 hands
// `PhotonServerSettings.AppSettings` to the client, so `UseNameServer` with that host
// and port reproduces the patch exactly, and works for any PUN2 game rather than one
// assembly shape.
import Foundation

enum PhotonMaster {

    /// The host and port OnlineFix's patch would return, verbatim.
    static let host = "photonmaster.online-fix.me"
    static let port = 5058

    /// Beside the game, read by the autopilot at startup. One line, `host:port`.
    static let file = "macsteam-photon-master.txt"

    static var address: String { "\(host):\(port)" }

    /// True when this fix should use their master: the game was patched onto their own
    /// two apps. A game left on its own app id keeps Photon's server, where that app
    /// exists.
    static func applies(ids: [String]) -> Bool {
        let written = ids.map { $0.lowercased() }
        guard !written.isEmpty else { return false }
        return written.allSatisfy { id in PhotonIDs.shared.contains { $0.lowercased() == id } }
    }

    /// Writes the address, and reports whether anything changed: a game already
    /// pointed there needs no second word about it.
    @discardableResult
    static func apply(in folder: URL) -> Bool {
        let url = folder.appendingPathComponent(file)
        if let existing = try? String(contentsOf: url, encoding: .utf8), existing == address {
            return false
        }
        return (try? address.write(to: url, atomically: true, encoding: .utf8)) != nil
    }

    static func remove(from folder: URL) {
        try? Paths.fm.removeItem(at: folder.appendingPathComponent(file))
    }

    /// What a run was given, or nil when the game is left on Photon's network. The
    /// address is all a fix writes; the lines below it are what a run may be given by
    /// hand while working out what their server wants.
    static func address(in folder: URL) -> (host: String, port: Int)? {
        let text = (try? String(contentsOf: folder.appendingPathComponent(file),
                                encoding: .utf8)) ?? ""
        let lines = text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard let first = lines.first else { return nil }
        let parts = first.split(separator: ":")
        guard parts.count == 2, let port = Int(parts[1]) else { return nil }
        return (String(parts[0]), port)
    }
}
