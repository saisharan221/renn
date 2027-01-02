import AppKit
import AVFoundation
import Carbon.HIToolbox
import Foundation
import Testing
@testable import NitKit

private let start = Date(timeIntervalSince1970: 1_798_000_000)

private func withStore<T>(_ body: (SessionStore) async throws -> T) async throws -> T {
    let base = FileManager.default.temporaryDirectory.appending(path: "nit-walkthrough-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: base) }
    return try await body(SessionStore(baseURL: base))
}

@MainActor
private func waitUntil(_ condition: @MainActor () async -> Bool) async {
    for _ in 0..<1500 {
        if await condition() { return }
        try? await Task.sleep(for: .milliseconds(5))
    }
}

// MARK: - Fakes

/// Counts what a recorder is told to do.
private final class FakeRecording: SessionVideoRecording, @unchecked Sendable {
    private let lock = NSLock()
    private var calls: [String] = []
    let isPlayable: Bool

    init(isPlayable: Bool = true) { self.isPlayable = isPlayable }

    var history: [String] { lock.withLock { calls } }

    func beginCutoff() { lock.withLock { calls.append("cutoff") } }
    func discard() { lock.withLock { calls.append("discard") } }
    func stop() async -> Bool {
        lock.withLock { calls.append("stop") }
        return isPlayable
    }
}

private final class StartCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var starts = 0

    var count: Int { lock.withLock { starts } }
    func next() -> Int {
        lock.withLock {
            starts += 1
            return starts
        }
    }
}

private func makeImage(width: Int = 800, height: Int = 600, gray: CGFloat = 1) -> CGImage {
    let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    )!
    context.setFillColor(CGColor(srgbRed: gray, green: gray, blue: gray, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return context.makeImage()!
}

/// What a pin runs into while it is drawn, set once there is a controller to ask.
@MainActor
private final class PinProbe {
    var onDraw: () -> Void = {}
    var startMicrophone: () -> Void = {}
}

// MARK: - A session, start to end

extension LiveSessionTests {
@MainActor
@Suite struct ContinuousNarrationTests {
    private func onlySession(_ store: SessionStore) async throws -> QASession {
        let summary = try #require(await store.listSessions().first)
        return try await store.loadSession(id: summary.id)
    }

    @Test func aCancelledQuickPinLeavesNothingBehind() async throws {
        let display = CGMainDisplayID()
        let recording = FakeRecording()
        var environment = SessionEnvironment(
            hasScreenRecording: true,
            captureDisplay: { _ in FreezeFrame(image: makeImage(), displayID: display) },
            startVideo: { _, _ in recording }
        )
        environment.annotate = { _ in nil }
        try await withController(environment, recordsVideo: true) { controller, store, _ in
            controller.pinIssue()
            await controller.captureTask?.value
            #expect(controller.liveSession == nil)
            #expect(await store.listSessions().isEmpty)
            #expect(recording.history.last == "discard" && !recording.history.contains("stop"))
        }
    }

    /// From the menubar's switch to the finished session.
    @Test func aStepsOnlySessionHasEverythingButTheVideo() async throws {
        let display = CGMainDisplayID()
        let starts = StartCounter()
        var environment = SessionEnvironment(
            hasScreenRecording: true,
            captureDisplay: { _ in FreezeFrame(image: makeImage(), displayID: display) },
            startVideo: { url, _ in
                _ = starts.next()
                try Data("video".utf8).write(to: url)
                return FakeRecording()
            }
        )
        environment.annotate = { _ in
            PinDraft(note: "Nice empty state", selectionRects: [NormalizedRect(x: 0.2, y: 0.2, width: 0.3, height: 0.3)])
        }
        try await withController(environment, recordsVideo: true) { controller, store, _ in
            #expect(controller.recordsVideo)
            controller.setRecordsVideo(false)
            #expect(!controller.recordsVideo && !controller.settingsStore.load().recordSessionVideo)

            controller.startSession()
            await waitUntil { controller.liveSession != nil }
            let id = try #require(await store.listSessions().first?.id)
            try await store.saveKeyframe(CapturedFrame(jpegData: Data([0xFF, 0xD8, 0xFF]), appName: "Arc"), sessionID: id)
            controller.pinIssue()
            await controller.captureTask?.value
            await controller.prepareToQuit()

            let session = try await store.loadSession(id: id)
            let pin = try #require(session.pins.first)
            #expect(session.endedAt != nil && session.videoPath == nil && starts.count == 0)
            #expect(session.keyframes.map(\.relativePath) == ["keyframes/kf-001.jpg"] && pin.beforeKeyframePath == "keyframes/kf-001.jpg")
            #expect(pin.annotatedImagePath == "pins/pin-001-annotated.jpg" && pin.croppedImagePath == "pins/pin-001-crop.jpg")
            #expect(pin.note == "Nice empty state")
            let files = try FileManager.default.subpathsOfDirectory(atPath: store.directory(for: id).path)
            #expect(files.contains("pins/pin-001-annotated.jpg") && !files.contains { $0.contains(".mp4") })

            // Settings turns it back on for both.
            var settings = controller.settingsStore.load()
            settings.recordSessionVideo = true
            try controller.applySettings(settings)
            #expect(controller.recordsVideo)
        }
    }

    /// Its recorder is still starting, so throwing it away takes a moment, in which the user starts a session or quits.
    @Test(arguments: [false, true])
    func aCancelledQuickPinNeverTouchesTheNextSession(quits: Bool) async throws {
        let display = CGMainDisplayID()
        let discarded = FakeRecording(), next = FakeRecording()
        let starts = StartCounter(), recorder = RenderGate()
        var environment = SessionEnvironment(
            hasScreenRecording: true,
            captureDisplay: { _ in FreezeFrame(image: makeImage(), displayID: display) },
            startVideo: { _, _ in
                guard starts.next() == 1 else { return next }
                await recorder.pass()
                return discarded
            }
        )
        environment.annotate = { _ in
            while starts.count == 0 { await Task.yield() }
            return nil
        }
        try await withController(environment, recordsVideo: true) { controller, store, _ in
            controller.pinIssue()
            await recorder.waitUntilStarted()
            await waitUntil { controller.liveSession == nil }
            #expect(controller.captureTask != nil)
            let opening = Task {
                try? await Task.sleep(for: .milliseconds(100))
                await recorder.open()
            }
            if quits {
                await controller.prepareToQuit()
                #expect(await store.listSessions().isEmpty && discarded.history == ["discard"])
                return
            }
            // However often the shortcut is pressed until it works.
            await waitUntil {
                if controller.liveSession == nil { controller.startSession() }
                return controller.recording != nil
            }
            await opening.value
            await controller.captureTask?.value
            try await Task.sleep(for: .milliseconds(100))
            #expect(controller.liveSession != nil && controller.recording != nil && next.history.isEmpty)
            #expect(discarded.history == ["discard"])
            #expect(await store.listSessions().count == 1)
            await controller.prepareToQuit()
            #expect(next.history == ["cutoff", "stop"])
        }
    }

    @Test func theRecordingIsLinkedOnceItIsFinished() async throws {
        let recording = FakeRecording()
        let environment = SessionEnvironment(hasScreenRecording: true, startVideo: { url, _ in
            try Data("video".utf8).write(to: url)
            return recording
        })
        try await withController(environment, recordsVideo: true) { controller, store, _ in
            controller.startSession()
            await waitUntil { controller.recording != nil }
            await controller.prepareToQuit()
            let session = try await onlySession(store)
            #expect(session.videoPath == "recording.mp4")
            #expect(recording.history == ["cutoff", "stop"])
            let path = store.directory(for: session.id).appending(path: "recording.mp4").path
            let bundle = try String(contentsOf: store.directory(for: session.id).appending(path: "bundle.md"), encoding: .utf8)
            #expect(bundle.contains("- **Video:** `\(path)`"))
        }
    }

    @Test func aSessionGoesOnWithoutARecording() async throws {
        let environment = SessionEnvironment(hasScreenRecording: true, startVideo: { _, _ in
            throw NitError.permissionDenied(.screenRecording)
        })
        try await withController(environment, recordsVideo: true) { controller, store, _ in
            controller.startSession()
            await waitUntil { controller.liveSession != nil }
            await controller.prepareToQuit()
            let session = try await onlySession(store)
            #expect(session.endedAt != nil && session.videoPath == nil)
            #expect(controller.errorMessage == nil)
        }
    }

    /// C1: a muted session stays muted through every pin; only the user turns the microphone back on.
    @Test(arguments: [true, false])
    func anExplicitMuteOutlivesEveryPin(narrates: Bool) async throws {
        let display = CGMainDisplayID()
        var environment = SessionEnvironment(
            hasScreenRecording: true,
            captureDisplay: { _ in FreezeFrame(image: makeImage(), displayID: display) }
        )
        let pins = PinProbe()
        environment.annotate = { _ in
            pins.onDraw()
            return PinDraft()
        }
        environment.startNarration = { pins.startMicrophone() }
        try await withController(environment, configure: { $0.autoNarrateOnStart = narrates }) { controller, _, _ in
            var listened: [Bool] = []
            pins.onDraw = { listened.append(controller.listensWhilePinning || controller.voice.isRecording) }
            pins.startMicrophone = { controller.voice.beginClip(continuous: true) }
            controller.startSession()
            await waitUntil { controller.liveSession != nil && controller.voice.isRecording == narrates }
            @MainActor func pin() async {
                controller.pinIssue()
                await controller.captureTask?.value
            }
            await pin()
            // Pin-only voice has nothing to mute until it listens, so it is turned on first.
            if !narrates {
                controller.toggleVoice()
                await waitUntil { controller.voice.isRecording }
            }
            controller.toggleVoice()
            #expect(controller.userMutedInSession && !controller.voice.isRecording)
            await pin()
            await pin()
            #expect(controller.userMutedInSession)
            controller.toggleVoice()
            await waitUntil { controller.voice.isRecording }
            #expect(!controller.userMutedInSession)
            await pin()
            #expect(listened == [true, false, false, true])
            await controller.prepareToQuit()
        }
    }

    /// Narration that is on but has no microphone isn't replaced by pin-only listening either.
    @Test func pinOnlyListeningNeedsNarrationOff() async throws {
        var environment = SessionEnvironment(hasScreenRecording: true)
        environment.startNarration = { throw NitError.permissionDenied(.microphone) }
        try await withController(environment, configure: { $0.autoNarrateOnStart = true }) { controller, _, _ in
            controller.startSession()
            await waitUntil { controller.liveSession != nil }
            try await Task.sleep(for: .milliseconds(20))
            #expect(!controller.voice.isRecording && !controller.listensWhilePinning)
            await controller.prepareToQuit()
        }
    }

    /// C2: by the time End returns, nothing captures anymore.
    @Test func endingCutsEverythingOffAtOnce() async throws {
        let recording = FakeRecording()
        let environment = SessionEnvironment(hasScreenRecording: true, startVideo: { _, _ in recording })
        try await withController(environment, recordsVideo: true) { controller, store, _ in
            controller.startSession()
            await waitUntil { controller.liveSession != nil }
            controller.voice.beginClip(continuous: true)
            await waitUntil { controller.recording != nil }

            controller.endSession()
            let end = try #require(controller.captureEnd)
            #expect(recording.history == ["cutoff"])
            #expect(!controller.voice.isRecording)
            #expect(controller.activeHotKeys == [.toggleSession])
            controller.pinIssue()
            controller.toggleVoice()
            controller.endSession()
            #expect(controller.captureTask == nil && !controller.voice.isRecording)
            #expect(controller.captureEnd == end)

            await controller.prepareToQuit()
            #expect(recording.history == ["cutoff", "stop"])
            let session = try await onlySession(store)
            let endedAt = try #require(session.endedAt)
            #expect(abs(endedAt.timeIntervalSince(end)) < 0.002)
            #expect(session.pins.isEmpty)
        }
    }

    /// C2: a recorder that is still starting when the session ends never becomes part of anything.
    @Test func aRecorderThatStartsTooLateIsTornDown() async throws {
        let recording = FakeRecording()
        let environment = SessionEnvironment(hasScreenRecording: true, startVideo: { _, _ in
            // Like ScreenCaptureKit, it doesn't notice being cancelled.
            await Task.detached { try? await Task.sleep(for: .milliseconds(150)) }.value
            return recording
        })
        try await withController(environment, recordsVideo: true) { controller, store, _ in
            controller.startSession()
            await waitUntil { controller.liveSession != nil }
            await controller.prepareToQuit()
            #expect(recording.history == ["discard"])
            let session = try await onlySession(store)
            #expect(session.endedAt != nil && session.videoPath == nil)
        }
    }

    /// H5: quitting waits for the user when edits can't be saved, and works once they are given up.
    @Test func quittingStopsForEditsThatCannotBeSaved() async throws {
        try await withController(SessionEnvironment(hasScreenRecording: true)) { controller, store, _ in
            let pin = PinItem(title: "A", appName: "Arc")
            var actions = controller.reviewActions(for: "s")
            actions.onUpdatePin = { _ in throw NitError.storageFailed("disk full") }
            let model = SessionReviewModel(
                session: QASession(id: "s", pins: [pin]), directory: store.directory(for: "s"),
                totalBytes: 0, groupIssues: false, actions: actions
            )
            controller.review.model = model
            model.binding(pin.id, \.title, default: "").wrappedValue = "B"
            var discards = false, questions = 0
            controller.review.confirmDiscard = { _ in
                questions += 1
                return discards
            }
            #expect(await controller.prepareToQuit() == false)
            #expect(model.hasUnsavedEdits)

            // Still running, so a session can start as usual.
            controller.startSession()
            await waitUntil { controller.liveSession != nil }
            #expect(controller.liveSession != nil)
            discards = true
            #expect(await controller.prepareToQuit())
            #expect(controller.liveSession == nil && questions == 2)
        }
    }

    /// H4: only a recording that plays is worth linking.
    @Test func recoveryDeletesARecordingThatDoesNotPlay() async throws {
        try await withController(SessionEnvironment()) { controller, store, _ in
            let id = try await store.createSession().id
            try await store.addTranscriptSegment(TranscriptSegment(offsetSeconds: 4, text: "Look"), sessionID: id)
            let video = try await store.videoURL(sessionID: id)
            for url in [video, VideoFile.stagingURL(for: video)] { try Data("not a video".utf8).write(to: url) }
            await controller.recoverInterruptedSessions()
            let recovered = try await store.loadSession(id: id)
            #expect(recovered.endedAt != nil && recovered.videoPath == nil)
            let files = try FileManager.default.contentsOfDirectory(atPath: store.directory(for: id).path)
            #expect(!files.contains { $0.hasPrefix("recording") })
        }
    }

    @Test func recoversAWalkthroughACrashLeftOpen() async throws {
        try await withController(SessionEnvironment()) { controller, store, _ in
            let narrated = try await store.createSession()
            try await store.addTranscriptSegment(TranscriptSegment(offsetSeconds: 42, text: "Look at this"), sessionID: narrated.id)
            let empty = try await store.createSession()
            await controller.recoverInterruptedSessions()
            let recovered = try await store.loadSession(id: narrated.id)
            #expect(Int(recovered.durationSeconds.rounded()) == 42)
            #expect(recovered.bundleMarkdownPath != nil)
            #expect(try await store.loadSession(id: empty.id).endedAt == nil)
        }
    }
}

}

// MARK: - Storage

@Suite struct WalkthroughStorageTests {
    @Test func transcriptIsRedactedAndKeptInSpokenOrder() async throws {
        try await withStore { store in
            let id = try await store.createSession().id
            let passages = [(9.0, "Third"), (2, "My token is lin_api_AbC123dEf456"), (5, "Second")].map { offset, text in
                SpokenPassage(startedAt: start + offset, text: text, heard: [])
            }
            let transcript = SessionTranscript(passages, startedAt: start, windows: [:])
            try await store.updateSession(id) { $0.take(transcript, except: []) }
            #expect(try await store.loadSession(id: id).transcriptSegments.map(\.offsetSeconds) == [2, 5, 9])
            let json = try String(contentsOf: store.directory(for: id).appending(path: "session.json"), encoding: .utf8)
            #expect(!json.contains("lin_api_") && json.contains("[REDACTED]"))
        }
    }

    @Test func aRecordingNeverLeavesItsSessionFolder() async throws {
        try await withStore { store in
            let id = try await store.createSession().id
            let directory = store.directory(for: id)
            #expect(try await store.videoURL(sessionID: id).path == directory.appending(path: "recording.mp4").path)
            // Nothing was recorded, and an empty file is no recording either.
            #expect(try await store.attachVideo(sessionID: id).videoPath == nil)
            try Data().write(to: directory.appending(path: "recording.mp4"))
            #expect(try await store.attachVideo(sessionID: id).videoPath == nil)

            let outside = store.baseURL.appending(path: "outside.mp4")
            try Data("video".utf8).write(to: outside)
            try FileManager.default.removeItem(at: directory.appending(path: "recording.mp4"))
            try FileManager.default.createSymbolicLink(at: directory.appending(path: "recording.mp4"), withDestinationURL: outside)
            await #expect(throws: NitError.self) { try await store.videoURL(sessionID: id) }
            await #expect(throws: NitError.self) { try await store.attachVideo(sessionID: id) }

            for path in ["../../outside.mp4", outside.path, "recording.mp4"] {
                let tampered = QASession(id: id, videoPath: path)
                #expect(!MarkdownExporter.renderSession(tampered, sessionDirectory: directory).contains("Video"))
            }
        }
    }

    @Test func sessionsAndSettingsFromBeforeWalkthroughsStillLoad() throws {
        let json = """
            {"id":"s","startedAt":"2026-12-26T10:00:00.000Z","keyframes":[],"recentEvents":[],
            "pins":[{"id":"\(UUID().uuidString)","index":1,"createdAt":"2026-12-26T10:00:18.000Z","type":"bug","title":"T",
            "note":"","expectedBehavior":"","appName":"Chrome","reproSteps":[],"consoleErrors":[],"failedRequests":[],"isSelectedForExport":true}]}
            """
        let session = try JSONDecoder.nit.decode(QASession.self, from: Data(json.utf8))
        #expect(session.transcriptSegments.isEmpty && session.videoPath == nil)
        #expect(session.pins[0].sketchStrokes.isEmpty && session.pins[0].arrows.isEmpty)
        #expect(session.pins[0].sessionOffsetSeconds == nil)
        #expect(session.offset(of: session.pins[0]) == 18)

        let settings = try JSONDecoder().decode(NitSettings.self, from: Data(#"{"linearTeamKey":"ENG"}"#.utf8))
        #expect(settings.autoNarrateOnStart && settings.recordSessionVideo)
    }

    @Test func pointsStayInsideTheImage() {
        #expect(NormalizedPoint(x: -1, y: 2) == NormalizedPoint(x: 0, y: 1))
        #expect(NormalizedPoint(CGPoint(x: 50, y: 25), in: CGSize(width: 100, height: 100)) == NormalizedPoint(x: 0.5, y: 0.25))
        #expect(NormalizedPoint(.zero, in: .zero) == nil)
    }
}

// MARK: - Timeline

@Suite struct TimelineExportTests {
    private func event(_ kind: ActionKind, _ summary: String, at seconds: Double) -> ActionEvent {
        ActionEvent(timestamp: start + seconds, kind: kind, appName: "Chrome", summary: summary)
    }

    private var session: QASession {
        QASession(
            id: "s", startedAt: start, endedAt: start + 4000,
            pins: [
                PinItem(index: 1, createdAt: start + 18, title: "Loading transition is choppy", appName: "Chrome", sessionOffsetSeconds: 18),
                PinItem(index: 2, createdAt: start + 3723, title: "Wrong total", appName: "Chrome", sessionOffsetSeconds: 3723),
            ],
            recentEvents: [
                event(.appSwitch, "Switched to Chrome", at: 1), event(.click, "Clicked Save", at: 13),
                event(.navigation, "Navigated to https://a.com/1844", at: 15),
                event(.navigation, "Navigated to https://a.com/1844", at: 16),
                event(.pin, "Pinned an issue", at: 18),
            ],
            transcriptSegments: [
                TranscriptSegment(offsetSeconds: 12.4, text: "So I'm opening project 1844,\nnotice how choppy this loader is"),
                TranscriptSegment(offsetSeconds: 20, text: " "),
                TranscriptSegment(offsetSeconds: 25, text: "And now the totals"),
            ]
        )
    }

    @Test func interleavesSpeechNavigationAndHighlights() {
        let markdown = MarkdownExporter.renderSession(session, sessionDirectory: URL(fileURLWithPath: "/tmp/s"))
        let sections = markdown.components(separatedBy: "\n\n---\n\n")
        #expect(sections.count == 4)
        #expect(sections[1] == """
            ## Walkthrough Timeline

            - [00:01] Switched to Chrome
            - [00:12] “So I'm opening project 1844, notice how choppy this loader is”
            - [00:15] Navigated to https://a.com/1844
            - → **Highlight #1** [00:18] — Loading transition is choppy
            - [00:25] “And now the totals”
            - → **Highlight #2** [1:02:03] — Wrong total
            """)
        #expect(sections[2].hasPrefix("## Highlights\n\n### Highlight #1 [00:18] [Bug] — Loading transition is choppy"))
        #expect(sections[3].hasPrefix("### Highlight #2 [1:02:03] [Bug] — Wrong total"))
    }

    /// Unchecking a highlight takes the words spoken over it out of the brief too.
    @Test func aPartialSelectionLeavesTheStoryOut() {
        var partial = session
        partial.pins[1].isSelectedForExport = false
        let markdown = MarkdownExporter.renderSession(partial, sessionDirectory: URL(fileURLWithPath: "/tmp/s"))
        #expect(markdown.contains("1 selected of 2") && markdown.contains("Loading transition is choppy"))
        for absent in ["Walkthrough Timeline", "And now the totals", "Wrong total"] { #expect(!markdown.contains(absent)) }
        #expect(SessionSummary(session: partial, directory: URL(fileURLWithPath: "/tmp/s"), totalBytes: 0).narrationPreview == nil)

        // Unchecking the rest doesn't bring it back.
        partial.pins[0].isSelectedForExport = false
        let nothing = MarkdownExporter.renderSession(partial, sessionDirectory: URL(fileURLWithPath: "/tmp/s"))
        for absent in ["Walkthrough Timeline", "And now the totals", "Highlight #"] { #expect(!nothing.contains(absent)) }
    }

    /// H6: the only highlight, unchecked, isn't the same as never having made one.
    @Test func uncheckingTheOnlyPinExportsNothing() async throws {
        try await withStore { store in
            let id = try await store.createSession().id
            try Data("video".utf8).write(to: try await store.videoURL(sessionID: id))
            let directory = store.directory(for: id)
            var only = session
            only.pins.removeLast()
            only.videoPath = "recording.mp4"
            #expect(only.exportsWalkthrough && only.hasExportableContent)
            #expect(MarkdownExporter.renderSession(only, sessionDirectory: directory).contains("- **Video:**"))

            only.pins[0].isSelectedForExport = false
            #expect(!only.exportsWalkthrough && !only.hasExportableContent && !only.canShipWalkthrough)
            let markdown = MarkdownExporter.renderSession(only, sessionDirectory: directory)
            for absent in ["Video", "Walkthrough", "choppy"] { #expect(!markdown.contains(absent)) }

            only.pins = []
            #expect(only.exportsWalkthrough && only.hasExportableContent && only.canShipWalkthrough)
            #expect(MarkdownExporter.renderSession(only, sessionDirectory: directory).contains("- **Video:**"))
        }
    }

    @Test func thereIsNoTimelineWhenOnlyHighlightsHappened() {
        let quiet = QASession(id: "s", startedAt: start, endedAt: start + 60, pins: [PinItem(createdAt: start + 5, appName: "Chrome")])
        #expect(!MarkdownExporter.renderSession(quiet, sessionDirectory: URL(fileURLWithPath: "/tmp/s")).contains("Timeline"))
    }
}

// MARK: - Titles

@Suite struct PinNarrationTests {
    @Test(arguments: [
        // Pointed at after the sentence was finished: that sentence is the issue.
        ("the old page. The loader is choppy.", "", "The loader is choppy.", "The loader is choppy."),
        // Said while drawing.
        ("Nice page.", "This button is cut off", "Nice page. This button is cut off", "This button is cut off"),
        // The screen froze mid-sentence.
        ("Nice page. This button", "is cut off", "Nice page. This button is cut off", "This button is cut off"),
        // Better half a sentence than nothing.
        ("and it never loads", "", "and it never loads", "and it never loads"),
        ("", "", "", ""),
    ])
    func takesTheSentenceThatNamesTheIssue(before: String, during: String, text: String, title: String) {
        let narration = PinNarration(before: before, during: during)
        #expect(narration.text == text)
        #expect(narration.titleSource == title)
    }
}

@Suite struct NarrationFinisherTests {
    /// One word every tenth of a second.
    private func passage(_ offset: TimeInterval, _ text: String) -> SpokenPassage {
        let count = text.split(separator: " ").count
        return SpokenPassage(
            startedAt: start + offset, text: text, heard: (1...count).map { start + offset + Double($0) / 10 }
        )
    }

    private func finish(done: TimeInterval, _ passages: [SpokenPassage], nextFreeze: TimeInterval? = nil) -> String? {
        NarrationFinisher.finish(
            [NarrationWindow(start: start, pinnedAt: start, end: start + done)]
                + (nextFreeze.map { [NarrationWindow(start: start + $0, pinnedAt: start + $0, end: start + $0)] } ?? []),
            passages: passages
        )[0]?.narration.text
    }

    @Test(arguments: [
        // Cut inside the passage, which goes on to other things.
        (["We can take primitives from providers. The logo is blurry."], 3, "We can take primitives from providers."),
        // Whisper ends a hesitation with a full stop, or a passage with a comma or on a conjunction.
        (["We can take primitives from other, Um.", "Kind of providers."], 3, "We can take primitives from other, Um. Kind of providers."),
        (["It is slow,", "and it flickers. Next one."], 3, "It is slow, and it flickers."),
        (["It is slow and.", "It flickers."], 3, "It is slow and. It flickers."),
        (["It is", "Um...", "really slow."], 3, "It is Um... really slow."),
        // Whisper cuts a long sentence into several passages.
        (["It is", "slow and", "it flickers."], 3, "It is slow and it flickers."),
        // Without a full stop anywhere, not for longer than 20 seconds.
        (["It is", "one", "two", "three", "four", "five", "six"], 4, "It is one two three four five"),
        // Too long a pause to be the same sentence.
        (["It is slow,", "The logo is blurry."], 9, "It is slow,"),
        // Finished when the drawing was.
        (["It is slow.", "The logo is blurry."], 3, "It is slow."),
        (["It is slow. Um.", "The logo is blurry."], 3, "It is slow. Um."),
    ] as [([String], Double, String)])
    func carriesOnToTheEndOfTheSentence(texts: [String], gap: Double, expected: String) {
        let passages = texts.enumerated().map { passage(Double($0.offset) * gap, $0.element) }
        #expect(finish(done: 0.45, passages) == expected)
    }

    @Test func neverReachesPastTheNextPin() {
        let passages = [passage(0, "We can take primitives from other, Um."), passage(3, "Kind of providers on how they make it work.")]
        #expect(finish(done: 0.45, passages, nextFreeze: 2)
            == "We can take primitives from other, Um.")
        #expect(finish(done: 0.45, passages, nextFreeze: 3.35)
            == "We can take primitives from other, Um. Kind of providers")
        #expect(finish(done: 0.45, passages, nextFreeze: 0.48)
            == "We can take primitives")
    }

    @Test func theNextPinDoesNotRepeatTheRestOfTheSentence() {
        let passages = [passage(0, "We can take primitives from providers. The logo is blurry.")]
        let finished = NarrationFinisher.finish([
            NarrationWindow(start: start, pinnedAt: start, end: start + 0.45),
            NarrationWindow(start: start + 0.45, pinnedAt: start + 0.75, end: start + 5),
        ], passages: passages)
        #expect(finished.map(\.?.narration.text) == ["We can take primitives from providers.", "The logo is blurry."])
        #expect(finished.map(\.?.narration.titleSource) == ["We can take primitives from providers.", "The logo is blurry."])
    }

    /// Both pins point at the same sentence, so the second isn't left without words.
    @Test func twoPinsInOneSentenceBothQuoteIt() {
        let passages = [passage(0, "We can take primitives from providers.")]
        let finished = NarrationFinisher.finish([
            NarrationWindow(start: start, pinnedAt: start, end: start + 0.25),
            NarrationWindow(start: start + 0.25, pinnedAt: start + 10, end: start + 11),
        ], passages: passages)
        #expect(finished.map(\.?.narration.text) == [
            "We can take primitives from providers.", "take primitives from providers.",
        ])
    }

    /// H3: correcting what one highlight quotes leaves the other's words alone, even when both were said in one breath.
    @Test func editingOneHighlightsWordsLeavesTheOthersAlone() throws {
        let first = PinItem(isAutoGeneratedTitle: true, appName: "Arc"), second = PinItem(isAutoGeneratedTitle: true, appName: "Arc")
        let transcript = SessionTranscript([passage(0, "Save fails. Search works.")], startedAt: start, windows: [
            first.id: NarrationWindow(start: start, pinnedAt: start + 0.1, end: start + 0.2),
            second.id: NarrationWindow(start: start + 0.2, pinnedAt: start + 0.3, end: start + 1),
        ])
        try #require(transcript.segments.map(\.text) == ["Save fails.", "Search works."])
        #expect(transcript.segments.map { ($0.offsetSeconds * 10).rounded() } == [0, 2])
        var session = QASession(id: "s", startedAt: start, pins: [first, second])
        session.take(transcript, except: [])
        #expect(session.pins.map(\.note) == ["Save fails.", "Search works."])

        var segments = session.transcriptSegments
        segments[1].text = "Search is slow."
        session.setTranscript(segments)
        #expect(session.pins.map(\.note) == ["Save fails.", "Search is slow."])
        #expect(session.pins.map(\.rawVoiceTranscript) == ["Save fails.", "Search is slow."])
    }

    /// H3: what no highlight quotes stays out of the one that quotes the rest of the passage.
    @Test func editingAHighlightNeverAddsWhatItDidNotQuote() throws {
        let pin = PinItem(isAutoGeneratedTitle: true, appName: "Arc")
        let transcript = SessionTranscript([passage(0, "Save fails. Private aside.")], startedAt: start, windows: [
            pin.id: NarrationWindow(start: start, pinnedAt: start + 0.1, end: start + 0.2),
        ])
        try #require(transcript.segments.map(\.text) == ["Save fails.", "Private aside."])
        var session = QASession(id: "s", startedAt: start, pins: [pin])
        session.take(transcript, except: [])
        #expect(session.pins[0].note == "Save fails.")

        var segments = session.transcriptSegments
        segments[0].text = segments[0].text.replacingOccurrences(of: "fails", with: "hangs")
        session.setTranscript(segments)
        #expect(session.pins[0].note == "Save hangs." && session.pins[0].rawVoiceTranscript == "Save hangs.")

        let whole = SessionTranscript([passage(0, "Save fails.")], startedAt: start, windows: [
            pin.id: NarrationWindow(start: start, pinnedAt: start + 0.1, end: start + 0.2),
        ])
        #expect(whole.segments.map(\.text) == ["Save fails."])
    }

    /// L1: Done while the first word is still being said.
    @Test func doneInTheMiddleOfTheFirstWordKeepsIt() {
        #expect(finish(done: 0.05, [passage(0, "Broken.")]) == "Broken.")
        #expect(finish(done: 0.05, [passage(0, "Broken header here. Next one.")]) == "Broken header here.")
        // Not yet begun.
        #expect(finish(done: 0.05, [passage(0.06, "Broken.")]) == nil)
        // Only a pin without words of its own reaches for one. "Next" belongs to whatever is pinned after it.
        #expect(finish(done: 0.25, [passage(0, "Save fails. Next one.")]) == "Save fails.")
    }

    @Test func aPinNothingWasSaidForStaysEmpty() {
        #expect(finish(done: 0.45, [passage(5, "Later.")]) == nil)
    }

    @Test func aTitleTheUserWroteStays() {
        var pin = PinItem(title: "Mine", note: "Cut", appName: "Arc", rawVoiceTranscript: "Cut")
        pin.requote(PinNarration(before: "", during: "Cut off here."), from: [])
        #expect(pin.title == "Mine" && pin.note == "Cut off here.")
    }
}

// MARK: - Drawing

@MainActor
@Suite struct AnnotationCanvasTests {
    private let canvas = AnnotationCanvas(bounds: CGSize(width: 1000, height: 500), tool: .sketch)

    private func drag(_ points: CGPoint...) {
        canvas.began(at: points[0])
        points.dropFirst().dropLast().forEach(canvas.moved)
        canvas.ended(at: points[points.count - 1])
    }

    @Test func drawsWithEachTool() {
        drag(CGPoint(x: 100, y: 100), CGPoint(x: 150, y: 120), CGPoint(x: 200, y: 100))
        canvas.tool = .box
        drag(CGPoint(x: 300, y: 200), CGPoint(x: 250, y: 100))
        canvas.tool = .arrow
        drag(CGPoint(x: 0, y: 0), CGPoint(x: 500, y: 250))
        let draft = canvas.finishedDraft()
        #expect(draft.sketchStrokes == [SketchStroke(points: [
            NormalizedPoint(x: 0.1, y: 0.2), NormalizedPoint(x: 0.15, y: 0.24), NormalizedPoint(x: 0.2, y: 0.2),
        ])])
        #expect(draft.selectionRects == [NormalizedRect(CGRect(x: 250, y: 100, width: 50, height: 100), in: canvas.bounds)!])
        #expect(draft.arrows == [ArrowAnnotation(start: NormalizedPoint(x: 0, y: 0), end: NormalizedPoint(x: 0.5, y: 0.5))])
    }

    @Test func undoTakesBackOneMarkAtATime() {
        for x in [100.0, 300] { drag(CGPoint(x: x, y: 100), CGPoint(x: x + 50, y: 100)) }
        canvas.undo()
        #expect(canvas.marks.count == 1)
        // Mid-drag it drops only what is under the pen.
        canvas.began(at: .zero)
        canvas.moved(to: CGPoint(x: 80, y: 80))
        canvas.undo()
        #expect(canvas.draft == nil && canvas.marks.count == 1)
        canvas.undo()
        canvas.undo()
        #expect(canvas.marks.isEmpty)
    }

    /// L1: dragged out and back, an arrow has no length and points at nothing.
    @Test func anArrowThatReturnsToItsStartIsDropped() {
        canvas.tool = .arrow
        drag(CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 200), CGPoint(x: 100, y: 100))
        drag(CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 200), CGPoint(x: 103, y: 102))
        #expect(canvas.marks.isEmpty && canvas.finishedDraft() == PinDraft())
        drag(CGPoint(x: 100, y: 100), CGPoint(x: 107, y: 100))
        #expect(canvas.marks.count == 1)
    }

    @Test func ignoresStrayClicksButKeepsAMarkStillBeingDrawn() {
        drag(CGPoint(x: 10, y: 10), CGPoint(x: 12, y: 11))
        canvas.tool = .box
        drag(CGPoint(x: 10, y: 10), CGPoint(x: 90, y: 12))
        #expect(canvas.finishedDraft() == PinDraft())
        canvas.began(at: CGPoint(x: 10, y: 10))
        canvas.moved(to: CGPoint(x: 90, y: 90))
        #expect(canvas.finishedDraft().selectionRects.count == 1)
    }

    @Test(arguments: [
        (kVK_Escape, "\u{1B}", OverlayKey.cancel), (kVK_Return, "\r", .done), (kVK_Space, " ", .done),
        (kVK_ANSI_KeypadEnter, "\u{3}", .done), (kVK_ANSI_1, "1", .tool(.box)), (kVK_ANSI_P, "P", .tool(.sketch)),
        (kVK_ANSI_2, "2", .tool(.sketch)), (kVK_ANSI_B, "b", .tool(.box)), (kVK_ANSI_3, "3", .tool(.arrow)),
        (kVK_ANSI_A, "a", .tool(.arrow)), (kVK_ANSI_Z, "z", nil),
        (kVK_ANSI_4, "4", .tool(.note)), (kVK_ANSI_N, "n", .note), (kVK_Tab, "\t", .note),
    ])
    func keysMatchTheDock(code: Int, characters: String, key: OverlayKey?) {
        #expect(OverlayKey(keyCode: UInt16(code), characters: characters, modifiers: []) == key)
    }

    @Test func commandZUndoesAndOtherCommandsDoNothing() {
        #expect(OverlayKey(keyCode: UInt16(kVK_ANSI_Z), characters: "z", modifiers: .command) == .undo)
        #expect(OverlayKey(keyCode: UInt16(kVK_ANSI_A), characters: "a", modifiers: .command) == nil)
    }
}

// MARK: - Rendering

@Suite struct AnnotationRenderingTests {
    /// A 2x capture of a 1440-point-wide screen.
    private let size = CGSize(width: 2880, height: 1800)

    private func point(_ x: Double, _ y: Double) -> NormalizedPoint { NormalizedPoint(CGPoint(x: x, y: y), in: size)! }

    private func decode(_ data: Data?) throws -> CGImage {
        let data = try #require(data)
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        return try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    }

    private func pixel(_ image: CGImage, _ x: Int, _ y: Int) throws -> [UInt8] {
        let part = try #require(image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)))
        var bytes = [UInt8](repeating: 0, count: 4)
        CGContext(
            data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )!.draw(part, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return Array(bytes[0..<3])
    }

    /// `#FF5A47`, give or take a rounding step.
    private func isEmber(_ pixel: [UInt8]) -> Bool {
        zip(pixel, [255, 90, 71]).allSatisfy { abs(Int($0) - $1) <= 3 }
    }

    @Test(arguments: [0.0, 1.0])
    func strokesAndArrowsAreEmberOnLightAndDark(gray: Double) throws {
        let image = makeImage(width: 2880, height: 1800, gray: gray)
        let annotated = try ScreenCapturer.annotatedImage(
            from: image,
            selectionRects: [NormalizedRect(CGRect(x: 2000, y: 1200, width: 300, height: 200), in: size)!],
            sketchStrokes: [SketchStroke(points: [point(400, 300), point(600, 300), point(800, 300)])],
            arrows: [ArrowAnnotation(start: point(1000, 600), end: point(1000, 900))]
        )
        #expect(annotated.width == 2880 && annotated.height == 1800)
        for (x, y) in [(402, 300), (600, 300), (798, 300)] { #expect(isEmber(try pixel(annotated, x, y))) }
        // The shaft, the head's full width near its base, and its tip.
        for (x, y) in [(1000, 650), (1000, 890), (990, 875), (1010, 875)] { #expect(isEmber(try pixel(annotated, x, y))) }
        // Sharp: nothing past the tip.
        #expect(!isEmber(try pixel(annotated, 1000, 904)))
        // The halo darkens a light screen just beside the line; the box still dims what is around it.
        if gray == 1 { #expect(try pixel(annotated, 600, 308)[0] < pixel(annotated, 600, 380)[0]) }
        #expect(try pixel(annotated, 2150, 1300) == [UInt8](repeating: UInt8(gray * 255), count: 3))
    }

    @Test func aSketchAloneLeavesTheScreenBright() throws {
        let assets = try ScreenCapturer().renderPinAssets(
            from: makeImage(width: 2880, height: 1800), selectionRects: [],
            sketchStrokes: [SketchStroke(points: [point(400, 300), point(500, 300)])], arrows: []
        )
        #expect(try pixel(try decode(assets.annotatedJPEG), 1500, 1500) == [255, 255, 255])
    }

    @Test func theCropCoversEveryAnnotation() throws {
        let assets = try ScreenCapturer().renderPinAssets(
            from: makeImage(width: 2880, height: 1800),
            selectionRects: [NormalizedRect(CGRect(x: 800, y: 700, width: 100, height: 100), in: size)!],
            sketchStrokes: [SketchStroke(points: [point(400, 500), point(500, 400)])],
            arrows: [ArrowAnnotation(start: point(1000, 600), end: point(1300, 900))]
        )
        let crop = try decode(assets.croppedJPEG)
        // From the sketch's left and top to the arrow's tip, with room on every side.
        #expect(crop.width > 900 && crop.width < 1200)
        #expect(crop.height > 500 && crop.height < 800)

        // A single short stroke is still shown with something around it.
        let small = try ScreenCapturer().renderPinAssets(
            from: makeImage(width: 2880, height: 1800), selectionRects: [],
            sketchStrokes: [SketchStroke(points: [point(400, 500), point(440, 500)])], arrows: []
        )
        let smallCrop = try decode(small.croppedJPEG)
        #expect(smallCrop.width > 80 && smallCrop.height > 40)
        #expect(try ScreenCapturer().renderPinAssets(from: makeImage(), selectionRects: []).croppedJPEG == nil)
    }
}

// MARK: - Video

@Suite struct VideoFormatTests {
    @Test(arguments: [
        (CGSize(width: 3456, height: 2234), 1440, 930), (CGSize(width: 5120, height: 2880), 1440, 810),
        (CGSize(width: 1280, height: 801), 1280, 800), (CGSize(width: 1081, height: 1921), 1080, 1920),
    ])
    func sizesAreEvenAndNeverTooWide(native: CGSize, width: Int, height: Int) {
        let size = VideoFormat.size(for: native)
        #expect((size.width, size.height) == (width, height))
        #expect(size.width % 2 == 0 && size.height % 2 == 0 && size.width <= VideoFormat.maxWidth)
    }

    @Test func isFeatherweightHEVCWithoutSound() throws {
        let settings = VideoFormat.outputSettings(width: 1440, height: 900)
        #expect(settings[AVVideoCodecKey] as? AVVideoCodecType == .hevc)
        let compression = try #require(settings[AVVideoCompressionPropertiesKey] as? [String: Any])
        #expect(compression[AVVideoAverageBitRateKey] as? Int == 380_000)
        let stream = VideoFormat.streamConfiguration(width: 1440, height: 900)
        #expect(stream.minimumFrameInterval == CMTime(value: 1, timescale: 10))
        #expect(stream.queueDepth > VideoFileWriter.maxHeldFrames)
        #expect(SecureInputTimeline.sampleInterval == .milliseconds(50))
        #expect((stream.width, stream.height) == (1440, 900))
        #expect(!stream.capturesAudio)
    }
}

@Suite struct VideoFileWriterTests {
    /// Secure Input and the clock it is watched on, both set by the test.
    private final class SecureInput: @unchecked Sendable {
        private let lock = NSLock()
        private var on = false
        private var seconds = 0.0
        private(set) lazy var timeline = SecureInputTimeline(
            isOn: { [unowned self] in lock.withLock { on } },
            now: { [unowned self] in VideoFileWriterTests.time(lock.withLock { seconds }) }
        )

        func turn(_ on: Bool, at seconds: Double) {
            pass(to: seconds)
            lock.withLock { self.on = on }
            timeline.sample()
        }

        func pass(to seconds: Double) {
            lock.withLock { self.seconds = seconds }
            timeline.sample()
        }
    }

    private static func time(_ seconds: Double) -> CMTime { CMTime(seconds: 100 + seconds, preferredTimescale: 600) }

    private func makeFrame() throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(
            nil, 640, 400, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer
        )
        return try #require(buffer)
    }

    private func withWriter(
        isPlayable: @escaping @Sendable (URL) async -> Bool = VideoFile.isPlayable,
        _ body: (VideoFileWriter, SecureInput, URL) async throws -> Void
    ) async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "nit-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "recording.mp4")
        let secure = SecureInput()
        let writer = try VideoFileWriter(
            url: url, width: 640, height: 400, start: Self.time(0), secureInput: secure.timeline, isPlayable: isPlayable
        )
        try await body(writer, secure, url)
    }

    private func finish(_ writer: VideoFileWriter, at seconds: Double) async -> Bool {
        writer.cutOff(at: Self.time(seconds))
        return await writer.finish()
    }

    private func files(beside url: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)
    }

    /// Appends like the stream does, waiting for the encoder instead of dropping.
    private func append(_ writer: VideoFileWriter, at seconds: Double) async throws -> Bool {
        let frame = try makeFrame()
        for _ in 0..<100 {
            if writer.queue.sync(execute: { writer.append(frame, at: Self.time(seconds)) }) { return true }
            try await Task.sleep(for: .milliseconds(5))
        }
        return false
    }

    @Test func writesAPlayableFileAsLongAsTheSession() async throws {
        try await withWriter { writer, _, url in
            // The first frame arrives late, and the screen doesn't change at the end.
            for seconds in [0.4, 0.6, 1, 1.4] { #expect(try await append(writer, at: seconds)) }
            #expect(try files(beside: url) == ["recording.mp4.tmp"])
            #expect(await finish(writer, at: 3))
            #expect(try files(beside: url) == ["recording.mp4"])
            let asset = AVURLAsset(url: url)
            #expect(try await asset.load(.isPlayable))
            #expect(abs(try await asset.load(.duration).seconds - 3) < 0.1)
            let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
            #expect(try await track.load(.naturalSize) == CGSize(width: 640, height: 400))
            let format = try #require(try await track.load(.formatDescriptions).first)
            #expect(format.mediaSubType == .hevc)
            #expect(try await asset.loadTracks(withMediaType: .audio).isEmpty)
        }
    }

    @Test func skipsFramesWhileAPasswordIsTyped() async throws {
        try await withWriter { writer, secure, url in
            #expect(try await append(writer, at: 0))
            secure.pass(to: 0.9)
            secure.turn(true, at: 1)
            let hidden = try makeFrame()
            #expect(!writer.queue.sync { writer.append(hidden, at: Self.time(1.1)) })
            secure.turn(false, at: 1.5)
            #expect(try await append(writer, at: 2))
            #expect(await finish(writer, at: 3))
            #expect(FileManager.default.fileExists(atPath: url.path))
        }
    }

    /// Secure Input that was on for a moment, watched as often as the app does.
    private final class Burst: @unchecked Sendable {
        private let lock = NSLock()
        private var seconds = 0.0
        private let on: ClosedRange<Double>
        private(set) lazy var timeline = SecureInputTimeline(
            isOn: { [unowned self] in lock.withLock { on.contains(seconds) } },
            now: { [unowned self] in VideoFileWriterTests.time(lock.withLock { seconds }) }
        )

        init(on: ClosedRange<Double>) { self.on = on }

        func pass(to end: Double) {
            guard case .milliseconds(let interval) = SecureInputTimeline.sampleInterval else { return }
            var next = (lock.withLock { seconds } * 1000 / Double(interval)).rounded(.down) + 1
            while next * Double(interval) / 1000 <= end {
                lock.withLock { seconds = next * Double(interval) / 1000 }
                timeline.sample()
                next += 1
            }
            lock.withLock { seconds = end }
        }
    }

    /// Delivers frames at made-up times and returns when the ones in the finished file were drawn.
    private func framesWritten(
        secureInput burst: Burst, _ frames: [(drawn: Double, delivered: Double)], finishedAt end: Double
    ) async throws -> [Double] {
        let url = FileManager.default.temporaryDirectory.appending(path: "nit-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try VideoFileWriter(url: url, width: 640, height: 400, start: Self.time(0), secureInput: burst.timeline)
        for frame in frames {
            burst.pass(to: frame.delivered)
            let image = try makeFrame()
            _ = writer.queue.sync { writer.append(image, at: Self.time(frame.drawn)) }
            try await Task.sleep(for: .milliseconds(20))
        }
        burst.pass(to: end)
        writer.cutOff(at: Self.time(end))
        #expect(await writer.finish())
        let asset = AVURLAsset(url: url)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        reader.add(output)
        #expect(reader.startReading())
        var times: [Double] = []
        while let sample = output.copyNextSampleBuffer() {
            if sample.numSamples > 0 { times.append((sample.presentationTimeStamp.seconds * 100).rounded() / 100) }
        }
        return times.sorted()
    }

    /// C2: Secure Input from 30 to 145 ms, a frame drawn at 100 ms and delivered at 165 ms, one second in.
    @Test func aPasswordTypedBetweenTwoLooksIsNeverRecorded() async throws {
        let times = try await framesWritten(
            secureInput: Burst(on: 1.03...1.145), [(0, 0.01), (0.4, 0.41), (1.1, 1.165), (2, 2.01)], finishedAt: 2.5
        )
        #expect(times == [0, 0.4, 2])
    }

    /// C2: delivered before Renn could know that a password field had the keyboard.
    @Test func aFrameWaitsUntilSecureInputWouldHaveBeenNoticed() async throws {
        let times = try await framesWritten(
            secureInput: Burst(on: 1.01...1.4), [(0, 0.01), (0.5, 0.51), (1, 1.005), (2, 2.01)], finishedAt: 2.5
        )
        #expect(times == [0, 0.5, 2])
    }

    /// C2: the last frames are checked as well, and those without a password are kept.
    @Test func finishingChecksTheFramesStillHeldBack() async throws {
        let dropped = try await framesWritten(secureInput: Burst(on: 2.01...9), [(0, 0.01), (1, 1.01), (2, 2.005)], finishedAt: 2.1)
        #expect(dropped == [0, 1])
        let kept = try await framesWritten(secureInput: Burst(on: 8...9), [(0, 0.01), (1, 1.01), (2, 2.005)], finishedAt: 2.1)
        #expect(kept == [0, 1, 2])
    }

    @Test func framesHeldBackNeverPileUp() async throws {
        let frames = (0..<20).map { (Double($0) / 100, Double($0) / 100) }
        let times = try await framesWritten(secureInput: Burst(on: 8...9), frames, finishedAt: 0.2)
        #expect(times.count <= VideoFileWriter.maxHeldFrames && times.last == 0.19)
    }

    /// H2: the frame was drawn while a password was typed, and only reaches the encoder once Secure Input is off again.
    @Test func aLateFrameIsJudgedByWhenItWasDrawn() async throws {
        try await withWriter { writer, secure, _ in
            #expect(try await append(writer, at: 0))
            secure.pass(to: 0.9)
            secure.turn(true, at: 1)
            secure.turn(false, at: 3)
            secure.pass(to: 10)
            let frame = try makeFrame()
            // Inside, and within 250 ms of either end, which no sample can place exactly.
            for hidden in [0.8, 1, 2, 3, 3.2] {
                #expect(!writer.queue.sync { writer.append(frame, at: Self.time(hidden)) })
            }
            #expect(try await append(writer, at: 3.3))
            writer.cancel()
        }
    }

    /// C2 and H3: every way a recording can fail leaves nothing on disk, and a late finish can't bring it back.
    @Test func aRecordingThatDoesNotPlayIsDeleted() async throws {
        try await withWriter(isPlayable: { _ in false }) { writer, _, url in
            let isRecording = try await append(writer, at: 0)
            #expect(isRecording)
            #expect(await finish(writer, at: 1) == false)
            writer.queue.sync {}
            #expect(try files(beside: url).isEmpty && !writer.isPublished)
        }
        // Given up on, e.g. after a timeout, while it was being checked.
        let (checking, started) = AsyncStream.makeStream(of: Void.self)
        try await withWriter(isPlayable: { _ in
            started.finish()
            try? await Task.sleep(for: .milliseconds(100))
            return true
        }) { writer, _, url in
            let isRecording = try await append(writer, at: 0)
            #expect(isRecording)
            async let isFinished = finish(writer, at: 1)
            for await _ in checking {}
            writer.cancel()
            #expect(try files(beside: url).isEmpty)
            #expect(await isFinished == false)
            #expect(try files(beside: url).isEmpty && !writer.isPublished)
        }
    }

    @Test func givingUpMidRecordingDeletesTheFileAtOnce() async throws {
        try await withWriter { writer, _, url in
            let isRecording = try await append(writer, at: 0)
            #expect(isRecording)
            writer.cancel()
            #expect(try files(beside: url).isEmpty)
            #expect(await finish(writer, at: 1) == false)
            #expect(try files(beside: url).isEmpty)
        }
    }

    /// H4: a crash leaves the staged file. It is kept if it plays, and so is a finished one.
    @Test func recoveryKeepsARecordingThatPlays() async throws {
        try await withStore { store in
            for isFinished in [true, false] {
                let id = try await store.createSession().id
                let target = try await store.videoURL(sessionID: id)
                try await withWriter { writer, _, url in
                    #expect(try await append(writer, at: 0))
                    #expect(await finish(writer, at: 1))
                    try FileManager.default.copyItem(at: url, to: isFinished ? target : VideoFile.stagingURL(for: target))
                }
                #expect(try await store.recoverVideo(sessionID: id).videoPath == "recording.mp4")
                #expect(try files(beside: target).filter { $0.hasPrefix("recording") } == ["recording.mp4"])
            }
        }
    }

    @Test func aRecordingWithoutFramesLeavesNoFile() async throws {
        try await withWriter { writer, _, url in
            #expect(await finish(writer, at: 1) == false)
            #expect(try files(beside: url).isEmpty)
            // Too late, and harmless.
            let frame = try makeFrame()
            #expect(!writer.queue.sync { writer.append(frame, at: Self.time(2)) })
            writer.cancel()
        }
    }

    /// C2: not even a frame drawn before the cutoff that was still on its way.
    @Test func framesAfterTheCutoffAreIgnored() async throws {
        try await withWriter { writer, _, url in
            #expect(try await append(writer, at: 0))
            writer.cutOff(at: Self.time(1))
            let late = try makeFrame()
            for seconds in [0.5, 1.5] { #expect(!writer.queue.sync { writer.append(late, at: Self.time(seconds)) }) }
            #expect(await finish(writer, at: 9))
            #expect(abs(try await AVURLAsset(url: url).load(.duration).seconds - 1) < 0.1)
        }
    }
}

@Suite struct DeadlineTests {
    @Test func givesUpWithoutStoppingTheWork() async {
        let slow = Task<Int, Never> {
            try? await Task.sleep(for: .milliseconds(150))
            return Task.isCancelled ? -1 : 7
        }
        #expect(await slow.value(within: .milliseconds(10)) == nil)
        #expect(await slow.value(within: .seconds(5)) == 7)
    }
}

// MARK: - Review

@MainActor
@Suite struct WalkthroughReviewTests {
    private func model(pins: [PinItem] = [], narrated: Bool = true) -> SessionReviewModel {
        SessionReviewModel(
            session: QASession(
                id: "s", pins: pins, transcriptSegments: narrated ? [TranscriptSegment(offsetSeconds: 1, text: "Hi")] : []
            ),
            directory: URL(fileURLWithPath: "/tmp/s"), totalBytes: 0, groupIssues: false,
            actions: SessionReviewActions(
                onUpdatePin: { _ in }, onDeletePin: { _ in }, onBeginCopy: { 0 }, onCopyBrief: { _, _ in true },
                onCopyPin: { _, _, _ in true },
                onShipToLinear: { _, pinIDs, _ in
                    #expect(pinIDs.isEmpty)
                    var session = QASession(id: "s")
                    session.walkthroughIssueIdentifier = "ACME-9"
                    session.walkthroughIssueURL = "https://linear.app/x/issue/ACME-9"
                    return session
                },
                onOpenFolder: {}, onReexportBundle: {}
            )
        )
    }

    @Test func opensOnTheWalkthroughAndMovesThroughTheHighlights() {
        let pins = [PinItem(index: 1, appName: "A"), PinItem(index: 2, appName: "A")]
        let model = model(pins: pins)
        #expect(model.selectedPinID == nil)
        model.moveSelection(by: -1)
        #expect(model.selectedPinID == nil)
        model.moveSelection(by: 1)
        model.moveSelection(by: 1)
        model.moveSelection(by: 1)
        #expect(model.selectedPinID == pins[1].id)
        // Without a walkthrough worth reading, the first highlight is what matters.
        #expect(self.model(pins: pins, narrated: false).selectedPinID == pins[0].id)
    }

    @Test func aWalkthroughWithoutHighlightsCopiesAndShipsOnce() async {
        let model = model()
        #expect(model.canCopy && model.canShip && model.copySubject == "Walkthrough")
        await model.shipToLinear().value
        #expect(model.linearIssues.map(\.identifier) == ["ACME-9"])
        #expect(!model.canShip)
        #expect(!self.model(narrated: false).canShip)
    }

    /// H6: with the only highlight unchecked, Copy and Ship are off.
    @Test func uncheckingEveryHighlightLeavesNothingToCopyOrShip() {
        let pin = PinItem(index: 1, appName: "A")
        let model = model(pins: [pin])
        #expect(model.canCopy && model.canShip && model.copySubject == "Walkthrough")
        model.binding(pin.id, \.isSelectedForExport, default: true).wrappedValue = false
        #expect(!model.canCopy && !model.canShip && model.copySubject == "0 Pins")
    }
}
