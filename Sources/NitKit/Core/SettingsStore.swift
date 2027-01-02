import Foundation

/// `UserDefaults`-backed settings. API keys are never stored here; they belong in `CredentialsStore`.
public struct SettingsStore {
    private let defaults: UserDefaults
    private let key: String

    public init(defaults: UserDefaults = .standard) {
        self.init(defaults: defaults, key: "renn.settings")
    }

    init(defaults: UserDefaults, key: String) {
        self.defaults = defaults
        self.key = key
    }

    enum Stored: Equatable {
        case missing
        case valid(NitSettings)
        /// Something is there, but not in a form Renn understands, so what the user chose isn't known.
        case unreadable
    }

    public func load() -> NitSettings {
        switch stored {
        case .missing: NitSettings()
        case .valid(let settings): settings
        case .unreadable: recovered()
        }
    }

    /// For settings that can't be read as a whole. Keeps every choice about what is captured and sent that still can be read,
    /// and takes the rest as a no, since the next save makes this permanent.
    private func recovered() -> NitSettings {
        let raw = defaults.dictionary(forKey: key) ?? [:]
        var settings = NitSettings()
        settings.transcriptionProvider = .local
        settings.writingProvider = .appleOnDevice
        settings.sendScreenshotsToCloudLLM = raw["sendScreenshotsToCloudLLM"] as? Bool ?? false
        settings.autoNarrateOnStart = raw["autoNarrateOnStart"] as? Bool ?? false
        settings.autoListenOnPin = raw["autoListenOnPin"] as? Bool ?? false
        settings.recordSessionVideo = raw["recordSessionVideo"] as? Bool ?? false
        settings.webBridgeEnabled = raw["webBridgeEnabled"] as? Bool ?? false
        settings.keepsTranscriptionLocal = raw["keepsTranscriptionLocal"] as? Bool ?? true
        settings.keepsWritingOnDevice = raw["keepsWritingOnDevice"] as? Bool ?? true
        settings.autoCheckForUpdates = raw["autoCheckForUpdates"] as? Bool ?? false
        settings.disconnectedAgentApps = Set((raw["disconnectedAgentApps"] as? [Any] ?? []).compactMap { $0 as? String })
        return settings
    }

    /// Read as a property list, which can also hold the dates and data that JSON can't.
    var stored: Stored {
        guard let value = defaults.object(forKey: key) else { return .missing }
        guard value is [String: Any],
              // Decoding fills in what is missing. It has to see that, since one default depends on the other settings.
              let data = try? PropertyListSerialization.data(fromPropertyList: value, format: .binary, options: 0),
              let settings = try? PropertyListDecoder().decode(NitSettings.self, from: data)
        else { return .unreadable }
        return .valid(settings)
    }

    /// False once choices were unreadable, even after a later save replaced them with defaults. Nothing may then act on
    /// a default as if the user had never said no.
    var knowsUserChoices: Bool { stored != .unreadable && !defaults.bool(forKey: lostChoicesKey) }

    private var lostChoicesKey: String { key + ".lostChoices" }

    /// For settings taken over from an app that had lost them.
    func markChoicesUnknown() { defaults.set(true, forKey: lostChoicesKey) }

    public func save(_ settings: NitSettings) throws {
        let values = try Self.dictionary(from: settings)
        if stored == .unreadable { markChoicesUnknown() }
        defaults.set(values, forKey: key)
    }

    private static func dictionary(from settings: NitSettings) throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(settings)) as? [String: Any] ?? [:]
    }
}
