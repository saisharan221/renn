import CryptoKit
import Foundation
import Security

/// A semantic version, such as `0.2.0` or `0.2.0-beta.1`.
struct AppVersion: Comparable, CustomStringConvertible, Sendable {
    private let core: [Int]
    private let prerelease: String

    var isPrerelease: Bool { !prerelease.isEmpty }

    var description: String {
        core.map(String.init).joined(separator: ".") + (isPrerelease ? "-" + prerelease : "")
    }

    /// Nil for anything else. A leading `v`, as in a tag, and build metadata are left out.
    init?(_ text: String) {
        let text = text.hasPrefix("v") ? text.dropFirst() : text[...]
        let parts = text.prefix { $0 != "+" }.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        // `Int` alone would also take a sign.
        guard let core = parts[0].wholeMatch(of: /([0-9]+)\.([0-9]+)\.([0-9]+)/)?.output,
              let major = Int(core.1), let minor = Int(core.2), let patch = Int(core.3),
              parts.count == 1 || parts[1].wholeMatch(of: /[0-9A-Za-z-]+(\.[0-9A-Za-z-]+)*/) != nil
        else { return nil }
        self.core = [major, minor, patch]
        prerelease = parts.count == 1 ? "" : String(parts[1])
    }

    /// This copy's own. Nil outside an app bundle, as with `swift run`.
    static var running: AppVersion? {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String).flatMap(AppVersion.init)
    }

    static func < (left: Self, right: Self) -> Bool {
        if left.core != right.core { return left.core.lexicographicallyPrecedes(right.core) }
        // A prerelease comes before the version it leads up to. Numbers in it count as such: beta.2 is before beta.11.
        guard left.isPrerelease, right.isPrerelease else { return left.isPrerelease && !right.isPrerelease }
        return left.prerelease.compare(right.prerelease, options: [.numeric, .literal]) == .orderedAscending
    }
}

/// Why there is no update, for display.
struct UpdateError: LocalizedError, Equatable {
    let errorDescription: String?

    init(_ reason: String) { errorDescription = reason }

    static let incompleteRelease = Self("The newest release isn’t complete yet. Try again in a while.")
    static let untrustedAddress = Self("The download pointed somewhere other than GitHub, so it was stopped.")
    static let tooLarge = Self("The download is larger than Renn should be, so it was stopped.")
    static let wrongChecksum = Self("The download doesn’t match its published checksum, so it wasn’t installed.")
    static let unreadableImage = Self("The downloaded disk image couldn’t be opened.")
    static let openImage = Self("The downloaded disk image couldn’t be closed again, so nothing was installed. Try again, or restart your Mac first.")
    static let untrustedSignature = Self("The download isn’t signed by Renn’s developer, so it wasn’t installed.")
    static let wrongVersion = Self("The download isn’t the version it should be, so it wasn’t installed.")
    static let otherCopyOpen = Self("Quit the other copy of Renn before updating.")
    static func alreadyInstalled(_ version: AppVersion, in folder: String) -> Self {
        Self("Renn \(version) is already installed in \(folder). Quit this copy and open that one.")
    }
    static func unknownVersion(in folder: String) -> Self {
        Self("Renn can’t tell which version is in “\(folder)”, so it wasn’t replaced. Download the new version and drag it there instead.")
    }
    static func needsNewerMacOS(_ version: String) -> Self { Self("This version of Renn needs macOS \(version) or later.") }
    static func cannotReplace(in folder: String) -> Self {
        Self("Renn can’t change “\(folder)” on this Mac. Download the new version and drag it there instead.")
    }
    static func server(_ status: Int) -> Self {
        Self(([403, 429].contains(status) ? "GitHub is busy right now." : "GitHub answered with an error (\(status)).") + " Try again in a while.")
    }
}

/// A published version and what it takes to install it.
struct AppRelease: Equatable, Sendable {
    struct Asset: Equatable, Sendable {
        let name: String
        let url: URL
        let size: Int
    }

    let version: AppVersion
    /// Its notes, on GitHub.
    let page: URL
    let diskImage: Asset
    let checksums: Asset

    static let latestURL = URL(string: "https://api.github.com/repos/saisharan221/renn/releases/latest")!

    private struct Response: Decodable {
        struct Asset: Decodable {
            let name: String
            let browserDownloadUrl: String
            let size: Int
        }
        let tagName: String
        let htmlUrl: String
        let draft: Bool
        let prerelease: Bool
        let assets: [Asset]
    }

    /// Nil when it is a draft or a prerelease, which nobody is offered.
    static func parse(_ json: Data) throws -> AppRelease? {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let response = try decoder.decode(Response.self, from: json)
        guard let version = AppVersion(response.tagName) else { throw UpdateError.incompleteRelease }
        if response.draft || response.prerelease || version.isPrerelease { return nil }

        func asset(_ names: String...) throws -> Asset {
            let found = names.lazy.compactMap { name in response.assets.first { $0.name == name } }.first
            guard let found else { throw UpdateError.incompleteRelease }
            guard let url = URL(string: found.browserDownloadUrl), TrustedDownload.isTrusted(url) else { throw UpdateError.untrustedAddress }
            return Asset(name: found.name, url: url, size: found.size)
        }
        guard let page = URL(string: response.htmlUrl), TrustedDownload.isTrusted(page) else { throw UpdateError.untrustedAddress }
        return try AppRelease(
            version: version, page: page, diskImage: asset("Renn.dmg", "Renn-\(version).dmg"), checksums: asset("SHA256SUMS.txt")
        )
    }

    /// The one for `name` in what `shasum -a 256` wrote. Nil when it is missing, malformed, or there are two different ones.
    static func checksum(of name: String, in list: String) -> String? {
        let found = list.split(whereSeparator: \.isNewline).compactMap { line -> String? in
            // Two spaces, or a space and an asterisk for a file read as binary.
            guard let match = line.wholeMatch(of: /([0-9A-Fa-f]{64}) [ *](.+)/), match.2 == name else { return nil }
            return match.1.lowercased()
        }
        return Set(found).count == 1 ? found[0] : nil
    }
}

/// Downloads that never leave HTTPS and GitHub, redirects included.
enum TrustedDownload {
    static let fileHosts: Set<String> = ["github.com", "objects.githubusercontent.com", "release-assets.githubusercontent.com"]
    static let apiHosts: Set<String> = ["api.github.com"]

    /// Keeps nothing on disk, and gives up on a server that goes quiet.
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 15 * 60
        return URLSession(configuration: configuration)
    }()

    static func isTrusted(_ url: URL, hosts: Set<String> = fileHosts) -> Bool {
        url.scheme?.lowercased() == "https" && url.user() == nil && [nil, 443].contains(url.port)
            && hosts.contains(url.host()?.lowercased() ?? "")
    }

    private final class RedirectGuard: NSObject, URLSessionTaskDelegate {
        let hosts: Set<String>

        init(hosts: Set<String>) { self.hosts = hosts }

        /// Turned down, a redirect is itself the answer, which isn't a 200.
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest
        ) async -> URLRequest? {
            request.url.map { isTrusted($0, hosts: hosts) } == true ? request : nil
        }
    }

    /// Hands over what arrives in pieces, never more than `limit` bytes of it.
    static func stream(
        _ request: URLRequest, from hosts: Set<String> = fileHosts, limit: Int, session: URLSession, to receive: (Data) async throws -> Void
    ) async throws {
        guard let url = request.url, isTrusted(url, hosts: hosts) else { throw UpdateError.untrustedAddress }
        let (bytes, response) = try await session.bytes(for: request, delegate: RedirectGuard(hosts: hosts))
        // Otherwise it would go on in the background after an error here.
        defer { bytes.task.cancel() }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if 300..<400 ~= status { throw UpdateError.untrustedAddress }
        guard status == 200 else { throw UpdateError.server(status) }
        guard response.expectedContentLength <= limit else { throw UpdateError.tooLarge }

        let pieceSize = 1 << 16
        var piece = Data(capacity: pieceSize), total = 0
        for try await byte in bytes {
            piece.append(byte)
            guard piece.count == pieceSize else { continue }
            total += piece.count
            guard total <= limit else { throw UpdateError.tooLarge }
            try await receive(piece)
            piece.removeAll(keepingCapacity: true)
        }
        guard total + piece.count <= limit else { throw UpdateError.tooLarge }
        try await receive(piece)
        try Task.checkCancellation()
    }

    /// All of it, for something small.
    static func data(_ request: URLRequest, from hosts: Set<String> = fileHosts, session: URLSession) async throws -> Data {
        var data = Data()
        try await stream(request, from: hosts, limit: 1 << 20, session: session) { data += $0 }
        return data
    }

    static func sha256(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256()
        while let piece = try handle.read(upToCount: 1 << 20), !piece.isEmpty { hash.update(data: piece) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// Who may have signed an update, and what it has to say about itself.
enum UpdateSignature {
    static let bundleIdentifier = "com.videntic.renn"
    /// Obsidian Peaks, which signs the releases.
    static let officialTeamID = "MKZ2WQAV4H"

    /// Apple vouches for the certificate, and it belongs to that team.
    static func requirement(teamID: String) -> String {
        #"anchor apple generic and identifier "\#(bundleIdentifier)" and certificate leaf[subject.OU] = "\#(teamID)""#
    }

    /// The team behind the running copy. A build signed on this Mac has none, and then only an official release will do.
    static func expectedTeamID(running: String? = runningTeamID()) -> String {
        guard let running, running.wholeMatch(of: /[A-Z0-9]{10}/) != nil else { return officialTeamID }
        return running
    }

    static func runningTeamID() -> String? {
        var code: SecCode?, onDisk: SecStaticCode?, information: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &onDisk) == errSecSuccess, let onDisk,
              SecCodeCopySigningInformation(onDisk, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess
        else { return nil }
        return (information as? [CFString: Any])?[kSecCodeInfoTeamIdentifier] as? String
    }

    /// Throws unless `app` is exactly `version` of Renn, signed by `teamID`, untouched since, and runs on this macOS.
    static func verify(
        _ app: URL, is version: AppVersion, teamID: String = expectedTeamID(),
        macOS: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion
    ) throws {
        var code: SecStaticCode?, requirement: SecRequirement?
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate | kSecCSRestrictSymlinks)
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(self.requirement(teamID: teamID) as CFString, [], &requirement) == errSecSuccess,
              let requirement, SecStaticCodeCheckValidityWithErrors(code, flags, requirement, nil) == errSecSuccess
        else { throw UpdateError.untrustedSignature }
        try verifyDescription(of: app, is: version, macOS: macOS)
    }

    /// Read from disk every time. `Bundle` would remember what was there before.
    static func info(of app: URL) -> [String: Any] {
        guard let data = try? Data(contentsOf: app.appending(path: "Contents/Info.plist")) else { return [:] }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] ?? [:]
    }

    /// Covered by the signature, so only worth reading after it. An older release is signed just as well as a new one.
    static func verifyDescription(of app: URL, is version: AppVersion, macOS: OperatingSystemVersion) throws {
        let info = info(of: app)
        guard info["CFBundleIdentifier"] as? String == bundleIdentifier,
              info["CFBundleShortVersionString"] as? String == version.description
        else { throw UpdateError.wrongVersion }
        // Replacing a copy that runs with one that doesn't would leave the user without either.
        guard let needed = info["LSMinimumSystemVersion"] as? String else { return }
        let parts = needed.split(separator: ".").compactMap { Int($0) } + [0, 0, 0]
        if [macOS.majorVersion, macOS.minorVersion, macOS.patchVersion].lexicographicallyPrecedes(parts.prefix(3)) {
            throw UpdateError.needsNewerMacOS(needed)
        }
    }
}
