// Photon is not one network: OnlineFix runs its own master server, and its Photon apps
// only exist there.
//
// Their plugin patches `LoadBalancingClient.get_NameServerAddress` to return
// `photonmaster.online-fix.me:5058`, so the client's "name server" *is* their master.
// Without it the game talks to Photon's public name server, authenticates, and is
// refused — `CustomAuthenticationFailed` — because the shared app id means nothing
// there. The region is served by their master too (`ua.onlinefix`), which is why the
// game's own settings leave it empty.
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

    /// The region that master serves. Its own name: asking for `eu` or `asia` there is
    /// refused with `InvalidRegion`, which is what a game with no fixed region does.
    static let region = "ua.onlinefix"

    /// Beside the game, read by the autopilot at startup. One line, `host:port`.
    static let file = "macsteam-photon-master.txt"

    static var address: String { "\(host):\(port)" }

    /// What is written beside the game: the address, then the region, one per line.
    static var written: String { address + "\n" + region }

    /// True when this fix should use their master: OnlineFix's own Photon patch is in
    /// place and the game runs on their shared app. A game that keeps its own app id is
    /// on Photon's network and must keep Photon's server.
    static func applies(photonPatched: [String], keepRealAppID: Bool,
                        sharesAppID: Bool) -> Bool {
        guard !photonPatched.isEmpty, !keepRealAppID, sharesAppID else { return false }
        return true
    }

    /// Writes the address, and reports whether anything changed: a game already
    /// pointed there needs no second word about it.
    @discardableResult
    static func apply(in folder: URL) -> Bool {
        let url = folder.appendingPathComponent(file)
        if let existing = try? String(contentsOf: url, encoding: .utf8), existing == written {
            return false
        }
        return (try? written.write(to: url, atomically: true, encoding: .utf8)) != nil
    }

    static func remove(from folder: URL) {
        try? Paths.fm.removeItem(at: folder.appendingPathComponent(file))
    }

    /// What a run was given, or nil when the game is left on Photon's network.
    static func address(in folder: URL) -> (host: String, port: Int, region: String)? {
        let text = (try? String(contentsOf: folder.appendingPathComponent(file),
                                encoding: .utf8)) ?? ""
        let lines = text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard let first = lines.first else { return nil }
        let parts = first.split(separator: ":")
        guard parts.count == 2, let port = Int(parts[1]) else { return nil }
        return (String(parts[0]), port, lines.count > 1 ? lines[1] : region)
    }
}
