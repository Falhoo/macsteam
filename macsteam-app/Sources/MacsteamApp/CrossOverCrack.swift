// CrossOver, installed and activated without asking CodeWeavers.
//
// CrossOver reads a licence from ~/Library/Preferences and checks it against the
// public key shipped in its own bundle (share/crossover/data/tie.pub), and its
// setup tool refuses bottles it cannot see a signature for. Both are files, so
// both can be written: NotProton's installer script grows a key pair, signs the
// licence with it, puts the matching public key in the bundle, drops in a setup
// module that answers "signed" for anything, and signs the app again.
//
// That script ships sealed rather than as text - see CrossOverInstaller.
import Foundation
import NotProtonApp

enum CrossOverCrack {

    enum Located: Sendable, Equatable {
        case installed(URL)      // activated and ready
        case unactivated(URL)    // there, but the licence does not match it
        case missing
    }

    static let searchDirectories = ["/Applications"]

    static func isInstalled(_ located: Located) -> Bool {
        if case .installed(_) = located { return true }
        return false
    }
    static let licenseName = "com.codeweavers.CrossOver.license"
    static let signatureName = "com.codeweavers.CrossOver.sha256"

    static var preferences: URL {
        URL(filePath: NSHomeDirectory()).appending(path: "Library/Preferences")
    }

    /// The vanilla copy the installer puts down, and whether it would start
    /// activated. Nothing repackaged counts here: macSteam installs CrossOver,
    /// not somebody's patched rebuild.
    static func locate(directories: [String] = searchDirectories) -> Located {
        guard let app = vanilla(in: directories) else { return .missing }
        return isActivated(app) ? .installed(app) : .unactivated(app)
    }

    /// Any CrossOver on the machine, vanilla first. Used when activating what a
    /// player already has rather than installing a second copy beside it.
    static func locateAny(directories: [String] = searchDirectories) -> Located {
        if case .missing = locate(directories: directories) {
            for app in variants(in: directories) {
                return isActivated(app) ? .installed(app) : .unactivated(app)
            }
            return .missing
        }
        return locate(directories: directories)
    }

    static func vanilla(in directories: [String] = searchDirectories) -> URL? {
        for directory in directories {
            let app = URL(filePath: directory).appending(path: "CrossOver.app")
            if looksLikeCrossOver(app) { return app }
        }
        return nil
    }

    static func variants(in directories: [String] = searchDirectories) -> [URL] {
        let fm = FileManager.default
        var found: [URL] = []
        for directory in directories {
            let names = ((try? fm.contentsOfDirectory(atPath: directory)) ?? []).sorted()
            for name in names
            where name.hasPrefix("CrossOver") && name.hasSuffix(".app") && name != "CrossOver.app" {
                let app = URL(filePath: directory).appending(path: name)
                if looksLikeCrossOver(app) { found.append(app) }
            }
        }
        return found
    }

    static func looksLikeCrossOver(_ app: URL) -> Bool {
        FileManager.default.fileExists(
            atPath: app.appending(path: "Contents/SharedSupport/CrossOver/share/crossover/data/tie.pub").path
        )
    }

    /// The same check CrossOver makes: the licence beside a signature its own
    /// public key accepts.
    static func isActivated(_ app: URL) -> Bool {
        let fm = FileManager.default
        let license = preferences.appending(path: licenseName)
        let signature = preferences.appending(path: signatureName)
        let key = app.appending(path: "Contents/SharedSupport/CrossOver/share/crossover/data/tie.pub")
        guard fm.fileExists(atPath: license.path),
              fm.fileExists(atPath: signature.path),
              fm.fileExists(atPath: key.path) else { return false }
        let result = try? Subprocess.run("/usr/bin/openssl", [
            "dgst", "-sha256", "-verify", key.path, "-signature", signature.path, license.path,
        ])
        return result?.code == 0
    }

    /// Activates an install that is already there. Nothing to do when there is
    /// none: downloading a gigabyte belongs to the Install button, not to launch.
    @discardableResult
    static func activateIfNeeded() async -> Bool {
        guard case .unactivated(let app) = locateAny() else { return false }
        AppLog.write("CrossOver at \(app.path) is not activated; activating", category: "crossover")
        do {
            try await CrossOverInstaller.crack(target: app)
            AppLog.write("CrossOver activated", category: "crossover")
            return true
        } catch {
            AppLog.write("CrossOver activation failed: \(error.localizedDescription)", category: "crossover")
            return false
        }
    }

    /// The Install button's side: download CrossOver when there is none and
    /// activate whatever is there otherwise.
    static func install(
        version: String = CrossOverInstaller.defaultVersion,
        phase: @escaping @Sendable (String) -> Void = { _ in }
    ) async throws {
        switch locate() {
        case .installed:
            return
        case .unactivated(let app):
            try await CrossOverInstaller.crack(target: app, phase: phase)
        case .missing:
            _ = try await CrossOverInstaller.install(version: version, phase: phase)
        }
    }
}
