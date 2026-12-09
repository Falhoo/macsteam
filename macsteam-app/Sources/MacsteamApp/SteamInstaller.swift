// Steam.app installer
import Foundation

enum SteamInstaller {

    enum Status: Equatable {
        case notInstalled          // pristine Valve bundle
        case installed             // macsteam injected, runtime stripped
        case outdated(bundled: String, deployed: String) // dylib needs update
        case needsOnlineFix        // macSteam is in, its separate OnlineFix dylib is not
        case steamMissing          // /Applications/Steam.app absent
        case foreign               // patched by something else (unknown state)
    }

    struct PermissionDenied: Error {}

    // MARK: - Status

    static func status() -> Status {
        let fm = FileManager.default
        guard fm.fileExists(atPath: Paths.steamApp.path) else { return .steamMissing }

        let dylibPresent = fm.fileExists(atPath: Paths.steamAppInjectedDylib.path)
        let insertsUs = insertedLibraries().contains(Paths.steamAppInjectedDylib.path)

        if dylibPresent && insertsUs {
            let bundled = bundledDylibVersion()
            let deployed = deployedDylibVersion()
            if let bundled, let deployed, bundled != deployed {
                return .outdated(bundled: bundled, deployed: deployed)
            }
            // OnlineFix routing is part of macsteam.dylib, so a Steam.app from an
            // older build just needs Install run again.
            return .installed
        }
        if lsEnvironmentInsert() != nil { return .foreign }
        return .notInstalled
    }

    /// Steam replaces its own bundle when it updates the client, and the replacement
    /// carries neither macSteam's dylib nor the injection list: the app looks installed
    /// but nothing is loaded, and every game runs without the fixes. A version file left
    /// behind by an earlier install is the evidence that this bundle used to carry us,
    /// so the install is put back without asking.
    @discardableResult
    static func repairIfReplaced() -> Bool {
        guard deployedDylibVersion() != nil else { return false }
        // Missing file, or present but no longer named in the injection list. Asking
        // status() would also stop at .foreign, which is what a bundle whose plist
        // still names a dylib that is gone looks like.
        let present = FileManager.default.fileExists(atPath: Paths.steamAppInjectedDylib.path)
        guard !present || !insertedLibraries().contains(Paths.steamAppInjectedDylib.path) else { return false }
        guard let dylib = Bundle.main.url(forResource: "macsteam", withExtension: "dylib") else { return false }
        do {
            // NotProton's dylib goes back first, so the injection list written by the
            // install below can name it again instead of dropping it as missing.
            restoreNotProtonDylib()
            try install(sourceDylib: dylib)
            AppLog.write("Steam was replaced by an update; macSteam is injected again.", category: "install")
            return true
        } catch {
            AppLog.write("Steam was replaced by an update and the repair failed: \(error.localizedDescription)", category: "install")
            return false
        }
    }

    /// Puts NotProton's dylib back after Steam replaced its bundle. The copy comes
    /// from the payload the app ships, which is also what NotProton's build record
    /// describes, so its own checks stay satisfied.
    private static func restoreNotProtonDylib() {
        let fm = FileManager.default
        let destination = Paths.steamApp.appendingPathComponent("Contents/MacOS/notproton.dylib")
        guard !fm.fileExists(atPath: destination.path) else { return }
        guard let source = Bundle.main.url(forResource: "payload/notproton", withExtension: "dylib")
                ?? notProtonPayloadDylib() else { return }
        try? fm.removeItem(at: destination)
        guard (try? fm.copyItem(at: source, to: destination)) != nil else { return }
        _ = Subprocess.run("/usr/bin/codesign", ["-f", "-s", "-", destination.path])
    }

    private static func notProtonPayloadDylib() -> URL? {
        guard let bundle = Bundle.main.url(forResource: "NotProtonApp_NotProtonApp", withExtension: "bundle") else {
            return nil
        }
        let candidate = bundle.appendingPathComponent("Contents/Resources/payload/notproton.dylib")
        return FileManager.default.fileExists(atPath: candidate.path) ? candidate : nil
    }


    /// The install again, as root. Only the steps that write into Steam.app are
    /// repeated here; the parts that write to the player's own folders already work.
    private static func installElevated(sourceDylib: URL) throws {
        let fm = FileManager.default
        Subprocess.killSteam()

        let notproton = notProtonPayloadDylib()
        let cloud = Paths.steamAppCloudRedirectDylib
        let cloudSource = Bundle.main.url(forResource: "cloud_redirect", withExtension: "dylib")
        let onlinefixSource = bundledOnlineFixDylib()

        restoreNotProtonDylib()
        if let cloudSource, !fm.fileExists(atPath: cloud.path) {
            try? fm.copyItem(at: cloudSource, to: cloud)
        }

        // Paths are written into the script rather than passed to it: "do shell script
        // ... with administrator privileges" re-quotes its command, and quoted
        // arguments do not survive that.
        let mac = sourceDylib.path
        var copies = ["cp -f \"\(mac)\" /Applications/Steam.app/Contents/MacOS/macsteam.dylib"]
        if let cloudSource { copies.append("cp -f \"\(cloudSource.path)\" /Applications/Steam.app/Contents/MacOS/cloud_redirect.dylib") }
        if let onlinefixSource { copies.append("cp -f \"\(onlinefixSource.path)\" /Applications/Steam.app/Contents/MacOS/onlinefix.dylib") }
        if let notproton { copies.append("cp -f \"\(notproton.path)\" /Applications/Steam.app/Contents/MacOS/notproton.dylib") }
        copies.append("for f in /Applications/Steam.app/Contents/MacOS/*.dylib; do /usr/bin/codesign -f -s - \"$f\"; done")

        let plist = Paths.steamAppInfoPlist.path
        let insert = (copyOrder(cloud: cloudSource != nil, onlinefix: onlinefixSource != nil,
                                notproton: notproton != nil)).joined(separator: ":")
        var plistLines: [String] = []
        for (key, value) in [("DYLD_INSERT_LIBRARIES", insert),
                              ("ONLINEFIX_SIG", Paths.onlineFixRuntimeDir.path),
                              ("ONLINEFIX_CONFIG", Paths.onlineFixRoutingFile.path),
                              ("ONLINEFIX_LOG", Paths.onlineFixLogFile.path)] {
            plistLines.append("/usr/libexec/PlistBuddy -c 'Delete :LSEnvironment:\(key)' \"\(plist)\" >/dev/null 2>&1 || true")
            plistLines.append("/usr/libexec/PlistBuddy -c 'Add :LSEnvironment:\(key) string \(value)' \"\(plist)\"")
        }
        plistLines.append("/usr/bin/codesign -f -s - \"/Applications/Steam.app/Contents/MacOS/steam_osx\"")
        plistLines.append("/usr/bin/codesign -f -s - \"/Applications/Steam.app\"")

        let script = (["#!/bin/sh", "set -e"] + copies + plistLines).joined(separator: "\n") + "\n"
        let file = FileManager.default.temporaryDirectory.appending(path: "macsteam-install-\(UUID().uuidString).sh")
        try script.write(to: file, atomically: true, encoding: .utf8)
        try? Paths.ensureDir(Paths.configDir)
        try? script.write(to: Paths.configDir.appendingPathComponent("install.sh"), atomically: true, encoding: .utf8)
        defer { try? fm.removeItem(at: file) }

        let command = "do shell script \"sh \(file.path)\" with administrator privileges"
        AppLog.write("elevated command: \(command)", category: "install")
        let result = Subprocess.run("/usr/bin/osascript", [
            "-e", "do shell script \"sh \(file.path)\" with administrator privileges",
        ])
        if result.code != 0 {
            throw StepFailure(step: "Install as administrator", detail: result.stderr)
        }

        if let version = bundledDylibVersion() {
            try? Paths.ensureDir(Paths.configDir)
            try? version.write(to: Paths.configDir.appendingPathComponent("dylib.version"),
                               atomically: true, encoding: .utf8)
        }
        try? writeUpdateBlock()
        registerBundle()
    }

    private static func copyOrder(cloud: Bool, onlinefix: Bool, notproton: Bool) -> [String] {
        // The insertion list in the order the dylibs have to load: macSteam first,
        // CloudRedirect's runtime next, NotProton's dylib last.
        var order = ["/Applications/Steam.app/Contents/MacOS/macsteam.dylib"]
        if cloud { order.append("/Applications/Steam.app/Contents/MacOS/cloud_redirect.dylib") }
        if onlinefix { order.append("/Applications/Steam.app/Contents/MacOS/onlinefix.dylib") }
        if notproton { order.append("/Applications/Steam.app/Contents/MacOS/notproton.dylib") }
        return order
    }

    static func bundledDylibVersion() -> String? {
        guard let url = Bundle.main.url(forResource: "macsteam.dylib", withExtension: "version") else {
            return nil
        }
        return try? String(contentsOf: url, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func deployedDylibVersion() -> String? {
        let url = Paths.configDir.appendingPathComponent("dylib.version")
        return try? String(contentsOf: url, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func updateBlockEnabled() -> Bool {
        FileManager.default.fileExists(atPath: Paths.steamCfgRoot.path)
    }

    // MARK: - Install

    static func install(sourceDylib: URL) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: Paths.steamApp.path) else {
            throw StepFailure(step: "Locate Steam", detail: "/Applications/Steam.app not found. Install Steam first.")
        }
        guard fm.fileExists(atPath: sourceDylib.path) else {
            throw StepFailure(step: "Locate payload", detail: "Bundled macsteam.dylib is missing.")
        }
        // App Management permission follows the app's signature, so a freshly built
        // macSteam loses it and cannot write the bundle at all. Root is not subject to
        // that check, so the same copies, plist writes and signatures run through an
        // authorised shell instead of the install failing outright.
        do {
            try ensureModifiable()
        } catch is PermissionDenied {
            try installElevated(sourceDylib: sourceDylib)
            return
        }

        Subprocess.killSteam()
        // A Steam update removes NotProton's dylib along with everything else; it
        // belongs in the injection list this install writes, so put it back first.
        restoreNotProtonDylib()

        do {
            if fm.fileExists(atPath: Paths.steamAppInjectedDylib.path) {
                try fm.removeItem(at: Paths.steamAppInjectedDylib)
            }
            try fm.copyItem(at: sourceDylib, to: Paths.steamAppInjectedDylib)

            // Write the deployed version so update checks can compare against it.
            if let version = bundledDylibVersion() {
                try? Paths.ensureDir(Paths.configDir)
                let versionFile = Paths.configDir.appendingPathComponent("dylib.version")
                try? version.write(to: versionFile, atomically: true, encoding: .utf8)
            }
        } catch {
            throw StepFailure(step: "Copy payload", detail: error.localizedDescription)
        }

        try deploySignatures()
        try CloudRedirectRuntime.install()
        try deployOnlineFix()
        _ = CloudRedirect.configure()

        try plistSet(":LSEnvironment:DYLD_INSERT_LIBRARIES", mergedInsertList())
        try configureOnlineFixEnvironment()

        // Sign inner-to-outer so each seal covers the one below.
        try adhocSign(Paths.steamAppInjectedDylib)
        try adhocSign(Paths.steamAppExecutable)
        try adhocSign(Paths.steamApp)

        try writeUpdateBlock()

        registerBundle()
    }

    // MARK: - Update block (steam.cfg)

    static func writeUpdateBlock() throws {
        let body = "BootStrapperInhibitUpdateOnLaunch=enable\n"
        for url in [Paths.steamCfgRoot, Paths.steamCfgInner] {
            do {
                try Paths.ensureDir(url.deletingLastPathComponent())
                try body.write(to: url, atomically: true, encoding: .utf8)
            } catch {
                if url == Paths.steamCfgRoot {
                    throw StepFailure(step: "Write steam.cfg", detail: error.localizedDescription)
                }
            }
        }
    }

    static func enableUpdateBlock() throws {
        try writeUpdateBlock()
    }

    static func disableUpdateBlock() throws {
        let fm = FileManager.default
        for url in [Paths.steamCfgRoot, Paths.steamCfgInner] where fm.fileExists(atPath: url.path) {
            try fm.removeItem(at: url)
        }
    }

    // MARK: - LSEnvironment read

    static func lsEnvironmentInsert() -> String? {
        let out = Subprocess.run("/usr/libexec/PlistBuddy",
                      ["-c", "Print :LSEnvironment:DYLD_INSERT_LIBRARIES", Paths.steamAppInfoPlist.path])
        guard out.code == 0 else { return nil }
        let v = out.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return v.isEmpty ? nil : v
    }

    private static func insertedLibraries() -> [String] {
        lsEnvironmentInsert()?.split(separator: ":").map(String.init) ?? []
    }

    private static func mergedInsertList() -> String {
        // macSteam's dylib first, then CloudRedirect's runtime, then anything else
        // already in the list (NotProton's dylib, for the combined app).
        // onlinefix.dylib is deliberately not injected: its hook on Steam's launch
        // path did not survive alongside the other dylibs, so OnlineFix routing
        // lives inside macsteam.dylib again.
        // NotProton's dylib is named outright as well: after a Steam update it came
        // back to the bundle but was not in the list any more, and "keep what the list
        // already has" cannot reintroduce it.
        let notproton = Paths.steamApp.appendingPathComponent("Contents/MacOS/notproton.dylib")
        let ours = [Paths.steamAppInjectedDylib,
                    Paths.steamAppCloudRedirectDylib,
                    notproton]
            .map(\.path)
            .filter { FileManager.default.fileExists(atPath: $0) }
        let existing = insertedLibraries().filter {
            !ours.contains($0)
                && $0 != Paths.steamAppOnlineFixDylib.path
                && FileManager.default.fileExists(atPath: $0)
        }
        return (ours + existing).joined(separator: ":")
    }

    // MARK: - Shell primitives

    private static func plistSet(_ keyPath: String, _ value: String) throws {
        let set = Subprocess.run("/usr/libexec/PlistBuddy",
                      ["-c", "Set \(keyPath) \(value)", Paths.steamAppInfoPlist.path])
        if set.code != 0 {
            let add = Subprocess.run("/usr/libexec/PlistBuddy",
                          ["-c", "Add \(keyPath) string \(value)", Paths.steamAppInfoPlist.path])
            if add.code != 0 {
                throw StepFailure(step: "Patch Info.plist", detail: add.stderr.isEmpty ? set.stderr : add.stderr)
            }
        }
    }

    private static func adhocSign(_ url: URL) throws {
        let out = Subprocess.run("/usr/bin/codesign", ["-f", "-s", "-", url.path])
        if out.code != 0 {
            throw StepFailure(step: "Sign \(url.lastPathComponent)", detail: out.stderr)
        }
    }

    private static func registerBundle() {
        let lsregister = "/System/Library/Frameworks/CoreServices.framework/Frameworks/"
            + "LaunchServices.framework/Support/lsregister"
        _ = Subprocess.run(lsregister, ["-f", Paths.steamApp.path])
    }

    /// OnlineFix's dylib and the per-build profiles it resolves its hooks from.
    /// Bundled by scripts/build-onlinefix.sh; absent in builds that skip it.
    static func bundledOnlineFixDylib() -> URL? {
        Bundle.main.resourceURL?.appendingPathComponent("onlinefix.dylib")
    }

    private static func onlineFixInjected() -> Bool {
        FileManager.default.fileExists(atPath: Paths.steamAppOnlineFixDylib.path)
            && insertedLibraries().contains(Paths.steamAppOnlineFixDylib.path)
    }

    /// Puts OnlineFix's dylib in Steam.app beside macSteam's. It is a separate
    /// injection, not part of macsteam.dylib: it owns its own hooks, game list and
    /// signature profiles, and can be updated or removed on its own.
    static func deployOnlineFix() throws {
        let fm = FileManager.default
        guard let bundled = bundledOnlineFixDylib(),
              fm.fileExists(atPath: bundled.path) else { return }

        let dest = Paths.steamAppOnlineFixDylib
        if fm.fileExists(atPath: dest.path) {
            try fm.removeItem(at: dest)
        }
        try fm.copyItem(at: bundled, to: dest)
        try adhocSign(dest)
        try deployOnlineFixProfiles()
    }

    /// The runtime folder the dylib points at with ONLINEFIX_SIG, one JSON per
    /// Steam build it knows.
    private static func deployOnlineFixProfiles() throws {
        let fm = FileManager.default
        guard let resources = Bundle.main.resourceURL else { return }
        let source = resources.appendingPathComponent("runtime", isDirectory: true)
        let profiles = (try? fm.contentsOfDirectory(at: source, includingPropertiesForKeys: nil))?
            .filter { $0.pathExtension == "json" } ?? []
        guard !profiles.isEmpty else { return }

        try Paths.ensureDir(Paths.onlineFixRuntimeDir)
        for profile in profiles {
            let target = Paths.onlineFixRuntimeDir.appendingPathComponent(profile.lastPathComponent)
            if fm.fileExists(atPath: target.path) {
                try fm.removeItem(at: target)
            }
            try fm.copyItem(at: profile, to: target)
        }
    }

    /// ONLINEFIX_SIG/CONFIG/LOG travel to Steam in LSEnvironment, the same way the
    /// injection list does, so a Finder launch sees them too.
    private static func configureOnlineFixEnvironment() throws {
        guard bundledOnlineFixDylib() != nil else { return }
        try Paths.ensureDir(Paths.onlineFixSupportDir)
        try Paths.ensureDir(Paths.onlineFixRuntimeDir)
        // CONFIG is the routed subset, not the manager's whole list: a game set
        // to keep its real AppID must reach Steam as itself.
        OnlineFixRoutingFile.writeFromManager()
        try plistSet(":LSEnvironment:ONLINEFIX_SIG", Paths.onlineFixRuntimeDir.path)
        try plistSet(":LSEnvironment:ONLINEFIX_CONFIG", Paths.onlineFixRoutingFile.path)
        try plistSet(":LSEnvironment:ONLINEFIX_LOG", Paths.onlineFixLogFile.path)
    }

    // MARK: - Signatures


    private static func deploySignatures() throws {
        guard let bundledSigs = Bundle.main.url(forResource: "signatures", withExtension: nil) else {
            throw StepFailure(step: "Deploy signatures", detail: "Bundled signatures missing from app.")
        }
        let dest = Paths.signaturesDir
        let fm = FileManager.default
        if fm.fileExists(atPath: dest.path) {
            try fm.removeItem(at: dest)
        }
        try Paths.ensureDir(dest)
        let enumerator = fm.enumerator(at: bundledSigs, includingPropertiesForKeys: nil)
        while let src = enumerator?.nextObject() as? URL {
            guard src.hasDirectoryPath == false else { continue }
            let rel = src.path.replacingOccurrences(of: bundledSigs.path + "/", with: "")
            let target = dest.appendingPathComponent(rel)
            try Paths.ensureDir(target.deletingLastPathComponent())
            if fm.fileExists(atPath: target.path) {
                try fm.removeItem(at: target)
            }
            try fm.copyItem(at: src, to: target)
        }
    }

    // MARK: - Preflight

    static func ensureModifiable() throws {
        let probe = Paths.steamApp
            .appendingPathComponent("Contents/MacOS/.macsteam-write-probe")
        let fm = FileManager.default
        do {
            try Data().write(to: probe, options: .atomic)
            try? fm.removeItem(at: probe)
        } catch let e as NSError
            where e.domain == NSCocoaErrorDomain
               && (e.code == NSFileWriteNoPermissionError || e.code == NSFileWriteVolumeReadOnlyError) {
            throw PermissionDenied()
        } catch {
            throw StepFailure(step: "Check Steam.app access", detail: error.localizedDescription)
        }
    }
}
