// Runs the bundled CrossOver installer with administrator rights

import AppKit
import Foundation

/// Downloads CrossOver from CodeWeavers and installs it into /Applications by
/// running the bundle's crossover-install.sh. The script does the download, the
/// signature check and the install; the only thing asked of the user is the
/// administrator password macOS shows for `do shell script … with administrator
/// privileges`.
public enum CrossOverInstaller {

    /// The release the Install button asks for: the newest 26.3.x. The script
    /// resolves the exact build from CodeWeavers' change log.
    public static let defaultVersion = "26.3"

    public static let target = URL(filePath: "/Applications/CrossOver.app", directoryHint: .isDirectory)

    private static let resourceName = "crossover-install"
    private static let sealKey = Array("macSteam-crossmac-2026".utf8)
    private static let sealHeader = "macSteam-sealed-1"

    public struct Failure: LocalizedError {
        public let detail: String

        public var errorDescription: String? { detail }
    }

    public enum Outcome: Sendable {
        case installed
        case cancelled
    }

    private enum Run: Sendable {
        case finished
        case cancelled
    }

    /// The script ships sealed: the tree is public, and a plain script that
    /// hands out an activation reads like one. `scripts/seal-resource.py` opens
    /// it again for editing.
    public static func scriptText() throws -> String {
        guard let url = Bundle.module.url(forResource: resourceName, withExtension: "dat") else {
            throw Failure(detail: String(localized: "The CrossOver script is missing from the app."))
        }
        let lines = (try String(contentsOf: url, encoding: .utf8)).split(separator: "\n")
        guard let header = lines.first, header == sealHeader else {
            throw Failure(detail: String(localized: "The CrossOver script is not readable."))
        }
        guard let scrambled = Data(base64Encoded: lines.dropFirst().joined()) else {
            throw Failure(detail: String(localized: "The CrossOver script is not readable."))
        }
        let opened = scrambled.enumerated().map { $0.element ^ UInt8(truncatingIfNeeded: sealKey[$0.offset % sealKey.count]) }
        return String(decoding: opened, as: UTF8.self)
    }

    /// Activates a CrossOver that is already installed: no download, no copy,
    /// just the licence, the key its bundle checks it against, and the setup
    /// module that trusts unsigned bottles.
    public static func crack(
        target: URL,
        phase: @escaping @Sendable (String) -> Void = { _ in }
    ) async throws {
        phase(String(localized: "Activating CrossOver…"))
        let outcome = try await runAskingOnlyWhenNeeded(
            script: scriptText(),
            arguments: ["--crack-only", "--target", target.path(percentEncoded: false)],
            phase: phase
        )
        if case .cancelled = outcome {
            throw Failure(detail: String(localized: "Activation was cancelled."))
        }
    }

    public static func install(
        version: String = defaultVersion,
        phase: @escaping @Sendable (String) -> Void = { _ in }
    ) async throws -> Outcome {
        if case .cancelled = try await runAskingOnlyWhenNeeded(
            script: scriptText(), arguments: ["-v", version], phase: phase
        ) {
            return .cancelled
        }

        guard FileManager.default.fileExists(atPath: target.path(percentEncoded: false)) else {
            throw Failure(detail: String(localized: "The installer finished but /Applications/CrossOver.app is not there."))
        }
        return .installed
    }

    /// The script runs as the signed-in user first: writing into an app bundle
    /// that user owns needs no password, and root is the one macOS refuses when
    /// App Management is watching. Only a run that trips over permissions is
    /// repeated with administrator rights.
    private static func runAskingOnlyWhenNeeded(
        script: String,
        arguments: [String],
        phase: @escaping @Sendable (String) -> Void
    ) async throws -> Run {
        do {
            return try await run(script: script, arguments: arguments, elevated: false, phase: phase)
        } catch let failure as Failure {
            let said = failure.detail
            let refused = said.contains("Operation not permitted")
                || said.contains("Permission denied")
                || said.contains("Read-only file system")
            guard refused else { throw failure }
        }
        return try await run(script: script, arguments: arguments, elevated: true, phase: phase)
    }

    /// Runs the script with the home folder and PATH a terminal would
    /// give it, and turns its log into the caller's progress text.
    private static func run(
        script: String,
        arguments: [String],
        elevated: Bool,
        phase: @escaping @Sendable (String) -> Void
    ) async throws -> Run {
        let files = FileManager.default
        let work = files.temporaryDirectory
            .appending(path: "NotProton-CrossOver-\(UUID().uuidString)", directoryHint: .isDirectory)
        try files.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: work) }

        let scriptCopy = work.appending(path: "crossover-install.sh")
        try Data(script.utf8).write(to: scriptCopy)
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptCopy.path(percentEncoded: false))

        // The script keeps its download here instead of ~/cracks, so a run that
        // fails halfway leaves nothing behind outside this folder.
        let downloads = work.appending(path: "downloads", directoryHint: .isDirectory)
        try files.createDirectory(at: downloads, withIntermediateDirectories: true)

        let log = work.appending(path: "install.log")
        _ = files.createFile(atPath: log.path(percentEncoded: false), contents: Data())

        // The script ends by opening CrossOver, and it runs as root: left alone
        // that starts CrossOver as root and leaves root-owned bottles behind, so
        // an `open` that does nothing goes first on PATH. The app is opened as
        // the signed-in user once it is installed.
        let shim = work.appending(path: "bin", directoryHint: .isDirectory)
        try files.createDirectory(at: shim, withIntermediateDirectories: true)
        let stub = shim.appending(path: "open")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: stub)
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path(percentEncoded: false))

        let runner = work.appending(path: "run.sh")
        let body = launcher(
            home: files.homeDirectoryForCurrentUser.path(percentEncoded: false),
            shim: shim.path(percentEncoded: false),
            script: scriptCopy.path(percentEncoded: false),
            arguments: arguments,
            elevated: elevated,
            downloads: downloads.path(percentEncoded: false),
            log: log.path(percentEncoded: false),
            owner: Int(getuid())
        )
        try Data(body.utf8).write(to: runner)
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: runner.path(percentEncoded: false))

        // The download is close to a gigabyte, so the log the script writes is
        // read while it runs and each stage becomes the Status view's activity.
        let monitor = Task.detached {
            var reported: String?
            while !Task.isCancelled {
                if let label = phaseLabel(log: log), label != reported {
                    reported = label
                    phase(label)
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }

        let result: CommandResult
        do {
            result = try await Task.detached(priority: .userInitiated) {
                try Shell.run(
                    "/usr/bin/osascript",
                    ["-e", applescript(runner: runner.path(percentEncoded: false), elevated: elevated)]
                )
            }.value
        } catch {
            monitor.cancel()
            throw error
        }
        monitor.cancel()

        // Kept past the run: when the script fails, its log is the only account of
        // why, and the temp folder is about to go.
        keepLog(log)

        guard result.status == 0 else {
            let said = (result.stderr + logText(log)).lowercased()
            if said.contains("user canceled") || said.contains("-128") {
                return .cancelled
            }
            throw Failure(detail: detail(from: result, log: log))
        }
        return .finished
    }

    // MARK: - Shell

    /// `do shell script` gives up after two minutes by default, and the
    /// download alone can take longer than that, so the command runs inside a
    /// `with timeout` block.
    private static func applescript(runner: String, elevated: Bool) -> String {
        let command = elevated
            ? "do shell script \"'\(runner)'\" with administrator privileges"
            : "do shell script \"'\(runner)'\""
        return [
            "with timeout of 3600 seconds",
            command,
            "end timeout",
        ].joined(separator: "\n")
    }

    /// The shell osascript runs as root, with the home folder and the PATH a
    /// terminal would give the script.
    private static func launcher(
        home: String,
        shim: String,
        script: String,
        arguments: [String],
        elevated: Bool,
        downloads: String,
        log: String,
        owner: Int
    ) -> String {
        let license = #"$HOME/Library/Preferences/com.codeweavers.CrossOver.license"#
        let signature = #"$HOME/Library/Preferences/com.codeweavers.CrossOver.sha256"#

        let lines = [
            "#!/bin/bash",
            "# Started by osascript as root: put back the home folder and the PATH",
            "# the script expects from a terminal.",
            "export HOME=\(quote(home))",
            "export PATH=\(quote(shim)):/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
            "export CROSSOVER_DIR=\(quote(downloads))",
            "export SUDO=\(elevated ? "sudo" : "")",
            "",
            "/bin/bash \(quote(script)) \(arguments.map(quote).joined(separator: " ")) >>\(quote(log)) 2>&1",
            "status=$?",
            "",
            "# The script writes these as root; hand them back to the user so",
            "# CrossOver can rewrite its own licence afterwards.",
            "chown -h \(owner) \"\(license)\" 2>/dev/null || true",
            "chown -h \(owner) \"\(signature)\" 2>/dev/null || true",
            "",
            "exit $status",
            "",
        ]
        return lines.joined(separator: "\n")
    }

    private static func quote(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }

    private static func keepLog(_ log: URL) {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/macSteam", directoryHint: .isDirectory)
        try? fm.createDirectory(at: home, withIntermediateDirectories: true)
        let kept = home.appending(path: "crossover-install.log")
        try? fm.removeItem(at: kept)
        try? fm.copyItem(at: log, to: kept)
    }

    // MARK: - Reading the script's progress

    private static func logText(_ log: URL) -> String {
        (try? String(contentsOf: log, encoding: .utf8)) ?? ""
    }

    /// The last stage the script announced, in the order they happen.
    private static func phaseLabel(log: URL) -> String? {
        let text = logText(log)
        if text.contains("Installing into") {
            return String(localized: "Copying CrossOver into /Applications…")
        }
        if text.contains("Activating") { return String(localized: "Activating CrossOver…") }
        if text.contains("Verifying the code signature") {
            return String(localized: "Checking CrossOver's signature…")
        }
        if text.contains("Extracting…") {
            return String(localized: "Unpacking CrossOver…")
        }
        if text.contains("Downloading http") {
            return String(localized: "Downloading CrossOver…")
        }
        return nil
    }

    /// The script's own message for a failed run, else what osascript said.
    private static func detail(from result: CommandResult, log: URL) -> String {
        let lines = logText(log)
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        if let failure = lines.last(where: { $0.hasPrefix("error:") }) {
            return String(failure.dropFirst("error:".count)).trimmingCharacters(in: .whitespaces)
        }
        // A tool the script called writes its own complaint; keep it, because the
        // caller decides from this text whether to ask for administrator rights.
        if let last = lines.last(where: { !$0.isEmpty }) {
            return last
        }
        let reason = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        if !reason.isEmpty { return reason }
        return String(localized: "The CrossOver install failed.")
    }
}
