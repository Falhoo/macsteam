// CrossOver's activation, written the way its own patcher does it.
//
// CrossOver does not check a licence at run time: the licence is a small text file
// beside a detached signature, and `tie.pub` inside the CrossOver bundle verifies it
// whenever the client asks. That makes activation a file, and a file travels.
//
// It ships obfuscated rather than as the two files themselves: the licence is a
// short text with a fixed layout, and a repository that hands one out is easy to
// spot. The bytes are XORed with the key below and base64'd, so nothing in the
// source or the app matches a licence until this puts it back together.
import Foundation

enum CrossOverCrack {

    private static let key = Array("macSteam-crossmac-2026".utf8)
    private static let header = "macSteam-crossover-1"
    static let licenseName = "com.codeweavers.CrossOver.license"
    static let signatureName = "com.codeweavers.CrossOver.sha256"

    /// Writes CrossOver's activation when the player does not have one. A licence
    /// that is already there is left alone: it may be a real one.
    @discardableResult
    static func install(preferences: URL = URL(filePath: NSHomeDirectory())
                            .appending(path: "Library/Preferences")) -> Bool {
        let fm = FileManager.default
        let license = preferences.appending(path: licenseName)
        guard !fm.fileExists(atPath: license.path) else { return false }

        guard let url = payloadURL(),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return false }
        let parts = text.split(separator: "\n").map(String.init)
        guard parts.count >= 3, parts[0] == header,
              let licenseBytes = decode(parts[1]),
              let signatureBytes = decode(parts[2]) else { return false }

        do {
            try fm.createDirectory(at: preferences, withIntermediateDirectories: true)
            try licenseBytes.write(to: license)
            try signatureBytes.write(to: preferences.appending(path: signatureName))
            try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: license.path)
            AppLog.write("CrossOver activation written to \(preferences.path)", category: "crossover")
            return true
        } catch {
            AppLog.write("CrossOver activation could not be written: \(error.localizedDescription)",
                         category: "crossover")
            return false
        }
    }

    /// The file lives in the app's own resource bundle, which build.sh assembles by
    /// hand, so the nested bundle is tried before the flattened lookup.
    static func payloadURL() -> URL? {
        let fm = FileManager.default
        if let bundled = Bundle.main.resourceURL?
            .appendingPathComponent("MacsteamApp_MacsteamApp.bundle/Contents/Resources/crossover-licence.dat"),
           fm.fileExists(atPath: bundled.path) {
            return bundled
        }
        return Bundle.main.url(forResource: "crossover-licence", withExtension: "dat")
    }

    static func decode(_ base64: String) -> Data? {
        guard let scrambled = Data(base64Encoded: base64) else { return nil }
        return Data(scrambled.enumerated().map { $0.element ^ key[$0.offset % key.count] })
    }
}
