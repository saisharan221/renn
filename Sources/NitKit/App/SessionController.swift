import AppKit
import Carbon.HIToolbox
import Combine

/// What the controller needs from the Mac itself, so tests can run it without permissions or the user's clipboard.
struct SessionEnvironment {
    var pasteboard = NSPasteboard.general
    var claimHotKey = HotKeyManager.claimFromMacOS
    /// Nil asks macOS, prompting if needed.
    var hasScreenRecording: Bool?
    var captureDisplay: @Sendable (CGDirectDisplayID?) async throws -> FreezeFrame = {
        try await ScreenCapturer().captureActiveDisplay(preferring: $0)
    }
    /// Nil draws on the real screen. Returns what was drawn, or nil when cancelled.
    var annotate: (@MainActor (CGImage) async -> PinDraft?)?
    /// Nil turns on the real microphone.
    var startNarration: (@MainActor () async throws -> Void)?
    /// Records the screen to a file, timed from the given moment.
    var startVideo: @Sendable (URL, Date) async throws -> any SessionVideoRecording = {
        try await VideoRecorder.start(writingTo: $0, sessionStart: $1)
    }
    var renderBrief: @Sendable (QASession, URL) async -> String = {
        MarkdownExporter.renderSession($0, sessionDirectory: $1)
    }
    var polisher: any TicketPolishing = OnDeviceTicketStructurer()
    var linear: any LinearShipping = LinearClient()
    var github = GitHubClient()
    /// The login of GitHub's command line tool, for whoever saved no token.
    var githubCLIToken: @Sendable () -> String? = GitHubCLI.token
    var whisper = WhisperModelManager.Backend.live
    var legacyKeychain = LegacyKeychain.login
    /// For speech and for writing. Nil reads the user's saved keys.
    var cloudKey: (@Sendable (CloudAPI) -> KeychainRead)?
    var cloudSession = CloudSpeechClient.ephemeralSession
    var agentConnector = AgentConnector.forCurrentUser()
    var updates = UpdateEnvironment()
}

/// Runs a QA session end to end. Everything the user can do from a hotkey, the HUD, the menubar or a window goes
/// through here; `SessionStore` stays the only source of truth for what was captured.
@MainActor
public final class SessionController: ObservableObject {
    private static let narrationLeadIn: TimeInterval = 15
    private static let reproStepLimit = 15
    private static let recentSessionLimit = 10

    /// Nil when idle.
    @Published public private(set) var liveSession: LiveSessionStatus?
    /// Finished sessions, newest first.
    @Published public private(set) var recentSessions: [SessionSummary] = []
    /// Finished sessions whose narration is still being read. What they export would be incomplete.
    @Published public private(set) var transcribingSessionIDs: Set<String> = []
    @Published public private(set) var errorMessage: String?
    /// The user's shortcuts, for showing next to what they do.
    @Published public private(set) var shortcuts: HotKeyBindings
    /// Whether the next session records the screen. The menubar and Settings both show and change it.
    @Published public private(set) var recordsVideo: Bool

    public let permissions = PermissionsManager()

    private let store: SessionStore
    let settingsStore: SettingsStore
    private let issueWork = IssueWork()
    private let environment: SessionEnvironment
    private let capturer = ScreenCapturer()
    private let tracker = EventTracker()
    private let webBridge = TelemetryBridge()
    private let hotKeys: HotKeyManager
    let whisperModel: WhisperModelManager
    let voice = SessionAudioRecorder()
    private let overlay: PinOverlayController<SessionAudioRecorder>
    let review = SessionReviewWindowController()
    let copyToast = CopyToastController()
    let agents: AgentConnections
    private(set) lazy var updater = AppUpdater(
        settingsStore: settingsStore, environment: environment.updates,
        host: UpdateHost(
            obstacle: { [weak self] in self?.updateObstacle },
            prepare: { [weak self] in try await self?.prepareToUpdate() },
            resume: { [weak self] in self?.stayOpen() },
            didReplace: { [weak self] in self?.isReplaced = true }
        )
    )
    private let settingsWindow = SettingsWindowController()
    private let onboardingWindow = OnboardingWindowController()
    private lazy var hud = FloatingHUDController(
        onPinIssue: { [weak self] in self?.pinIssue(fromHUD: true) },
        onEndSession: { [weak self] in self?.endSession() },
        onToggleVoice: { [weak self] in self?.toggleVoice() }
    )

    private var liveSessionID: String?
    /// Who reads what is said in the live session. Changing the setting never sends a recording made before elsewhere.
    private var sessionProvider = TranscriptionProvider.local
    private struct WritingConsent {
        let provider: WritingProvider
        let sendsScreenshots: Bool
    }
    /// Who writes up each session recorded since Renn opened, or nobody else than this Mac, and whether they see its
    /// screenshots. Fixed when it starts, for the same reason.
    private var writingConsents: [String: WritingConsent] = [:]
    /// Nothing new is written about these.
    private var deletingSessionIDs: Set<String> = []
    private let keychain = KeychainAccounts()
    private let keys: KeychainHelper
    /// An old key in the Keychain can block on a prompt; call off the main actor.
    private var cloudKey: @Sendable (CloudAPI) -> KeychainRead {
        environment.cloudKey ?? { [keys] in keys.readKey(account: $0.keyAccount) }
    }
    /// When the live session was ended. From then on nothing more is captured; what was is still being saved.
    private(set) var captureEnd: Date?
    /// The session finalized last, for opening its review.
    private var finalizedSessionID: String?
    /// An ended session on its way to the clipboard by itself, or just there.
    private struct AutoCopy: Equatable {
        let sessionID: String
        let copyGeneration: Int
        /// The clipboard's when the user pressed Done. Another one means they have copied something since.
        let changeCount: Int
    }
    /// Whatever takes its place clears it.
    private var autoCopy: AutoCopy?
    /// Sessions that couldn't be saved in full, and why.
    private var saveFailures: [String: String] = [:]
    /// The user turned the microphone off, which holds for the whole session until they turn it on again.
    private(set) var userMutedInSession = false
    /// True while a session is starting or ending, so a second key press can't start or end it twice.
    private var isTransitioning = false
    /// Bumped when a session starts or starts ending. A pin flow from an older generation never presents or discards.
    private var sessionGeneration = 0
    /// Nothing new may start: it would be cut short.
    private var isClosing: Bool { isQuitting || isUpdating }
    private var isQuitting = false
    private var isUpdating = false
    /// An update has taken this copy's place on disk, after everything was saved. Nothing may keep it open any more.
    private var isReplaced = false
    /// Ending and quitting share one finalization, so Quit waits for an End already under way.
    private let finalization = FinalizationGate()
    /// Freezing the screen and drawing on it; over as soon as the user is done, when the app is theirs again.
    private(set) var captureTask: Task<Void, Never>?
    /// Finished pins still being written, one after the other so they keep their order. Ending and quitting wait.
    private(set) var pinSaves: Task<Void, Never>?
    /// Up to here, what was said already belongs to a pin.
    private var lastSnippetEnd = Date.distantPast
    /// Turning the microphone on for the session, which can sit behind a permission prompt.
    private var narrationStart: Task<Void, Never>?
    /// The stretch of time each pin of the live session takes its words from.
    private var narrationWindows: [PinItem.ID: NarrationWindow] = [:]
    /// One per session in `transcribingSessionIDs`. They run one after the other.
    private var transcriptions: [String: Task<Void, Never>] = [:]
    private var lastTranscription: Task<Void, Never>?
    /// Highlights the user has written in while their session is being transcribed.
    private var editedWhileTranscribing: [String: Set<PinItem.ID>] = [:]
    private var transcriptionNotices: [String: String] = [:]
    /// Done once the recorder is running, or has given up or been torn down.
    private var videoStart: Task<Void, Never>?
    private(set) var recording: (any SessionVideoRecording)?
    private var keyframeTask: Task<Void, Never>?
    private var lastKeyframeAt = Date.distantPast
    private var isShipping = false
    /// Bumped by every copy request. Only the newest may write the clipboard, however long older ones take to render.
    private var copyGeneration = 0
    /// How long quitting waits for a session that is still being transcribed.
    var quitPatience: Duration = .seconds(20)
    /// Hotkeys that apply right now: only the start shortcut while idle, so the rest stay free for other apps.
    private(set) var activeHotKeys: Set<HotKeyAction> = [.toggleSession]
    /// Hotkeys are off meanwhile, so pressing a current shortcut records it instead of running it.
    private var isRecordingShortcut = false
    private var subscriptions: Set<AnyCancellable> = []

    public convenience init(store: SessionStore = SessionStore(), settingsStore: SettingsStore = SettingsStore()) {
        self.init(store: store, settingsStore: settingsStore, environment: SessionEnvironment())
    }

    init(store: SessionStore, settingsStore: SettingsStore, environment: SessionEnvironment) {
        self.environment = environment
        self.store = store
        self.settingsStore = settingsStore
        hotKeys = HotKeyManager(claim: environment.claimHotKey)
        keys = KeychainHelper(credentials: CredentialsStore(baseURL: store.baseURL), legacy: environment.legacyKeychain)
        agents = AgentConnections(connector: environment.agentConnector, settingsStore: settingsStore)
        let settings = settingsStore.load()
        shortcuts = settings.hotKeys
        recordsVideo = settings.recordSessionVideo
        whisperModel = WhisperModelManager(
            variant: settings.whisperModel,
            baseURL: store.baseURL,
            removedByUser: settings.whisperModelRemoved,
            backend: environment.whisper
        )
        whisperModel.isChosen = settings.transcriptionProvider == .local
        overlay = PinOverlayController(voice: voice)
        whisperModel.isNeeded = { [weak self] in
            guard let self else { return false }
            return liveSession != nil || !transcribingSessionIDs.isEmpty
        }
    }

    // MARK: App lifecycle

    /// Call once the app has launched. Shows no windows, except the welcome guide the first time.
    public func activate() {
        hotKeys.onAction = { [weak self] action in
            switch action {
            case .toggleSession: self?.toggleSession()
            case .pinIssue: self?.pinIssue()
            case .endSession: self?.endSession()
            case .toggleVoice: self?.toggleVoice()
            }
        }
        registerHotKeys([.toggleSession])
        whisperModel.onRemovedByUserChange = { [settingsStore] removed in
            var settings = settingsStore.load()
            settings.whisperModelRemoved = removed
            try? settingsStore.save(settings)
        }
        tracker.onSignificantAction = { [weak self] event in
            // `EventTracker` is main-actor bound and calls this synchronously.
            MainActor.assumeIsolated { self?.captureKeyframe(after: event) }
        }
        hud.levelMeter = voice.levelMeter
        hud.shortcuts = shortcuts
        preloadWhisper()
        agents.connectDetected()
        updater.start()
        voice.$isRecording.sink { [weak self] isRecording in
            guard let self else { return }
            if isRecording { fetchWhisperIfNeeded() }
            hud.isVoiceActive = isRecording && voice.isContinuous
        }.store(in: &subscriptions)
        voice.$errorMessage.compactMap(\.self).sink { [weak self] message in
            // The overlay shows its own microphone errors.
            guard let self, !overlay.isPresented else { return }
            hud.showMessage(message)
        }.store(in: &subscriptions)
        review.onClose = { [weak self] in
            Task { await self?.refreshRecentSessions() }
        }

        let keyframeLimit = settingsStore.load().maxUnpinnedKeyframes
        Task {
            await store.setMaxUnpinnedKeyframes(keyframeLimit)
            await recoverInterruptedSessions()
            Task.detached(priority: .utility) { [store] in try? store.syncMemory() }
            await refreshRecentSessions()
            guard liveSession == nil, !isClosing, Self.shouldShowOnboardingOnLaunch(
                settings: settingsStore.load(),
                hasExistingSessions: !recentSessions.isEmpty
            ) else { return }
            // Granting Screen Recording makes macOS reopen the app in the middle of the guide.
            openOnboarding(at: permissions.screenRecording == .granted ? .permissions : .howItWorks)
        }
    }

    /// At low priority, so ending the first session has no cold start. A cloud service needs no model in memory.
    func preloadWhisper() {
        if settingsStore.load().transcriptionProvider == .local { whisperModel.prepare() }
    }

    /// The first session ever fetches the model while it is still being recorded.
    private func fetchWhisperIfNeeded() {
        guard sessionProvider == .local, !whisperModel.isDownloaded else { return }
        whisperModel.downloadIfWanted()
    }

    /// Finishes whatever is in progress. A pin still being drawn is dropped; finished ones are kept. Returns false when
    /// the user would rather stay than lose edits that couldn't be saved.
    @discardableResult
    public func prepareToQuit() async -> Bool {
        if isReplaced {
            // Typed in the blink since. Without asking anything, or waiting for a disk that doesn't answer.
            await Task { _ = await review.model?.finishEditing() }.value(within: .seconds(5))
            return true
        }
        isQuitting = true
        guard await finishWork(stopping: updater) else {
            isQuitting = false
            updater.start()
            return false
        }
        return true
    }

    /// Why Renn can't be replaced right now, for display.
    private var updateObstacle: String? {
        if isQuitting { return "Renn is closing. Update once it’s open again." }
        if liveSession != nil || isTransitioning { return "Finish your recording before updating." }
        if !transcribingSessionIDs.isEmpty { return "Your last recording is still being transcribed. Update once it’s done." }
        return isShipping ? "Your issues are still being sent. Update once they’re filed." : nil
    }

    /// The same as for quitting, except that nothing under way is cut short for it.
    private func prepareToUpdate() async throws {
        if let updateObstacle { throw UpdateError(updateObstacle) }
        isUpdating = true
        guard await finishWork() else { throw UpdateError("Save your edits in Review before updating.") }
    }

    /// The update was called off.
    private func stayOpen() {
        isUpdating = false
        applyHotKeys()
    }

    /// Returns false when the user would rather stay. Only call it while `isClosing`, so nothing is added meanwhile.
    /// - Parameter updater: To stop as well. Nil when it is the one asking.
    private func finishWork(stopping updater: AppUpdater? = nil) async -> Bool {
        review.model?.cancelPolishing()
        cutOffCapture()
        invalidatePinFlows()
        overlay.cancel()
        stopCopying()
        await finishSession()
        guard await review.finishEditing() else { return false }
        await finishTranscriptions()
        repeat {
            // A Disconnect cut short would leave the app connected.
            await agents.finishChanges()
            await updater?.stop()
            // Last, for what was typed or deleted during all of that. Nothing is asked about what was given up before.
            guard await review.finishEditing() else { return false }
        } while agents.isBusy
        hotKeys.unregisterAll()
        return true
    }

    /// Nothing that happens from this moment on is seen, heard or recorded. What was taken in before is still saved.
    /// Only the first call counts.
    func cutOffCapture() {
        guard liveSession != nil, captureEnd == nil else { return }
        captureEnd = Date()
        recording?.beginCutoff()
        videoStart?.cancel()
        tracker.stop()
        keyframeTask?.cancel()
        narrationStart?.cancel()
        narrationStart = nil
        voice.stop()
        webBridge.stop()
        // Without reporting a refused one again: it was when the session started, and would hide what went wrong since.
        activeHotKeys = [.toggleSession]
        applyHotKeys()
        hud.hide()
    }

    /// Stops any pin that is still being captured from ever covering the screen or discarding its session.
    private func invalidatePinFlows() {
        sessionGeneration += 1
        captureTask?.cancel()
    }

    /// Finalizes sessions a crash or force-quit left open, so what they captured can still be reviewed and shipped.
    func recoverInterruptedSessions() async {
        // The user's voice never outlives a crash, even if what they said is lost with it.
        let (silenced, failure) = await store.discardLeftoverAudio()
        if let failure { report(failure) }
        for id in silenced { await giveUpTranscript(of: id) }
        for summary in await store.listSessions(limit: Self.recentSessionLimit) where !store.isInUse(summary.id) {
            let isAbandoned = summary.transcriptionStatus == .pending
            if isAbandoned { await giveUpTranscript(of: summary.id) }
            guard summary.endedAt == nil else {
                try? await store.discardStagedVideo(sessionID: summary.id)
                if isAbandoned || silenced.contains(summary.id) {
                    _ = try? await store.finalizeSession(id: summary.id, markdown: Self.markdown)
                }
                continue
            }
            guard let session = try? await store.recoverVideo(sessionID: summary.id),
                  !session.pins.isEmpty || session.hasNarrationOrVideo
            else { continue }
            let recordedUntil = try? await store.videoURL(sessionID: summary.id)
                .resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            let lastSigns = [
                session.pins.last?.createdAt,
                session.transcriptSegments.last.map { session.startedAt.addingTimeInterval($0.offsetSeconds) },
                recordedUntil,
            ]
            _ = try? await store.finalizeSession(
                id: summary.id,
                endedAt: lastSigns.compactMap(\.self).max() ?? session.startedAt,
                markdown: Self.markdown
            )
        }
    }

    // MARK: Session

    public func toggleSession() {
        if liveSession == nil { startSession() } else { endSession() }
    }

    public func startSession() {
        Task { await beginSession() }
    }

    /// Returns whether a session is live afterwards.
    @discardableResult
    private func beginSession(asQuickPin isQuickPin: Bool = false) async -> Bool {
        guard liveSession == nil else { return true }
        guard !isTransitioning, !isClosing, ensureScreenRecording() else { return false }
        isTransitioning = true
        defer { isTransitioning = false }
        // Before waiting for the disk, or an earlier session could still reach the clipboard meanwhile.
        stopCopying()
        do {
            let settings = settingsStore.load()
            let session = try await store.createSession(isRecording: true)
            guard !isClosing else {
                try await store.deleteSession(id: session.id)
                return false
            }
            var status = LiveSessionStatus(startedAt: session.startedAt)
            status.isQuickPin = isQuickPin
            status.copiesOnEnd = isQuickPin || settings.autoCopyWalkthroughOnEnd
            liveSessionID = session.id
            sessionProvider = settings.transcriptionProvider
            writingConsents[session.id] = WritingConsent(
                provider: settings.structureTicketsOnDevice ? settings.writingProvider : .appleOnDevice,
                sendsScreenshots: settings.sendScreenshotsToCloudLLM
            )
            liveSession = status
            sessionGeneration += 1
            userMutedInSession = false
            lastKeyframeAt = .distantPast
            tracker.start()
            if !isQuickPin { hud.show(status) }
            errorMessage = nil
            applyWebBridge(settings)
            registerHotKeys(Set(HotKeyAction.allCases))
            voice.beginSession { [store] in store.audioClipURL($0, sessionID: session.id) }
            if settings.autoNarrateOnStart { startNarration() }
            if settings.recordSessionVideo { startVideo(sessionID: session.id, startedAt: session.startedAt) }
            // The first capture is several times slower than the rest, so get it over with before the first pin.
            if !isQuickPin { captureKeyframe(appName: NSWorkspace.shared.frontmostApplication?.localizedName) }
            return true
        } catch {
            report(error)
            return false
        }
    }

    /// Capture stops before this returns. A pin still being drawn is saved as it is.
    public func endSession() {
        guard let id = liveSessionID, let status = liveSession, captureEnd == nil else { return }
        let copy = status.copiesOnEnd
            ? AutoCopy(sessionID: id, copyGeneration: beginCopy(), changeCount: environment.pasteboard.changeCount) : nil
        autoCopy = copy
        cutOffCapture()
        let drawing = overlay.isPresented ? captureTask : nil
        if drawing == nil { invalidatePinFlows() }
        overlay.submit()
        Task {
            await drawing?.value
            await finishSession()
            guard !isClosing else { return }
            if let copy { return await finish(copy, as: status) }
            // Outside the finalization, which Quit waits for: this may ask about unsaved edits of another session.
            if finalizedSessionID == id { await reviewEnded(id) }
        }
    }

    private func reviewEnded(_ id: String) async {
        do { try await showReview(of: id) } catch { return report(error) }
        polishReview(of: id)
    }

    /// Copies a session that just ended, once every word said in it is there. Anything less is never copied: the toast
    /// says why, and offers Review. An empty walkthrough isn't worth what is on the clipboard now.
    private func finish(_ copy: AutoCopy, as status: LiveSessionStatus) async {
        let id = copy.sessionID
        let subject = status.isQuickPin ? "Pin" : "Walkthrough"
        let showToast = { [weak self] (state: CopyToastState) in
            self?.copyToast.show(state) { Task { await self?.reviewEnded(id) } }
        }
        guard autoCopy == copy else { return }
        if let transcription = transcriptions[id] {
            showToast(.transcribing("Transcribing \(subject.lowercased())…"))
            await transcription.value
        }
        guard autoCopy == copy else { return }
        do {
            if let failure = saveFailures[id] { throw NitError.nothingToExport(failure) }
            let session = try await store.loadSession(id: id)
            guard session.endedAt != nil else { throw NitError.nothingToExport("The session couldn’t be finished.") }
            if let explanation = session.transcriptionStatus.explanation {
                throw NitError.nothingToExport(transcriptionNotices[id] ?? explanation)
            }
            if session.pins.isEmpty, status.isQuickPin || status.pinCount > 0 {
                throw NitError.nothingToExport(errorMessage ?? "No pin was saved.")
            }
            guard session.hasExportableContent else { return stopCopying(id) }
            let isCopied = try await writeBrief(of: id, copyGeneration: copy.copyGeneration, ifUnchangedSince: copy.changeCount)
            guard autoCopy == copy else { return }
            if isCopied { showToast(.copied) } else { stopCopying(id) }
        } catch {
            guard autoCopy == copy else { return }
            report(error)
            showToast(.failed("\(subject) not copied", reason: error.localizedDescription))
        }
    }

    /// Nothing of it reaches the clipboard from here on. A copy the user asked for since goes on.
    /// - Parameter id: Only if it is this session. Nil stops whichever it is.
    private func stopCopying(_ id: String? = nil) {
        guard let copy = autoCopy, id == nil || id == copy.sessionID else { return }
        if copy.copyGeneration == copyGeneration { copyGeneration += 1 }
        autoCopy = nil
        copyToast.hide()
    }

    /// Joins a finalization already under way instead of returning before it is saved.
    func finishSession() async {
        await finalization.run { [weak self] in await self?.finalize() }
    }

    private func finalize() async {
        guard let id = liveSessionID, let endedAt = captureEnd, !isTransitioning else { return }
        isTransitioning = true
        defer { isTransitioning = false }
        // A pin still being captured is dropped; a finished one is waited for.
        invalidatePinFlows()
        async let hasVideo = finishVideo()
        let (clips, isMissingAudio) = await voice.endSession()
        await pinSaves?.value
        let isRecorded = await hasVideo
        let windows = narrationWindows
        stopCapturing()
        let events = tracker.sessionEvents().filter { $0.timestamp <= endedAt }
        let audioNotice = isMissingAudio ? "Some of what you said couldn’t be saved. Check that your disk has space." : nil
        transcriptionNotices[id] = audioNotice
        do {
            if isRecorded {
                try await store.attachVideo(sessionID: id)
            } else {
                try await store.discardStagedVideo(sessionID: id)
            }
            try await store.updateSession(id) {
                $0.recentEvents = events
                $0.transcriptionStatus = !clips.isEmpty ? .pending : isMissingAudio ? .failed : .none
            }
            let session = try await store.finalizeSession(id: id, endedAt: endedAt, markdown: Self.markdown)
            finalizedSessionID = id
            if clips.isEmpty {
                discardAudio(of: id)
                await store.release(id)
            } else {
                startTranscribing(clips, audioNotice: audioNotice, of: session, windows: windows, provider: sessionProvider)
            }
            await refreshRecentSessions()
        } catch {
            saveFailures[id] = error.localizedDescription
            report(error)
            discardAudio(of: id)
            if !clips.isEmpty || isMissingAudio { await giveUpTranscript(of: id) }
            await store.release(id)
        }
    }

    /// Back to idle.
    private func stopCapturing() {
        cutOffCapture()
        sessionGeneration += 1
        narrationWindows = [:]
        liveSession = nil
        liveSessionID = nil
        captureEnd = nil
        whisperModel.unloadWhenIdle()
    }

    // MARK: Narration

    /// Never holds up the session: without a microphone it simply goes on muted.
    private func startNarration() {
        narrationStart = Task {
            guard !Task.isCancelled else { return }
            // Failures arrive through `voice.errorMessage`.
            if let start = environment.startNarration { try? await start() } else { _ = try? await voice.start(continuous: true) }
            if !Task.isCancelled { narrationStart = nil }
        }
    }

    private var isListening: Bool { voice.isRecording || narrationStart != nil }

    /// Whether a pin turns the microphone on while it is drawn. Narration needs no help, and a user who muted it, or
    /// whose microphone didn't start, isn't overruled.
    var listensWhilePinning: Bool {
        let settings = settingsStore.load()
        return settings.autoListenOnPin && !settings.autoNarrateOnStart && !userMutedInSession && !isListening
    }

    func toggleVoice() {
        guard liveSession != nil, captureEnd == nil else { return }
        userMutedInSession = isListening
        guard userMutedInSession else { return startNarration() }
        narrationStart?.cancel()
        narrationStart = nil
        voice.stop()
    }

    // MARK: Transcription

    /// - Parameter audioNotice: Set if `clips` isn't everything that was said.
    private func startTranscribing(
        _ clips: [AudioClip], audioNotice: String?, of session: QASession, windows: [PinItem.ID: NarrationWindow],
        provider: TranscriptionProvider
    ) {
        let id = session.id
        transcribingSessionIDs.insert(id)
        let task = Task { [previous = lastTranscription] in
            await previous?.value
            await transcribe(clips, audioNotice: audioNotice, of: session, windows: windows, provider: provider)
            await store.release(id)
            transcriptions[id] = nil
            editedWhileTranscribing[id] = nil
            transcribingSessionIDs.remove(id)
            if let model = review.model, model.session.id == id {
                model.showTranscription(isRunning: false, notice: transcriptionNotices[id])
            }
            whisperModel.unloadWhenIdle()
            polishReview(of: id)
        }
        transcriptions[id] = task
        lastTranscription = task
    }

    /// The recordings are gone before the bundle is written, however this ends.
    private func transcribe(
        _ clips: [AudioClip], audioNotice: String?, of session: QASession, windows: [PinItem.ID: NarrationWindow],
        provider: TranscriptionProvider
    ) async {
        do {
            if var outcome = try? await hear(clips, sessionID: session.id, provider: provider) {
                if let audioNotice { outcome.addLostAudio(audioNotice) }
                transcriptionNotices[session.id] = outcome.notice
                let transcript = SessionTranscript(
                    outcome.passages, startedAt: session.startedAt, windows: windows, status: outcome.status
                )
                try await save(transcript, sessionID: session.id)
            } else {
                transcriptionNotices[session.id] = "Transcribing was stopped, so what you said is missing."
                await giveUpTranscript(of: session.id)
            }
            try await store.finalizeSession(id: session.id, markdown: Self.markdown)
            await refreshRecentSessions()
        } catch {
            let failure = "What you said couldn’t be saved. \(error.localizedDescription)"
            transcriptionNotices[session.id] = failure
            saveFailures[session.id] = failure
            await giveUpTranscript(of: session.id)
        }
    }

    private func hear(
        _ clips: [AudioClip], sessionID: String, provider: TranscriptionProvider
    ) async throws -> SessionTranscriber.Outcome {
        defer { discardAudio(of: sessionID) }
        return try await SessionTranscriber(
            provider: provider,
            models: whisperModel,
            speechKey: cloudKey,
            urlSession: environment.cloudSession,
            waitForQuiet: { [weak self] in try await self?.waitUntilNotRecording() }
        ).transcribe(clips)
    }

    /// Reading speech keeps the Mac busy, which would show in a recording made meanwhile.
    private func waitUntilNotRecording() async throws {
        while liveSession != nil {
            let (recording, end) = AsyncStream.makeStream(of: Void.self)
            let subscription = $liveSession.sink { if $0 == nil { end.finish() } }
            for await _ in recording {}
            subscription.cancel()
            try Task.checkCancellation()
        }
    }

    /// Reports a recording of the user's voice that is still there afterwards.
    private func discardAudio(of id: String) {
        do { try store.discardTemporaryAudio(sessionID: id) } catch { report(error) }
    }

    /// Nobody is going to read what was said in this session any more.
    private func giveUpTranscript(of id: String) async {
        _ = try? await store.updateSession(id) {
            switch $0.transcriptionStatus {
            case .completed, .partial: break
            case .none, .pending, .failed: $0.transcriptionStatus = $0.transcriptSegments.isEmpty ? .failed : .partial
            }
        }
    }

    /// Goes through the open review, if there is one, so an edit saved there earlier can't land on top of this.
    private func save(_ transcript: SessionTranscript, sessionID: String) async throws {
        let edited = { @MainActor @Sendable [self] in editedWhileTranscribing[sessionID] ?? [] }
        let write = { @MainActor @Sendable [store] in
            let edited = edited()
            _ = try await store.updateSession(sessionID) { $0.take(transcript, except: edited) }
        }
        let model = review.model.flatMap { $0.session.id == sessionID ? $0 : nil }
        if let model { try await model.take(transcript, except: edited, saving: write) } else { try await write() }
        // Opened while this was being written.
        if let current = review.model, current !== model, current.session.id == sessionID { current.show(transcript, except: edited()) }
    }

    /// Before quitting. What isn't read in time is given up rather than left on disk.
    private func finishTranscriptions() async {
        guard let lastTranscription, !transcriptions.isEmpty else { return }
        await lastTranscription.value(within: quitPatience)
        for id in transcriptions.keys { cancelTranscription(of: id) }
        await lastTranscription.value(within: .seconds(2))
        // A last compressed copy may have been written since.
        for id in transcribingSessionIDs {
            discardAudio(of: id)
            await giveUpTranscript(of: id)
            _ = try? await store.finalizeSession(id: id, markdown: Self.markdown)
        }
    }

    private func cancelTranscription(of id: String) {
        guard let task = transcriptions[id] else { return }
        task.cancel()
        discardAudio(of: id)
    }

    // MARK: Video

    /// Best effort: a session without a recording still has its screenshots.
    private func startVideo(sessionID: String, startedAt: Date) {
        videoStart = Task { [store, start = environment.startVideo] in
            do {
                let started = try await start(store.videoURL(sessionID: sessionID), startedAt)
                // Cancelled when the session ended first.
                if Task.isCancelled { started.discard() } else { recording = started }
            } catch {
                if !Task.isCancelled { hud.showMessage("The screen isn't being recorded this time. Pins still work.") }
            }
        }
    }

    /// Call after the cutoff. Returns whether there is a recording to keep. Takes a few seconds at most.
    private func finishVideo() async -> Bool {
        // One that was still starting tears itself down, however long that takes.
        await videoStart?.value(within: .seconds(1))
        videoStart = nil
        defer { recording = nil }
        return await recording?.stop() ?? false
    }

    // MARK: Web bridge

    /// Listens only while a session is live, so there is no open port the rest of the time.
    private func applyWebBridge(_ settings: NitSettings) {
        guard liveSession != nil, captureEnd == nil, settings.webBridgeEnabled else { return webBridge.stop() }
        webBridge.start(port: settings.webBridgePort) { [weak self] result in
            guard case .failure(let error) = result else { return }
            Task { @MainActor in self?.report(error) }
        }
    }

    // MARK: Keyframes

    private func captureKeyframe(after event: ActionEvent) {
        guard event.kind != .pin else { return }
        captureKeyframe(appName: event.appName, url: event.url)
    }

    /// Best effort: a failed background capture only costs a pin its "before" image. Never while Secure Input is on,
    /// since a password or one-time code may be on screen.
    private func captureKeyframe(appName: String?, url: String? = nil) {
        // Nothing is learned from the frozen screen, and overlapping captures would only queue up.
        guard let id = liveSessionID, captureEnd == nil, keyframeTask == nil, !overlay.isPresented, !IsSecureEventInputEnabled()
        else { return }
        let settings = settingsStore.load()
        guard Date().timeIntervalSince(lastKeyframeAt) >= settings.keyframeMinIntervalSeconds else { return }
        lastKeyframeAt = Date()
        keyframeTask = Task { [capturer, store] in
            defer { keyframeTask = nil }
            // Captured and encoded off the main actor; only the JPEG comes back.
            guard let data = try? await capturer.captureKeyframeData(
                maxWidth: settings.maxKeyframeWidth,
                quality: settings.jpegQuality
            ), !Task.isCancelled, !IsSecureEventInputEnabled() else { return }
            let frame = CapturedFrame(jpegData: data, appName: appName ?? "Unknown", url: url)
            _ = try? await store.saveKeyframe(frame, sessionID: id)
        }
    }

    // MARK: Pinning

    /// Freezes the screen to draw on; pressed again, it is Done. When idle this is a Quick Pin: it starts a session
    /// first, which Done ends and copies, and a cancelled or failed one discards.
    public func pinIssue() {
        pinIssue(fromHUD: false)
    }

    /// - Parameter fromHUD: The pointer is on the pill, so freeze the display of the app under test instead.
    private func pinIssue(fromHUD: Bool) {
        if overlay.isPresented { return overlay.submit() }
        guard captureTask == nil, captureEnd == nil, !isTransitioning, !isClosing else { return }
        let preferredDisplay = fromHUD
            ? NSWorkspace.shared.frontmostApplication.flatMap { ScreenCapturer.display(ofFrontWindowOf: $0.processIdentifier) }
            : nil
        captureTask = Task {
            defer { captureTask = nil }
            let isQuickPin = liveSession == nil
            guard await beginSession(asQuickPin: isQuickPin), let id = liveSessionID else { return }
            // The first ever narration asks for the microphone, which the frozen screen would cover.
            if MicrophoneAccess.promptPending() { await narrationStart?.value }
            let generation = sessionGeneration
            var isDone = false
            do {
                isDone = try await capturePin(sessionID: id, generation: generation, display: preferredDisplay)
            } catch {
                report(error)
            }
            guard isQuickPin, generation == sessionGeneration else { return }
            // Cancelled or failed, the session started just for this pin has nothing in it.
            if isDone { endSession() } else { await discardSession(id) }
        }
    }

    /// Returns once the user has their app back: true if there is a pin, which is then saved in the background; false
    /// when they cancelled, or the session ended or quit first.
    private func capturePin(sessionID: String, generation: Int, display: CGDirectDisplayID?) async throws -> Bool {
        let pinTime = Date()
        // Reading the browser URL can take longer than the freeze, so the overlay doesn't wait for it.
        let context = Task { await tracker.currentContext() }

        // The only reference to the full-resolution frame outside the overlay. Cleared on every way out.
        var capturedImage: CGImage?
        let screen: NSScreen
        do {
            let freeze = try await environment.captureDisplay(display)
            guard let display = freeze.screen else {
                throw NitError.captureFailed("The display was disconnected.")
            }
            capturedImage = freeze.image
            screen = display
        }
        // Taken now, so what led up to the pin doesn't expire while drawing.
        let telemetry = await webBridge.snapshot(before: pinTime)
        // Checked right before covering the screen: never for a session that ended, or while quitting.
        guard !Task.isCancelled, !isClosing, generation == sessionGeneration, liveSessionID == sessionID,
              let startedAt = liveSession?.startedAt
        else { return false }

        guard let draft = await present(capturedImage, on: screen) else {
            capturedImage = nil
            return false
        }
        // Apart from the rest of that sentence, anything said from now on belongs to the next pin.
        let doneAt = Date()
        let window = NarrationWindow(
            start: max(pinTime.addingTimeInterval(-Self.narrationLeadIn), lastSnippetEnd), pinnedAt: pinTime, end: doneAt
        )
        lastSnippetEnd = doneAt
        let rendering = Task.detached(priority: .userInitiated) { [capturedImage, capturer, draft] in
            try capturedImage.map {
                try capturer.renderPinAssets(
                    from: $0,
                    selectionRects: draft.selectionRects,
                    sketchStrokes: draft.sketchStrokes,
                    arrows: draft.arrows,
                    noteAnchor: draft.noteAnchor
                )
            }
        }
        capturedImage = nil
        changePinCount(by: 1)
        hud.showMessage("Snapped #\(liveSession?.pinCount ?? 1)", for: .seconds(1.6))

        pinSaves = Task { [previous = pinSaves] in
            await previous?.value
            let (appName, windowTitle, url) = await context.value
            let pin = Self.makePin(
                from: draft,
                createdAt: pinTime,
                sessionOffsetSeconds: max(0, pinTime.timeIntervalSince(startedAt)),
                appName: appName,
                windowTitle: windowTitle,
                url: url,
                reproSteps: await tracker.settledEvents(before: pinTime, limit: Self.reproStepLimit),
                telemetry: telemetry.telemetry(forPage: url, at: pinTime)
            )
            // A failed render mustn't lose what the user said.
            let assets = await rendering.result
            do {
                try await store.addPin(
                    pin,
                    annotatedPNG: try? assets.get()?.annotatedJPEG,
                    croppedPNG: try? assets.get()?.croppedJPEG,
                    sessionID: sessionID
                )
            } catch {
                changePinCount(by: -1)
                return report(error)
            }
            narrationWindows[pin.id] = window
            tracker.record(.pin, appName: appName, windowTitle: windowTitle, url: url, at: pinTime)
            errorMessage = nil
            if case .failure(let error) = assets { report(error) }
        }
        return true
    }

    private func changePinCount(by change: Int) {
        guard let count = liveSession?.pinCount else { return }
        liveSession?.pinCount = count + change
        hud.updatePinCount(count + change)
    }

    /// Nil when cancelled. Narration keeps running underneath; without it, the overlay can listen on its own.
    private func present(_ image: CGImage?, on screen: NSScreen) async -> PinDraft? {
        guard let image else { return nil }
        if let annotate = environment.annotate { return await annotate(image) }
        return await withCheckedContinuation { continuation in
            overlay.present(
                image: image,
                on: screen,
                listensImmediately: listensWhilePinning,
                resumesNarration: settingsStore.load().autoNarrateOnStart,
                copiesWhenDone: liveSession?.isQuickPin == true,
                onMute: { [weak self] in self?.userMutedInSession = $0 },
                onSubmit: { continuation.resume(returning: $0) },
                onCancel: { continuation.resume(returning: nil) }
            )
        }
    }

    nonisolated static func makePin(
        from draft: PinDraft,
        createdAt: Date,
        sessionOffsetSeconds: TimeInterval? = nil,
        appName: String,
        windowTitle: String?,
        url: String?,
        reproSteps: [ActionEvent],
        telemetry: PinTelemetry = PinTelemetry()
    ) -> PinItem {
        // Before it is cut to a title, which could leave part of a secret unrecognizable.
        let note = SecretRedactor.redact(draft.note.trimmingCharacters(in: .whitespacesAndNewlines))
        var pin = PinItem(
            createdAt: createdAt,
            title: VoiceFeedbackStructurer.title(from: note),
            isAutoGeneratedTitle: !note.isEmpty,
            note: note,
            appName: appName,
            windowTitle: windowTitle,
            url: url,
            selectionRects: draft.selectionRects,
            sketchStrokes: draft.sketchStrokes,
            arrows: draft.arrows,
            sessionOffsetSeconds: sessionOffsetSeconds,
            reproSteps: reproSteps,
            consoleErrors: telemetry.consoleErrors,
            failedRequests: telemetry.failedRequests,
            componentHint: telemetry.componentHint
        )
        pin.noteAnchor = draft.noteAnchor
        pin.hasTypedNote = !note.isEmpty
        return pin
    }

    /// No session starts meanwhile, and Quit waits for it.
    private func discardSession(_ id: String) async {
        isTransitioning = true
        defer { isTransitioning = false }
        await finalization.run { [weak self] in await self?.tearDown(id) }
    }

    private func tearDown(_ id: String) async {
        // First, so nothing said for a cancelled pin is still written while the session is being deleted.
        stopCapturing()
        // Taken before anything is waited for, so only what belongs to this session is ever stopped.
        let (starting, recorded, keyframe) = (videoStart, recording, keyframeTask)
        videoStart = nil
        recording = nil
        recorded?.discard()
        _ = await voice.endSession()
        // One that was still starting tears itself down, however long that takes.
        await starting?.value(within: .seconds(1))
        await keyframe?.value
        // Even if the rest of the folder can't be deleted.
        discardAudio(of: id)
        do { try await store.deleteSession(id: id) } catch { report(error) }
        await store.release(id)
    }

    // MARK: Review

    public func openReview(_ id: String) {
        if let model = review.model, model.session.id != id { model.cancelPolishing() }
        attempt { try await self.showReview(of: id) }
    }

    /// Reuses the window if it already shows `id`, so its unsaved edits stay; otherwise swaps it once the edits of the
    /// session it shows are saved. If they can't be, the user may keep that one open instead.
    private func showReview(of id: String) async throws {
        // Review has its own Copy, and edits the user may want in it.
        stopCopying(id)
        if review.reveal(sessionID: id) { return }
        let trackers = await configuredTrackers()
        guard await review.finishEditing() else { return }
        let wasTranscribing = try await isTranscriptPending(id)
        var session = try await store.loadSession(id: id)
        if wasTranscribing, !transcribingSessionIDs.contains(id) { session = try await store.loadSession(id: id) }
        let settings = settingsStore.load()
        review.show(
            session: session,
            directory: store.directory(for: id),
            totalBytes: recentSessions.first { $0.id == id }?.totalBytes ?? session.totalBytes,
            groupIssues: settings.groupLinearIssues,
            pinShortcut: shortcuts.pinIssue.displayString,
            actions: reviewActions(for: id),
            polisher: environment.polisher,
            writer: synthesizer(settings.writingProvider, sendsScreenshots: settings.sendScreenshotsToCloudLLM),
            isTranscribing: transcribingSessionIDs.contains(id),
            notice: transcriptionNotices[id]
        )
        review.model?.trackers = trackers
    }

    /// Where Review offers to ship. Linear, unless only GitHub is set up.
    private func configuredTrackers() async -> [IssueTracker] {
        guard GitHubRepository(settingsStore.load().githubRepo) != nil else { return [.linear] }
        let linear = await Task.detached { [keys] in keys.linearAPIKeyStatus() }.value
        return linear.source == .none ? [.github] : [.linear, .github]
    }

    private func refreshTrackers() {
        guard review.model != nil else { return }
        Task { review.model?.trackers = await configuredTrackers() }
    }

    /// Tidies a session that just ended while its review is already open, once everything said in it is there.
    func polishReview(of id: String) {
        let settings = settingsStore.load()
        guard !isClosing, !transcribingSessionIDs.contains(id), !deletingSessionIDs.contains(id),
              settings.structureTicketsOnDevice, let model = review.model, model.session.id == id
        else { return }
        model.polishSpokenHighlights(with: automaticWriter(for: id, settings))
    }

    /// A cloud service gets a session on its own only if the user wanted that when recording it and still does. Nil
    /// leaves it to this Mac. The same goes for its screenshots, without which it gets only text.
    private func automaticWriter(for id: String, _ settings: NitSettings) -> CloudTicketSynthesizer? {
        guard settings.structureTicketsOnDevice, let consent = writingConsents[id], consent.provider == settings.writingProvider
        else { return nil }
        return synthesizer(consent.provider, sendsScreenshots: consent.sendsScreenshots && settings.sendScreenshotsToCloudLLM)
    }

    /// Nil for Apple's model.
    private func synthesizer(_ provider: WritingProvider, sendsScreenshots: Bool) -> CloudTicketSynthesizer? {
        CloudTicketSynthesizer(provider, sendsScreenshots: sendsScreenshots, readKey: cloudKey, session: environment.cloudSession)
    }

    func reviewActions(for id: String) -> SessionReviewActions {
        var actions = SessionReviewActions(
            onEditText: { [weak self] pinID in
                guard let self, transcribingSessionIDs.contains(id) else { return }
                editedWhileTranscribing[id, default: []].insert(pinID)
            },
            onUpdatePin: { [store] in try await store.updatePin($0, sessionID: id) },
            onDeletePin: { [store] in try await store.removePin(id: $0, sessionID: id) },
            onUpdateTranscript: { [store] segments in
                _ = try await store.updateSession(id) {
                    $0.setTranscript(segments.filter { !$0.text.allSatisfy(\.isWhitespace) })
                }
            },
            onUpdateGeneratedText: { [store] title, summary, pins in
                _ = try await store.updateSession(id) { session in
                    for pin in pins {
                        guard let index = session.pins.firstIndex(where: { $0.id == pin.id }) else { continue }
                        session.pins[index].applyEditableFields(from: pin)
                    }
                    session.summary = summary
                    session.isAutoGeneratedSummary = summary != nil
                    guard session.title == nil || session.isAutoGeneratedTitle else { return }
                    session.title = title
                    session.isAutoGeneratedTitle = title != nil
                }
            },
            onBeginCopy: { [weak self] in self?.beginCopy() ?? 0 },
            onCopyBrief: { [weak self] in
                try await self?.writeBrief(of: id, reviewed: $0, copyGeneration: $1) ?? false
            },
            onCopyPin: { [weak self] in
                try await self?.writePin($1, of: id, reviewed: $0, copyGeneration: $2) ?? false
            },
            onCopyText: { [weak self] in try self?.copyToClipboard($0, copyGeneration: $1) ?? false },
            onShipToLinear: { [weak self] reviewed, pinIDs, grouped in
                guard let self else { throw CancellationError() }
                return try await ship(pinIDs, of: id, reviewed: reviewed, grouped: grouped, to: .linear)
            },
            onUpdateInLinear: { [weak self] in
                guard let self else { throw CancellationError() }
                return try await updateIssues($1, of: id, reviewed: $0, in: .linear)
            },
            onShipToGitHub: { [weak self] reviewed, pinIDs, grouped in
                guard let self else { throw CancellationError() }
                return try await ship(pinIDs, of: id, reviewed: reviewed, grouped: grouped, to: .github)
            },
            onUpdateInGitHub: { [weak self] in
                guard let self else { throw CancellationError() }
                return try await updateIssues($1, of: id, reviewed: $0, in: .github)
            },
            onOpenFolder: { [store] in _ = NSWorkspace.shared.open(store.directory(for: id)) },
            // The window calls this after every saved edit or deletion, which keeps `bundle.md` and `latest.md`
            // in step without rendering twice.
            onReexportBundle: { [weak self] in
                guard let self else { return }
                try await store.finalizeSession(id: id, markdown: Self.markdown)
                await refreshRecentSessions()
            }
        )
        actions.issueWork = issueWork
        // Off the main actor, since another copy of Renn may be writing.
        actions.onRemember = { [store] pin in
            try await Task.detached { try store.recall { try $0.memory(of: pin, sessionID: id) } }.value
        }
        actions.onSaveRule = { [memory = store.memory] pin in
            try await Task.detached { try memory.saveRule(from: pin, sessionID: id) }.value
        }
        actions.onDeleteRule = { [memory = store.memory] ruleID in
            _ = try await Task.detached { try memory.deleteNote(id: ruleID) }.value
        }
        return actions
    }

    /// Outdates earlier copies before returning. The value is whether the brief reached the clipboard; false too when a
    /// newer copy replaced this one. Unsaved edits in a review of the same session go first.
    @discardableResult
    public func copyBrief(_ id: String) -> Task<Bool, Never> {
        if let model = review.model, model.session.id == id {
            let copying = model.copyBrief()
            return Task {
                let copied = await copying.value
                if !copied, let message = model.errorMessage { report(message) }
                return copied
            }
        }
        let copyGeneration = beginCopy()
        return Task {
            do {
                guard try await writeBrief(of: id, copyGeneration: copyGeneration) else { return false }
                errorMessage = nil
                return true
            } catch {
                report(error)
                return false
            }
        }
    }

    private func beginCopy() -> Int {
        copyGeneration += 1
        return copyGeneration
    }

    /// - Parameter reviewed: What the user saw when they asked. Nil copies the session as stored.
    private func writeBrief(
        of id: String, reviewed: QASession? = nil, copyGeneration: Int, ifUnchangedSince changeCount: Int? = nil
    ) async throws -> Bool {
        try await requireTranscript(of: id)
        let stored = try await store.loadSession(id: id)
        let session = reviewed.map(stored.asReviewed) ?? stored
        guard session.hasExportableContent || (session.pins.isEmpty && session.exportsWalkthrough) else {
            throw NitError.nothingToExport("You left out every pin, so there is nothing to copy.")
        }
        let directory = store.directory(for: id)
        let markdown = await Task.detached { [render = environment.renderBrief] in await render(session, directory) }.value
        return try copyToClipboard(markdown, copyGeneration: copyGeneration, ifUnchangedSince: changeCount)
    }

    private func writePin(
        _ pinID: PinItem.ID, of id: String, reviewed: QASession, copyGeneration: Int
    ) async throws -> Bool {
        try await requireTranscript(of: id)
        let session = try await store.loadSession(id: id).asReviewed(reviewed)
        guard let pin = session.pins.first(where: { $0.id == pinID }) else {
            throw NitError.storageFailed("this pin no longer exists.")
        }
        let markdown = MarkdownExporter.renderPin(pin, sessionDirectory: store.directory(for: id)) + "\n"
        return try copyToClipboard(markdown, copyGeneration: copyGeneration)
    }

    /// The guide's sample pin. Whatever was on its way to the clipboard no longer gets there.
    private func copySample(_ text: String) -> Bool {
        stopCopying()
        return (try? copyToClipboard(text, copyGeneration: beginCopy())) ?? false
    }

    /// Nothing leaves Renn with half of what was said missing.
    private func requireTranscript(of id: String) async throws {
        guard try await isTranscriptPending(id) else { return }
        throw NitError.nothingToExport("What you said is still being transcribed. Try again in a moment.")
    }

    /// A session left pending by a copy of Renn that is gone is given up instead.
    private func isTranscriptPending(_ id: String) async throws -> Bool {
        if transcribingSessionIDs.contains(id) { return true }
        guard try await store.loadSession(id: id).transcriptionStatus == .pending else { return false }
        if store.isInUse(id) { return true }
        await giveUpTranscript(of: id)
        return false
    }

    /// Returns false, leaving the clipboard alone, when a newer copy was requested meanwhile.
    /// - Parameter changeCount: Only onto what was on the clipboard then. Throws if another app put something there since.
    private func copyToClipboard(_ text: String, copyGeneration: Int, ifUnchangedSince changeCount: Int? = nil) throws -> Bool {
        guard copyGeneration == self.copyGeneration else { return false }
        if let changeCount, changeCount != environment.pasteboard.changeCount {
            throw NitError.nothingToExport("You copied something else while transcribing.")
        }
        environment.pasteboard.clearContents()
        guard environment.pasteboard.setString(text, forType: .string) else {
            throw NitError.storageFailed("the clipboard didn't accept the copy.")
        }
        return true
    }

    public func deleteSession(_ id: String) {
        deletingSessionIDs.insert(id)
        if let model = review.model, model.session.id == id { model.cancelPolishing() }
        issueWork.cancel { $0.sessionID == id }
        stopCopying(id)
        cancelTranscription(of: id)
        attempt {
            defer { self.deletingSessionIDs.remove(id) }
            try await self.store.deleteSession(id: id)
            if self.review.model?.session.id == id { self.review.close() }
            await self.refreshRecentSessions()
        }
    }

    /// Every upload and every issue is saved the moment it lands, so a failure partway neither orphans uploads nor
    /// files duplicates on the next try.
    private func ship(
        _ pinIDs: [PinItem.ID], of id: String, reviewed: QASession, grouped: Bool, to tracker: IssueTracker
    ) async throws -> QASession {
        try await requireTranscript(of: id)
        try beginShipping(to: tracker)
        defer { isShipping = false }
        let apiKey = try await apiKey(for: tracker)
        try Task.checkCancellation()
        guard !deletingSessionIDs.contains(id) else { throw CancellationError() }
        let settings = settingsStore.load()

        // Links and uploads come from disk rather than the window's copy, the words from what the user reviewed.
        let session = try await store.loadSession(id: id).asReviewed(reviewed)
        let linked = session.linked(to: tracker)
        let pending = LinearClient.unshipped(linked, pinIDs: pinIDs)
        // Without pins, the walkthrough itself would be filed: right only if that was asked for, and only once.
        guard !pending.pins.isEmpty || (pinIDs.isEmpty && linked.canShipWalkthrough) else { return session }
        let save = { @Sendable [store] (event: LinearShipEvent) in
            _ = try await store.updateSession(id) { $0.record(event, in: tracker) }
        }
        do {
            switch tracker {
            case .linear:
                _ = try await environment.linear.shipSession(
                    pending,
                    directory: store.directory(for: id),
                    apiKey: apiKey,
                    teamKey: settings.linearTeamKey,
                    grouped: grouped,
                    defaultStateName: settings.linearDefaultStateName,
                    defaultLabelName: settings.linearDefaultLabelName,
                    onProgress: save
                )
            case .github:
                _ = try await environment.github.shipSession(
                    pending, directory: store.directory(for: id), token: apiKey, repo: settings.githubRepo,
                    label: settings.githubLabel, grouped: grouped, onProgress: save
                )
            }
        } catch {
            let partial = try? await store.finalizeSession(id: id, markdown: Self.markdown)
            if let partial, review.model?.session.id == id { review.model?.applyLinearLinks(from: partial) }
            throw error
        }
        let shipped = try await store.finalizeSession(id: id, markdown: Self.markdown)
        // Review may have been closed and opened again meanwhile.
        if review.model?.session.id == id { review.model?.applyLinearLinks(from: shipped) }
        return shipped
    }

    private func beginShipping(to tracker: IssueTracker) throws {
        // Cut short, an issue could be filed without Renn ever knowing.
        let reason = isClosing ? "Renn is closing. Try again once it’s open again." : isShipping ? "Pins are already being shipped." : nil
        if let reason { throw tracker == .linear ? NitError.linearRequestFailed(reason) : .githubRequestFailed(reason) }
        isShipping = true
    }

    private func apiKey(for tracker: IssueTracker) async throws -> String {
        // An old key in the Keychain can block on a prompt, and `gh` takes a moment.
        let resolved = await Task.detached { [keys, cli = environment.githubCLIToken] in
            tracker == .linear ? keys.resolveLinearAPIKey() : keys.resolveGitHubToken(cli: cli)
        }.value
        if let key = resolved.key { return key }
        throw switch tracker {
        case .linear: resolved == .denied ? NitError.linearAPIKeyDenied : .linearAPIKeyMissing
        case .github: resolved == .denied ? NitError.githubTokenDenied : .githubNotConnected
        }
    }

    /// As for `ship`, links and uploads come from disk and the words from `reviewed`.
    private func updateIssues(
        _ pinIDs: [PinItem.ID]?, of id: String, reviewed: QASession, in tracker: IssueTracker
    ) async throws -> [LinearIssueResult] {
        try await requireTranscript(of: id)
        try beginShipping(to: tracker)
        defer { isShipping = false }
        let apiKey = try await apiKey(for: tracker)
        // Without a repository in Settings, GitHub is off, whatever was filed there before.
        if tracker == .github, settingsStore.load().githubRepo.allSatisfy(\.isWhitespace) { return [] }
        let session = try await store.loadSession(id: id).asReviewed(reviewed)
        guard !deletingSessionIDs.contains(id) else { throw CancellationError() }
        let directory = store.directory(for: id)
        let save = { @Sendable [store] (event: LinearShipEvent) in
            _ = try await store.updateSession(id) { $0.record(event, in: tracker) }
        }
        return switch tracker {
        case .linear:
            try await environment.linear.updateShippedIssues(
                in: session, pinIDs: pinIDs, directory: directory, apiKey: apiKey, onProgress: save
            )
        case .github:
            try await environment.github.updateShippedIssues(
                in: session, pinIDs: pinIDs, directory: directory, token: apiKey, onProgress: save
            )
        }
    }

    // MARK: Welcome guide

    /// Only for people new to Renn: whoever has recorded before the guide existed knows their way around.
    nonisolated static func shouldShowOnboardingOnLaunch(settings: NitSettings, hasExistingSessions: Bool) -> Bool {
        !settings.hasCompletedOnboarding && !hasExistingSessions
    }

    public func openOnboarding() { openOnboarding(at: .howItWorks) }

    private func openOnboarding(at step: OnboardingStep) {
        onboardingWindow.show(
            OnboardingFlow(startingAt: step, needsMove: AppLocationGuard.temporaryLocation() != nil),
            host: onboardingHost()
        )
    }

    func onboardingHost() -> OnboardingHost {
        OnboardingHost(
            shortcuts: shortcuts,
            permissions: permissions,
            connections: agents,
            speechModel: whisperModel,
            onCopy: { [weak self] in self?.copySample($0) ?? false },
            onMove: { try await Self.moveToApplications() },
            onFinish: { [weak self] in self?.completeOnboarding() }
        )
    }

    /// The guide opens again in the installed copy, which takes over once this one has quit.
    private static func moveToApplications() async throws {
        try await AppLocationGuard.move(Bundle.main.bundleURL)
        try AppLocationGuard.open(afterExitOf: [getpid()])
        quit()
    }

    /// For use in a task. Quitting blocks until `prepareToQuit` has answered, and that can't run before such a task is over.
    static func quit(by terminate: @escaping @MainActor @Sendable () -> Void = { NSApp.terminate(nil) }) {
        RunLoop.main.perform { MainActor.assumeIsolated(terminate) }
    }

    func completeOnboarding() {
        var settings = settingsStore.load()
        settings.hasCompletedOnboarding = true
        do { try settingsStore.save(settings) } catch { report(error) }
        onboardingWindow.close()
    }

    // MARK: Settings

    public func openSettings() {
        settingsWindow.show(
            settings: settingsStore.load(),
            permissions: permissions,
            voiceModel: whisperModel,
            polisher: environment.polisher,
            actions: SettingsActions(
                keychain: keychain,
                connections: agents,
                updater: updater,
                recordsVideo: $recordsVideo.dropFirst().eraseToAnyPublisher(),
                onSaveSettings: { [weak self] in try self?.applySettings($0) },
                onRecordingShortcut: { [weak self] isRecording in
                    self?.isRecordingShortcut = isRecording
                    self?.applyHotKeys()
                },
                onSaveLinearKey: { [weak self, keys] key in
                    try await Task.detached { try keys.saveKey(key, account: KeychainHelper.linearAccount) }.value
                    self?.refreshTrackers()
                },
                onClearLinearKey: { [weak self, keys] in
                    try await Task.detached { try keys.deleteKey(account: KeychainHelper.linearAccount) }.value
                    self?.refreshTrackers()
                },
                onResolveKeyStatus: { [keys] in
                    await Task.detached { keys.linearAPIKeyStatus() }.value
                },
                onSaveGitHubToken: { [keys] token in
                    try await Task.detached { try keys.forGitHub.saveKey(token, account: KeychainHelper.githubAccount) }.value
                },
                onResolveGitHubSource: { [keys, cli = environment.githubCLIToken] in
                    await Task.detached { keys.resolveGitHubToken(cli: cli).source }.value
                },
                onSaveCloudKey: { [weak self] in try await self?.saveCloudKey($0, for: $1) },
                onSpeechKeyReady: { [weak self] in self?.useSpeechServiceForWriting(keyAccount: $0) },
                onResolveCloudKeyStatus: { [keys] api in
                    await Task.detached { keys.status(account: api.keyAccount) }.value
                },
                onMeasureDiskUsage: { [store] in await store.totalDiskUsage() },
                onPruneSessions: { [weak self] cutoff in
                    guard let self else { return 0 }
                    if let model = review.model, model.session.startedAt < cutoff { model.cancelPolishing() }
                    issueWork.cancel { $0.startedAt < cutoff }
                    let count = try await store.pruneSessions(olderThan: cutoff, activeSessionID: liveSessionID)
                    await refreshRecentSessions()
                    return count
                },
                onOpenDataFolder: { [store] in
                    // Missing until the first session is recorded.
                    try? FileManager.default.createDirectory(at: store.baseURL, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(store.baseURL)
                },
                onOpenWelcomeGuide: { [weak self] in self?.openOnboarding() }
            )
        )
    }

    /// Finishes even if the Settings window is closed meanwhile. A blank key deletes the saved one.
    func saveCloudKey(_ key: String, for api: CloudAPI) async throws {
        try await Task.detached { [keys] in try keys.saveKey(key, account: api.keyAccount) }.value
        if KeychainHelper.trimmed(key) != nil { useSpeechServiceForWriting(keyAccount: api.keyAccount) }
    }

    /// Starts from what is stored now, since the user may have changed their mind while the key was saved.
    private func useSpeechServiceForWriting(keyAccount account: String) {
        let stored = settingsStore.load()
        var settings = stored
        settings.useSpeechServiceForWriting(keyAccount: account)
        guard settings != stored else { return }
        do { try applySettings(settings) } catch { report(error) }
    }

    /// From the menubar. An open Settings window follows, so its own copy never brings the old choice back.
    func setRecordsVideo(_ isOn: Bool) {
        var settings = settingsStore.load()
        settings.recordSessionVideo = isOn
        do {
            try settingsStore.save(settings)
            recordsVideo = isOn
        } catch {
            report(error)
        }
    }

    /// A shortcut macOS refuses is never saved: the previous ones stay, everything else is kept, and this throws.
    func applySettings(_ settings: NitSettings) throws {
        var settings = settings
        let refused = refusedShortcuts(in: settings.hotKeys)
        if !refused.isEmpty { settings.hotKeys = shortcuts }
        // Changed by the model's own Download and Remove, which the window's copy doesn't see.
        settings.whisperModelRemoved = whisperModel.isRemovedByUser
        // The guide can be finished while Settings is open, too.
        settings.hasCompletedOnboarding = settings.hasCompletedOnboarding || settingsStore.load().hasCompletedOnboarding
        // Changed by Connect and Disconnect, which don't go through the window's copy either.
        settings.disconnectedAgentApps = settingsStore.load().disconnectedAgentApps
        // Changed by the menubar's card, too.
        settings.dismissedUpdateVersion = settingsStore.load().dismissedUpdateVersion
        let isGitHubMoved = settings.githubRepo != settingsStore.load().githubRepo
        try settingsStore.save(settings)
        recordsVideo = settings.recordSessionVideo
        if isGitHubMoved {
            if settings.githubRepo.allSatisfy(\.isWhitespace) { issueWork.cancel { $0.kind == .automaticUpdate } }
            refreshTrackers()
        }
        if let model = review.model {
            let isAutomaticOver = automaticWriter(for: model.session.id, settings) == nil && model.cancelAutomaticSynthesis()
            // Stops what the user asked another service for, too.
            model.writer = synthesizer(settings.writingProvider, sendsScreenshots: settings.sendScreenshotsToCloudLLM)
            if isAutomaticOver { polishReview(of: model.session.id) }
        }
        whisperModel.select(settings.whisperModel)
        whisperModel.isChosen = settings.transcriptionProvider == .local
        Task { await store.setMaxUnpinnedKeyframes(settings.maxUnpinnedKeyframes) }
        applyWebBridge(settings)
        guard refused.isEmpty else { throw NitError.shortcutsTaken(refused) }
        guard settings.hotKeys != shortcuts else { return }
        shortcuts = settings.hotKeys
        hud.shortcuts = shortcuts
        applyHotKeys()
    }

    /// Registers changed shortcuts for a moment to learn which ones macOS refuses, for display. Includes those that
    /// only apply during a session, which would otherwise fail once it starts.
    private func refusedShortcuts(in bindings: HotKeyBindings) -> [String] {
        let changed = HotKeyAction.allCases.filter { !bindings[$0].matches(shortcuts[$0]) }
        guard !changed.isEmpty else { return [] }
        let wanted = activeHotKeys.union(changed).map { ($0, bindings[$0]) }
        let refused = hotKeys.register(Dictionary(uniqueKeysWithValues: wanted)).intersection(changed)
        applyHotKeys()
        return refused.map { bindings[$0].displayString }.sorted()
    }

    // MARK: Helpers

    private nonisolated static let markdown: @Sendable (QASession, URL) throws -> String = {
        MarkdownExporter.renderSession($0, sessionDirectory: $1)
    }

    private func refreshRecentSessions() async {
        recentSessions = await store.listSessions(limit: Self.recentSessionLimit).filter { $0.endedAt != nil }
    }

    private func registerHotKeys(_ actions: Set<HotKeyAction>) {
        activeHotKeys = actions
        let refused = applyHotKeys()
        if !refused.isEmpty { report(NitError.shortcutsTaken(refused)) }
    }

    /// Returns the shortcuts macOS refused, for display.
    @discardableResult
    private func applyHotKeys() -> [String] {
        guard !isRecordingShortcut else {
            hotKeys.unregisterAll()
            return []
        }
        let wanted = Dictionary(uniqueKeysWithValues: activeHotKeys.map { ($0, shortcuts[$0]) })
        return hotKeys.register(wanted).map { shortcuts[$0].displayString }.sorted()
    }

    /// Renn can do nothing without it, so ask right away instead of failing on the first pin.
    private func ensureScreenRecording() -> Bool {
        if let hasScreenRecording = environment.hasScreenRecording { return hasScreenRecording }
        permissions.refresh()
        guard permissions.screenRecording != .granted else { return true }
        permissions.requestScreenRecording()
        guard permissions.screenRecording != .granted else { return true }
        report(NitError.permissionDenied(.screenRecording))
        return false
    }

    private func attempt(_ work: @escaping @MainActor () async throws -> Void) {
        Task {
            do {
                try await work()
                errorMessage = nil
            } catch {
                report(error)
            }
        }
    }

    private func report(_ error: any Error) {
        report(error.localizedDescription)
    }

    private func report(_ message: String) {
        errorMessage = message
        if hud.isVisible { hud.showMessage(message) }
    }
}

/// Runs one piece of work at a time. A caller arriving while it runs waits for it to finish instead of returning early
/// or starting a second one.
@MainActor
final class FinalizationGate {
    private var activeFinalizationTask: Task<Void, Never>?

    var isRunning: Bool { activeFinalizationTask != nil }

    func run(_ work: @escaping @MainActor () async -> Void) async {
        if let activeFinalizationTask { return await activeFinalizationTask.value }
        let task = Task { await work() }
        activeFinalizationTask = task
        await task.value
        activeFinalizationTask = nil
    }
}
