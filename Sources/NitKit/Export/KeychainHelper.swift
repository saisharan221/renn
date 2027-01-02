import Darwin
import Foundation
import LocalAuthentication
import Security

public enum KeySource: String, Sendable {
    /// `denied`: a key is saved, but it can't be read.
    case saved, environment, githubCLI, denied, none
}

/// Where the key for Linear or GitHub came from, or why there is none.
public enum LinearKeyResolution: Equatable, Sendable {
    case found(key: String, source: KeySource)
    /// A key is saved but can't be read. Never silently replaced by another credential.
    case denied
    case missing

    public var key: String? {
        if case .found(let key, _) = self { key } else { nil }
    }

    public var source: KeySource {
        switch self {
        case .found(_, let source): source
        case .denied: .denied
        case .missing: .none
        }
    }
}

/// What Settings shows about a key. Of a saved one, only that it is there.
public struct APIKeyStatus: Equatable, Sendable {
    public let source: KeySource
    /// For example "lin_api_••••••••1a2b". Only for a key from the environment.
    public let maskedKey: String?

    init(source: KeySource, maskedKey: String? = nil) {
        self.source = source
        self.maskedKey = maskedKey
    }

    /// Keeps the last four characters, and nothing at all of a key too short to spare them.
    static func mask(_ key: String) -> String {
        let prefix = ["lin_api_", "github_pat_", "ghp_", "gho_", "gsk_", "sk-ant-", "sk-"].first(where: key.hasPrefix) ?? ""
        return prefix + "••••••••" + (key.count >= 20 ? String(key.suffix(4)) : "")
    }
}

/// What looking for a saved key returned.
enum KeychainRead: Equatable {
    case found(String)
    case denied
    case missing
}

/// The user's API keys. They live in `CredentialsStore`; one that an earlier version left in the Keychain moves there the
/// first time it is needed. Linear's also falls back to the environment.
struct KeychainHelper: Sendable {
    static let linearAccount = "LINEAR_API_KEY"

    var credentials = CredentialsStore()
    var legacy = LegacyKeychain.login

    /// Whether a key is saved. Never shows a prompt.
    func status(account: String) -> APIKeyStatus {
        switch credentials.read(account) {
        case .found: APIKeyStatus(source: .saved)
        case .denied: APIKeyStatus(source: .denied)
        case .missing: APIKeyStatus(source: .none)
        case nil: APIKeyStatus(source: legacy.status(account))
        }
    }

    /// Looks in the same order as `resolveLinearAPIKey`.
    func linearAPIKeyStatus(environment: [String: String] = ProcessInfo.processInfo.environment) -> APIKeyStatus {
        let saved = status(account: Self.linearAccount)
        guard saved.source == .none, let key = Self.trimmed(environment[Self.linearAccount]) else { return saved }
        return APIKeyStatus(source: .environment, maskedKey: APIKeyStatus.mask(key))
    }

    /// The Keychain can block on a prompt, once per key that is still in there; call off the main actor.
    func readKey(account: String) -> KeychainRead {
        if let saved = credentials.read(account) { return saved }
        let old = legacy.read(account)
        if case .found(let key) = old { return migrate(key, account) }
        // Someone else may have moved it between the two looks.
        return credentials.read(account) ?? old
    }

    /// macOS may have waited for the user for minutes, so a key saved or cleared meanwhile wins. The old one is deleted
    /// only once the file that replaces it is on disk. Until then it stays, and moves another time.
    private func migrate(_ key: String, _ account: String) -> KeychainRead {
        var isReplaced = false
        let moved = try? credentials.update { contents -> KeychainRead in
            if contents[account] == nil, !contents.managed.contains(account) {
                switch legacy.status(account) {
                case .none: return .missing
                case .saved: contents[account] = key
                // The Keychain has a problem, so nothing in it is touched.
                case .denied, .environment, .githubCLI: return .found(key)
                }
            }
            isReplaced = true
            return contents[account].map(KeychainRead.found) ?? .missing
        } afterwards: {
            if isReplaced { try? legacy.delete(account) }
        }
        return moved ?? .found(key)
    }

    /// Adds or replaces the key. A blank key deletes it.
    func saveKey(_ key: String, account: String) throws {
        guard let key = Self.trimmed(key) else { return try deleteKey(account: account) }
        try credentials.update { $0[account] = key } afterwards: { try? legacy.delete(account) }
    }

    /// Succeeds when there is nothing to delete. Throws if one stays in the Keychain, even though it isn't used any more.
    func deleteKey(account: String) throws {
        var leftover: (any Error)?
        func deleteOld() { do { try legacy.delete(account) } catch { leftover = error } }
        do {
            try credentials.update { $0[account] = nil } afterwards: { deleteOld() }
        } catch {
            deleteOld()
            throw error
        }
        if let leftover { throw leftover }
    }

    // MARK: Resolution

    /// The saved key, then the `LINEAR_API_KEY` environment variable. One that can't be read stops there, so a different
    /// account's key is never used behind the user's back. Call off the main actor.
    func resolveLinearAPIKey(environment: [String: String] = ProcessInfo.processInfo.environment) -> LinearKeyResolution {
        switch readKey(account: Self.linearAccount) {
        case .found(let key): return .found(key: key, source: .saved)
        case .denied: return .denied
        case .missing: break
        }
        return Self.trimmed(environment[Self.linearAccount]).map { .found(key: $0, source: .environment) } ?? .missing
    }

    // MARK: GitHub

    static let githubAccount = "github_token"

    /// GitHub's token was never in the Keychain, so nothing looks for it there.
    var forGitHub: KeychainHelper {
        KeychainHelper(credentials: credentials, legacy: LegacyKeychain(status: { _ in .none }, read: { _ in .missing }, delete: { _ in }))
    }

    /// The first of GitHub's own environment variables that is set.
    static func githubVariable(in environment: [String: String] = ProcessInfo.processInfo.environment) -> (name: String, token: String)? {
        ["GITHUB_TOKEN", "GH_TOKEN"].lazy.compactMap { name in trimmed(environment[name]).map { (name, $0) } }.first
    }

    /// The saved token, then the environment, then the login of GitHub's own command line tool. A saved one that can't
    /// be read stops there, as for Linear. Can take a few seconds; call off the main actor.
    func resolveGitHubToken(
        environment: [String: String] = ProcessInfo.processInfo.environment, cli: () -> String? = GitHubCLI.token
    ) -> LinearKeyResolution {
        switch forGitHub.readKey(account: Self.githubAccount) {
        case .found(let token): return .found(key: token, source: .saved)
        case .denied: return .denied
        case .missing: break
        }
        if let variable = Self.githubVariable(in: environment) { return .found(key: variable.token, source: .environment) }
        return Self.trimmed(cli()).map { .found(key: $0, source: .githubCLI) } ?? .missing
    }

    static func trimmed(_ key: String?) -> String? {
        guard let key = key?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else { return nil }
        return key
    }
}

/// Whoever uses `gh` is logged in to GitHub already.
enum GitHubCLI {
    private static let paths = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", "/usr/bin/gh"]

    @Sendable static func token() -> String? {
        paths.first(where: FileManager.default.isExecutableFile).flatMap {
            CommandLineTool.output(of: $0, ["auth", "token", "--hostname", "github.com"])
        }
    }
}

enum CommandLineTool {
    /// What it prints if it succeeds in time. Never goes through a shell.
    static func output(of path: String, _ arguments: [String], within seconds: Double = 3) -> String? {
        let process = Process()
        process.executableURL = URL(filePath: path)
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        guard (try? process.run()) != nil else { return nil }
        guard exited.wait(timeout: .now() + seconds) == .success else {
            kill(process.processIdentifier, SIGKILL)
            return nil
        }
        guard process.terminationStatus == 0 else { return nil }
        return String(decoding: output.fileHandleForReading.availableData, as: UTF8.self)
    }
}

/// Where earlier versions kept the keys. Nothing is added here any more.
struct LegacyKeychain: Sendable {
    /// `.saved`, `.denied` or `.none`. Never shows a prompt.
    var status: @Sendable (_ account: String) -> KeySource
    var read: @Sendable (_ account: String) -> KeychainRead
    /// Succeeds when there is nothing to delete.
    var delete: @Sendable (_ account: String) throws -> Void

    /// From when Renn was called Nit, and before that Pinpoint.
    static let login = items(of: "com.videntic.nit").fallingBack(to: items(of: "com.videntic.pinpoint"))

    /// Looks in `other` only when there is nothing here. Deleting clears both, so an old key can't come back.
    func fallingBack(to other: LegacyKeychain) -> LegacyKeychain {
        LegacyKeychain(
            status: { account in
                let source = status(account)
                return source == .none ? other.status(account) : source
            },
            read: { account in
                let key = read(account)
                return key == .missing ? other.read(account) : key
            },
            delete: { account in
                let first = Result { try delete(account) }
                try other.delete(account)
                try first.get()
            }
        )
    }

    static func items(of service: String) -> LegacyKeychain { LegacyKeychain(
        status: { account in
            source(for: SecItemCopyMatching(statusQuery(account: account, service: service) as CFDictionary, nil))
        },
        read: { account in
            var query = itemQuery(account, service)
            query[kSecReturnData as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne
            var result: CFTypeRef?
            let status = SecItemCopyMatching(query as CFDictionary, &result)
            guard source(for: status) != .denied else { return .denied }
            guard status == errSecSuccess, let data = result as? Data,
                  let key = KeychainHelper.trimmed(String(data: data, encoding: .utf8))
            else { return .missing }
            return .found(key)
        },
        delete: { account in
            var status = SecItemDelete(itemQuery(account, service) as CFDictionary)
            if status == errSecInvalidOwnerEdit { status = deleteItemOfAnotherBuild(account, service) }
            guard status != errSecSuccess, status != errSecItemNotFound else { return }
            let reason = SecCopyErrorMessageString(status, nil) as String? ?? "OSStatus \(status)"
            throw NitError.credentialsFailed("Couldn’t remove the old key from your Keychain: \(reason)")
        }
    ) }

    /// Only one answer means that there is no key. Any other failure leaves open whether there is one.
    static func source(for status: OSStatus) -> KeySource {
        switch status {
        case errSecSuccess: .saved
        case errSecItemNotFound: .none
        default: .denied
        }
    }

    /// Asks only for the item's attributes: asking for the key itself is what makes macOS show a prompt.
    static func statusQuery(account: String, service: String) -> [String: Any] {
        let context = LAContext()
        context.interactionNotAllowed = true
        return itemQuery(account, service).merging([
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecUseAuthenticationContext as String: context,
        ]) { $1 }
    }

    /// `SecItemDelete` refuses items that another build saved. The older call deletes them, without a prompt.
    private static func deleteItemOfAnotherBuild(_ account: String, _ service: String) -> OSStatus {
        var query = itemQuery(account, service)
        query[kSecReturnRef as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let item else { return status }
        let legacyItem: any LegacyKeychainItem = item as! SecKeychainItem
        return legacyItem.delete()
    }

    private static func itemQuery(_ account: String, _ service: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }
}

/// Calls the deprecated API through a protocol, which keeps the build free of warnings. It has no replacement.
private protocol LegacyKeychainItem {
    func delete() -> OSStatus
}

extension SecKeychainItem: LegacyKeychainItem {
    @available(macOS, deprecated: 10.10)
    func delete() -> OSStatus { SecKeychainItemDelete(self) }
}
