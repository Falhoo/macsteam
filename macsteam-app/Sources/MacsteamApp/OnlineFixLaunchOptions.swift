// OnlineFix's proxy DLLs only load when Wine is told to prefer the copies
// beside the game. The prefix registry has that answer, but NotProton passes
// its own WINEDLLOVERRIDES in the child's environment, and Wine then ignores
// the registry. So the same names go on the game's launch options, where
// NotProton turns NAME=value before %command% into the environment of the
// process that starts Wine.
import AppKit
import Foundation

enum OnlineFixLaunchOptions {

    /// Merges the fix's DLL names into the app's launch options, through Steam
    /// itself so the change survives the client's own config write. Returns true
    /// when Steam accepted it, or when there was nothing new to set.
    static func apply(appID: Int, assignments: [String]) async -> Bool {
        NSLog("OnlineFixLaunch enter app=%d steam=%d", appID, steamIsRunning ? 1 : 0)
        guard !assignments.isEmpty else { return true }
        let current = LaunchOptions.current(appID: appID) ?? "%command%"
        let updated = LaunchOptions.mergingEnvironment(
            "WINEDLLOVERRIDES", entries: assignments, into: current)
        // Steam closed is the easy case: its own file is the right copy, and it
        // reads that file when it next starts.
        if !steamIsRunning {
            let ok = LaunchOptions.set(updated, appID: appID)
            NSLog("OnlineFixLaunch apply app=%d via file ok=%d current=%@ updated=%@",
                  appID, ok ? 1 : 0, current, updated)
            return ok
        }
        // Ask the live UI even when the file already matches. Steam keeps its own
        // copy in memory and writes it back on quit, so a file-only change would
        // otherwise wait for a restart before the next launch saw it.
        let ok = await SteamUICompat.setLaunchOptions(appID: appID, options: updated)
        // The file is written either way: Steam's own copy is what the launch reads,
        // and the file is what everything else — the audit, the launch test, the next
        // install — reads back. Steam writes the same text back on its way out.
        _ = LaunchOptions.set(updated, appID: appID)
        NSLog("OnlineFixLaunch apply app=%d via Steam ok=%d current=%@ updated=%@",
              appID, ok ? 1 : 0, current, updated)
        return ok || (LaunchOptions.current(appID: appID) == updated)
    }

    /// Guarantees the app's launch options carry these names, quitting and starting
    /// Steam when the only way to make the change stick is to do it while it is down.
    ///
    /// Steam keeps its launch options in memory and writes that copy back when it
    /// quits, so a change made to the file underneath a running client is lost. Its
    /// own UI takes the change while it runs — that is tried first — and when Steam
    /// refuses the call, the client is restarted around the write. Callers use this
    /// before a launch, when a few seconds of Steam restarting is harmless and an
    /// unpatched launch is not.
    static func ensure(appID: Int, assignments: [String]) async -> Bool {
        guard !assignments.isEmpty else { return true }
        let current = LaunchOptions.current(appID: appID) ?? "%command%"
        let updated = LaunchOptions.mergingEnvironment(
            "WINEDLLOVERRIDES", entries: assignments, into: current)
        if current == updated { return true }
        if steamIsRunning {
            if await SteamUICompat.setLaunchOptions(appID: appID, options: updated) {
                _ = LaunchOptions.set(updated, appID: appID)
                return true
            }
            // Steam's own copy is what its next launch reads, and the file is only
            // safe to write while the client is down.
            guard !aGameIsRunning() else {
                _ = LaunchOptions.set(updated, appID: appID)
                return false
            }
            _ = Subprocess.run("/usr/bin/open", ["steam://exit"])
            if !(await waitForExit(seconds: 25)) {
                Subprocess.killSteam()
                _ = await waitForExit(seconds: 10)
            }
            let written = LaunchOptions.set(updated, appID: appID)
            _ = Subprocess.run("/usr/bin/open", [Paths.steamApp.path])
            _ = await waitForStart(seconds: 120)
            return written && LaunchOptions.current(appID: appID) == updated
        }
        return LaunchOptions.set(updated, appID: appID)
    }

    /// Takes these names back out when the fix is removed, leaving any other
    /// overrides the player had on the same line.
    static func clear(appID: Int, assignments: [String]) async -> Bool {
        guard !assignments.isEmpty else { return true }
        let current = LaunchOptions.current(appID: appID) ?? "%command%"
        let updated = LaunchOptions.clearingEnvironment(
            "WINEDLLOVERRIDES", entries: assignments, from: current)
        if !steamIsRunning { return LaunchOptions.set(updated, appID: appID) }
        let ok = await SteamUICompat.setLaunchOptions(appID: appID, options: updated)
        if !ok { _ = LaunchOptions.set(updated, appID: appID) }
        return ok
    }

    private static var steamIsRunning: Bool {
        !NSRunningApplication.runningApplications(
            withBundleIdentifier: "com.valvesoftware.steam").isEmpty
    }

    /// A game runs out of `steamapps/common`, so anything started from there means
    /// Steam is in use and must not be quit.
    private static func aGameIsRunning() -> Bool {
        Subprocess.run("/usr/bin/pgrep", ["-f", "steamapps/common/"]).code == 0
    }

    private static func waitForExit(seconds: TimeInterval) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if !steamIsRunning { return true }
            try? await Task.sleep(for: .milliseconds(500))
        }
        return !steamIsRunning
    }

    private static func waitForStart(seconds: TimeInterval) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if steamIsRunning { return true }
            try? await Task.sleep(for: .milliseconds(500))
        }
        return steamIsRunning
    }
}
