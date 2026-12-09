// PlayFab is a login, not a server: what the fix needs to know is which login the game
// offers, and what PlayFab said when it was given one. These pin the reading, the
// verdict, and that a title that only takes Steam's ticket is called out rather than
// silently failing at the title screen.
import Foundation
import Testing
@testable import OnlineFixApp

@Suite("PlayFab")
struct PlayFabTests {

    @Test
    func loginsKnowWhichOnesNeedATicket() {
        #expect(PlayFab.Login.steam.needsSteamTicket)
        #expect(PlayFab.Login.xboxLive.needsSteamTicket)
        #expect(!PlayFab.Login.customID.isLocal == false)
        #expect(PlayFab.Login.customID.isLocal)
        #expect(PlayFab.Login.gameCenter.isLocal)
        #expect(!PlayFab.Login.emailPassword.isLocal)
        #expect(!PlayFab.Login.emailPassword.needsSteamTicket)
    }

    @Test
    func theLibraryIsFoundByName() throws {
        let game = try folder()
        defer { try? FileManager.default.removeItem(at: game) }
        let managed = game.appendingPathComponent("Game_Data/Managed", isDirectory: true)
        try FileManager.default.createDirectory(at: managed, withIntermediateDirectories: true)
        try Data("not really a PE file".utf8)
            .write(to: managed.appendingPathComponent("PlayFabClientSDK.dll"))
        try Data("x".utf8).write(to: managed.appendingPathComponent("Assembly-CSharp.dll"))

        let found = PlayFab.libraryFiles(in: game)
        #expect(found.map(\.lastPathComponent) == ["PlayFabClientSDK.dll"])

        let evidence = PlayFab.evidence(folder: game)
        #expect(evidence.isPlayFab)
        #expect(evidence.libraries == ["PlayFabClientSDK.dll"])
        // An unreadable library offers no logins, which is not the same as none needed.
        #expect(evidence.logins.isEmpty)
    }

    @Test
    func aGameWithoutPlayFabIsNotPlayFab() throws {
        let game = try folder()
        defer { try? FileManager.default.removeItem(at: game) }
        #expect(!PlayFab.evidence(folder: game).isPlayFab)
        #expect(PlayFab.verdict(PlayFab.evidence(folder: game)) == .notPlayFab)
    }

    @Test
    func aRefusedTicketIsReadFromTheLog() {
        let said = PlayFabLog.parse("""
        PlayFab: LoginWithSteam result: PlayFabError InvalidTicket
        PlayFabError: Steam ticket is not valid
        """)
        #expect(said.lastRun == .ticketRefused)
        #expect(said.line != nil)
    }

    @Test
    func anUnknownTitleIsReadFromTheLog() {
        let said = PlayFabLog.parse("PlayFabError: InvalidTitleId: Title not found\n")
        #expect(said.lastRun == .titleRefused)
    }

    @Test
    func aQuietLogIsNoFailure() {
        let said = PlayFabLog.parse("PlayFab initialised with title 1A2B3\n")
        #expect(said.lastRun == .noFailure)
        #expect(PlayFabLog.parse("nothing to see here\n").lastRun == .none)
    }

    @Test
    func aSteamOnlyGameIsCalledOut() {
        var evidence = PlayFab.Evidence()
        evidence.isPlayFab = true
        evidence.logins = [.steam]
        #expect(PlayFab.verdict(evidence) == .steamOnly)
        // An account that owns the game still has a ticket, so it works there.
        #expect(PlayFab.verdict(evidence, ownsApp: true) == .localLogin)
    }

    @Test
    func aGameWithItsOwnLoginNeedsNothing() {
        var evidence = PlayFab.Evidence()
        evidence.isPlayFab = true
        evidence.logins = [.steam, .customID]
        #expect(evidence.localLogins == [.customID])
        #expect(!evidence.needsSteamTicket)
        #expect(PlayFab.verdict(evidence, ownsApp: false) == .localLogin)
    }

    @Test
    func theLogOutranksTheLoginList() {
        var evidence = PlayFab.Evidence()
        evidence.isPlayFab = true
        evidence.logins = [.customID]
        evidence.lastRun = .ticketRefused
        #expect(PlayFab.verdict(evidence) == .ticketRefused)
        evidence.lastRun = .titleRefused
        #expect(PlayFab.verdict(evidence) == .titleRefused)
    }

    /// The audit has to report what it found, because nothing about PlayFab is a file
    /// repair: the player either needs the ticket warning or does not.
    @Test
    func theAuditReportsPlayFab() throws {
        let game = try folder()
        defer { try? FileManager.default.removeItem(at: game) }
        let launch = game.appendingPathComponent("Game", isDirectory: true)
        try FileManager.default.createDirectory(at: launch, withIntermediateDirectories: true)
        try Data("MZ".utf8).write(to: launch.appendingPathComponent("Game.exe"))
        try Data("not a PE".utf8)
            .write(to: launch.appendingPathComponent("PlayFabClientSDK.dll"))

        let scan = GameScan.read(folder: game, appID: 200, name: "Game")
        let report = FixAudit.run(appID: 200, name: "Game", scan: scan, package: nil)
        #expect(report.findings.contains { $0.code == "OF090" })
        #expect(report.notes.contains { $0.contains("PlayFab") })
    }

    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("playfab-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
