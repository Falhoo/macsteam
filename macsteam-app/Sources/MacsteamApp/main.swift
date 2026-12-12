import AppKit
import Dispatch
import Darwin
import NotProtonApp
import OnlineFixApp

// NotProton can be started by Steam with command-line flags (rebuild a game's prefix, remove
// everything). This handles those and exits; for a normal launch it returns straight away.
NotProtonLaunch.handleCommandLineModes()

// Headless save sync, run by macSteam inside Steam: --cloud-sync push|pull.
if let index = CommandLine.arguments.firstIndex(of: "--cloud-sync") {
    let direction = CommandLine.arguments.count > index + 1
        ? CommandLine.arguments[index + 1] : "push"
    exit(CloudSync.run(direction: direction))
}

// Writes the OnlineFix Manager's list and toggles into config.yaml, then exits.
if CommandLine.arguments.contains("--onlinefix-sync") {
    exit(OnlineFixSync.run())
}

// Takes OnlineFix out and leaves macSteam and NotProton in place: its manager state,
// its section in config.yaml, its dylib and environment keys, and the files and
// Photon patches it put in the games' folders. --keep-gamefiles leaves those files so
// another attempt needs no download. This is what scripts/onlinefix-lab.sh calls.
if CommandLine.arguments.contains("--uninstall-onlinefix") {
    exit(OnlineFixCommand.uninstall(
        keepGameFiles: CommandLine.arguments.contains("--keep-gamefiles")))
}

// Installs the OnlineFix fix for one AppID without the window, for the lab:
// --onlinefix-install <appid> [--name <name>].
if let index = CommandLine.arguments.firstIndex(of: "--onlinefix-install"),
   CommandLine.arguments.count > index + 1,
   let appID = Int(CommandLine.arguments[index + 1]) {
    var name = ""
    if let nameIndex = CommandLine.arguments.firstIndex(of: "--name"),
       CommandLine.arguments.count > nameIndex + 1 {
        name = CommandLine.arguments[nameIndex + 1]
    }
    Task { @MainActor in
        let code = await OnlineFixCommand.install(appID: appID, name: name)
        // The window writes the routing into config.yaml after an install; do the same
        // here, so a script's game launches routed on its first try.
        if code == 0 { _ = OnlineFixSync.run() }
        exit(code)
    }
    dispatchMain()
}

// Reads the Photon app ids a game carries and says what the automatic patch would do
// with them, writing nothing: --photon-ids <appid> [--name <name>]. This is the lab's
// read-only check, so a game whose id is not found shows up before a fix is installed.
if let index = CommandLine.arguments.firstIndex(of: "--photon-ids"),
   CommandLine.arguments.count > index + 1,
   let appID = Int(CommandLine.arguments[index + 1]) {
    var name = ""
    if let nameIndex = CommandLine.arguments.firstIndex(of: "--name"),
       CommandLine.arguments.count > nameIndex + 1 {
        name = CommandLine.arguments[nameIndex + 1]
    }
    exit(OnlineFixCommand.photonIDs(appID: appID, name: name))
}

// Reports what a game and a fix package need, writing nothing:
// --onlinefix-diagnose <appid> [--name <name>].
if let index = CommandLine.arguments.firstIndex(of: "--onlinefix-diagnose"),
   CommandLine.arguments.count > index + 1,
   let appID = Int(CommandLine.arguments[index + 1]) {
    var name = ""
    if let nameIndex = CommandLine.arguments.firstIndex(of: "--name"),
       CommandLine.arguments.count > nameIndex + 1 {
        name = CommandLine.arguments[nameIndex + 1]
    }
    exit(OnlineFixCommand.diagnose(appID: appID, name: name))
}

// Puts one game back the way its fix pack found it, then rewrites the routing:
// --onlinefix-uninstall <appid> [--name <name>].
if let index = CommandLine.arguments.firstIndex(of: "--onlinefix-uninstall"),
   CommandLine.arguments.count > index + 1,
   let appID = Int(CommandLine.arguments[index + 1]) {
    var name = ""
    if let nameIndex = CommandLine.arguments.firstIndex(of: "--name"),
       CommandLine.arguments.count > nameIndex + 1 {
        name = CommandLine.arguments[nameIndex + 1]
    }
    let removed = MainActor.assumeIsolated {
        OnlineFixCommand.uninstallGame(appID: appID, name: name)
    }
    guard removed == 0 else { exit(removed) }
    exit(OnlineFixSync.run())
}

// Keeps a game's own Steam API and relies on the routing, for a game whose fix loader
// never opens it: --onlinefix-routing-only <appid>.
if let index = CommandLine.arguments.firstIndex(of: "--onlinefix-routing-only"),
   CommandLine.arguments.count > index + 1,
   let appID = Int(CommandLine.arguments[index + 1]) {
    exit(OnlineFixCommand.routingOnly(appID: appID))
}

// Launches a game through Steam and reports whether its window appeared, which is the
// only proof that a fix actually runs it: --onlinefix-probe <appid> [--seconds N].
if let index = CommandLine.arguments.firstIndex(of: "--onlinefix-probe"),
   CommandLine.arguments.count > index + 1,
   let appID = Int(CommandLine.arguments[index + 1]) {
    var seconds: Double = 75
    if let secondsIndex = CommandLine.arguments.firstIndex(of: "--seconds"),
       CommandLine.arguments.count > secondsIndex + 1,
       let value = Double(CommandLine.arguments[secondsIndex + 1]) {
        seconds = value
    }
    var settle: Double = 0
    if let settleIndex = CommandLine.arguments.firstIndex(of: "--settle"),
       CommandLine.arguments.count > settleIndex + 1,
       let value = Double(CommandLine.arguments[settleIndex + 1]) {
        settle = value
    }
    exit(OnlineFixCommand.probe(appID: appID, seconds: seconds, settle: settle))
}

// The install test without a window: --onlinefix-test <appid> [--seconds N]
// [--settle N] [--repair]. It launches once, reads the failure, and with --repair
// applies one known-safe fix and tests once more.
if let index = CommandLine.arguments.firstIndex(of: "--onlinefix-test"),
   CommandLine.arguments.count > index + 1,
   let appID = Int(CommandLine.arguments[index + 1]) {
    var seconds: Double = 120
    if let secondsIndex = CommandLine.arguments.firstIndex(of: "--seconds"),
       CommandLine.arguments.count > secondsIndex + 1,
       let value = Double(CommandLine.arguments[secondsIndex + 1]) {
        seconds = value
    }
    var settle: Double = 12
    if let settleIndex = CommandLine.arguments.firstIndex(of: "--settle"),
       CommandLine.arguments.count > settleIndex + 1,
       let value = Double(CommandLine.arguments[settleIndex + 1]) {
        settle = value
    }
    var name = ""
    if let nameIndex = CommandLine.arguments.firstIndex(of: "--name"),
       CommandLine.arguments.count > nameIndex + 1 {
        name = CommandLine.arguments[nameIndex + 1]
    }
    var code: Int32 = 1
    Task { @MainActor in
        code = await OnlineFixCommand.test(appID: appID, name: name, seconds: seconds,
                                           settle: settle,
                                           repair: CommandLine.arguments.contains("--repair"))
        CFRunLoopStop(CFRunLoopGetMain())
    }
    CFRunLoopRun()
    exit(code)
}

// Reads a Mac build and says what the OnlineFix patch would do with it. Nothing
// is written without --apply: --onlinefix-mac-patch <folder> [--apply] [--off].
if let index = CommandLine.arguments.firstIndex(of: "--onlinefix-mac-patch"),
   CommandLine.arguments.count > index + 1 {
    let folder = URL(fileURLWithPath: CommandLine.arguments[index + 1])
    exit(OnlineFixCommand.macPatch(
        folder: folder,
        apply: CommandLine.arguments.contains("--apply"),
        off: CommandLine.arguments.contains("--off")))
}

// Reads the auth type a game's Photon assembly sends, and what the patch would make
// it: --onlinefix-photon-auth <appid> [--name <name>] [--folder <path>] [--apply|--off].
if let index = CommandLine.arguments.firstIndex(of: "--onlinefix-photon-auth"),
   CommandLine.arguments.count > index + 1,
   let appID = Int(CommandLine.arguments[index + 1]) {
    var name = ""
    if let nameIndex = CommandLine.arguments.firstIndex(of: "--name"),
       CommandLine.arguments.count > nameIndex + 1 {
        name = CommandLine.arguments[nameIndex + 1]
    }
    var folder: URL?
    if let folderIndex = CommandLine.arguments.firstIndex(of: "--folder"),
       CommandLine.arguments.count > folderIndex + 1 {
        folder = URL(fileURLWithPath: CommandLine.arguments[folderIndex + 1])
    }
    exit(OnlineFixCommand.photonAuth(
        appID: appID, name: name, folder: folder,
        apply: CommandLine.arguments.contains("--apply"),
        off: CommandLine.arguments.contains("--off"),
        strip: CommandLine.arguments.contains("--strip")))
}

// Reads every piece of Photon evidence and says which route it selects, writing
// nothing: --onlinefix-photon-audit <appid> [--name <name>].
if let index = CommandLine.arguments.firstIndex(of: "--onlinefix-photon-audit"),
   CommandLine.arguments.count > index + 1,
   let appID = Int(CommandLine.arguments[index + 1]) {
    var name = ""
    if let nameIndex = CommandLine.arguments.firstIndex(of: "--name"),
       CommandLine.arguments.count > nameIndex + 1 {
        name = CommandLine.arguments[nameIndex + 1]
    }
    var folder: URL?
    if let folderIndex = CommandLine.arguments.firstIndex(of: "--folder"),
       CommandLine.arguments.count > folderIndex + 1 {
        folder = URL(fileURLWithPath: CommandLine.arguments[folderIndex + 1])
    }
    exit(OnlineFixCommand.photonAudit(appID: appID, name: name, folder: folder))
}

// Reads the game's own log and says what Photon made of its last connection:
// --onlinefix-photon <appid> [--name <name>]. Read only.
if let index = CommandLine.arguments.firstIndex(of: "--onlinefix-photon"),
   CommandLine.arguments.count > index + 1,
   let appID = Int(CommandLine.arguments[index + 1]) {
    var name = ""
    if let nameIndex = CommandLine.arguments.firstIndex(of: "--name"),
       CommandLine.arguments.count > nameIndex + 1 {
        name = CommandLine.arguments[nameIndex + 1]
    }
    exit(OnlineFixCommand.photon(appID: appID, name: name))
}

// Puts the complete BepInEx chain into a Photon game that already has its fix:
// --onlinefix-photon-chain <appid> [--name <name>].
if let index = CommandLine.arguments.firstIndex(of: "--onlinefix-photon-chain"),
   CommandLine.arguments.count > index + 1,
   let appID = Int(CommandLine.arguments[index + 1]) {
    var name = ""
    if let nameIndex = CommandLine.arguments.firstIndex(of: "--name"),
       CommandLine.arguments.count > nameIndex + 1 {
        name = CommandLine.arguments[nameIndex + 1]
    }
    exit(OnlineFixCommand.photonChain(appID: appID, name: name))
}

// Replaces the Photon app id a game carries with OnlineFix's, so it meets the other
// copies on OnlineFix's Photon app: --photon-swap <appid> [--id <guid>].
if let index = CommandLine.arguments.firstIndex(of: "--photon-swap"),
   CommandLine.arguments.count > index + 1,
   let appID = Int(CommandLine.arguments[index + 1]) {
    var id = ""
    if let idIndex = CommandLine.arguments.firstIndex(of: "--id"),
       CommandLine.arguments.count > idIndex + 1 {
        id = CommandLine.arguments[idIndex + 1]
    }
    exit(OnlineFixCommand.photonSwap(appID: appID, id: id))
}

// Puts back whatever a fix pack says has changed, for one game or all of them:
// --onlinefix-repair <appid> | --onlinefix-repair --all.
if CommandLine.arguments.contains("--onlinefix-repair") {
    if CommandLine.arguments.contains("--all") {
        exit(OnlineFixCommand.repair())
    }
    if let index = CommandLine.arguments.firstIndex(of: "--onlinefix-repair"),
       CommandLine.arguments.count > index + 1,
       let appID = Int(CommandLine.arguments[index + 1]) {
        exit(OnlineFixCommand.repair(appID: appID))
    }
    exit(OnlineFixCommand.repair())
}

// Installs (or updates) CloudRedirect's runtime in Steam and exits.
if CommandLine.arguments.contains("--install-cloud-redirect") {
    do {
        try CloudRedirectRuntime.install()
        exit(EXIT_SUCCESS)
    } catch {
        FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
        exit(EXIT_FAILURE)
    }
}

// The Install page's CrossOver step, for the command line: activate an install
// that is already there. The download belongs to the window, where it can ask.
func activateCrossOver() {
    let done = DispatchSemaphore(value: 0)
    Task {
        await CrossOverCrack.activateIfNeeded()
        done.signal()
    }
    _ = done.wait(timeout: .now() + 120)
}

// Runs the same install the Install page does, without the window: deploy the
// bundled dylib, CloudRedirect and OnlineFix, write the injection list. Steam is
// restarted by the installer.
if CommandLine.arguments.contains("--install") {
    guard let dylib = Bundle.main.url(forResource: "macsteam", withExtension: "dylib") else {
        FileHandle.standardError.write(Data("macsteam.dylib is missing from this app.\n".utf8))
        exit(EXIT_FAILURE)
    }
    activateCrossOver()
    // The Install page puts NotProton in first (it sets up Steam and the CrossOver tool),
    // then adds macSteam alongside it. Without the window the same order applies.
    // dispatchMain keeps the main queue draining: NotProton's install hands work back to the
    // main actor between steps, and a blocked main thread would freeze it half way.
    Task { @MainActor in
        let notProton = await NotProtonEmbed.installIntoSteam()
        print("NotProton: \(notProton.message)")
        guard notProton.succeeded else { exit(EXIT_FAILURE) }
        do {
            try SteamInstaller.install(sourceDylib: dylib)
            print("Installed macSteam into /Applications/Steam.app")
            exit(EXIT_SUCCESS)
        } catch {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
            exit(EXIT_FAILURE)
        }
    }
    dispatchMain()
}

if CommandLine.arguments.contains("--hubcap-store-bridge") {
    // Do not create NSApplication here: registering the invisible helper with
    // Launch Services makes it look like the config window is already open.
    let bridge = HubcapStoreBridge()
    Task { await bridge.run(); exit(EXIT_SUCCESS) }
    dispatchMain()
} else if CommandLine.arguments.contains("--diagnose-playing") {
    // Read-only: what does Steam report as the running game, and under what name?
    Task { exit(await SteamPlayingDiagnostic.run()) }
    dispatchMain()
} else {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.regular)
    if #available(macOS 14, *) {
        app.activate()
    } else {
        app.activate(ignoringOtherApps: true)
    }
    app.run()
}
