import Foundation
import Testing
@testable import NitKit

/// GitHub, as one test wants it. A session of its own keeps tests that run side by side apart.
final class StubbedGitHub: URLProtocol, @unchecked Sendable {
    struct Answer: Sendable {
        var status = 200
        var body = Data()
        /// Where a redirect leads.
        var location: String?
        /// Never ends, as on a connection that went quiet.
        var isStuck = false
    }
    private static let header = "X-Stub"
    private static let lock = NSLock()
    nonisolated(unsafe) private static var answers: [String: @Sendable (URLRequest) -> Answer] = [:]

    static func session(_ answer: @escaping @Sendable (URLRequest) -> Answer) -> URLSession {
        let id = UUID().uuidString
        lock.withLock { answers[id] = answer }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubbedGitHub.self]
        configuration.httpAdditionalHeaders = [header: id]
        return URLSession(configuration: configuration)
    }

    static func release(
        _ version: String, draft: Bool = false, prerelease: Bool = false, size: Int = 1, files: [String] = ["Renn-VERSION.dmg", "Renn.dmg", "SHA256SUMS.txt"],
        base: String = "https://github.com/saisharan221/renn/releases"
    ) -> Data {
        let assets = files.map { $0.replacing("VERSION", with: version) }.map {
            #"{"name":"\#($0)","browser_download_url":"\#(base)/download/v\#(version)/\#($0)","size":\#(size),"label":""}"#
        }
        return Data(#"""
        {"tag_name":"v\#(version)","html_url":"https://github.com/saisharan221/renn/releases/tag/v\#(version)",
        "draft":\#(draft),"prerelease":\#(prerelease),"assets":[\#(assets.joined(separator: ","))]}
        """#.utf8)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let id = request.value(forHTTPHeaderField: Self.header) ?? ""
        guard let url = request.url, let answer = Self.lock.withLock({ Self.answers[id] })?(request) else { return }
        let response = HTTPURLResponse(url: url, statusCode: answer.status, httpVersion: nil, headerFields: nil)!
        if let target = answer.location.flatMap(URL.init) {
            var redirected = request
            redirected.url = target
            client?.urlProtocol(self, wasRedirectedTo: redirected, redirectResponse: response)
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: answer.body)
        if !answer.isStuck { client?.urlProtocolDidFinishLoading(self) }
    }
}

private final class Log<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [Value] = []
    var values: [Value] { lock.withLock { stored } }
    func append(_ value: Value) { lock.withLock { stored.append(value) } }
}

extension AppUpdater {
    /// Does nothing until asked, and never installs anything.
    static func idle(version: String? = nil, session: URLSession = StubbedGitHub.session { _ in .init(status: 500) }) -> AppUpdater {
        AppUpdater(
            settingsStore: SettingsStore(defaults: UserDefaults(suiteName: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).path)!),
            environment: UpdateEnvironment(currentVersion: version.flatMap(AppVersion.init), session: session),
            host: UpdateHost(obstacle: { "Not in a test" }, prepare: {}, resume: {}, didReplace: {})
        )
    }
}

@Suite struct AppVersionTests {
    @Test(arguments: [
        ("0.1.0", "v0.2.0"), ("0.2.0", "0.10.0"), ("0.9.9", "1.0.0"), ("0.2.0-beta.1", "0.2.0"), ("0.1.0", "0.2.0-beta.1"),
        ("1.0.0-alpha", "1.0.0-alpha.1"), ("1.0.0-alpha.1", "1.0.0-alpha.beta"), ("1.0.0-beta.2", "1.0.0-beta.11"), ("1.0.0-beta.11", "1.0.0-rc.1"),
    ])
    func comesBefore(older: String, newer: String) throws {
        let (older, newer) = (try #require(AppVersion(older)), try #require(AppVersion(newer)))
        #expect(older < newer && !(newer < older) && older != newer)
    }

    @Test(arguments: ["", "v", "1", "1.2", "1.2.3.4", "1..3", "1.2.", "a.b.c", "1.2.x", "+1.2.3", "-1.2.3", "1.2.3-", "1.2.3-a..b", "1.2.3-é", "vv1.2.3", " 1.2.3", "99999999999999999999.0.0"])
    func refusesWhatIsNoVersion(text: String) { #expect(AppVersion(text) == nil) }

    @Test func readsTags() {
        #expect(AppVersion("v0.2.0") == AppVersion("0.2.0") && AppVersion("0.2.0+5")?.description == "0.2.0")
        #expect(AppVersion("v1.2.3-beta.1")?.description == "1.2.3-beta.1" && AppVersion("1.2.3-beta.1")?.isPrerelease == true)
    }
}

private let abcChecksum = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"

@Suite struct AppReleaseTests {
    @Test func takesTheDiskImageAndItsChecksums() throws {
        let release = try #require(try AppRelease.parse(StubbedGitHub.release("0.2.0", size: 7)))
        #expect(release.version == AppVersion("0.2.0") && release.diskImage.name == "Renn.dmg" && release.diskImage.size == 7)
        #expect(release.checksums.url.absoluteString == "https://github.com/saisharan221/renn/releases/download/v0.2.0/SHA256SUMS.txt")
        let versioned = try AppRelease.parse(StubbedGitHub.release("0.2.0", files: ["Renn-VERSION.dmg", "SHA256SUMS.txt"]))
        #expect(versioned?.diskImage.name == "Renn-0.2.0.dmg")
    }

    @Test(arguments: [("0.2.0", true, false), ("0.2.0", false, true), ("0.2.0-beta.1", false, false)])
    func offersNoDraftsOrPrereleases(version: String, draft: Bool, prerelease: Bool) throws {
        #expect(try AppRelease.parse(StubbedGitHub.release(version, draft: draft, prerelease: prerelease)) == nil)
    }

    @Test func refusesWhatIsIncompleteOrElsewhere() {
        for files in [["Renn.dmg"], ["SHA256SUMS.txt"], ["Renn-9.9.9.dmg", "SHA256SUMS.txt"]] {
            #expect(throws: UpdateError.incompleteRelease) { try AppRelease.parse(StubbedGitHub.release("0.2.0", files: files)) }
        }
        #expect(throws: UpdateError.incompleteRelease) { try AppRelease.parse(StubbedGitHub.release("latest")) }
        for base in ["http://github.com/a", "https://example.com/a"] {
            #expect(throws: UpdateError.untrustedAddress) { try AppRelease.parse(StubbedGitHub.release("0.2.0", base: base)) }
        }
    }

    @Test(arguments: [
        ("https://github.com/saisharan221/renn/releases/download/v0.2.0/Renn.dmg", true),
        ("https://objects.githubusercontent.com/a?b=c", true), ("https://release-assets.githubusercontent.com/a", true), ("HTTPS://GitHub.com/a", true),
        ("http://github.com/a", false), ("ftp://github.com/a", false), ("file:///etc/passwd", false), ("https://evil.com/github.com", false),
        ("https://github.com.evil.com/a", false), ("https://notgithub.com/a", false), ("https://github.com@evil.com/a", false),
        ("https://someone@github.com/a", false), ("https://github.com:8443/a", false), ("https://raw.githubusercontent.com/a", false),
    ])
    func trustsOnlyGitHubOverHTTPS(url: String, isTrusted: Bool) throws {
        #expect(TrustedDownload.isTrusted(try #require(URL(string: url))) == isTrusted)
    }

    @Test func findsTheChecksum() {
        let (one, other) = (String(repeating: "a1", count: 32), String(repeating: "b2", count: 32))
        let list = "\(one)  Renn-0.2.0.dmg\n\(other.uppercased()) *Renn.dmg\r\n"
        #expect(AppRelease.checksum(of: "Renn-0.2.0.dmg", in: list) == one && AppRelease.checksum(of: "Renn.dmg", in: list) == other)
        #expect(AppRelease.checksum(of: "Renn", in: list) == nil && AppRelease.checksum(of: "Renn.dmg", in: "") == nil)
        #expect(AppRelease.checksum(of: "Renn.dmg", in: "abc  Renn.dmg") == nil)
        // Which one counts isn't for Renn to guess.
        #expect(AppRelease.checksum(of: "Renn.dmg", in: "\(one)  Renn.dmg\n\(other)  Renn.dmg") == nil)
    }

    @Test func hashesAFile() async throws {
        try await withFolder {
            try Data("abc".utf8).write(to: $0.appending(path: "file"))
            #expect(try TrustedDownload.sha256(of: $0.appending(path: "file")) == abcChecksum)
        }
    }

    @Test(arguments: [("https://release-assets.githubusercontent.com/a", nil), ("https://evil.com/a", UpdateError.untrustedAddress), ("http://github.com/a", .untrustedAddress)])
    func followsRedirectsOnlyWithinGitHub(target: String, error: UpdateError?) async throws {
        let session = StubbedGitHub.session { $0.url?.absoluteString == target ? .init(body: Data("there".utf8)) : .init(status: 302, location: target) }
        var caught: UpdateError?, data: Data?
        do { data = try await TrustedDownload.data(URLRequest(url: URL(string: "https://github.com/a")!), session: session) } catch { caught = error as? UpdateError }
        #expect(caught == error && data == (error == nil ? Data("there".utf8) : nil))
    }

    @Test func stopsAtTheLimit() async throws {
        let session = StubbedGitHub.session { _ in .init(body: Data(count: 200_000)) }
        let request = URLRequest(url: URL(string: "https://github.com/a")!)
        var received = 0
        try await TrustedDownload.stream(request, limit: 200_000, session: session) { received += $0.count }
        #expect(received == 200_000)
        for limit in [199_999, 70_000] {
            received = 0
            await #expect(throws: UpdateError.tooLarge) {
                try await TrustedDownload.stream(request, limit: limit, session: session) { received += $0.count }
            }
            #expect(received <= limit)
        }
    }
}

private func makeApp(at app: URL, version: String, identifier: String = "com.videntic.renn", needs macOS: String = "14.0") throws {
    try FileManager.default.createDirectory(at: app.appending(path: "Contents/MacOS"), withIntermediateDirectories: true)
    try FileManager.default.copyItem(atPath: "/usr/bin/true", toPath: app.appending(path: "Contents/MacOS/Renn").path)
    let info = ["CFBundleIdentifier": identifier, "CFBundleShortVersionString": version, "CFBundleExecutable": "Renn", "LSMinimumSystemVersion": macOS]
    try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: app.appending(path: "Contents/Info.plist"))
}

private func withFolder(isolation: isolated (any Actor)? = #isolation, _ body: (URL) async throws -> Void) async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "renn-updater-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    try await body(folder)
}

@Suite struct UpdateSignatureTests {
    private let macOS = OperatingSystemVersion(majorVersion: 15, minorVersion: 2, patchVersion: 0)
    private let version = AppVersion("0.2.0")!

    @Test func pinsTheTeamOfTheRunningCopy() {
        #expect(UpdateSignature.expectedTeamID(running: "ABCDE12345") == "ABCDE12345")
        for running in [nil, "", "not set", "ABCDE12345\" or true"] { #expect(UpdateSignature.expectedTeamID(running: running) == "MKZ2WQAV4H") }
        #expect(UpdateSignature.requirement(teamID: "MKZ2WQAV4H")
            == #"anchor apple generic and identifier "com.videntic.renn" and certificate leaf[subject.OU] = "MKZ2WQAV4H""#)
    }

    /// Unsigned, signed by nobody in particular, and signed by Apple as something else.
    @Test func refusesAnyoneElsesSignature() async throws {
        try await withFolder { folder in
            let app = folder.appending(path: "Renn.app")
            try makeApp(at: app, version: "0.2.0")
            #expect(throws: UpdateError.untrustedSignature) { try UpdateSignature.verify(app, is: version, macOS: macOS) }
            for arguments in [["--force", "--sign", "-"], ["--verify", "--strict"]] {
                try #require(await UpdatePackage.run("/usr/bin/codesign", arguments + [app.path], within: 20) == 0)
            }
            #expect(throws: UpdateError.untrustedSignature) { try UpdateSignature.verify(app, is: version, macOS: macOS) }
            let apple = URL(filePath: "/System/Applications/Calculator.app")
            #expect(throws: UpdateError.untrustedSignature) { try UpdateSignature.verify(apple, is: version, macOS: macOS) }
        }
    }

    @Test(arguments: [
        ("0.2.0", "com.videntic.renn", "14.0", nil), ("0.2.0", "com.videntic.renn", "15.2", nil),
        ("0.1.0", "com.videntic.renn", "14.0", UpdateError.wrongVersion), ("0.3.0", "com.videntic.renn", "14.0", .wrongVersion),
        ("0.2.0", "com.evil.renn", "14.0", .wrongVersion), ("0.2.0", "com.videntic.renn", "15.3", .needsNewerMacOS("15.3")),
        ("0.2.0", "com.videntic.renn", "26", .needsNewerMacOS("26")),
    ])
    func readsWhatItSaysAboutItself(says: String, identifier: String, needs: String, error: UpdateError?) async throws {
        try await withFolder { folder in
            let app = folder.appending(path: "Renn.app")
            try makeApp(at: app, version: says, identifier: identifier, needs: needs)
            let check = { try UpdateSignature.verifyDescription(of: app, is: version, macOS: macOS) }
            if let error { #expect(throws: error, performing: check) } else { try check() }
        }
    }
}

// MARK: - The whole way

@MainActor
@Suite struct AppUpdaterTests {
    /// An installed copy, a release with a real disk image, and a record of what happened in which order.
    @MainActor
    private final class Bench {
        let folder: URL
        let installed: URL
        let settingsStore: SettingsStore
        var diskImage = Data()
        var latest = "0.2.0"
        var checksum: String?
        /// Sent before the connection goes quiet.
        var stuckAfter: Int?
        var obstacle: String?
        var otherCopies: [pid_t] = []
        private var hdiutil = "/usr/bin/hdiutil"
        var onPrepare: () throws -> Void = {}
        var accepts: @Sendable (URL, AppVersion) throws -> Void = {
            try UpdateSignature.verifyDescription(of: $0, is: $1, macOS: ProcessInfo.processInfo.operatingSystemVersion)
        }
        private(set) var events: [String] = []
        let requests = Log<URLRequest>()

        init(in folder: URL) async throws {
            self.folder = folder
            installed = folder.appending(path: "Applications/Renn.app", directoryHint: .isDirectory)
            // A path keeps it out of the user's own preferences folder.
            settingsStore = SettingsStore(defaults: try #require(UserDefaults(suiteName: folder.appending(path: "settings").path)))
            try makeApp(at: installed, version: "0.1.0")
            try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
            try makeApp(at: folder.appending(path: "volume/Renn.app"), version: "0.2.0")
            let image = folder.appending(path: "new.dmg")
            let arguments = ["makehybrid", "-quiet", "-hfs", "-o", image.path, folder.appending(path: "volume").path]
            try #require(await UpdatePackage.run("/usr/bin/hdiutil", arguments, within: 30) == 0)
            diskImage = try Data(contentsOf: image)
            checksum = try TrustedDownload.sha256(of: image)
        }

        func install(_ version: String) throws {
            try FileManager.default.removeItem(at: installed)
            try makeApp(at: installed, version: version)
        }

        /// Runs `script` before the real hdiutil, which it can also keep from running.
        func meddleWithHdiutil(_ script: String) throws {
            hdiutil = folder.appending(path: "hdiutil").path
            try Data("#!/bin/sh\n\(script)\nexec /usr/bin/hdiutil \"$@\"\n".utf8).write(to: URL(filePath: hdiutil))
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hdiutil)
        }

        func closeImages() {
            for path in leftovers.map({ temporary.appending(path: "\($0)/volume").path }) where FileManager.default.fileExists(atPath: path + "/Renn.app") {
                _ = GitHubCLI.output(of: "/usr/bin/hdiutil", ["detach", path, "-force", "-quiet"], within: 15)
            }
        }

        var temporary: URL { folder.appending(path: "temporary") }
        var requestedPaths: [String] { requests.values.compactMap { $0.url?.lastPathComponent } }
        var leftovers: [String] { (try? FileManager.default.contentsOfDirectory(atPath: temporary.path)) ?? ["?"] }

        var installedVersion: String {
            let info = NSDictionary(contentsOf: installed.appending(path: "Contents/Info.plist"))
            return info?["CFBundleShortVersionString"] as? String ?? "none"
        }

        func environment(current: String = "0.1.0") -> UpdateEnvironment {
            let (image, latest, checksum, stuckAfter, requests) = (diskImage, latest, checksum, stuckAfter, requests)
            let session = StubbedGitHub.session { request in
                requests.append(request)
                switch request.url?.lastPathComponent {
                case "latest": return .init(body: StubbedGitHub.release(latest, size: image.count))
                case "SHA256SUMS.txt": return .init(body: Data((checksum.map { "\($0)  Renn.dmg\n" } ?? "").utf8))
                case "Renn.dmg": return .init(body: image.prefix(stuckAfter ?? image.count), isStuck: stuckAfter != nil)
                default: return .init(status: 404)
                }
            }
            return UpdateEnvironment(
                currentVersion: AppVersion(current), session: session, verify: accepts, destination: { [installed] in installed }, otherCopies: { [self] in otherCopies },
                relaunch: { [self] in events.append("relaunch \($0.lastPathComponent) \(installedVersion)") },
                quit: { [self] in events.append("quit") }, temporaryFolder: temporary, hdiutil: hdiutil
            )
        }

        func updater(current: String = "0.1.0") -> AppUpdater {
            AppUpdater(settingsStore: settingsStore, environment: environment(current: current), host: UpdateHost(
                obstacle: { [self] in obstacle },
                prepare: { [self] in
                    events.append("prepare \(installedVersion), \(leftovers.count) left")
                    try onPrepare()
                },
                resume: { [self] in events.append("resume") }, didReplace: { [self] in events.append("replaced") }
            ))
        }
    }

    private func withBench(_ body: (Bench) async throws -> Void) async throws {
        try await withFolder {
            let bench = try await Bench(in: $0)
            defer { bench.closeImages() }
            try await body(bench)
        }
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<3000 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
    }

    private func reason(_ updater: AppUpdater) -> String? {
        if case .failed(_, let reason) = updater.phase { reason } else { nil }
    }

    // MARK: Installing

    @Test func replacesTheInstalledCopyOnceEverythingIsSaved() async throws {
        try await withBench { bench in
            let updater = bench.updater()
            var progress: [Double] = []
            let phases = updater.$phase.sink { if case .downloading(_, let fraction) = $0 { progress.append(fraction) } }
            defer { phases.cancel() }
            await updater.checkNow().value
            #expect(updater.isOffering && updater.phase.release?.version == AppVersion("0.2.0"))
            let headers = bench.requests.values.last?.allHTTPHeaderFields
            #expect(headers?["User-Agent"] == "Renn/0.1.0" && headers?["Accept"] == "application/vnd.github+json")

            updater.update()
            await updater.work?.value
            // Saved while the old version was still in place, with the disk image already gone.
            #expect(bench.events == ["prepare 0.1.0, 0 left", "replaced", "relaunch Renn.app 0.2.0", "quit"])
            #expect(bench.installedVersion == "0.2.0" && bench.leftovers.isEmpty)
            #expect(progress.first == 0 && progress.last == 1 && progress == progress.sorted() && progress.count > 3)
        }
    }

    private enum Trouble: CaseIterable { case otherChecksum, noChecksum, notAnImage, signature, olderThanPromised, unsavedEdits }

    @Test(arguments: Trouble.allCases)
    private func leavesTheInstalledCopyAlone(trouble: Trouble) async throws {
        try await withBench { bench in
            let expected: UpdateError
            switch trouble {
            case .otherChecksum: (bench.checksum, expected) = (String(repeating: "0", count: 64), .wrongChecksum)
            case .noChecksum: (bench.checksum, expected) = (nil, .wrongChecksum)
            case .notAnImage:
                bench.diskImage = Data("abc".utf8)
                (bench.checksum, expected) = (abcChecksum, .unreadableImage)
            case .signature:
                // The real thing. This copy has no signature at all.
                bench.accepts = { try UpdateSignature.verify($0, is: $1) }
                expected = .untrustedSignature
            case .olderThanPromised: (bench.latest, expected) = ("0.3.0", .wrongVersion)
            case .unsavedEdits:
                expected = UpdateError("Save your edits first.")
                bench.onPrepare = { throw expected }
            }
            let updater = bench.updater()
            await updater.checkNow().value
            updater.update()
            await updater.work?.value
            #expect(reason(updater) == expected.localizedDescription && updater.isOffering)
            #expect(bench.installedVersion == "0.1.0" && bench.leftovers.isEmpty)
            #expect(bench.events == (trouble == .unsavedEdits ? ["prepare 0.1.0, 0 left", "resume"] : []))

            // Trying again works as soon as what was in the way is gone.
            guard trouble == .unsavedEdits else { return }
            bench.onPrepare = {}
            updater.update()
            await updater.work?.value
            #expect(bench.installedVersion == "0.2.0" && bench.events.last == "quit")
        }
    }

    private enum Surprise: CaseIterable { case recording, otherCopy, sameVersion, newerVersion, unknownVersion }
    private enum Moment: CaseIterable { case before, whileDownloading, whileSaving }

    /// Another copy may be recording, and this one may be an old one that was opened from somewhere else.
    @Test(arguments: Surprise.allCases, Moment.allCases)
    private func isNeverInstalledOver(surprise: Surprise, moment: Moment) async throws {
        try await withBench { bench in
            let other = try Process.run(URL(filePath: "/bin/sleep"), arguments: ["300"])
            defer { other.terminate() }
            var expected = (reason: "Finish your recording before updating.", version: "0.1.0")
            let appear = {
                switch surprise {
                case .recording: bench.obstacle = expected.reason
                case .otherCopy:
                    bench.otherCopies = [other.processIdentifier]
                    expected.reason = "Quit the other copy of Renn before updating."
                case .sameVersion, .newerVersion:
                    expected.version = surprise == .sameVersion ? "0.2.0" : "0.3.0"
                    try bench.install(expected.version)
                    expected.reason = "Renn \(expected.version) is already installed in Applications. Quit this copy and open that one."
                case .unknownVersion:
                    expected = (UpdateError.unknownVersion(in: "Applications").localizedDescription, "nightly")
                    try bench.install(expected.version)
                }
            }
            let updater = bench.updater()
            await updater.checkNow().value
            if moment == .before { try appear() } else if moment == .whileSaving { bench.onPrepare = appear }
            updater.update()
            if moment == .whileDownloading { try appear() }
            await updater.work?.value
            #expect(reason(updater) == expected.reason && bench.installedVersion == expected.version && other.isRunning)
            #expect(bench.requestedPaths.contains("Renn.dmg") == (moment != .before) && bench.leftovers.isEmpty)
            #expect(bench.events == (moment == .whileSaving ? ["prepare 0.1.0, 0 left", "resume"] : []))
        }
    }

    /// It may be newer, or only half copied. Once the user has moved it away, the update goes through.
    @Test func aCopyWithoutAReadableVersionIsNeverReplaced() async throws {
        try await withBench { bench in
            let updater = bench.updater(), info = bench.installed.appending(path: "Contents/Info.plist")
            await updater.checkNow().value
            func value(_ version: String) -> String { "<plist version=\"1.0\"><dict><key>CFBundleShortVersionString</key>\(version)</dict></plist>" }
            for text in [nil, "", "abc", "<plist version=\"1.0\"><array/></plist>", value("<integer>3</integer>"), value("<string></string>"), value("<string>1.0</string>")] {
                try FileManager.default.removeItem(at: info)
                try text.map { try Data($0.utf8).write(to: info) }
                updater.update()
                #expect(updater.work == nil && reason(updater)?.contains("can’t tell which version is in “Applications”") == true, "\(text ?? "none")")
                if text == nil { try Data().write(to: info) }
            }
            #expect(FileManager.default.fileExists(atPath: bench.installed.appending(path: "Contents/MacOS/Renn").path))
            #expect(!bench.requestedPaths.contains("Renn.dmg") && bench.events.isEmpty)
            try FileManager.default.removeItem(at: bench.installed)
            updater.update()
            await updater.work?.value
            #expect(bench.installedVersion == "0.2.0" && bench.events.last == "quit")
        }
    }

    /// Whether an image from `folder` is open, mounted or not. hdiutil may miss one while others come and go, so this can't
    /// tell that one is.
    private func isAttached(_ folder: URL) async throws -> Bool {
        let script = "disks=$(/usr/bin/hdiutil info) || exit 2; case $disks in *\(folder.lastPathComponent)*) exit 0;; esac; exit 1"
        let status = await UpdatePackage.run("/bin/sh", ["-c", script], within: 30)
        try #require(status == 0 || status == 1)
        return status == 0
    }

    @Test(arguments: [0, 15, 40, 80, 150])
    func quittingWhileTheDiskImageOpensLeavesNothingAttached(milliseconds: Int) async throws {
        try await withBench { bench in
            let updater = bench.updater()
            await updater.checkNow().value
            updater.update()
            try await waitUntil { if case .verifying = updater.phase { true } else { false } }
            try await Task.sleep(for: .milliseconds(milliseconds))
            await updater.stop()
            // Over, rather than given up on.
            #expect(updater.work == nil)
            #expect(try await !isAttached(bench.folder) && bench.leftovers.isEmpty)
        }
    }

    /// When hdiutil hangs, it is killed, and macOS mounts the image a moment later. This one does so whatever happens to the
    /// download meanwhile.
    @Test(arguments: [true, false])
    func aDiskImageThatOpensAfterAllIsClosedAgain(isQuitting: Bool) async throws {
        try await withBench { bench in
            let copy = bench.folder.appending(path: "copy.dmg").path, over = bench.folder.appending(path: "over").path
            try bench.meddleWithHdiutil(#"""
            [ "$1" = attach ] && {
                ln "$2" \#(copy)
                (sleep 0.3; mkdir -p "$9"; /usr/bin/hdiutil attach \#(copy) -quiet -nobrowse -readonly -noverify -mountpoint "$9"; touch \#(over)) &
                kill -9 $$
            }
            """#)
            let updater = bench.updater()
            await updater.checkNow().value
            updater.update()
            if isQuitting {
                try await waitUntil { if case .verifying = updater.phase { true } else { false } }
                await updater.stop()
                #expect(updater.work == nil)
            } else {
                await updater.work?.value
                #expect(reason(updater) == UpdateError.unreadableImage.localizedDescription)
            }
            try await waitUntil { FileManager.default.fileExists(atPath: over) }
            #expect(try await !isAttached(bench.folder) && bench.leftovers.isEmpty)
            #expect(bench.installedVersion == "0.1.0" && bench.events.isEmpty)
        }
    }

    @Test func aBusyDiskImageIsClosedByForce() async throws {
        try await withBench { bench in
            try bench.meddleWithHdiutil(#"case "$*" in detach*-quiet) exit 16;; esac"#)
            let updater = bench.updater()
            await updater.checkNow().value
            updater.update()
            await updater.work?.value
            #expect(bench.installedVersion == "0.2.0" && bench.events.last == "quit")
            #expect(try await !isAttached(bench.folder) && bench.leftovers.isEmpty)
        }
    }

    /// Nobody would see it, so Renn neither goes on nor forgets about it.
    @Test(arguments: [true, false])
    func nothingIsReplacedWhileTheDiskImageStaysOpen(isQuitting: Bool) async throws {
        try await withBench { bench in
            let stuck = bench.folder.appending(path: "stuck")
            try Data().write(to: stuck)
            try bench.meddleWithHdiutil(#"[ "$1" = detach ] && [ -e \#(stuck.path) ] && exit 16"#)
            let updater = bench.updater()
            await updater.checkNow().value
            // Trying again is no way around it.
            for _ in 0..<2 {
                updater.update()
                await updater.work?.value
                #expect(reason(updater) == UpdateError.openImage.localizedDescription)
                #expect(bench.installedVersion == "0.1.0" && bench.events.isEmpty)
                // Still the only one, still open, and nothing of it was deleted.
                let folder = bench.temporary.appending(path: try #require(bench.leftovers.first))
                #expect(try bench.leftovers.count == 1 && FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == ["Renn.dmg", "volume"])
                #expect(FileManager.default.fileExists(atPath: folder.appending(path: "volume/Renn.app/Contents/Info.plist").path))
            }

            try FileManager.default.removeItem(at: stuck)
            if isQuitting { await updater.stop() } else { updater.update() }
            await updater.work?.value
            #expect(bench.installedVersion == (isQuitting ? "0.1.0" : "0.2.0"))
            #expect(try await !isAttached(bench.folder) && bench.leftovers.isEmpty)
        }
    }

    @Test func aToolEndsInTimeButIsNeverCutShort() async throws {
        #expect(await UpdatePackage.run("/bin/sleep", ["30"], within: 0.2) == nil)
        #expect(await UpdatePackage.run("/nowhere", [], within: 10) == nil)
        #expect(await UpdatePackage.run("/usr/bin/false", [], within: 10) == 1)
        let tool = Task { await UpdatePackage.run("/bin/sleep", ["0.5"], within: 30) }
        try await Task.sleep(for: .milliseconds(100))
        tool.cancel()
        #expect(await tool.value == 0)
    }

    @Test func cancellingTheDownloadLeavesNothingBehind() async throws {
        try await withBench { bench in
            bench.stuckAfter = bench.diskImage.count / 2
            let updater = bench.updater()
            await updater.checkNow().value
            updater.update()
            try await waitUntil { if case .downloading(_, let fraction) = updater.phase { fraction > 0.3 } else { false } }
            #expect(bench.leftovers.count == 1)
            updater.cancel()
            await updater.work?.value
            guard case .available = updater.phase else { return #expect(Bool(false), "\(updater.phase)") }
            #expect(bench.leftovers.isEmpty && bench.events.isEmpty)

            // Quitting does the same.
            updater.update()
            try await waitUntil { !bench.leftovers.isEmpty }
            await updater.stop()
            #expect(bench.leftovers.isEmpty)
            #expect(bench.installedVersion == "0.1.0")
        }
    }

    @Test func saysSoWhenTheFolderCannotBeChanged() async throws {
        try await withBench { bench in
            let updater = bench.updater(), applications = bench.installed.deletingLastPathComponent().path
            await updater.checkNow().value
            try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: applications)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: applications) }
            updater.update()
            #expect(updater.work == nil && reason(updater)?.contains("“Applications”") == true)
            #expect(!bench.requestedPaths.contains("Renn.dmg"))
        }
    }

    // MARK: Looking

    @Test func looksByItselfOnlyWhenItMay() async throws {
        try await withBench { bench in
            let updater = bench.updater()
            var settings = bench.settingsStore.load()
            #expect(settings.autoCheckForUpdates)
            settings.autoCheckForUpdates = false
            try bench.settingsStore.save(settings)
            #expect(await !updater.checkAutomatically())
            settings.autoCheckForUpdates = true
            try bench.settingsStore.save(settings)
            bench.obstacle = "Recording"
            #expect(await !updater.checkAutomatically())
            #expect(bench.requestedPaths.isEmpty && !updater.isOffering)

            bench.obstacle = nil
            async let one = updater.checkAutomatically(), other = updater.checkAutomatically()
            #expect(await [one, other].count { $0 } == 1)
            #expect(bench.requestedPaths == ["latest"] && updater.isOffering)
        }
    }

    @Test func staysQuietAboutADismissedVersion() async throws {
        try await withBench { bench in
            var updater = bench.updater()
            await updater.checkAutomatically()
            updater.dismiss()
            #expect(!updater.isOffering)
            // Also after it was opened again. Settings still knows.
            updater = bench.updater()
            await updater.checkAutomatically()
            #expect(!updater.isOffering && updater.phase.release != nil)
            await updater.checkNow().value
            #expect(updater.isOffering)
            updater.dismiss()
            bench.latest = "0.2.1"
            updater = bench.updater()
            await updater.checkAutomatically()
            #expect(updater.isOffering)
        }
    }

    @Test(arguments: [("0.2.0", "up to date"), ("0.10.0", "a downgrade"), ("0.2.0-beta.1", "leaving the beta")])
    func offersOnlyWhatIsNewer(current: String, case: String) async throws {
        try await withBench { bench in
            let updater = bench.updater(current: current)
            await updater.checkNow().value
            #expect(updater.isOffering == current.contains("-") && (updater.phase == .upToDate) == !current.contains("-"))
        }
    }

    @Test func onlySaysWhyWhenAsked() async {
        let updater = AppUpdater.idle(version: "0.1.0", session: StubbedGitHub.session { _ in .init(status: 403) })
        #expect(await !updater.checkAutomatically())
        #expect(updater.checkError == nil)
        await updater.checkNow().value
        #expect(updater.checkError == UpdateError.server(403).localizedDescription && !updater.isOffering && !updater.isChecking)
    }

    // MARK: With the rest of Renn

    @Test func aRecordingIsNeverCutShort() async throws {
        try await withBench { bench in
            try await withController(SessionEnvironment(hasScreenRecording: true, updates: bench.environment())) { controller, _, _ in
                await controller.updater.checkNow().value
                controller.startSession()
                try await waitUntil { controller.liveSession != nil }
                controller.updater.update()
                #expect(reason(controller.updater) == "Finish your recording before updating." && controller.liveSession != nil)
                #expect(bench.installedVersion == "0.1.0")
                await controller.prepareToQuit()
            }
        }
    }

    /// Started while everything is being saved, it would be cut short by the new copy. So would a deletion that is still
    /// waiting for that save.
    @Test func nothingNewStartsWhileItIsBeingReplaced() async throws {
        try await withBench { bench in
            try await withController(SessionEnvironment(hasScreenRecording: true, updates: bench.environment())) { controller, store, _ in
                let session = try await store.createSession()
                let ship = controller.reviewActions(for: session.id).onShipToLinear
                let pin = PinItem(title: "A", appName: "Arc"), other = PinItem(title: "C", appName: "Arc")
                var actions = controller.reviewActions(for: session.id)
                var refusals: [NitError?] = []
                var versionWhenDeleted: String?
                actions.onDeletePin = { _ in
                    try await Task.sleep(for: .milliseconds(200))
                    versionWhenDeleted = bench.installedVersion
                }
                actions.onUpdatePin = { _ in
                    // Not by itself while the disk image is still there, but right before the swap.
                    guard bench.leftovers.isEmpty else { throw NitError.storageFailed("not yet") }
                    controller.startSession()
                    controller.review.model?.delete(other.id)
                    do { _ = try await ship(session, [], false) } catch { refusals.append(error as? NitError) }
                }
                let model = SessionReviewModel(
                    session: QASession(id: session.id, pins: [pin, other]), directory: store.directory(for: session.id), totalBytes: 0,
                    groupIssues: false, actions: actions
                )
                controller.review.model = model
                await controller.updater.checkNow().value
                let typing = controller.updater.$phase.sink {
                    if case .installing = $0 { model.binding(pin.id, \.title, default: "").wrappedValue = "B" }
                }
                defer { typing.cancel() }
                controller.updater.update()
                await controller.updater.work?.value
                #expect(refusals == [.linearRequestFailed("Renn is closing. Try again once it’s open again.")])
                #expect(controller.liveSession == nil && bench.installedVersion == "0.2.0" && bench.events.last == "quit")
                #expect(versionWhenDeleted == "0.1.0")
            }
        }
    }

    /// Quitting waits for the disk image, and the review window can still be used until then.
    @Test func whatIsDeletedWhileTheDiskImageClosesIsDeletedBeforeQuitting() async throws {
        try await withBench { bench in
            let opening = bench.folder.appending(path: "opening").path
            try bench.meddleWithHdiutil(#"[ "$1" = attach ] && { touch \#(opening); sleep 1; }"#)
            try await withController(SessionEnvironment(hasScreenRecording: true, updates: bench.environment())) { controller, store, _ in
                let session = try await store.createSession(), pin = PinItem(title: "A", appName: "Arc")
                var actions = controller.reviewActions(for: session.id), isDeleted = false
                actions.onDeletePin = { _ in
                    try await waitUntil { bench.leftovers.isEmpty }
                    try await Task.sleep(for: .milliseconds(300))
                    isDeleted = true
                }
                let model = SessionReviewModel(
                    session: QASession(id: session.id, pins: [pin]), directory: store.directory(for: session.id), totalBytes: 0,
                    groupIssues: false, actions: actions
                )
                controller.review.model = model
                await controller.updater.checkNow().value
                controller.updater.update()
                try await waitUntil { FileManager.default.fileExists(atPath: opening) }
                let quitting = Task { await controller.prepareToQuit() }
                try await Task.sleep(for: .milliseconds(300))
                model.delete(pin.id)
                #expect(await quitting.value && isDeleted && controller.updater.work == nil)
                #expect(try await !isAttached(bench.folder) && bench.leftovers.isEmpty && bench.installedVersion == "0.1.0")
            }
        }
    }

    /// Kept, everything goes on as before. Given up, the update goes on, and nothing asks again on the way out.
    @Test(arguments: [true, false])
    func editsAreSavedOrGivenUpBeforeAnythingIsReplaced(givesUp: Bool) async throws {
        try await withBench { bench in
            try await withController(SessionEnvironment(hasScreenRecording: true, updates: bench.environment())) { controller, store, _ in
                let pin = PinItem(title: "A", appName: "Arc")
                var actions = controller.reviewActions(for: "s")
                actions.onUpdatePin = { _ in throw NitError.storageFailed("disk full") }
                let model = SessionReviewModel(
                    session: QASession(id: "s", pins: [pin]), directory: store.directory(for: "s"), totalBytes: 0, groupIssues: false, actions: actions
                )
                controller.review.model = model
                model.binding(pin.id, \.title, default: "").wrappedValue = "B"
                var versionsWhenAsked: [String] = []
                controller.review.confirmDiscard = { _ in
                    versionsWhenAsked.append(bench.installedVersion)
                    return givesUp
                }
                let updater = controller.updater
                await updater.checkNow().value
                updater.update()
                await updater.work?.value
                // Once, even though saving still fails.
                #expect(versionsWhenAsked == ["0.1.0"])

                if givesUp {
                    #expect(bench.installedVersion == "0.2.0" && bench.events.last == "quit")
                    controller.review.confirmDiscard = { _ in
                        versionsWhenAsked.append("again")
                        return false
                    }
                    #expect(await controller.prepareToQuit())
                    #expect(versionsWhenAsked == ["0.1.0"])
                } else {
                    #expect(reason(updater) == "Save your edits in Review before updating." && model.hasUnsavedEdits)
                    #expect(bench.installedVersion == "0.1.0" && bench.events.isEmpty)
                    controller.startSession()
                    try await waitUntil { controller.liveSession != nil }
                    #expect(controller.liveSession != nil)
                    controller.review.confirmDiscard = { _ in
                        updater.update()
                        return updater.work == nil
                    }
                    #expect(await controller.prepareToQuit())
                }
            }
        }
    }

    /// An open Settings window saves its own copy of everything.
    @Test func settingsKeepTheDismissedVersion() async throws {
        try await withController(SessionEnvironment()) { controller, _, _ in
            let window = controller.settingsStore.load()
            var settings = window
            settings.dismissedUpdateVersion = "0.2.0"
            try controller.settingsStore.save(settings)
            try controller.applySettings(window)
            #expect(controller.settingsStore.load().dismissedUpdateVersion == "0.2.0")
        }
    }

    /// The real release from GitHub, into a folder of its own. Opt-in: set `RENN_UPDATE_LIVE=1`.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["RENN_UPDATE_LIVE"] != nil))
    func installsTheRealRelease() async throws {
        try await withBench { bench in
            try bench.install("0.0.1")
            var environment = bench.environment(current: "0.0.1")
            environment.session = TrustedDownload.session
            // What runs this test is signed by Apple, so its team isn't the one to expect.
            environment.verify = { try UpdateSignature.verify($0, is: $1, teamID: UpdateSignature.officialTeamID) }
            let updater = AppUpdater(settingsStore: bench.settingsStore, environment: environment, host: UpdateHost(
                obstacle: { nil }, prepare: {}, resume: {}, didReplace: {}
            ))
            await updater.checkNow().value
            let version = try #require(updater.phase.release).version
            updater.update()
            await updater.work?.value
            #expect(reason(updater) == nil && bench.leftovers.isEmpty)
            try UpdateSignature.verify(bench.installed, is: version, teamID: UpdateSignature.officialTeamID)
            #expect(throws: UpdateError.untrustedSignature) { try UpdateSignature.verify(bench.installed, is: version, teamID: "ABCDE12345") }
        }
    }
}
