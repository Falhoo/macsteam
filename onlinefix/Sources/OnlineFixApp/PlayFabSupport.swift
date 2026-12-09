// PlayFab: the other service a cracked game's online play can hang on.
//
// PlayFab is not a game server, it is an account service. A game signs a player in
// once - with Steam's ticket, a device id, an email, or an id it makes up - and every
// later call carries the session that login returned. So the question a fix has to
// answer is not "which server" but "which login": a title that only accepts Steam's
// ticket needs a ticket Steam signed for the app the game is running as, and a title
// that also offers `LoginWithCustomID` needs nothing at all, because the id is local.
//
// The game carries its title id and the SDK offers every login it was compiled with, so
// both are readable from the game folder without guessing. What is *not* readable is
// which one the game calls at runtime; the log says that, and it only says it after a
// run, which is why this collects evidence instead of deciding alone.
import Foundation

enum PlayFab {

    /// The logins the PlayFab client library can offer. The raw values are the
    /// method-name suffixes: `LoginWithSteam` carries `Steam`, and so on.
    enum Login: String, CaseIterable, Sendable {
        case steam = "Steam"
        case customID = "CustomID"
        case androidDeviceID = "AndroidDeviceID"
        case iosDeviceID = "IOSDeviceID"
        case emailPassword = "EmailPassword"
        case playFab = "PlayFab"
        case xboxLive = "XboxLive"
        case psn = "PSN"
        case kongregate = "Kongregate"
        case gameCenter = "GameCenter"
        case googleAccount = "GoogleAccount"
        case openId = "OpenId"

        /// True when the login needs a Steam ticket Steam signed for the running app,
        /// which an account that does not own the game cannot get.
        var needsSteamTicket: Bool { self == .steam || self == .xboxLive }

        /// True when the login is a value the game makes up itself, which no account
        /// check touches.
        var isLocal: Bool {
            switch self {
            case .customID, .androidDeviceID, .iosDeviceID, .gameCenter, .googleAccount,
                 .openId, .kongregate:
                return true
            case .steam, .xboxLive, .psn, .emailPassword, .playFab:
                return false
            }
        }

        var title: String {
            switch self {
            case .steam: return "Steam ticket"
            case .customID: return "custom id"
            case .androidDeviceID: return "Android device id"
            case .iosDeviceID: return "iOS device id"
            case .emailPassword: return "email and password"
            case .playFab: return "a PlayFab username"
            case .xboxLive: return "Xbox Live ticket"
            case .psn: return "PlayStation Network"
            case .kongregate: return "Kongregate"
            case .gameCenter: return "Game Center"
            case .googleAccount: return "Google account"
            case .openId: return "an OpenID token"
            }
        }
    }

    /// What the game folder says about PlayFab, and what its last run said.
    struct Evidence: Sendable, Equatable {
        var isPlayFab = false
        /// The SDK files found, by name, for the report.
        var libraries: [String] = []
        /// Every login the shipped SDK offers.
        var logins: Set<Login> = []
        /// What the game's own log said about the last attempt.
        var lastRun: LastRun = .none
        /// The line the log gave, kept for the report.
        var line: String?

        enum LastRun: String, Sendable, Equatable {
            /// Nothing in the log mentions PlayFab.
            case none
            /// The log names no failure.
            case noFailure
            /// PlayFab refused the Steam ticket it was given.
            case ticketRefused
            /// PlayFab refused the title itself: a title id that does not exist or is
            /// not enabled for this game.
            case titleRefused

            var isFailure: Bool { self == .ticketRefused || self == .titleRefused }
        }

        /// The logins this game could use without a Steam ticket.
        var localLogins: [Login] { logins.filter(\.isLocal).sorted { $0.rawValue < $1.rawValue } }

        var needsSteamTicket: Bool {
            !logins.isEmpty && localLogins.isEmpty && logins.contains(where: \.needsSteamTicket)
        }
    }

    /// Reads the SDK out of the game folder. The libraries are named `PlayFab*.dll` in
    /// every SDK version, and the logins are method names on `PlayFabClientAPI`, so the
    /// answer does not depend on the SDK's version.
    static func evidence(folder: URL, prefix: URL? = nil) -> Evidence {
        var result = Evidence()
        let libraries = libraryFiles(in: folder)
        result.libraries = libraries.map(\.lastPathComponent).sorted()
        result.isPlayFab = !libraries.isEmpty || hasPlayFabStrings(in: folder)
        for library in libraries {
            guard let assembly = ManagedAssembly(library) else { continue }
            for type in assembly.types where type.name == "PlayFabClientAPI" {
                for method in assembly.methods(of: type) where method.name.hasPrefix("LoginWith") {
                    let suffix = String(method.name.dropFirst("LoginWith".count))
                    if let login = Login(rawValue: suffix) { result.logins.insert(login) }
                }
            }
        }
        if let log = logText(folder: folder, prefix: prefix) {
            let said = PlayFabLog.parse(log)
            result.lastRun = said.lastRun
            result.line = said.line
        }
        return result
    }

    /// A game whose SDK file was renamed still imports it, so the folder is searched for
    /// the SDK's own type names as a second opinion.
    private static func hasPlayFabStrings(in folder: URL) -> Bool {
        let fm = Paths.fm
        let names = ["PlayFabClientAPI", "PlayFabSharedSettings", "PlayFabError"]
        guard let walk = fm.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey]) else {
            return false
        }
        var seen = 0
        for case let url as URL in walk {
            guard url.pathExtension.lowercased() == "dll", seen < 40 else { continue }
            seen += 1
            guard let data = try? Data(contentsOf: url, options: [.mappedIfSafe]) else { continue }
            if names.contains(where: { data.range(of: Data($0.utf8)) != nil }) { return true }
        }
        return false
    }

    static func libraryFiles(in folder: URL) -> [URL] {
        let fm = Paths.fm
        guard let walk = fm.enumerator(at: folder, includingPropertiesForKeys: nil) else {
            return []
        }
        var found: [URL] = []
        for case let url as URL in walk {
            let name = url.lastPathComponent.lowercased()
            guard name.hasSuffix(".dll") else { continue }
            guard name.hasPrefix("playfab") else { continue }
            found.append(url)
        }
        return found.sorted { $0.path < $1.path }
    }

    private static func logText(folder: URL, prefix: URL?) -> String? {
        guard let log = PhotonLog.newestLog(gameFolder: folder, prefix: prefix) else {
            return nil
        }
        return PhotonLog.text(at: log)
    }

    // MARK: - The decision

    enum Verdict: String, Sendable, Equatable {
        case notPlayFab
        /// The game can sign in with something it makes up itself.
        case localLogin
        /// The only login on offer is Steam's ticket.
        case steamOnly
        /// Steam's ticket was refused.
        case ticketRefused
        /// The title itself was refused.
        case titleRefused

        var isFailure: Bool { self == .ticketRefused || self == .titleRefused }
    }

    /// What to report, given the folder and whether the account owns the game.
    static func verdict(_ evidence: Evidence, ownsApp: Bool? = nil) -> Verdict {
        guard evidence.isPlayFab else { return .notPlayFab }
        switch evidence.lastRun {
        case .ticketRefused: return .ticketRefused
        case .titleRefused: return .titleRefused
        case .none, .noFailure:
            // A ticket is only a problem when there is no local login to fall back on.
            // An account that does not own the game cannot pass it either way, which is
            // what makes the difference worth reporting.
            if evidence.needsSteamTicket, ownsApp != true { return .steamOnly }
            return .localLogin
        }
    }
}

/// PlayFab's own words in a player log. Kept apart from the Photon parser: the two
/// services are unrelated, and only the log-reading plumbing is shared.
enum PlayFabLog {

    static let interesting = ["playfab", "steamticket", "steam ticket", "invalidticket",
                             "loginwithsteam", "loginwithcustomid", "playfabelogin"]

    struct Said: Sendable, Equatable {
        var lastRun: PlayFab.Evidence.LastRun = .none
        var line: String?
    }

    static func parse(_ text: String) -> Said {
        var said = Said()
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            let lowered = line.lowercased()
            guard interesting.contains(where: { lowered.contains($0) })
                    || lowered.contains("playfab") else { continue }
            said.line = line
            if lowered.contains("invalidticket") || lowered.contains("inv...dsteamticket")
                || (lowered.contains("steam") && lowered.contains("ticket")
                    && (lowered.contains("invalid") || lowered.contains("failed"))) {
                said.lastRun = .ticketRefused
            } else if lowered.contains("titlenotfound")
                        || lowered.contains("invalidtitleid")
                        || lowered.contains("title id") && lowered.contains("invalid") {
                said.lastRun = .titleRefused
            } else if said.lastRun == .none {
                said.lastRun = .noFailure
            }
        }
        return said
    }
}
