import AppKit
import Foundation
import Testing
@testable import NitKit

// Regression tests for the privacy, persistence and race fixes. Named helpers rather than inline closures next to
// `#expect`; see the note in ExportTests.swift.

// MARK: - Helpers

private let linearKey = "lin_api_AbC123dEf456"
private let githubKey = "ghp_AbC123dEf456GhI789"
private let jwt = "eyJhbGciOiJI.eyJzdWIi.c2ln"

private func makeTemporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("NitHardening-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func withStore<T>(cap: Int = 30, _ body: (SessionStore, URL) async throws -> T) async throws -> T {
    let base = try makeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: base) }
    return try await body(SessionStore(baseURL: base, maxUnpinnedKeyframes: cap), base)
}

private func text(at url: URL) -> String {
    (try? String(contentsOf: url, encoding: .utf8)) ?? ""
}

private func containsAny(_ text: String, _ needles: [String]) -> Bool {
    needles.contains { text.contains($0) }
}

private func titles(_ summaries: [SessionSummary]) -> [String] {
    summaries.flatMap(\.pinTitles)
}

private func identifiers(_ session: QASession) -> [String?] {
    session.pins.map(\.linearIssueIdentifier)
}

private func keyframePaths(_ session: QASession) -> [String] {
    session.keyframes.map(\.relativePath)
}

private func pinnedFlags(_ session: QASession) -> [Bool] {
    session.keyframes.map(\.isPinned)
}

private func frame(at seconds: Double, url: String? = nil) -> CapturedFrame {
    CapturedFrame(
        jpegData: Data("jpeg".utf8),
        capturedAt: Date(timeIntervalSince1970: 1_798_000_000 + seconds),
        appName: "Arc",
        url: url
    )
}

private func pin(at seconds: Double, title: String = "Pin") -> PinItem {
    PinItem(createdAt: Date(timeIntervalSince1970: 1_798_000_000 + seconds), title: title, appName: "Arc")
}

/// Records what the review window asked to save, and fails on request.
@MainActor
private final class ReviewHost {
    var saved: [PinItem] = []
    var savedTranscript: [TranscriptSegment] = []
    var exports = 0
    var failingPinIDs: Set<PinItem.ID> = []
    var failExport = false
    var failTranscript = false

    var actions: SessionReviewActions {
        SessionReviewActions(
            onUpdatePin: { [self] pin in
                if failingPinIDs.contains(pin.id) { throw NitError.storageFailed("disk full") }
                saved.append(pin)
            },
            onDeletePin: { _ in },
            onUpdateTranscript: { [self] segments in
                if failTranscript { throw NitError.storageFailed("disk full") }
                savedTranscript = segments
            },
            onBeginCopy: { 0 },
            onCopyBrief: { _, _ in true },
            onCopyPin: { _, _, _ in true },
            onShipToLinear: { _, _, _ in QASession(id: "s") },
            onOpenFolder: {},
            onReexportBundle: { [self] in
                if failExport { throw NitError.storageFailed("bundle") }
                exports += 1
            }
        )
    }
}

@MainActor
private func makeReview(_ pins: [PinItem], host: ReviewHost) -> SessionReviewModel {
    SessionReviewModel(
        session: QASession(id: "s", pins: pins),
        directory: URL(fileURLWithPath: "/tmp/renn-review"),
        totalBytes: 0,
        groupIssues: false,
        actions: host.actions
    )
}

@MainActor
private func type(_ text: String, into keyPath: WritableKeyPath<PinItem, String>, of id: PinItem.ID, in model: SessionReviewModel) {
    model.binding(id, keyPath, default: "").wrappedValue = text
}

// MARK: - C1 Summaries

@Suite struct SummaryPrivacyTests {
    @Test func secretsAndDeselectedPinsNeverReachSummaryTitles() {
        let atTheCut = String(repeating: "a", count: 110) + " sk-proj-abc123DEF456ghi789"
        let session = QASession(id: "s", pins: [
            PinItem(note: "Header shows \(linearKey) in plain text", appName: "Arc"),
            PinItem(title: "Hidden customer data", appName: "Arc", isSelectedForExport: false),
            PinItem(title: atTheCut, appName: "Arc"),
        ])
        let summary = SessionSummary(session: session, directory: URL(fileURLWithPath: "/tmp/s"), totalBytes: 0)
        #expect(summary.pinTitles.count == 2)
        #expect(summary.pinCount == 3)
        #expect(!containsAny(summary.pinTitles.joined(separator: "\n"), ["lin_api_", "Hidden", "sk-proj"]))
        #expect(summary.pinTitles[0] == "Header shows [REDACTED] in plain text")
    }

    @Test func latestJSONListAndMCPOmitDeselectedPins() async throws {
        try await withStore { store, base in
            let session = try await store.createSession()
            try await store.addPin(PinItem(title: "Visible", appName: "Arc"), annotatedPNG: nil, croppedPNG: nil, sessionID: session.id)
            try await store.addPin(
                PinItem(title: "Deselected secret", appName: "Arc", isSelectedForExport: false),
                annotatedPNG: nil, croppedPNG: nil, sessionID: session.id
            )
            try await store.finalizeSession(id: session.id) { MarkdownExporter.renderSession($0, sessionDirectory: $1) }

            #expect(!text(at: base.appendingPathComponent("latest.json")).contains("Deselected"))
            #expect(titles(await store.listSessions()) == ["Visible"])
            let request = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"renn_list_sessions"}}"#
            let reply = try #require(await MCPServer.handleRequestLine(request, store: store))
            #expect(reply.contains("Visible"))
            #expect(!reply.contains("Deselected"))
        }
    }
}

/// Both layers of the issue filed for `pin`.
private func linearText(of pin: PinItem) -> String {
    let context = LinearTicket.context(
        of: QASession(id: "s", pins: [pin]), pins: [pin], trails: [[MarkdownExporter.fullTrail(of: pin)]], isWhole: false,
        assetURLs: [:]
    )
    return LinearTicket.description(of: pin, assetURLs: [:]) + (context ?? "")
}

// MARK: - C2 Raw voice

@MainActor
@Suite struct RawVoiceTests {
    private let spoken = "um my password is hunter2 and the save button broke"

    @Test func editingDictatedNoteInReviewDropsDeletedSpeechFromEveryExport() async throws {
        let host = ReviewHost()
        let original = PinItem(index: 1, note: "My password is hunter2 and the save button broke", appName: "Arc", rawVoiceTranscript: spoken)
        let model = makeReview([original], host: host)

        type("The save button broke", into: \.note, of: original.id, in: model)
        #expect(model.session.pins[0].rawVoiceTranscript == nil)
        await model.saveEdits()

        let saved = try #require(host.saved.last)
        #expect(saved.rawVoiceTranscript == nil)
        let directory = URL(fileURLWithPath: "/tmp/s")
        let markdown = MarkdownExporter.renderSession(QASession(id: "s", pins: [saved]), sessionDirectory: directory)
        let linear = linearText(of: saved)
        #expect(!markdown.contains("hunter2"))
        #expect(!linear.contains("hunter2"))
    }

    @Test func editingExpectedBehaviorAlsoDropsTheTranscript() {
        let host = ReviewHost()
        let original = PinItem(note: "Save broke", expectedBehavior: "It should show hunter2", appName: "Arc", rawVoiceTranscript: spoken)
        let model = makeReview([original], host: host)
        type("It should save", into: \.expectedBehavior, of: original.id, in: model)
        #expect(model.session.pins[0].rawVoiceTranscript == nil)
    }

    @Test func removeRawVoiceIsOneClick() {
        let host = ReviewHost()
        let original = PinItem(note: "Save broke", appName: "Arc", rawVoiceTranscript: spoken)
        let model = makeReview([original], host: host)
        model.removeRawVoice(original.id)
        #expect(model.session.pins[0].rawVoiceTranscript == nil)
        #expect(model.unsavedPinIDs == [original.id])
    }

    @Test func editingALineOfTheTranscriptRemovesWhatWasSaid() async {
        let host = ReviewHost()
        let segments = [TranscriptSegment(offsetSeconds: 1, text: spoken), TranscriptSegment(offsetSeconds: 5, text: "Bye")]
        let model = SessionReviewModel(
            session: QASession(id: "s", transcriptSegments: segments),
            directory: URL(fileURLWithPath: "/tmp/renn-review"), totalBytes: 0, groupIssues: false, actions: host.actions
        )
        model.transcriptBinding(segments[0].id).wrappedValue = "The save button broke"
        model.removeTranscriptSegment(segments[1].id)
        await model.saveEdits()
        #expect(host.savedTranscript.map(\.text) == ["The save button broke"])
        #expect(host.savedTranscript.map(\.offsetSeconds) == [1])
        #expect(host.exports == 1)
        // Nothing left to save.
        host.savedTranscript = []
        await model.saveEdits()
        #expect(host.savedTranscript.isEmpty && host.exports == 1)
    }
}

// MARK: - C3 Redaction

@Suite struct EmbeddedURLRedactionTests {
    @Test(arguments: [
        (
            "Callback – https://app.example.com/cb?code=4/0AbCdEf&state=xyz&tab=2 – Google Chrome",
            "Callback – https://app.example.com/cb?tab=2 – Google Chrome"
        ),
        (
            "Login https://auth.example.com/login?next=https%3A%2F%2Fapp.example.com%2Fcb%3Fcode%3Dabc123%26state%3Dq%26page%3D2",
            "Login https://auth.example.com/login?next=https%3A%2F%2Fapp.example.com%2Fcb%3Fpage%3D2"
        ),
        ("See https://a.com/p?q=shoes%26token%3Dhunter2&x=1 now", "See https://a.com/p?q=shoes&x=1 now"),
        ("Opened https://a.com/cb#access_token=abc.def&expires_in=3600.", "Opened https://a.com/cb#expires_in=3600."),
        ("https://a.com/login?redirect_uri=https://b.com/cb?code=xyz", "https://a.com/login?redirect_uri=https%3A%2F%2Fb.com%2Fcb"),
        ("(docs at https://a.com/invite/[REDACTED]?tab=1)", "(docs at https://a.com/invite/[REDACTED]?tab=1)"),
        ("No links here, just prose.", "No links here, just prose."),
    ])
    func scrubsURLsInsideText(input: String, expected: String) {
        let once = SecretRedactor.redact(input)
        #expect(once == expected)
        #expect(SecretRedactor.redact(once) == once)
    }

    @Test func redactsBeforeCuttingDisplayTitles() {
        let title = PinItem(title: String(repeating: "x", count: 112) + " " + linearKey, appName: "Arc").displayTitle
        #expect(title.count <= 120)
        #expect(!title.contains("lin_api"))
    }
}

@Suite struct StorageRedactionTests {
    private let secrets = [linearKey, githubKey, jwt, "hunter2pw", "oauthcode123", "sessiontoken9"]

    private func dirtyPin() -> PinItem {
        PinItem(
            title: "Leaks \(linearKey)",
            note: "Header shows Bearer \(jwt)",
            expectedBehavior: "password=hunter2pw stays hidden",
            appName: "Arc",
            windowTitle: "Callback https://app.example.com/cb?code=oauthcode123&tab=1",
            url: "https://app.example.com/a?token=sessiontoken9&tab=1",
            rawVoiceTranscript: "my key is \(githubKey)",
            reproSteps: [
                ActionEvent(kind: .navigation, appName: "Arc", url: "https://a.com/?code=oauthcode123",
                            summary: "Navigated to https://a.com/?code=oauthcode123"),
            ],
            consoleErrors: ["401 for \(jwt)"]
        )
    }

    @Test func everyPersistedAndExportedFileIsScrubbed() async throws {
        try await withStore { store, base in
            let session = try await store.createSession()
            try await store.saveKeyframe(frame(at: 0, url: "https://a.com/?token=sessiontoken9"), sessionID: session.id)
            var added = try await store.addPin(dirtyPin(), annotatedPNG: nil, croppedPNG: nil, sessionID: session.id)
            added.note = "Edited with \(githubKey)"
            try await store.updatePin(added, sessionID: session.id)
            let events = dirtyPin().reproSteps
            try await store.updateSession(session.id) { $0.recentEvents = events }
            let directory = store.directory(for: session.id)
            // Before finalizing too: every write is redacted, not just the last one.
            #expect(!containsAny(text(at: directory.appendingPathComponent("session.json")), secrets))
            try await store.finalizeSession(id: session.id) { MarkdownExporter.renderSession($0, sessionDirectory: $1) }

            for file in [
                directory.appendingPathComponent("session.json"), directory.appendingPathComponent("bundle.md"),
                base.appendingPathComponent("latest.json"), base.appendingPathComponent("latest.md"),
            ] {
                let contents = text(at: file)
                #expect(!contents.isEmpty, "\(file.lastPathComponent) should exist")
                #expect(!containsAny(contents, secrets), "\(file.lastPathComponent) leaked a secret")
            }
            let stored = try await store.loadSession(id: session.id).pins[0]
            #expect(stored.windowTitle == "Callback https://app.example.com/cb?tab=1")
            #expect(stored.url == "https://app.example.com/a?tab=1")
            let linear = linearText(of: stored)
            #expect(!containsAny(linear, secrets))
        }
    }
}

// MARK: - C4 Asset paths

@Suite final class AssetPathTests {
    private let root: URL
    private let session: URL

    init() throws {
        root = try makeTemporaryDirectory()
        session = root.appendingPathComponent("sessions/s1", isDirectory: true)
        let manager = FileManager.default
        try manager.createDirectory(at: session.appendingPathComponent("pins"), withIntermediateDirectories: true)
        try Data("png".utf8).write(to: session.appendingPathComponent("pins/pin-001-annotated.png"))
        try Data("secret".utf8).write(to: root.appendingPathComponent("secret.png"))
        try manager.createSymbolicLink(
            at: session.appendingPathComponent("pins/link.png"),
            withDestinationURL: root.appendingPathComponent("secret.png")
        )
        try manager.createSymbolicLink(at: session.appendingPathComponent("escape"), withDestinationURL: root)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    @Test(arguments: ["pins/pin-001-annotated.png", "pins/not-yet-written.png"])
    func acceptsPathsInsideTheSession(path: String) {
        #expect(SessionStore.safeAssetURL(relativePath: path, in: session) == session.appendingPathComponent(path))
    }

    @Test(arguments: [
        "../secret.png", "../../secret.png", "pins/../../secret.png", "/etc/hosts", "", "./pins/pin-001-annotated.png",
        "pins//pin-001-annotated.png", "pins/link.png", "escape/secret.png", "escape/missing.png",
    ])
    func rejectsTraversalAbsolutePathsAndSymlinkEscapes(path: String) {
        #expect(SessionStore.safeAssetURL(relativePath: path, in: session) == nil)
    }

    @Test func storeNeverDeletesOrServesFilesOutsideTheSession() async throws {
        try await withStore { store, base in
            let created = try await store.createSession()
            let victim = base.appendingPathComponent("victim.png")
            try Data("keep me".utf8).write(to: victim)
            let added = try await store.addPin(
                PinItem(title: "Pin", appName: "Arc"), annotatedPNG: Data("png".utf8), croppedPNG: nil, sessionID: created.id
            )
            try await store.updateSession(created.id) { $0.pins[0].annotatedImagePath = "../../victim.png" }

            let request = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"renn_get_session","arguments":{"sessionId":"\#(created.id)"}}}"#
            let reply = try #require(await MCPServer.handleRequestLine(request, store: store))
            #expect(!reply.contains("victim"))
            #expect(!reply.contains(#""type":"image""#))

            try await store.removePin(id: added.id, sessionID: created.id)
            #expect(FileManager.default.fileExists(atPath: victim.path))
        }
    }

    @Test func rejectsSessionJSONCopiedFromAnotherSession() async throws {
        try await withStore { store, _ in
            let first = try await store.createSession(startedAt: Date(timeIntervalSince1970: 1_798_000_000))
            let second = try await store.createSession(startedAt: Date(timeIntervalSince1970: 1_798_000_100))
            let firstJSON = store.directory(for: first.id).appendingPathComponent("session.json")
            let secondJSON = store.directory(for: second.id).appendingPathComponent("session.json")
            try FileManager.default.removeItem(at: firstJSON)
            try FileManager.default.copyItem(at: secondJSON, to: firstJSON)
            await #expect(throws: NitError.self) { try await store.loadSession(id: first.id) }
        }
    }
}

// MARK: - H1 / H2 Review saves

@Suite struct EditablePinMergeTests {

    @Test func storeCanClearButNeverResurrectATranscript() async throws {
        try await withStore { store, _ in
            let session = try await store.createSession()
            var stored = try await store.addPin(
                PinItem(note: "Save broke", appName: "Arc", rawVoiceTranscript: "um my password is hunter2"),
                annotatedPNG: nil, croppedPNG: nil, sessionID: session.id
            )
            let stale = stored
            stored.rawVoiceTranscript = nil
            try await store.updatePin(stored, sessionID: session.id)
            try await store.updatePin(stale, sessionID: session.id)
            #expect(try await store.loadSession(id: session.id).pins[0].rawVoiceTranscript == nil)
        }
    }

    @Test func reviewSaveKeepsLinearLinksUploadsAndAssetPaths() async throws {
        try await withStore { store, _ in
            let session = try await store.createSession()
            let stale = try await store.addPin(
                PinItem(title: "Before", appName: "Arc"), annotatedPNG: Data("png".utf8), croppedPNG: nil, sessionID: session.id
            )
            try await store.updateSession(session.id) { session in
                session.pins[0].linearIssueIdentifier = "ACME-7"
                session.pins[0].linearIssueURL = "https://linear.app/x/issue/ACME-7"
                session.pins[0].uploadedAssetURLs = ["pins/pin-001-annotated.png": "https://uploads.linear.app/a"]
            }
            var edited = stale
            edited.title = "After"
            edited.annotatedImagePath = "../elsewhere.png"
            try await store.updatePin(edited, sessionID: session.id)

            let stored = try await store.loadSession(id: session.id).pins[0]
            #expect(stored.title == "After")
            #expect(stored.linearIssueIdentifier == "ACME-7")
            #expect(stored.linearIssueURL == "https://linear.app/x/issue/ACME-7")
            #expect(stored.uploadedAssetURLs == ["pins/pin-001-annotated.png": "https://uploads.linear.app/a"])
            #expect(stored.annotatedImagePath == "pins/pin-001-annotated.png")
        }
    }
}

@MainActor
@Suite struct ReviewSaveTests {
    @Test func failedSaveKeepsEveryDirtyPinDirty() async {
        let host = ReviewHost()
        let first = PinItem(index: 1, title: "A", appName: "Arc")
        let second = PinItem(index: 2, title: "B", appName: "Arc")
        let model = makeReview([first, second], host: host)
        host.failingPinIDs = [first.id]

        type("A edited", into: \.title, of: first.id, in: model)
        type("B edited", into: \.title, of: second.id, in: model)
        await model.saveEdits()
        #expect(model.unsavedPinIDs == [first.id, second.id])
        #expect(model.errorMessage != nil)
        #expect(host.exports == 0)

        host.failingPinIDs = []
        await model.saveEdits()
        #expect(model.unsavedPinIDs.isEmpty)
        #expect(host.saved.map(\.title) == ["A edited", "B edited"])
        #expect(host.exports == 1)
    }

    @Test func failedBundleExportRunsAgainOnTheNextSave() async {
        let host = ReviewHost()
        let only = PinItem(title: "A", appName: "Arc")
        let model = makeReview([only], host: host)
        host.failExport = true
        type("A edited", into: \.title, of: only.id, in: model)
        await model.saveEdits()
        #expect(model.unsavedPinIDs.isEmpty)
        #expect(model.needsBundleExport)

        host.failExport = false
        await model.saveEdits()
        #expect(!model.needsBundleExport)
        #expect(host.exports == 1)
    }

    /// H5: closing, opening another session and quitting all go through `finishEditing`.
    @Test func aWindowWhoseEditsCannotBeSavedStaysOpenWithThem() async {
        let host = ReviewHost()
        let pin = PinItem(title: "A", appName: "Arc")
        let model = makeReview([pin], host: host)
        let window = SessionReviewWindowController()
        window.model = model
        var reasons: [String] = []
        var discards = false
        window.confirmDiscard = {
            reasons.append($0)
            return discards
        }

        host.failingPinIDs = [pin.id]
        type("A edited", into: \.title, of: pin.id, in: model)
        #expect(!window.windowShouldClose(NSWindow()))
        #expect(await window.finishEditing() == false)
        #expect(reasons.count == 1 && reasons.first?.contains("disk full") == true)
        #expect(window.model === model && model.session.pins[0].title == "A edited")
        #expect(model.unsavedPinIDs == [pin.id] && model.errorMessage?.contains("disk full") == true)

        // The same for the transcript, and only the user can give the edit up.
        host.failingPinIDs = []
        host.failTranscript = true
        model.removeTranscriptSegment(UUID())
        #expect(await window.finishEditing() == false)
        #expect(model.hasUnsavedEdits)
        discards = true
        #expect(await window.finishEditing())

        host.failTranscript = false
        #expect(await window.finishEditing())
        #expect(reasons.count == 3)
        #expect(!model.hasUnsavedEdits && model.errorMessage == nil)
        #expect(host.saved.map(\.title) == ["A edited"])
    }

    @Test func aFailedDeletionAlsoKeepsTheWindowOpen() async {
        let pin = PinItem(title: "A", appName: "Arc")
        var actions = ReviewHost().actions
        actions.onDeletePin = { _ in throw NitError.storageFailed("disk full") }
        let model = SessionReviewModel(
            session: QASession(id: "s", pins: [pin]), directory: URL(fileURLWithPath: "/tmp/s"),
            totalBytes: 0, groupIssues: false, actions: actions
        )
        model.delete(pin.id)
        #expect(await model.finishEditing() == false)
        #expect(model.session.pins == [pin])
    }

    private enum Click: CaseIterable { case duringTheSave, rightAfterIt, whileItFails, rightAfterGivingUp }

    /// A deletion waits for the save before it. Nothing closes, updates or quits until it is over, even if it was clicked in
    /// the moment between that save and going on.
    @Test(arguments: Click.allCases)
    private func nothingGoesOnWhileADeletionWaitsForItsTurn(click: Click) async {
        let edited = PinItem(title: "A", appName: "Arc"), other = PinItem(title: "B", appName: "Arc")
        let window = SessionReviewWindowController(), savingFails = [.whileItFails, .rightAfterGivingUp].contains(click)
        var actions = ReviewHost().actions, isDeleted = false, questions = 0
        actions.onUpdatePin = { _ in
            switch click {
            case .duringTheSave, .whileItFails: window.model?.delete(other.id)
            case .rightAfterIt: Task { window.model?.delete(other.id) }
            case .rightAfterGivingUp: break
            }
            if savingFails { throw NitError.storageFailed("disk full") }
        }
        actions.onDeletePin = { _ in
            try await Task.sleep(for: .milliseconds(50))
            isDeleted = true
        }
        window.confirmDiscard = { _ in
            questions += 1
            #expect(isDeleted == (click == .whileItFails))
            if click == .rightAfterGivingUp { Task { window.model?.delete(other.id) } }
            return true
        }
        let model = SessionReviewModel(
            session: QASession(id: "s", pins: [edited, other]), directory: URL(fileURLWithPath: "/tmp/s"),
            totalBytes: 0, groupIssues: false, actions: actions
        )
        window.model = model
        type("A edited", into: \.title, of: edited.id, in: model)
        #expect(await window.finishEditing() && isDeleted)
        #expect(model.session.pins.map(\.title) == ["A edited"] && questions == (savingFails ? 1 : 0))
    }

    // MARK: H1

    private func narrated(_ segments: [TranscriptSegment], _ pins: [PinItem]) -> QASession {
        QASession(id: "s", pins: pins, transcriptSegments: segments)
    }

    @Test func correctingTheTranscriptCorrectsThePinsMadeFromIt() async throws {
        let host = ReviewHost()
        let segments = ["The header is broken.", "My code is 4711.", "Unrelated."].enumerated().map {
            TranscriptSegment(offsetSeconds: Double($0.offset), text: $0.element)
        }
        let generated = PinItem(
            title: "The header is broken", isAutoGeneratedTitle: true, note: "The header is broken. My code is 4711.",
            appName: "Arc", rawVoiceTranscript: "the header is broken. my code is 4711.",
            sourceSegmentIDs: [segments[0].id, segments[1].id]
        )
        let titled = PinItem(
            title: "Mine", note: "My code is 4711.", appName: "Arc", rawVoiceTranscript: "my code is 4711.",
            sourceSegmentIDs: [segments[1].id]
        )
        let written = PinItem(title: "Typed", note: "Typed by hand", appName: "Arc")
        let model = SessionReviewModel(
            session: narrated(segments, [generated, titled, written]), directory: URL(fileURLWithPath: "/tmp/s"),
            totalBytes: 0, groupIssues: false, actions: host.actions
        )

        model.removeTranscriptSegment(segments[1].id)
        var pins = model.session.pins
        #expect(pins[0].note == "The header is broken." && pins[0].rawVoiceTranscript == "The header is broken.")
        #expect(pins[1].title == "Mine" && pins[1].note.isEmpty && pins[1].rawVoiceTranscript == nil)
        #expect(pins[2] == written)

        model.transcriptBinding(segments[0].id).wrappedValue = "The footer is broken."
        pins = model.session.pins
        #expect(pins[0].title == "The footer is broken" && pins[0].note == "The footer is broken.")
        #expect(model.unsavedPinIDs == [generated.id, titled.id])
        await model.saveEdits()
        #expect(Set(host.saved.map(\.id)) == [generated.id, titled.id])
        #expect(host.savedTranscript.map(\.text) == ["The footer is broken.", "Unrelated."])

        // Written by the user from here on, so the transcript no longer touches it.
        type("The logo is broken", into: \.note, of: generated.id, in: model)
        model.removeTranscriptSegment(segments[0].id)
        #expect(model.session.pins[0].note == "The logo is broken")
    }

    @Test nonisolated func theStoreAppliesTheSameRuleAndKeepsLinksAcrossLoads() async throws {
        try await withStore { store, _ in
            let id = try await store.createSession().id
            let segment = TranscriptSegment(offsetSeconds: 1, text: "The header is broken.")
            try await store.addTranscriptSegment(segment, sessionID: id)
            let pin = PinItem(
                title: "The header is broken", isAutoGeneratedTitle: true, note: "The header is broken.", appName: "Arc",
                rawVoiceTranscript: "The header is broken.", sourceSegmentIDs: [segment.id], titleSourceSegmentIDs: [segment.id]
            )
            try await store.addPin(pin, annotatedPNG: nil, croppedPNG: nil, sessionID: id)
            #expect(try await store.loadSession(id: id).pins[0].sourceSegmentIDs == [segment.id])

            try await store.updateSession(id) { $0.setTranscript([]) }
            let cleared = try await store.loadSession(id: id).pins[0]
            #expect(cleared.title.isEmpty && cleared.note.isEmpty && cleared.rawVoiceTranscript == nil)
        }
    }
}

// MARK: - H5 Voice ownership

@Suite struct RecordingOwnershipTests {
    @Test func dismissingAnOldRecordingNeverStopsANewerOne() {
        var ownership = RecordingOwnership()
        let old = ownership.begin()
        let newer = ownership.begin()
        #expect(!ownership.allowsStop(by: old))
        #expect(ownership.allowsStop(by: newer))
        #expect(ownership.allowsStop(by: nil))
        ownership.end()
        #expect(ownership.current == nil)
        #expect(!ownership.allowsStop(by: newer))
    }

    @MainActor
    @Test func staleTokenLeavesRecorderUntouched() {
        let voice = SessionAudioRecorder()
        voice.stop(token: UUID())
        #expect(!voice.isRecording)
    }
}

// MARK: - H6 Secure input

@MainActor
@Suite struct SensitiveCaptureTests {
    @Test func sensitiveClicksNeverTriggerBackgroundScreenshots() async {
        let tracker = EventTracker()
        let (reported, continuation) = AsyncStream.makeStream(of: ActionEvent.self)
        tracker.onSignificantAction = { continuation.yield($0) }

        tracker.record(.click, appName: "Arc", elementRole: "AXSecureTextField", elementTitle: "Password")
        tracker.record(.click, appName: "Arc", elementRole: "AXButton", elementTitle: "Sign in", capturesKeyframe: false)
        tracker.record(.click, appName: "Arc", elementRole: "AXButton", elementTitle: "Next")

        var iterator = reported.makeAsyncIterator()
        #expect(await iterator.next()?.elementTitle == "Next")
        #expect(tracker.snapshotRecentEvents(limit: 3).count == 3)
    }

    @Test func settledEventsStopAtThePinTime() async {
        let tracker = EventTracker()
        let pinTime = Date()
        tracker.record(.click, appName: "Arc", elementTitle: "Before", at: pinTime.addingTimeInterval(-1))
        tracker.record(.click, appName: "Arc", elementTitle: "After", at: pinTime.addingTimeInterval(1))
        let trail = await tracker.settledEvents(before: pinTime, limit: 10)
        #expect(trail.map(\.elementTitle) == ["Before"])
    }
}

// MARK: - H9 Keyframes

@Suite struct KeyframeProtectionTests {
    @Test func deletingAPinReleasesItsKeyframeToTheCap() async throws {
        try await withStore(cap: 2) { store, _ in
            let session = try await store.createSession()
            try await store.saveKeyframe(frame(at: 1), sessionID: session.id)
            try await store.saveKeyframe(frame(at: 2), sessionID: session.id)
            let first = try await store.addPin(pin(at: 1.5), annotatedPNG: nil, croppedPNG: nil, sessionID: session.id)
            try await store.addPin(pin(at: 2.5), annotatedPNG: nil, croppedPNG: nil, sessionID: session.id)
            try await store.saveKeyframe(frame(at: 3), sessionID: session.id)
            try await store.saveKeyframe(frame(at: 4), sessionID: session.id)
            #expect(first.beforeKeyframePath == "keyframes/kf-001.jpg")

            let after = try await store.removePin(id: first.id, sessionID: session.id)
            #expect(keyframePaths(after) == ["keyframes/kf-002.jpg", "keyframes/kf-003.jpg", "keyframes/kf-004.jpg"])
            #expect(pinnedFlags(after) == [true, false, false])
            let file = store.directory(for: session.id).appendingPathComponent("keyframes/kf-001.jpg")
            #expect(!FileManager.default.fileExists(atPath: file.path))
        }
    }
}

// MARK: - H10 Latest pointer

@Suite struct LatestPointerTests {
    @Test func latestMarkdownFollowsLatestJSONEvenIfLatestMDIsMissingOrStale() async throws {
        try await withStore { store, base in
            let session = try await store.createSession()
            let finalized = try await store.finalizeSession(id: session.id) { session, _ in "bundle of \(session.id)" }
            let expected = MarkdownExporter.renderSession(finalized, sessionDirectory: store.directory(for: session.id))
            let latestMD = base.appendingPathComponent("latest.md")

            try FileManager.default.removeItem(at: latestMD)
            #expect(await store.latestMarkdown() == expected)

            try Data("stale".utf8).write(to: latestMD)
            #expect(await store.latestMarkdown() == expected)
        }
    }
}

// MARK: - MCP framing

@Suite struct MessageFramerLimitTests {
    @Test func skipsOversizedMessagesAndRecovers() {
        var framer = MCPServer.MessageFramer()
        let limit = MCPServer.MessageFramer.maxMessageBytes
        framer.append(Data("Content-Length: \(limit + 1)\r\n\r\n".utf8))
        framer.append(Data(repeating: UInt8(ascii: "x"), count: limit + 1))
        framer.append(Data("{\"ok\":1}\n".utf8))
        #expect(framer.next()?.isOversized == true)
        #expect(framer.next()?.text == "{\"ok\":1}")

        framer.append(Data(repeating: UInt8(ascii: "y"), count: limit + 1))
        #expect(framer.next()?.isOversized == true)
        framer.append(Data("yyy\n{\"ok\":2}\n".utf8))
        #expect(framer.next()?.text == "{\"ok\":2}")
    }
}
