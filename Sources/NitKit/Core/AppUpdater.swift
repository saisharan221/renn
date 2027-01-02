import AppKit
import Combine
import os

/// What an update needs from the Mac, so tests can run one without GitHub, a signed release or quitting.
struct UpdateEnvironment {
    /// Nil never looks for updates.
    var currentVersion = AppVersion.running
    var session = TrustedDownload.session
    var verify: @Sendable (_ app: URL, AppVersion) throws -> Void = { try UpdateSignature.verify($0, is: $1) }
    var destination: @MainActor () -> URL = { AppLocationGuard.updateDestination() }
    var otherCopies: @MainActor () -> [pid_t] = AppLocationGuard.otherCopies
    var relaunch: @MainActor (URL) throws -> Void = { try AppLocationGuard.open($0, afterExitOf: [getpid()]) }
    var quit: @MainActor () -> Void = {
        // Or an open dialog could keep a copy running whose files are gone.
        for window in NSApp.windows { window.preventsApplicationTerminationWhenModal = false }
        SessionController.quit()
    }
    var temporaryFolder = FileManager.default.temporaryDirectory
    var hdiutil = "/usr/bin/hdiutil"
}

/// What an update needs from the rest of Renn.
struct UpdateHost {
    /// Why nothing may be replaced right now, for display.
    var obstacle: @MainActor () -> String?
    /// Saves everything, as for quitting. Throws if the user would rather stay.
    var prepare: @MainActor () async throws -> Void
    /// Undoes `prepare` when nothing was replaced after all.
    var resume: @MainActor () -> Void
    /// Renn's files were just replaced. It has to quit, whatever happens.
    var didReplace: @MainActor () -> Void
}

/// Finds a newer Renn on GitHub, and installs it when the user asks.
@MainActor
final class AppUpdater: ObservableObject {
    enum Phase: Equatable {
        /// Nothing is known yet.
        case idle
        case upToDate
        case available(AppRelease)
        case downloading(AppRelease, Double)
        case verifying(AppRelease)
        case installing(AppRelease)
        case failed(AppRelease, String)

        var release: AppRelease? {
            switch self {
            case .idle, .upToDate: nil
            case .available(let release), .downloading(let release, _), .verifying(let release), .installing(let release),
                 .failed(let release, _): release
            }
        }
    }

    @Published private(set) var phase = Phase.idle
    @Published private(set) var isChecking = false
    /// Why the check the user asked for got no answer.
    @Published private(set) var checkError: String?
    @Published private var dismissedVersion: AppVersion?

    let currentVersion: AppVersion?
    private let settingsStore: SettingsStore
    private let environment: UpdateEnvironment
    private let host: UpdateHost
    private var schedule: Task<Void, Never>?
    private(set) var work: Task<Void, Never>?
    /// The latest one. If its disk image couldn't be closed, that is tried again before the next one and before quitting.
    private var package: UpdatePackage?

    private static let logger = Logger(subsystem: "com.renn", category: "update")

    init(settingsStore: SettingsStore, environment: UpdateEnvironment, host: UpdateHost) {
        self.settingsStore = settingsStore
        self.environment = environment
        self.host = host
        currentVersion = environment.currentVersion
        dismissedVersion = settingsStore.load().dismissedUpdateVersion.flatMap(AppVersion.init)
    }

    /// Whether the menubar brings it up. Settings always shows where things stand.
    var isOffering: Bool {
        guard case .available(let release) = phase else { return phase.release != nil }
        return dismissedVersion.map { release.version > $0 } ?? true
    }

    // MARK: Looking

    /// Shortly after launch, then once a day. Sooner when it was skipped or GitHub couldn't be reached.
    func start() {
        guard schedule == nil, currentVersion != nil else { return }
        schedule = Task { [weak self] in
            var pause = Duration.seconds(5)
            while (try? await Task.sleep(for: pause)) != nil {
                guard let isChecked = await self?.checkAutomatically() else { return }
                pause = .seconds(isChecked ? 24 * 3600 : 3600)
            }
        }
    }

    /// Says nothing unless there is an update. Returns whether GitHub answered.
    @discardableResult
    func checkAutomatically() async -> Bool {
        guard settingsStore.load().autoCheckForUpdates, host.obstacle() == nil else { return false }
        return if case .success = await check() { true } else { false }
    }

    /// The user wants to know, even about a version they had dismissed.
    @discardableResult
    func checkNow() -> Task<Void, Never> {
        Task {
            dismiss(nil)
            checkError = nil
            if case .failure(let error) = await check() { checkError = error.localizedDescription }
        }
    }

    /// Nil when there was no need to ask.
    private func check() async -> Result<Void, any Error>? {
        guard let currentVersion, !isChecking, work == nil else { return nil }
        isChecking = true
        defer { isChecking = false }
        do {
            var request = URLRequest(url: AppRelease.latestURL)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("Renn/\(currentVersion)", forHTTPHeaderField: "User-Agent")
            let json = try await TrustedDownload.data(request, from: TrustedDownload.apiHosts, session: environment.session)
            let release = try AppRelease.parse(json)
            // The user may have started an update meanwhile.
            guard work == nil else { return nil }
            phase = release.flatMap { $0.version > currentVersion ? .available($0) : nil } ?? .upToDate
            checkError = nil
            return .success(())
        } catch {
            return .failure(error)
        }
    }

    /// Stays quiet about the version on offer until there is a newer one.
    func dismiss() {
        switch phase {
        case .available(let release), .failed(let release, _):
            dismiss(release.version)
            phase = .available(release)
        case .idle, .upToDate, .downloading, .verifying, .installing: break
        }
    }

    private func dismiss(_ version: AppVersion?) {
        dismissedVersion = version
        var settings = settingsStore.load()
        guard settings.dismissedUpdateVersion != version?.description else { return }
        settings.dismissedUpdateVersion = version?.description
        try? settingsStore.save(settings)
    }

    // MARK: Installing

    func update() {
        guard work == nil, let release = phase.release else { return }
        let destination = environment.destination()
        do { try checkObstacles(to: release, at: destination) } catch { return phase = .failed(release, error.localizedDescription) }
        phase = .downloading(release, 0)
        work = Task {
            await install(release, at: destination)
            work = nil
        }
    }

    /// Throws if `release` can't go to `destination` right now. Asked before downloading it, before opening it, and right
    /// before the swap, since a lot can happen in between.
    private func checkObstacles(to release: AppRelease, at destination: URL) throws {
        if let obstacle = host.obstacle() { throw UpdateError(obstacle) }
        // It may be recording, which asking it to quit would end.
        guard AppLocationGuard.openCopies(at: destination, others: environment.otherCopies()).isEmpty else { throw UpdateError.otherCopyOpen }
        let folder = destination.deletingLastPathComponent(), files = FileManager.default
        let isInstalled = files.fileExists(atPath: destination.path)
        if isInstalled {
            // This copy may be an old one that was opened from somewhere else. Without a version, the installed one may be newer.
            let installed = UpdateSignature.info(of: destination)["CFBundleShortVersionString"] as? String
            guard let installed = installed.flatMap(AppVersion.init) else { throw UpdateError.unknownVersion(in: folder.lastPathComponent) }
            guard installed < release.version else { throw UpdateError.alreadyInstalled(installed, in: folder.lastPathComponent) }
        }
        guard files.isWritableFile(atPath: folder.path), !isInstalled || files.isWritableFile(atPath: destination.path)
        else { throw UpdateError.cannotReplace(in: folder.lastPathComponent) }
    }

    /// Only while downloading. What comes after is over in seconds.
    func cancel() {
        if case .downloading = phase { work?.cancel() }
    }

    /// Before quitting, so no disk image stays behind, mounted where nobody sees it. Hardly ever takes a second, but this
    /// waits for longer than everything in `UpdatePackage` may take, even if hdiutil hangs.
    func stop() async {
        schedule?.cancel()
        schedule = nil
        work?.cancel()
        await Task {
            if let work { await work.value } else { try? await package?.discard() }
        }.value(within: .seconds(70))
    }

    private func install(_ release: AppRelease, at destination: URL) async {
        var isPrepared = false
        do {
            try await package?.discard()
            let package = UpdatePackage(in: environment.temporaryFolder, hdiutil: environment.hdiutil)
            self.package = package
            try await package.download(release, session: environment.session) { [self] in phase = .downloading(release, $0) }
            try Task.checkCancellation()
            try checkObstacles(to: release, at: destination)
            phase = .verifying(release)
            let app = try await package.open { [verify = environment.verify] in try verify($0, release.version) }
            try Task.checkCancellation()
            phase = .installing(release)
            try await AppLocationGuard.move(app, to: destination, others: environment.otherCopies, quit: nil, beforeReplacing: {
                // The new version is copied by now, so nothing has to be waited for once it is in place. Nobody would close
                // an image that is still open then, so this stops here if it can't be closed.
                try await package.discard()
                isPrepared = true
                try await host.prepare()
                try Task.checkCancellation()
                try checkObstacles(to: release, at: destination)
            })
        } catch {
            try? await package?.discard()
            if isPrepared { host.resume() }
            phase = Task.isCancelled ? .available(release) : .failed(release, error.localizedDescription)
            return
        }
        // No `await` from here on: this copy runs without its files.
        host.didReplace()
        do { try environment.relaunch(destination) } catch {
            Self.logger.error("Renn won't reopen by itself: \(error.localizedDescription, privacy: .public)")
        }
        environment.quit()
    }
}

/// A release being unpacked, in a folder only this user can look into.
struct UpdatePackage: Sendable {
    private static let sizeLimit = 100 << 20
    private static let logger = Logger(subsystem: "com.renn", category: "update")

    let folder: URL
    private let hdiutil: String
    private var image: URL { folder.appending(path: "Renn.dmg") }
    private var volume: URL { folder.appending(path: "volume", directoryHint: .isDirectory) }

    init(in parent: URL, hdiutil: String) {
        self.hdiutil = hdiutil
        folder = parent.appending(path: "renn-update-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    /// Done only once it matches its published checksum.
    func download(_ release: AppRelease, session: URLSession, onProgress: @MainActor (Double) -> Void) async throws {
        try FileManager.default.createDirectory(at: volume, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let list = try await TrustedDownload.data(URLRequest(url: release.checksums.url), session: session)
        guard let checksum = AppRelease.checksum(of: release.diskImage.name, in: String(decoding: list, as: UTF8.self)) else {
            throw UpdateError.wrongChecksum
        }
        try Data().write(to: image, options: .withoutOverwriting)
        let file = try FileHandle(forWritingTo: image)
        defer { try? file.close() }
        var received = 0, percent = 0
        try await TrustedDownload.stream(URLRequest(url: release.diskImage.url), limit: Self.sizeLimit, session: session) {
            try file.write(contentsOf: $0)
            received += $0.count
            let now = min(100, received * 100 / max(release.diskImage.size, 1))
            guard now > percent else { return }
            percent = now
            await onProgress(Double(now) / 100)
        }
        try file.synchronize()
        guard try TrustedDownload.sha256(of: image) == checksum else { throw UpdateError.wrongChecksum }
    }

    /// Opens the disk image out of sight, and returns the app in it once `verify` accepts that.
    func open(verify: @Sendable (URL) throws -> Void) async throws -> URL {
        // Without checking it all over again, which its checksum has done and would take seconds, also when quitting.
        let arguments = ["attach", image.path, "-quiet", "-nobrowse", "-readonly", "-noautoopen", "-noverify", "-mountpoint", volume.path]
        let status = await Self.run(hdiutil, arguments, within: 15)
        // macOS mounts the image of a killed hdiutil a moment later all the same, and only then can it be closed again. Waited
        // for in a task of its own, since quitting cancels this one.
        for _ in 0..<50 where status == nil && !isMounted {
            await Task.detached { try? await Task.sleep(for: .milliseconds(100)) }.value
        }
        try Task.checkCancellation()
        let app = volume.appending(path: "Renn.app", directoryHint: .isDirectory)
        guard status == 0, isMounted, FileManager.default.fileExists(atPath: app.path) else { throw UpdateError.unreadableImage }
        try verify(app)
        return app
    }

    /// Nothing is left afterwards. Throws if the disk image can't be closed, and then leaves everything where it is, because
    /// deleting would reach into it. Can be called again.
    func discard() async throws {
        for force in [[], ["-force"]] {
            if isMounted { _ = await Self.run(hdiutil, ["detach", volume.path, "-quiet"] + force, within: 15) }
            // macOS refuses this while anything is mounted there, and nothing can be from then on.
            guard rmdir(volume.path) == 0 || errno == ENOENT else { continue }
            try? FileManager.default.removeItem(at: folder)
            return
        }
        Self.logger.error("\(volume.path, privacy: .public) couldn't be unmounted")
        throw UpdateError.openImage
    }

    /// Also when there is no telling.
    var isMounted: Bool {
        var inside = stat(), outside = stat()
        guard lstat(volume.path, &inside) == 0 else { return errno != ENOENT }
        return lstat(folder.path, &outside) != 0 || inside.st_dev != outside.st_dev
    }

    /// Its exit status, or nil if it was killed or never ran. Cancelling the task doesn't cut it short, because a killed hdiutil
    /// leaves a helper behind that never ends. So the time limit is only for one that hangs.
    static func run(_ path: String, _ arguments: [String], within seconds: Double) async -> Int32? {
        let process = Process()
        process.executableURL = URL(filePath: path)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        return await withCheckedContinuation { ended in
            process.terminationHandler = { ended.resume(returning: $0.terminationReason == .exit ? $0.terminationStatus : nil) }
            do { try process.run() } catch {
                process.terminationHandler = nil
                return ended.resume(returning: nil)
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + seconds) {
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            }
        }
    }
}
