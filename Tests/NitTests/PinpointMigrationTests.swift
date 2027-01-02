import Foundation
import Testing
@testable import NitKit

/// Every folder here is a temporary one. No test may touch the real `~/.pinpoint`, `~/.nit` or `~/.renn`.
@Suite struct PinpointMigrationTests {
    private let files = FileManager.default

    /// What Pinpoint left behind, and where Renn will keep its own, which doesn't exist yet.
    private func withHome(_ body: (_ old: URL, _ new: URL) throws -> Void) throws {
        let home = files.temporaryDirectory.appending(path: "nit-migration-\(UUID().uuidString)")
        defer { try? files.removeItem(at: home) }
        let old = home.appending(path: ".pinpoint")
        try files.createDirectory(at: old, withIntermediateDirectories: true)
        try body(old, home.appending(path: ".renn"))
    }

    private func write(_ text: String, to url: URL) throws {
        try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func permissions(_ url: URL) throws -> Int? {
        try files.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
    }

    private func names(in url: URL) throws -> [String] { try files.contentsOfDirectory(atPath: url.path).sorted() }

    @Test func copiesKeysAndModelsButNotSessions() throws {
        try withHome { old, new in
            let saved = CredentialsStore(baseURL: old)
            try saved.update { $0["linear"] = "one"; $0["cleared"] = nil }
            let model = WhisperModelManager.modelFolder(.accurate, in: old)
            try write("weights", to: model.appending(path: "weights.bin"))
            try write("", to: model.appending(path: ".pinpoint-complete"))
            try write("{}", to: WhisperModelManager.tokenizerFolder(.accurate, in: old).appending(path: "tokenizer.json"))
            try write("half", to: WhisperModelManager.modelFolder(.fast, in: old).appending(path: "weights.bin"))
            try write("{}", to: old.appending(path: "sessions/s/session.json"))

            PinpointMigration.run(from: old, to: new)

            let keys = CredentialsStore(baseURL: new)
            #expect(keys.read("linear") == .found("one") && keys.read("cleared") == .missing)
            #expect(try permissions(new) == 0o700 && permissions(new.appending(path: "credentials.json")) == 0o600)
            #expect(try names(in: new) == ["credentials.json", "models"])
            #expect(WhisperModelManager.isDownloaded(.accurate, in: new) && !WhisperModelManager.isDownloaded(.fast, in: new))
            #expect(files.fileExists(atPath: WhisperModelManager.tokenizerFolder(.accurate, in: new).appending(path: "tokenizer.json").path))
            // Pinpoint still has all of it.
            #expect(saved.read("linear") == .found("one"))
            #expect(try names(in: old) == ["credentials.json", "models", "sessions"])
            #expect(try names(in: model) == [".pinpoint-complete", "weights.bin"])
        }
    }

    @Test func neverReplacesWhatNitHas() throws {
        try withHome { old, new in
            try CredentialsStore(baseURL: old).update { $0["a"] = "old"; $0["b"] = "old" }
            try write("old", to: old.appending(path: "models/file"))
            try CredentialsStore(baseURL: new).update { $0["a"] = "new" }
            try write("new", to: new.appending(path: "models/file"))
            PinpointMigration.run(from: old, to: new)
            let keys = CredentialsStore(baseURL: new)
            #expect(keys.read("a") == .found("new") && keys.read("b") == nil)
            #expect(try String(contentsOf: new.appending(path: "models/file"), encoding: .utf8) == "new")
        }
    }

    /// A key deleted in Renn isn't brought back by the next launch.
    @Test func runsOnlyOnce() throws {
        try withHome { old, new in
            try CredentialsStore(baseURL: old).update { $0["a"] = "old" }
            PinpointMigration.run(from: old, to: new)
            try CredentialsStore(baseURL: new).update { $0["a"] = nil }
            PinpointMigration.run(from: old, to: new)
            #expect(CredentialsStore(baseURL: new).read("a") == .missing)
        }
    }

    @Test func leavesNothingBehindWithoutPinpointOrWithADamagedFile() throws {
        try withHome { old, new in
            PinpointMigration.run(from: old, to: new)
            PinpointMigration.run(from: old.appending(path: "missing"), to: new)
            try write("not JSON", to: old.appending(path: "credentials.json"))
            PinpointMigration.run(from: old, to: new)
            #expect(!files.fileExists(atPath: new.path))
        }
    }

    /// A planted link must not make Renn copy a file from elsewhere.
    @Test func neverFollowsALinkInPlaceOfTheKeys() throws {
        try withHome { old, new in
            let elsewhere = old.appending(path: "elsewhere.json")
            try write(#"{"a":"other"}"#, to: elsewhere)
            try files.createSymbolicLink(at: old.appending(path: "credentials.json"), withDestinationURL: elsewhere)
            PinpointMigration.run(from: old, to: new)
            #expect(!files.fileExists(atPath: new.path))
        }
    }
}

/// Preferences live in throwaway suites. No test may touch the real ones of either app.
@Suite struct PinpointSettingsMigrationTests {
    private func withDefaults(_ body: (_ old: UserDefaults, _ new: UserDefaults) throws -> Void) throws {
        let names = ["old", "new"].map { "nit.tests.\($0).\(UUID().uuidString)" }
        let suites = try names.map { try #require(UserDefaults(suiteName: $0)) }
        defer { for (suite, name) in zip(suites, names) { suite.removePersistentDomain(forName: name) } }
        try body(suites[0], suites[1])
    }

    private func pinpoint(_ configure: (inout NitSettings) -> Void = { _ in }) -> NitSettings {
        var settings = NitSettings()
        settings.transcriptionProvider = .openai
        settings.writingProvider = .openai
        settings.linearTeamKey = "VID"
        settings.linearDefaultStateName = "Triage"
        settings.groupLinearIssues = true
        settings.whisperModel = .fast
        settings.hotKeys.pinIssue = HotKeyBinding(keyCode: 40, modifiers: 768, key: "K")
        settings.hasCompletedOnboarding = true
        configure(&settings)
        return settings
    }

    private func save(_ settings: NitSettings, in old: UserDefaults) throws {
        try SettingsStore(defaults: old, key: "pinpoint.settings").save(settings)
    }

    @Test(arguments: [true, false])
    func aFreshNitStartsWithPinpointsSettings(sendsScreenshots: Bool) throws {
        try withDefaults { old, new in
            let former = pinpoint { $0.sendScreenshotsToCloudLLM = sendsScreenshots }
            try save(former, in: old)
            PinpointMigration.migrateSettings(from: old, to: new)
            #expect(SettingsStore(defaults: new).load() == former)
            #expect(SettingsStore(defaults: old, key: "pinpoint.settings").load() == former)
        }
    }

    @Test(arguments: [true, false])
    func fillsInANitThatWasOpenedBefore(sendsScreenshots: Bool) throws {
        try withDefaults { old, new in
            let former = pinpoint { $0.sendScreenshotsToCloudLLM = sendsScreenshots }
            try save(former, in: old)
            var opened = NitSettings()
            opened.hasCompletedOnboarding = true
            opened.linearDefaultLabelName = "Bug"
            opened.disconnectedAgentApps = ["cursor"]
            try SettingsStore(defaults: new).save(opened)
            PinpointMigration.migrateSettings(from: old, to: new)

            var expected = former
            expected.linearDefaultLabelName = "Bug"
            expected.disconnectedAgentApps = ["cursor"]
            #expect(SettingsStore(defaults: new).load() == expected)
        }
    }

    @Test func neverReplacesWhatWasChosenInNit() throws {
        try withDefaults { old, new in
            try save(pinpoint(), in: old)
            var chosen = NitSettings()
            chosen.transcriptionProvider = .groq
            chosen.writingProvider = .anthropic
            chosen.sendScreenshotsToCloudLLM = false
            chosen.linearTeamKey = "ENG"
            chosen.linearDefaultStateName = "Backlog"
            chosen.recordSessionVideo = false
            chosen.hotKeys.endSession = HotKeyBinding(keyCode: 38, modifiers: 768, key: "J")
            try SettingsStore(defaults: new).save(chosen)
            PinpointMigration.migrateSettings(from: old, to: new)

            var expected = chosen
            expected.groupLinearIssues = true
            expected.whisperModel = .fast
            expected.hasCompletedOnboarding = true
            #expect(SettingsStore(defaults: new).load() == expected)
        }
    }

    /// Looks like the default, but moving the user's words to a cloud service would undo their choice.
    @Test func keepsWritingOnThisMacWhenChosenInNit() throws {
        try withDefaults { old, new in
            try save(pinpoint(), in: old)
            var chosen = NitSettings()
            chosen.chooseWritingProvider(.appleOnDevice)
            try SettingsStore(defaults: new).save(chosen)
            PinpointMigration.migrateSettings(from: old, to: new)
            let settings = SettingsStore(defaults: new).load()
            #expect(settings.writingProvider == .appleOnDevice && settings.keepsWritingOnDevice)
        }
    }

    /// Pinpoint from before the screenshot switch only ever had consent for text.
    @Test func aMissingScreenshotConsentIsNotAYes() throws {
        try withDefaults { old, new in
            old.set(["writingProvider": "openai"], forKey: "pinpoint.settings")
            try SettingsStore(defaults: new).save(NitSettings())
            PinpointMigration.migrateSettings(from: old, to: new)
            let settings = SettingsStore(defaults: new).load()
            #expect(settings.writingProvider == .openai && !settings.sendScreenshotsToCloudLLM)
        }
    }

    @Test func runsOnlyOnce() throws {
        try withDefaults { old, new in
            try save(pinpoint(), in: old)
            PinpointMigration.migrateSettings(from: old, to: new)
            #expect(new.bool(forKey: "renn.migratedPinpointSettings"))
            try SettingsStore(defaults: new).save(NitSettings())
            PinpointMigration.migrateSettings(from: old, to: new)
            #expect(SettingsStore(defaults: new).load() == NitSettings())
        }
    }

    @Test func leavesNitAloneWithoutReadablePinpointSettings() throws {
        try withDefaults { old, new in
            PinpointMigration.migrateSettings(from: old, to: new)
            old.set(["linearTeamKey": 1], forKey: "pinpoint.settings")
            PinpointMigration.migrateSettings(from: old, to: new)
            #expect(new.dictionary(forKey: "renn.settings") == nil && !new.bool(forKey: "renn.migratedPinpointSettings"))
        }
    }

    /// Audio must not start going to a cloud service because this Mac is also the default.
    @Test func keepsTranscribingOnThisMacWhenChosenInNit() throws {
        try withDefaults { old, new in
            try save(pinpoint(), in: old)
            var chosen = NitSettings()
            chosen.chooseTranscriptionProvider(.openai)
            #expect(!chosen.keepsTranscriptionLocal)
            chosen.chooseTranscriptionProvider(.local)
            try SettingsStore(defaults: new).save(chosen)
            PinpointMigration.migrateSettings(from: old, to: new)
            let settings = SettingsStore(defaults: new).load()
            #expect(settings.transcriptionProvider == .local && settings.keepsTranscriptionLocal)
            #expect(settings.linearTeamKey == "VID")
        }
    }

    @Test func settingsFromBeforeTheLocalChoiceStillLoad() throws {
        let older = try JSONDecoder().decode(NitSettings.self, from: Data(#"{"transcriptionProvider":"local"}"#.utf8))
        #expect(!older.keepsTranscriptionLocal)
    }

    @Test(arguments: [true, false])
    func neverReplacesNitSettingsItCannotRead(isDictionary: Bool) throws {
        try withDefaults { old, new in
            try save(pinpoint(), in: old)
            let damaged: Any = isDictionary
                ? ["sendScreenshotsToCloudLLM": false, "keepsWritingOnDevice": true, "webBridgePort": "x"] as [String: Any] : "damaged"
            new.set(damaged, forKey: "renn.settings")
            let store = SettingsStore(defaults: new)
            #expect(store.stored == .unreadable)
            PinpointMigration.migrateSettings(from: old, to: new)
            #expect(new.object(forKey: "renn.settings") as? NSObject == damaged as? NSObject)
            #expect(!new.bool(forKey: "renn.migratedPinpointSettings"))

            // Finishing the guide saves over it. The next launch must not take that for the user's choices.
            var recovered = store.load()
            #expect(!recovered.sendScreenshotsToCloudLLM && recovered.keepsTranscriptionLocal && recovered.keepsWritingOnDevice)
            #expect(!recovered.autoCheckForUpdates)
            recovered.hasCompletedOnboarding = true
            try store.save(recovered)
            PinpointMigration.migrateSettings(from: old, to: new)
            #expect(store.load() == recovered && !new.bool(forKey: "renn.migratedPinpointSettings"))
        }
    }

    /// One damaged setting, and then a save of something unrelated, as finishing the guide does.
    @Test func privacyChoicesSurviveAnotherSettingBeingDamaged() throws {
        try withDefaults { old, new in
            try save(pinpoint(), in: old)
            let store = SettingsStore(defaults: new)
            var chosen = NitSettings()
            chosen.sendScreenshotsToCloudLLM = false
            chosen.keepsTranscriptionLocal = true
            chosen.keepsWritingOnDevice = true
            chosen.disconnectedAgentApps = ["cursor"]
            try store.save(chosen)
            var raw = try #require(new.dictionary(forKey: "renn.settings"))
            raw["linearTeamKey"] = 123
            new.set(raw, forKey: "renn.settings")
            #expect(store.stored == .unreadable)

            var settings = store.load()
            settings.hasCompletedOnboarding = true
            try store.save(settings)
            PinpointMigration.migrateSettings(from: old, to: new)

            settings = store.load()
            #expect(settings.hasCompletedOnboarding && settings.transcriptionProvider == .local)
            #expect(!settings.sendScreenshotsToCloudLLM && settings.keepsTranscriptionLocal && settings.keepsWritingOnDevice)
            #expect(settings.disconnectedAgentApps == ["cursor"] && !store.knowsUserChoices)

            // A key saved for OpenAI speech has OpenAI write the tickets too, unless the user said no.
            settings.chooseTranscriptionProvider(.openai)
            settings.useSpeechServiceForWriting(keyAccount: try #require(settings.transcriptionProvider.cloudAPI?.keyAccount))
            #expect(settings.writingProvider == .appleOnDevice && !settings.sendScreenshotsToCloudLLM)
        }
    }

    /// A yes that is still readable stays a yes, and what is damaged counts as a no.
    @Test func recoversOnlyChoicesItCanRead() throws {
        try withDefaults { _, new in
            new.set([
                "linearTeamKey": 123, "sendScreenshotsToCloudLLM": true, "keepsWritingOnDevice": "x",
                "transcriptionProvider": "openai", "disconnectedAgentApps": ["cursor", 1],
            ] as [String: Any], forKey: "renn.settings")
            var settings = SettingsStore(defaults: new).load()
            #expect(settings.sendScreenshotsToCloudLLM && settings.keepsWritingOnDevice && settings.keepsTranscriptionLocal)
            #expect(settings.transcriptionProvider == .local && settings.disconnectedAgentApps == ["cursor"])

            let toggles: [(name: String, path: KeyPath<NitSettings, Bool>)] = [
                ("autoNarrateOnStart", \.autoNarrateOnStart), ("autoListenOnPin", \.autoListenOnPin),
                ("recordSessionVideo", \.recordSessionVideo), ("webBridgeEnabled", \.webBridgeEnabled),
            ]
            for (name, _) in toggles {
                for (value, expected) in [(true, true), (false, false), ("damaged", false), (nil, false)] as [(Any?, Bool)] {
                    var raw = Dictionary(uniqueKeysWithValues: toggles.map { ($0.name, !expected as Any) })
                    raw["linearTeamKey"] = 123
                    raw[name] = value
                    new.set(raw, forKey: "renn.settings")
                    settings = SettingsStore(defaults: new).load()
                    for toggle in toggles {
                        #expect(settings[keyPath: toggle.path] == (toggle.name == name ? expected : !expected), "\(toggle.name)")
                    }
                }
            }
        }
    }

    /// Preferences can hold dates and data, which JSON can't; trying took the whole app down.
    @Test func readsSettingsNextToDatesAndData() throws {
        try withDefaults { old, new in
            try save(pinpoint(), in: old)
            var former = try #require(old.dictionary(forKey: "pinpoint.settings"))
            former["lastOpened"] = Date()
            former["blob"] = Data([1, 2])
            former["nested"] = ["when": [Date()]]
            old.set(former, forKey: "pinpoint.settings")
            PinpointMigration.migrateSettings(from: old, to: new)
            #expect(SettingsStore(defaults: new).load() == pinpoint())

            old.set(["linearTeamKey": Date()], forKey: "pinpoint.settings")
            #expect(SettingsStore(defaults: old, key: "pinpoint.settings").stored == .unreadable)
        }
    }
}
