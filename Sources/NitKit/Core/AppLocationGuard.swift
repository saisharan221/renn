import AppKit
import os

/// Spots a copy of Renn that runs from where it was downloaded, and installs it for good. That place doesn't last: a disk
/// image is ejected and Downloads gets cleaned up, and with it goes the path AI apps start Renn by.
enum AppLocationGuard {
    enum TemporaryLocation: Equatable, Sendable {
        case diskImage
        /// macOS runs a downloaded app from a random, read-only folder until the user has moved it.
        case translocated
        case downloads
    }

    static let installedURL = URL(filePath: "/Applications/Renn.app", directoryHint: .isDirectory)

    /// Nil when `bundle` is installed, was built here, or is somewhere else the user chose to keep it.
    static func temporaryLocation(
        of bundle: URL = Bundle.main.bundleURL,
        homeURL: URL = FileManager.default.homeDirectoryForCurrentUser,
        isReadOnly: (URL) -> Bool = isOnReadOnlyVolume
    ) -> TemporaryLocation? {
        let path = bundle.standardizedFileURL.pathComponents
        guard bundle.pathExtension == "app", !isBuild(bundle) else { return nil }
        if path.contains("AppTranslocation") { return .translocated }
        // An external disk is mounted there too, and an app can stay on that.
        if path.starts(with: ["/", "Volumes"]) { return isReadOnly(bundle) ? .diskImage : nil }
        let downloads = homeURL.appending(path: "Downloads").standardizedFileURL.pathComponents
        return path.starts(with: downloads) ? .downloads : nil
    }

    private static func isBuild(_ bundle: URL) -> Bool {
        bundle.standardizedFileURL.pathComponents.contains { $0.hasPrefix(".build") || $0 == "DerivedData" }
    }

    /// What an update replaces: this copy where the user keeps it, or else the one in Applications.
    static func updateDestination(
        for bundle: URL = Bundle.main.bundleURL,
        homeURL: URL = FileManager.default.homeDirectoryForCurrentUser,
        isReadOnly: (URL) -> Bool = isOnReadOnlyVolume
    ) -> URL {
        let isKept = bundle.pathExtension == "app" && !isBuild(bundle)
            && temporaryLocation(of: bundle, homeURL: homeURL, isReadOnly: isReadOnly) == nil
        return isKept ? bundle : installedURL
    }

    /// Where Renn itself is in its bundle, whatever that is called: a second download becomes `Renn 2.app`.
    private static let executablePath = "/Contents/MacOS/Renn"

    /// Whether `executable` is Renn in such a place, which may be gone by now, as after ejecting the disk image.
    static func isTemporaryRenn(_ executable: String, homeURL: URL) -> Bool {
        guard executable.hasSuffix(executablePath) else { return false }
        return temporaryLocation(of: URL(filePath: String(executable.dropLast(executablePath.count))), homeURL: homeURL) {
            !FileManager.default.fileExists(atPath: $0.path) || isOnReadOnlyVolume($0)
        } != nil
    }

    static func isOnReadOnlyVolume(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly ?? false
    }

    struct OtherCopyOpen: LocalizedError {
        var errorDescription: String? { "Another copy of Renn is still open, maybe with unsaved edits. Quit it, then try again." }
    }

    /// Installs `bundle`, in place of any version at `destination`. Copying takes a while, so that comes first, and nothing
    /// comes between seeing that no other copy is open and the swap. A copy that stays open may be the installed one, and
    /// would be left running without its files, so then nothing is replaced. Any other failure leaves it as it was, too.
    /// - Parameters:
    ///   - current: Never asked to quit. When it is the installed copy, it has to quit right after this returns.
    ///   - quit: Asks another copy to. Nil refuses right away instead, as that could end a recording in it.
    ///   - beforeReplacing: Once the new version is copied and no other copy is open. Nothing else runs on the main actor
    ///     between its return and the swap, and throwing calls the swap off.
    @MainActor
    static func move(
        _ bundle: URL, to destination: URL = installedURL, patience: Duration = .seconds(15), files: FileManager = .default,
        current: pid_t = getpid(), others: () -> [pid_t] = otherCopies,
        quit: ((pid_t) -> Bool)? = { NSRunningApplication(processIdentifier: $0)?.terminate() ?? false },
        beforeReplacing: @MainActor () async throws -> Void = {}
    ) async throws {
        let staging = try files.url(
            for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: destination, create: true
        )
        defer { try? files.removeItem(at: staging) }
        let copy = staging.appending(path: destination.lastPathComponent, directoryHint: .isDirectory)
        try await Task.detached(priority: .userInitiated) { try stage(bundle, at: copy) }.value

        let deadline = ContinuousClock.now + patience
        var asked: Set<pid_t> = [], isReady = false
        while true {
            let open = openCopies(at: destination, except: current, others: others()).union(asked.filter(isRunning))
            if open.isEmpty {
                if isReady { break }
                try await beforeReplacing()
                // A copy may have been opened meanwhile.
                isReady = true
                continue
            }
            isReady = false
            guard let quit, ContinuousClock.now < deadline else { throw OtherCopyOpen() }
            // One that is still starting can't be asked yet.
            for process in open.subtracting(asked) where quit(process) { asked.insert(process) }
            try await Task.sleep(for: .milliseconds(50))
        }
        if files.fileExists(atPath: destination.path) {
            _ = try files.replaceItemAt(destination, withItemAt: copy, options: .usingNewMetadataOnly)
        } else {
            try files.moveItem(at: copy, to: destination)
        }
    }

    private static func stage(_ bundle: URL, at copy: URL) throws {
        try FileManager.default.copyItem(at: bundle, to: copy)
        // The user has already allowed this app to open. Still marked, it would be translocated all over again.
        try removeQuarantine(from: copy)
        for case let url as URL in FileManager.default.enumerator(at: copy, includingPropertiesForKeys: nil)?.allObjects ?? [] {
            do { try removeQuarantine(from: url) } catch {
                logger.error("\(url.lastPathComponent, privacy: .public) is still quarantined: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private static func isRunning(_ process: pid_t) -> Bool { kill(process, 0) == 0 || errno != ESRCH }

    /// Every copy of Renn but `current`. The one at `destination` counts even when it is only just starting.
    static func openCopies(at destination: URL, except current: pid_t = getpid(), others: [pid_t]) -> Set<pid_t> {
        Set(others).union(apps(runningFrom: destination)).subtracting([current]).filter(isRunning)
    }

    static func otherCopies() -> [pid_t] {
        NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
            .filter { $0 != .current }.map(\.processIdentifier)
    }

    /// From the process table, because an app that is only just starting isn't always among the running applications.
    /// Started with arguments, Renn is a helper that an AI app keeps open, which does without its files.
    private static func apps(runningFrom bundle: URL) -> [pid_t] {
        guard let bundle = try? bundle.resourceValues(forKeys: [.canonicalPathKey]).canonicalPath else { return [] }
        var processes = [pid_t](repeating: 0, count: Int(proc_listallpids(nil, 0)) + 64)
        let count = proc_listallpids(&processes, Int32(processes.count * MemoryLayout<pid_t>.size))
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        return processes.prefix(Int(max(count, 0))).filter {
            proc_pidpath($0, &path, UInt32(path.count)) > 0 && String(cString: path) == bundle + executablePath && !hasArguments($0)
        }
    }

    private static func hasArguments(_ process: pid_t) -> Bool {
        var name = [CTL_KERN, KERN_PROCARGS2, process], size = 0
        guard sysctl(&name, 3, nil, &size, nil, 0) == 0 else { return false }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&name, 3, &buffer, &size, nil, 0) == 0, size >= MemoryLayout<Int32>.size else { return false }
        // Starts with how many there are, the executable's own name included.
        return buffer.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) } > 1
    }

    private static let logger = Logger(subsystem: "com.renn", category: "install")

    /// Looks first, because removing the mark from a read-only file is refused even when there is none.
    static func removeQuarantine(from url: URL) throws {
        let name = "com.apple.quarantine"
        func isClean(_ result: Int) -> Bool { result < 0 && [ENOATTR, ENOENT].contains(errno) }
        if isClean(getxattr(url.path, name, nil, 0, 0, XATTR_NOFOLLOW)) { return }
        let result = removexattr(url.path, name, XATTR_NOFOLLOW)
        guard result != 0, !isClean(Int(result)) else { return }
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }

    /// Opens `app` once all of `processes` are gone, so two copies never compete for the shortcuts. Gives up on one that is
    /// still running after a minute, as when the user chose to stay with unsaved edits.
    static func open(_ app: URL = installedURL, afterExitOf processes: [pid_t], with opener: String = "/usr/bin/open") throws {
        let waiter = Process()
        waiter.executableURL = URL(filePath: "/bin/sh")
        waiter.arguments = ["-c", """
            opener=$1 app=$2
            shift 2
            for pid; do
                tries=0
                while /bin/kill -0 "$pid" 2>/dev/null; do
                    tries=$((tries + 1))
                    [ "$tries" -le 600 ] || exit 1
                    /bin/sleep 0.1
                done
            done
            exec "$opener" "$app"
            """, "sh", opener, app.path] + processes.map(String.init)
        try waiter.run()
    }
}
