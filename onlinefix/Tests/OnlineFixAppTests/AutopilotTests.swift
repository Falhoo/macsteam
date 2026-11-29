import Foundation
import Testing
@testable import OnlineFixApp

/// Reading the answer the autopilot wrote, and only driving games that can be driven.
@Suite struct AutopilotTests {

    private func folder(_ lines: [String]) throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("autopilot-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try lines.joined(separator: "\n").write(to: folder.appendingPathComponent(Autopilot.log),
                                                atomically: true, encoding: .utf8)
        return folder
    }

    @Test func nothingWrittenIsNoAnswer() throws {
        let empty = try folder([])
        #expect(Autopilot.outcome(in: empty) == nil)
    }

    @Test func aRefusalKeepsPhotonsOwnWords() throws {
        let refusal = try folder(["12:00:01 start", "12:00:09 fail CustomAuthenticationFailed",
                                  "12:00:09 fail CustomAuthenticationFailed region=asia"])
        #expect(Autopilot.outcome(in: refusal) == .refused("CustomAuthenticationFailed region=asia"))
        #expect(Autopilot.outcome(in: refusal)?.refusal == "CustomAuthenticationFailed region=asia")
    }

    @Test func authenticatingIsNotARefusal() throws {
        let ok = try folder(["12:00:01 start", "12:00:05 region=eu",
                             "12:00:06 state Authenticating", "12:00:09 ok ConnectedToMasterServer"])
        let outcome = Autopilot.outcome(in: ok)
        #expect(outcome?.isAuthenticated == true)
        #expect(outcome?.isAnswer == true)
        #expect(outcome?.summary.contains("eu") == true)
    }

    @Test func anAuthThatIsAlreadyThereNeedsNoRegion() throws {
        let ok = try folder(["12:00:01 start", "12:00:02 ok already-connected"])
        #expect(Autopilot.outcome(in: ok) == .authenticated(region: ""))
    }

    @Test func aGameThatNeverReachedPhotonIsSilent() throws {
        let quiet = try folder(["12:00:01 start", "12:01:02 fail no-photon"])
        #expect(Autopilot.outcome(in: quiet)?.isAnswer == false)
        #expect(Autopilot.outcome(in: quiet)?.isAuthenticated == false)
    }

    @Test func aTimeoutIsReportedAsOne() throws {
        let stuck = try folder(["12:00:01 start", "12:00:40 fail timeout at ConnectingToMasterServer"])
        #expect(Autopilot.outcome(in: stuck)?.refusal?.hasPrefix("timeout") == true)
    }

    @Test func onlyAMonoPhotonGameUnderWineIsDriven() {
        #expect(Autopilot.canDrive(photonGame: true, managed: true, nativeMacBuild: false))
        // IL2CPP: no Mono to load an assembly into.
        #expect(!Autopilot.canDrive(photonGame: true, managed: false, nativeMacBuild: false))
        // A native Mac build runs no Wine and no Mono either.
        #expect(!Autopilot.canDrive(photonGame: true, managed: true, nativeMacBuild: true))
        // Nothing to ask a game that does not speak Photon.
        #expect(!Autopilot.canDrive(photonGame: false, managed: true, nativeMacBuild: false))
    }

    @Test func theAskFlagIsShortLived() throws {
        let folder = try folder([])
        Autopilot.start(in: folder)
        #expect(Paths.fm.fileExists(atPath: folder.appendingPathComponent(Autopilot.flag).path))
        try "answer".write(to: folder.appendingPathComponent(Autopilot.log), atomically: true,
                           encoding: .utf8)
        Autopilot.finish(in: folder)
        #expect(!Paths.fm.fileExists(atPath: folder.appendingPathComponent(Autopilot.flag).path))
        // The log stays, so a report can quote it; the next run empties it before the
        // game starts, which is what keeps a stale answer from being read.
        #expect(Paths.fm.fileExists(atPath: folder.appendingPathComponent(Autopilot.log).path))
        Autopilot.start(in: folder)
        let emptied = (try? String(contentsOf: folder.appendingPathComponent(Autopilot.log),
                                   encoding: .utf8)) ?? "unreadable"
        #expect(emptied.isEmpty)
    }

    @Test func theShutdownClearsWhatItOwns() throws {
        let folder = try folder([])
        for name in Autopilot.owned {
            try "x".write(to: folder.appendingPathComponent(name), atomically: true,
                          encoding: .utf8)
        }
        Autopilot.forget(in: folder)
        for name in Autopilot.owned {
            #expect(!Paths.fm.fileExists(atPath: folder.appendingPathComponent(name).path))
        }
    }

    @Test func theShimIsNamedAfterTheRuntimeItNeeds() throws {
        // The shim reaches the Mono the game has already loaded, so its dlllist entry
        // has to come after that load — the list is read top to bottom.
        let folder = try folder([])
        let list = ["SteamOverlay64.dll", "OnlineFix64.dll",
                    "MonoBleedingEdge\\EmbedRuntime\\mono-2.0-bdwgc.dll", "Custom.dll"]
            .joined(separator: "\r\n")
        try list.write(to: folder.appendingPathComponent("dlllist.txt"), atomically: true,
                       encoding: .utf8)
        #expect(Autopilot.name(in: folder, launchFolder: folder))
        let lines = try String(contentsOf: folder.appendingPathComponent("dlllist.txt"),
                               encoding: .utf8)
            .replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n")
        let mono = try #require(lines.firstIndex(of:
            "MonoBleedingEdge\\EmbedRuntime\\mono-2.0-bdwgc.dll"))
        let shim = try #require(lines.firstIndex(of: Autopilot.dll))
        #expect(shim > mono)
        // Naming it twice would load the shim twice.
        #expect(!Autopilot.name(in: folder, launchFolder: folder))
    }

    // MARK: - Their master server

    @Test func aGameOnTheirSharedAppIsPointedAtTheirMaster() throws {
        let folder = try folder([])
        #expect(PhotonMaster.apply(in: folder))
        #expect(PhotonMaster.address(in: folder)?.host == "photonmaster.online-fix.me")
        #expect(PhotonMaster.address(in: folder)?.port == 5058)
        // One line, and nothing else: the region comes from their master's own list.
        let written = try String(contentsOf: folder.appendingPathComponent(PhotonMaster.file),
                                 encoding: .utf8)
        #expect(written == "photonmaster.online-fix.me:5058")
        // A second install says nothing new about it.
        #expect(!PhotonMaster.apply(in: folder))
        PhotonMaster.remove(from: folder)
        #expect(PhotonMaster.address(in: folder) == nil)
    }

    /// Only a game patched onto their own two apps gets their master: it hosts no
    /// other app id, and answers the rest with `InvalidRegion`.
    @Test func onlyAGameOnTheirSharedAppIsRerouted() {
        #expect(PhotonMaster.applies(ids: PhotonIDs.shared))
        #expect(PhotonMaster.applies(ids: [PhotonIDs.realtime]))
        #expect(PhotonMaster.applies(ids: PhotonIDs.shared.map { $0.uppercased() }))
        // The game's own pair exists on Photon's network, so it stays there.
        #expect(!PhotonMaster.applies(ids: [PhotonIDs.gamesOwnRealtime,
                                            PhotonIDs.gamesOwnVoice]))
        #expect(!PhotonMaster.applies(ids: [PhotonIDs.realtime, PhotonIDs.gamesOwnVoice]))
        // Nothing patched: nothing to reroute.
        #expect(!PhotonMaster.applies(ids: []))
    }

    /// Their master names its regions after its own two apps, and turns away anything
    /// else with `InvalidRegion`. That is the answer a mis-set app id gets.
    @Test func theirMastersRegionRefusalIsItsOwnFailure() {
        let evidence = PhotonLog.classify(
            message: "InvalidRegion", returnCode: 32756,
            text: "OperationResponse 230: ReturnCode: 32756 ()")
        #expect(evidence == .regionRefused)
        #expect(!PhotonAuth.modes(in: URL(fileURLWithPath: "/tmp")).isEmpty
                ? PhotonAuth.nextMode(after: evidence, current: .custom,
                                      in: URL(fileURLWithPath: "/tmp")) == nil
                : true)
    }

    /// A lobby joined is worth saying: it is one step past being let in, and it is
    /// what a friend joins.
    @Test func aJoinedLobbyIsSaid() throws {
        let folder = try folder([])
        try Autopilot.log.write(to: folder.appendingPathComponent(Autopilot.log),
                                atomically: true, encoding: .utf8)
        let written = """
        09:00:01 start base=S:\\game
        09:00:05 ok ConnectedToMasterServer room=ok
        """
        try written.write(to: folder.appendingPathComponent(Autopilot.log),
                          atomically: true, encoding: .utf8)
        let outcome = try #require(Autopilot.outcome(in: folder))
        #expect(outcome.isAuthenticated)
        #expect(outcome.summary.contains("lobby"))
        // A room that could not be made is a detail, not a verdict.
        try """
        09:00:01 start base=S:\\game
        09:00:05 ok ConnectedToMasterServer room=fail room-timeout
        """.write(to: folder.appendingPathComponent(Autopilot.log), atomically: true,
                  encoding: .utf8)
        let plain = try #require(Autopilot.outcome(in: folder))
        #expect(plain.isAuthenticated)
        #expect(!plain.summary.contains("lobby"))
    }

    @Test func theAddressIsReadBackTheWayItWasWritten() throws {
        let folder = try folder([])
        try PhotonMaster.address.write(to: folder.appendingPathComponent(PhotonMaster.file),
                                       atomically: true, encoding: .utf8)
        let address = try #require(PhotonMaster.address(in: folder))
        #expect(address.host == PhotonMaster.host)
        #expect(address.port == PhotonMaster.port)
    }
}
