import AppKit
import ImageIO
import SwiftUI

/// Everything the review window asks its host to do. The window shows thrown errors inline.
public struct SessionReviewActions {
    public var onEditText: @MainActor (PinItem.ID) -> Void
    public var onUpdatePin: @MainActor (PinItem) async throws -> Void
    public var onDeletePin: @MainActor (PinItem.ID) async throws -> Void
    public var onUpdateTranscript: @MainActor ([TranscriptSegment]) async throws -> Void
    public var onUpdateGeneratedText: @MainActor (_ title: String?, _ summary: String?, _ pins: [PinItem]) async throws -> Void
    public var onBeginCopy: @MainActor () -> Int
    public var onCopyBrief: @MainActor (_ reviewed: QASession, _ copyGeneration: Int) async throws -> Bool
    public var onCopyPin: @MainActor (_ reviewed: QASession, PinItem.ID, _ copyGeneration: Int) async throws -> Bool
    public var onCopyText: @MainActor (_ text: String, _ copyGeneration: Int) throws -> Bool
    public var onShipToLinear: @MainActor (
        _ reviewed: QASession, _ pinIDs: [PinItem.ID], _ grouped: Bool
    ) async throws -> QASession
    public var onUpdateInLinear: @MainActor (_ reviewed: QASession, _ pinIDs: [PinItem.ID]?) async throws -> [LinearIssueResult]
    public var onShipToGitHub: @MainActor (
        _ reviewed: QASession, _ pinIDs: [PinItem.ID], _ grouped: Bool
    ) async throws -> QASession
    public var onUpdateInGitHub: @MainActor (_ reviewed: QASession, _ pinIDs: [PinItem.ID]?) async throws -> [LinearIssueResult]
    public var onOpenFolder: @MainActor () -> Void
    public var onReexportBundle: @MainActor () async throws -> Void
    /// Shared by every review of a session, so whatever one started another can stop.
    var issueWork = IssueWork()
    /// What earlier sessions had to say about where a highlight is, and whether it is saved as a rule.
    var onRemember: @MainActor (PinItem) async throws -> HighlightMemory = { _ in HighlightMemory() }
    /// Saves what a highlight says, as the user sees it, for its project. Returns the ID of the rule.
    var onSaveRule: @MainActor (PinItem) async throws -> String = { _ in "" }
    var onDeleteRule: @MainActor (_ ruleID: String) async throws -> Void = { _ in }

    /// Copying and shipping get the session as it was `reviewed`, taken the moment the user clicked. Export those words,
    /// never what was saved since.
    /// - Parameters:
    ///   - onEditText: Called on every change the user makes to a pin's title or text.
    ///   - onUpdatePin: Called about 0.4s after the last keystroke, and before copy, ship and close.
    ///   - onUpdateTranscript: The same for the whole transcript, after a line was edited or removed.
    ///   - onUpdateGeneratedText: The same for the session's title and summary once they are generated, or cleared
    ///     because what they were made from is gone. Saved together with the pins written along with them.
    ///   - onBeginCopy: Called the moment a copy is requested. Returns its generation, which outdates earlier copies.
    ///   - onCopyBrief: Copies the walkthrough, or just the selected pins if only some are. Pending edits are already saved when this runs. Returns false,
    ///     leaving the clipboard alone, if a newer copy was requested meanwhile.
    ///   - onCopyPin: The same for just this pin, selected or not.
    ///   - onCopyText: The same for a short text that is ready to copy, such as a link.
    ///   - onShipToLinear: Ship exactly `pinIDs`: selected pins that have no issue yet, so shipping twice never
    ///     files duplicates. Empty ships the walkthrough itself. Return the session with `linearIssueIdentifier` and `linearIssueURL` filled in.
    ///   - onUpdateInLinear: Rewrite the issues already filed for `pinIDs`, or all of them when nil, and return them.
    ///   - onShipToGitHub: As `onShipToLinear`, with the links to GitHub filled in. `onUpdateInGitHub` is alike, too.
    ///   - onReexportBundle: Called after edits or a deletion are saved, to keep `bundle.md` current for MCP.
    public init(
        onEditText: @escaping @MainActor (PinItem.ID) -> Void = { _ in },
        onUpdatePin: @escaping @MainActor (PinItem) async throws -> Void,
        onDeletePin: @escaping @MainActor (PinItem.ID) async throws -> Void,
        onUpdateTranscript: @escaping @MainActor ([TranscriptSegment]) async throws -> Void = { _ in },
        onUpdateGeneratedText: @escaping @MainActor (String?, String?, [PinItem]) async throws -> Void = { _, _, _ in },
        onBeginCopy: @escaping @MainActor () -> Int,
        onCopyBrief: @escaping @MainActor (_ reviewed: QASession, _ copyGeneration: Int) async throws -> Bool,
        onCopyPin: @escaping @MainActor (
            _ reviewed: QASession, PinItem.ID, _ copyGeneration: Int
        ) async throws -> Bool,
        onCopyText: @escaping @MainActor (_ text: String, _ copyGeneration: Int) throws -> Bool = { _, _ in false },
        onShipToLinear: @escaping @MainActor (
            _ reviewed: QASession, _ pinIDs: [PinItem.ID], _ grouped: Bool
        ) async throws -> QASession,
        onUpdateInLinear: @escaping @MainActor (
            _ reviewed: QASession, _ pinIDs: [PinItem.ID]?
        ) async throws -> [LinearIssueResult] = { _, _ in [] },
        onShipToGitHub: @escaping @MainActor (
            _ reviewed: QASession, _ pinIDs: [PinItem.ID], _ grouped: Bool
        ) async throws -> QASession = { reviewed, _, _ in reviewed },
        onUpdateInGitHub: @escaping @MainActor (
            _ reviewed: QASession, _ pinIDs: [PinItem.ID]?
        ) async throws -> [LinearIssueResult] = { _, _ in [] },
        onOpenFolder: @escaping @MainActor () -> Void,
        onReexportBundle: @escaping @MainActor () async throws -> Void
    ) {
        self.onEditText = onEditText
        self.onUpdatePin = onUpdatePin
        self.onDeletePin = onDeletePin
        self.onUpdateTranscript = onUpdateTranscript
        self.onUpdateGeneratedText = onUpdateGeneratedText
        self.onBeginCopy = onBeginCopy
        self.onCopyBrief = onCopyBrief
        self.onCopyPin = onCopyPin
        self.onCopyText = onCopyText
        self.onShipToLinear = onShipToLinear
        self.onUpdateInLinear = onUpdateInLinear
        self.onShipToGitHub = onShipToGitHub
        self.onUpdateInGitHub = onUpdateInGitHub
        self.onOpenFolder = onOpenFolder
        self.onReexportBundle = onReexportBundle
    }
}

/// Ships and updates under way or waiting. A ship goes on after Review closes, so it is kept here rather than there.
@MainActor
final class IssueWork {
    enum Kind { case ship, update, automaticUpdate }
    struct Item {
        let sessionID: String
        let startedAt: Date
        let kind: Kind
        let task: Task<Void, Never>
    }

    private var items: [UUID: Item] = [:]

    nonisolated init() {}

    func start(_ kind: Kind, for session: QASession, _ work: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let id = UUID()
        let task = Task {
            await work()
            items[id] = nil
        }
        items[id] = Item(sessionID: session.id, startedAt: session.startedAt, kind: kind, task: task)
        return task
    }

    /// An issue being written right now may still change. Returns whether this stopped anything the user had asked for.
    @discardableResult
    func cancel(where isCancelled: (Item) -> Bool) -> Bool {
        let stopped = items.values.filter { !$0.task.isCancelled && isCancelled($0) }
        for item in stopped { item.task.cancel() }
        return stopped.contains { $0.kind != .automaticUpdate }
    }
}

// MARK: - Model

@MainActor
public final class SessionReviewModel: ObservableObject {
    @Published public private(set) var session: QASession
    @Published public var totalBytes: Int
    @Published public var groupIssues: Bool
    @Published public private(set) var isShipping = false
    /// Where the footer offers to ship.
    @Published var trackers: [IssueTracker] = [.linear]
    /// Issues are being updated, in Linear or GitHub.
    @Published private(set) var isUpdatingLinear = false
    /// How the last update of issues went, in either. Gone once anything is edited.
    @Published private(set) var linearNotice: String?
    @Published public private(set) var errorMessage: String?
    /// What was said is still being read, so there is nothing complete to copy or ship yet.
    @Published private(set) var isTranscribing: Bool
    /// How transcribing went, if not as expected.
    @Published private(set) var notice: String?
    /// Nil shows the walkthrough.
    @Published var selectedPinID: PinItem.ID?

    public let directory: URL

    private let actions: SessionReviewActions
    /// The message of a failed save, taken back once saving works again.
    private var saveError: String?
    /// How many saves and deletions have failed.
    private var failedWrites = 0
    /// Pins edited since their own last successful save.
    private(set) var unsavedPinIDs: Set<PinItem.ID> = []
    private var hasUnsavedTranscript = false
    private var savedTitle: String?
    private var savedSummary: String?
    /// `bundle.md` may be behind what is saved, so the next save, copy, ship or close regenerates it.
    private(set) var needsBundleExport = false
    private var debounce: Task<Void, Never>?
    /// Writes run one after another, so an older edit can never land on top of a newer one.
    private var lastWrite: Task<Bool, Never>?
    /// How many of them aren't over yet.
    private var pendingWrites = 0

    struct PolishRequest: Equatable, Identifiable {
        let id = UUID()
        let pinID: PinItem.ID
        let isManual: Bool
        /// Nil rewrites on this Mac.
        var writer: CloudTicketSynthesizer?
        /// `reviewRevision` when the user asked for just this highlight, to update its issue afterwards.
        var revision: Int?

        static func == (one: Self, other: Self) -> Bool { one.id == other.id }
    }
    /// Highlights still to be polished, the first one right now. Whatever changes a highlight takes it out, so a
    /// result only counts while its own request is still in here.
    @Published private(set) var polishQueue: [PolishRequest] = []
    /// The highlight last asked for by hand that couldn't be polished.
    @Published private(set) var failedPolishID: PinItem.ID?
    /// The cloud service chosen in Settings, for rewrites the user asks for. Nil rewrites on this Mac. Rewrites under way
    /// follow: one by another service stops, and one with screenshots starts over once those aren't wanted any more.
    @Published var writer: CloudTicketSynthesizer? {
        didSet {
            if let synthesis, synthesis.writer.provider != writer?.provider { cancelSynthesis() }
            withdrawPolish { $0.writer != nil && $0.writer?.provider != writer?.provider }
            guard let writer, !writer.sendsScreenshots else { return }
            restartSynthesis(with: writer)
            restartPolish(with: writer) { _ in true }
        }
    }
    /// Why the chosen service couldn't rewrite what the user sees. Set once that is final.
    @Published private(set) var rewriteNotice: String?
    /// The highlight `rewriteNotice` is about. Nil when it is about the session.
    @Published private(set) var noticePinID: PinItem.ID?
    /// Goes up when the session is rewritten again or left, so an earlier rewrite has nothing to say any more.
    private var rewriteCount = 0
    private var didRewriteOnDevice = false
    /// The highlights that the last rewrite of the whole session did rewrite, and whether it did the title or summary.
    private var rewrittenPinIDs: Set<PinItem.ID> = []
    private var didRewriteSessionText = false
    /// Goes up when anything a cloud service is told about is corrected or removed. A cloud service that was told about an older one may repeat
    /// what is gone, so its answer no longer counts.
    private var speechRevision = 0
    /// Goes up with every edit, and when the session is rewritten again or left. A rewrite only updates issues if this
    /// hasn't changed since it was asked for, so nothing half typed is ever sent.
    private var reviewRevision = 0
    /// Ships and updates run one after another.
    private var lastLinearWork: Task<Void, Never>?

    /// A rewrite of the whole session under way. Whatever changes a highlight takes it out, as with `polishQueue`.
    private struct Synthesis {
        var pinIDs: Set<PinItem.ID>
        var writer: CloudTicketSynthesizer
        let isManual: Bool
        let revision: Int
        var includesSessionText = true
    }
    @Published private var synthesis: Synthesis?
    private var synthesizing: Task<Void, Never>?

    /// Whether this Mac could polish when the window opened.
    private let canPolishOnDevice: Bool
    var canPolish: Bool { canPolishOnDevice || writer != nil }
    var isRewriting: Bool { synthesis != nil || !polishQueue.isEmpty }
    var canRewriteAll: Bool { canPolish && !isTranscribing && session.hasSpeech }
    private let polisher: (any TicketPolishing)?
    private var polishing: Task<Void, Never>?
    /// The rewrite under way for a request, so taking that request out also stops the model.
    private var rewrites: [PolishRequest.ID: Task<StructuredTicketResult?, Never>] = [:]
    /// Naming the session. Cancelled when what was said changes, and then its result no longer counts.
    private var titling: Task<Void, Never>?

    public init(
        session: QASession,
        directory: URL,
        totalBytes: Int,
        groupIssues: Bool,
        actions: SessionReviewActions,
        polisher: (any TicketPolishing)? = nil,
        isTranscribing: Bool = false,
        notice: String? = nil
    ) {
        savedSummary = session.summary
        let isTranscribing = isTranscribing || session.transcriptionStatus == .pending
        self.isTranscribing = isTranscribing
        self.notice = notice ?? (isTranscribing ? nil : session.transcriptionStatus.explanation)
        self.polisher = polisher
        canPolishOnDevice = polisher?.availability.isAvailable ?? false
        self.session = session
        savedTitle = session.title
        self.directory = directory
        self.totalBytes = totalBytes
        self.groupIssues = groupIssues
        self.actions = actions
        selectedPinID = isTranscribing || session.hasNarrationOrVideo ? nil : session.pins.first?.id
    }

    /// Who rewrites when the user asks.
    var writerName: String { writer?.api.name ?? "Apple Intelligence, on this Mac" }

    var selectedPin: PinItem? { session.pins.first { $0.id == selectedPinID } }

    func moveSelection(by offset: Int) {
        let items = [nil] + session.pins.map { Optional($0.id) }
        guard let index = items.firstIndex(of: selectedPinID), items.indices.contains(index + offset) else { return }
        selectedPinID = items[index + offset]
    }

    var selectedCount: Int { session.pins.count(where: \.isSelectedForExport) }

    /// Exactly what the main button copies.
    var copySubject: String {
        if session.exportsWalkthrough { return "Walkthrough" }
        return selectedCount == 1 ? "1 Pin" : "\(selectedCount) Pins"
    }

    var canCopy: Bool { !isTranscribing && session.hasExportableContent }

    /// Either checked pins without an issue yet, or a walkthrough that never had pins.
    func canShip(to tracker: IssueTracker) -> Bool {
        !isTranscribing && (!unshippedSelection(for: tracker).isEmpty || session.linked(to: tracker).canShipWalkthrough)
    }

    var canShip: Bool { canShip(to: .linear) }

    func unshippedSelection(for tracker: IssueTracker) -> [PinItem.ID] {
        session.linked(to: tracker).pins.filter { $0.isSelectedForExport && $0.linearIssueIdentifier == nil }.map(\.id)
    }

    var unshippedSelection: [PinItem.ID] { unshippedSelection(for: .linear) }

    /// The checked highlights, or nil for everything, whose issues the footer can update.
    private var updatablePinIDs: [PinItem.ID]? {
        session.exportsWalkthrough ? nil : session.pins.filter(\.isSelectedForExport).map(\.id)
    }

    /// Everything checked is in `tracker` already, so there is something to update and nothing to ship.
    func canUpdate(in tracker: IssueTracker) -> Bool {
        !isTranscribing && !canShip(to: tracker) && !filedIdentifiers(in: tracker).isEmpty
    }

    var canUpdateLinear: Bool { canUpdate(in: .linear) }

    private func filedIdentifiers(in tracker: IssueTracker) -> [String] {
        session.linked(to: tracker).linearIssueIdentifiers(covering: updatablePinIDs)
    }

    /// What shipping to `tracker`, or updating what is there, is called.
    func shipTitle(for tracker: IssueTracker) -> String {
        if canUpdate(in: tracker) {
            let issues = filedIdentifiers(in: tracker)
            return "Update \(issues.count == 1 ? issues[0] : "in \(tracker.name)")"
        }
        let count = unshippedSelection(for: tracker).count
        return count > 0 && count < session.pins.count ? "Ship \(count) to \(tracker.name)" : "Ship to \(tracker.name)"
    }

    var updateTitle: String { shipTitle(for: .linear) }

    var linearIssues: [(identifier: String, url: URL)] { issues(in: .linear) }

    /// One entry per created issue, even when several pins share a grouped one.
    func issues(in tracker: IssueTracker) -> [(identifier: String, url: URL)] {
        var seen: Set<String> = []
        let session = session.linked(to: tracker)
        let all = [(session.walkthroughIssueIdentifier, session.walkthroughLinearIssueID, session.walkthroughIssueURL)]
            + session.pins.map { ($0.linearIssueIdentifier, $0.linearIssueID, $0.linearIssueURL) }
        let issues = all.compactMap { identifier, id, url -> (identifier: String, id: String?, url: URL)? in
            guard let identifier, let url = url.flatMap(URL.init(string:)),
                  seen.insert(url.absoluteString).inserted
            else { return nil }
            return (identifier, id, url)
        }
        return Array(zip(QASession.names(of: issues.map { ($0.identifier, $0.id) }), issues.map(\.url)))
    }

    func binding<Value>(_ id: PinItem.ID, _ keyPath: WritableKeyPath<PinItem, Value>, default fallback: Value) -> Binding<Value> {
        Binding(
            get: { self.session.pins.first { $0.id == id }?[keyPath: keyPath] ?? fallback },
            set: { value in self.edit(id) { $0[keyPath: keyPath] = value } }
        )
    }

    private func edit(_ id: PinItem.ID, _ change: (inout PinItem) -> Void) {
        guard let index = session.pins.firstIndex(where: { $0.id == id }) else { return }
        let original = session.pins[index]
        var pin = original
        change(&pin)
        // Words deleted from dictated text mustn't live on in the verbatim transcript or a title made from it.
        if pin.title != original.title {
            pin.isAutoGeneratedTitle = false
            pin.titleSourceSegmentIDs = []
            pin.ownText.title = nil
        }
        // What the user writes is theirs: nothing that happens to the transcript replaces it.
        if pin.note != original.note {
            pin.sourceSegmentIDs = []
            pin.ownText.note = nil
        }
        if pin.expectedBehavior != original.expectedBehavior {
            pin.expectedSourceSegmentIDs = []
            pin.ownText.expectedBehavior = nil
        }
        if pin.note != original.note || pin.expectedBehavior != original.expectedBehavior {
            pin.rawVoiceTranscript = nil
            // An expectation the user wrote has no part in the title, unless there is nothing else.
            let titleMayQuoteEdit = pin.note != original.note || pin.note.isEmpty
                || !original.expectedSourceSegmentIDs.isEmpty
            if pin.isAutoGeneratedTitle, titleMayQuoteEdit { pin.retitle() }
        }
        guard pin != original else { return }
        noteEdit()
        if pin.isSelectedForExport != original.isSelectedForExport { cancelLinearWork() }
        if pin.title != original.title || pin.note != original.note || pin.expectedBehavior != original.expectedBehavior {
            actions.onEditText(id)
        }
        // Checking a highlight for export says nothing about its text.
        var rechecked = original
        rechecked.isSelectedForExport = pin.isSelectedForExport
        if pin != rechecked { withdrawPolish(of: [id]) }
        let titleSource = session.titleSource
        session.pins[index] = pin
        if session.titleSource != titleSource { dropGeneratedText() }
        if original.isSelectedForExport, !pin.isSelectedForExport, pin.annotatedImagePath != nil {
            restartSynthesis()
            restartPolish { $0.pinID == id }
        }
        unsavedPinIDs.insert(id)
        scheduleSave()
    }

    private func noteEdit() {
        outdateReview()
        linearNotice = nil
        cancelLinearWork { $0 == .ship }
    }

    /// Whatever was about to go to an issue on its own is no longer what the user sees.
    private func outdateReview() {
        reviewRevision += 1
        cancelLinearWork { $0 == .automaticUpdate }
    }

    /// Counts as the user's choice even when it is the type the pin already has.
    func chooseType(_ type: PinType, for id: PinItem.ID) {
        edit(id) {
            $0.type = type
            $0.hasExplicitType = true
        }
    }

    func removeRawVoice(_ id: PinItem.ID) {
        withhold(from: id) { $0.rawVoiceTranscript = nil }
    }

    func removeConsoleError(at index: Int, from id: PinItem.ID) {
        edit(id) { if $0.consoleErrors.indices.contains(index) { $0.consoleErrors.remove(at: index) } }
    }

    func removeFailedRequest(at index: Int, from id: PinItem.ID) {
        edit(id) { if $0.failedRequests.indices.contains(index) { $0.failedRequests.remove(at: index) } }
    }

    func removeComponentHint(from id: PinItem.ID) {
        withhold(from: id) { $0.componentHint = nil }
    }

    /// Removes something a cloud service is told about every highlight's surroundings, so whatever it wrote about any
    /// of them may repeat it.
    private func withhold(from id: PinItem.ID, _ remove: (inout PinItem) -> Void) {
        guard let pin = session.pins.first(where: { $0.id == id }) else { return }
        var without = pin
        remove(&without)
        guard without != pin else { return }
        dropGeneratedText()
        unsavedPinIDs.formUnion(session.restoreOwnText())
        edit(id, remove)
    }

    func transcriptBinding(_ id: TranscriptSegment.ID) -> Binding<String> {
        Binding(
            get: { self.session.transcriptSegments.first { $0.id == id }?.text ?? "" },
            set: { text in
                guard let index = self.session.transcriptSegments.firstIndex(where: { $0.id == id }),
                      self.session.transcriptSegments[index].text != text
                else { return }
                var segments = self.session.transcriptSegments
                segments[index].text = text
                self.setTranscript(segments)
            }
        )
    }

    func removeTranscriptSegment(_ id: TranscriptSegment.ID) {
        setTranscript(session.transcriptSegments.filter { $0.id != id })
    }

    /// Also rewrites the pins made from what changed, which are then unsaved too.
    private func setTranscript(_ segments: [TranscriptSegment]) {
        noteEdit()
        dropGeneratedText()
        let changed = session.setTranscript(segments)
        withdrawPolish(of: changed)
        unsavedPinIDs.formUnion(changed)
        hasUnsavedTranscript = true
        scheduleSave()
    }

    // MARK: Transcription

    /// Saves and shows what was said, after every edit already on its way to disk.
    /// - Parameter edited: Highlights the user has written in, asked again once this is on disk.
    func take(
        _ transcript: SessionTranscript,
        except edited: @escaping @MainActor () -> Set<PinItem.ID>,
        saving save: @escaping @MainActor () async throws -> Void
    ) async throws {
        var failure: (any Error)?
        _ = await scheduleWrite {
            do {
                try await save()
                self.show(transcript, except: edited())
            } catch { failure = error }
        }.value
        if let failure { throw failure }
    }

    func show(_ transcript: SessionTranscript, except edited: Set<PinItem.ID>) {
        session.take(transcript, except: edited)
    }

    func showTranscription(isRunning: Bool, notice: String?) {
        isTranscribing = isRunning
        self.notice = notice
    }

    // MARK: Polish

    /// Names the session, and polishes every highlight that is still exactly as it was dictated.
    /// - Parameter writer: Writes them all up in one request. Nil polishes one after the other, on this Mac.
    func polishSpokenHighlights(with writer: CloudTicketSynthesizer? = nil) {
        rewrite(
            session.pins.filter { $0.isUntouchedSpeech && !unsavedPinIDs.contains($0.id) && !isPolishing($0.id) },
            with: writer, isManual: false
        )
    }

    /// Rewrites everything that was dictated, because the user asked. Highlights they have written in stay theirs.
    func rewriteAll() {
        guard canRewriteAll, !isRewriting else { return }
        rewrite(session.pins.filter { $0.spokenText?.isEmpty == false }, with: writer, isManual: true)
    }

    private func rewrite(_ pins: [PinItem], with writer: CloudTicketSynthesizer?, isManual: Bool) {
        clearRewriteNotice()
        rewriteCount += 1
        outdateReview()
        rewrittenPinIDs = []
        didRewriteSessionText = false
        guard let writer, session.hasSpeech else {
            didRewriteOnDevice = false
            polishOnDevice(pins.map(\.id), isManual: isManual, includesTitle: true)
            guard isManual else { return }
            let (revision, titling, polishing) = (reviewRevision, titling, polishing)
            Task {
                await titling?.value
                await polishing?.value
                updateIssuesAfterRewritingAll(askedAt: revision)
            }
            return
        }
        guard synthesis == nil else { return }
        titling?.cancel()
        titling = nil
        synthesis = Synthesis(pinIDs: Set(pins.map(\.id)), writer: writer, isManual: isManual, revision: reviewRevision)
        synthesizing = Task { await synthesize(with: writer) }
    }

    private func polishOnDevice(_ ids: [PinItem.ID], isManual: Bool, includesTitle: Bool) {
        guard canPolishOnDevice else { return }
        if includesTitle { generateTitle(replacing: isManual) }
        polishQueue += ids.map { PolishRequest(pinID: $0, isManual: isManual) }
        startPolishing()
    }

    private func synthesize(with writer: CloudTicketSynthesizer) async {
        // As in `run`: what is still unsaved would undo this on disk.
        while let synthesis, hasUnsavedTranscript || !unsavedPinIDs.isDisjoint(with: synthesis.pinIDs) {
            guard await saveEdits() else { return cancelSynthesis() }
        }
        guard !Task.isCancelled, synthesis != nil else { return }
        let revision = speechRevision
        let result: Result<SessionSynthesis, any Error>
        do { result = .success(try await writer.synthesize(session, in: directory)) } catch { result = .failure(error) }
        // Nothing is awaited from here until the text is in place, so no edit can slip in between.
        guard !Task.isCancelled, let synthesis else { return }
        self.synthesis = nil
        synthesizing = nil
        guard revision == speechRevision else { return }
        let pins = session.pins.filter { synthesis.pinIDs.contains($0.id) }
        switch result {
        case .success(let written):
            apply(written, to: synthesis)
            let missing = pins.filter { written.highlights[$0.index] == nil }
            await finishOnDevice(
                missing, of: synthesis, includesTitle: written.title == nil,
                because: missing.isEmpty ? nil : "\(writer.api.name) left out \(missing.count == 1 ? "a pin" : "some pins")."
            )
        case .failure(let error):
            await finishOnDevice(pins, of: synthesis, includesTitle: true, because: error.localizedDescription)
        }
        if synthesis.isManual { updateIssuesAfterRewritingAll(askedAt: synthesis.revision) }
    }

    /// Rewrites what the service didn't, and only then says so.
    private func finishOnDevice(_ pins: [PinItem], of synthesis: Synthesis, includesTitle: Bool, because reason: String?) async {
        didRewriteOnDevice = false
        polishOnDevice(pins.map(\.id), isManual: synthesis.isManual, includesTitle: includesTitle && synthesis.includesSessionText)
        let (count, titling, polishing) = (rewriteCount, titling, polishing)
        await saveEdits()
        await titling?.value
        await polishing?.value
        guard count == rewriteCount, let reason else { return }
        showRewriteNotice(reason, isRewrittenOnDevice: didRewriteOnDevice)
    }

    private func showRewriteNotice(_ reason: String, isRewrittenOnDevice: Bool, for pinID: PinItem.ID? = nil) {
        rewriteNotice = reason + (isRewrittenOnDevice ? " Rewritten on this Mac instead." : "")
        noticePinID = pinID
    }

    private func clearRewriteNotice() {
        failedPolishID = nil
        rewriteNotice = nil
        noticePinID = nil
        linearNotice = nil
    }

    private func apply(_ written: SessionSynthesis, to synthesis: Synthesis) {
        var session = session
        if synthesis.includesSessionText {
            if let title = written.title, session.title == nil || session.isAutoGeneratedTitle {
                session.title = title
                session.isAutoGeneratedTitle = true
            }
            if let summary = written.summary {
                session.summary = summary
                session.isAutoGeneratedSummary = true
            }
            if written.title != nil || written.summary != nil { didRewriteSessionText = true }
        }
        let context = session.transcriptSegments.map(\.id)
        for index in session.pins.indices where synthesis.pinIDs.contains(session.pins[index].id) {
            guard let polished = written.highlights[session.pins[index].index] else { continue }
            session.pins[index].apply(polished, context: context)
            rewrittenPinIDs.insert(session.pins[index].id)
            if session.pins[index] != self.session.pins[index] { unsavedPinIDs.insert(session.pins[index].id) }
        }
        self.session = session
    }

    /// Asks again without what may no longer be shown, which may not have been sent yet: the screenshot of a highlight
    /// that was just unchecked, or with a new `writer`, all of them.
    private func restartSynthesis(with writer: CloudTicketSynthesizer? = nil) {
        guard let current = synthesis?.writer, current.sendsScreenshots else { return }
        let writer = writer ?? current
        synthesis?.writer = writer
        synthesizing?.cancel()
        synthesizing = Task { await synthesize(with: writer) }
    }

    /// As `restartSynthesis`, for highlights the user asked about one by one. They keep their place in the queue.
    private func restartPolish(with writer: CloudTicketSynthesizer? = nil, where isAffected: (PolishRequest) -> Bool) {
        for (position, request) in polishQueue.enumerated() where request.writer?.sendsScreenshots == true && isAffected(request) {
            // A new request, so whatever the old one still returns doesn't count.
            polishQueue[position] = PolishRequest(
                pinID: request.pinID, isManual: request.isManual, writer: writer ?? request.writer, revision: request.revision
            )
            rewrites[request.id]?.cancel()
        }
    }

    private func cancelSynthesis() {
        synthesizing?.cancel()
        synthesizing = nil
        synthesis = nil
    }

    /// Before this returns, no cloud service gets anything any more, nor counts what one still answers.
    private func cancelCloudRewrites() {
        cancelSynthesis()
        withdrawPolish { $0.writer != nil }
    }

    /// For when the user no longer wants a cloud service to rewrite sessions on its own. Returns whether one was.
    func cancelAutomaticSynthesis() -> Bool {
        guard let synthesis, !synthesis.isManual else { return false }
        cancelSynthesis()
        return true
    }

    func removeSummary() {
        noteEdit()
        synthesis?.includesSessionText = false
        session.summary = nil
        session.isAutoGeneratedSummary = false
        scheduleSave()
    }

    /// Polishes one highlight because the user asked, ahead of any that are waiting.
    func polish(_ id: PinItem.ID) {
        guard canPolish, !isPolishing(id) else { return }
        clearRewriteNotice()
        polishQueue.insert(PolishRequest(pinID: id, isManual: true, writer: writer, revision: reviewRevision), at: min(1, polishQueue.count))
        startPolishing()
    }

    func isPolishing(_ id: PinItem.ID) -> Bool {
        synthesis?.pinIDs.contains(id) == true || polishQueue.contains { $0.pinID == id }
    }

    /// Only for a session without a title, unless `replacing` a generated one. Copying and shipping don't wait for it: they export the title as it was when
    /// the user clicked.
    private func generateTitle(replacing: Bool = false) {
        guard titling == nil, session.title == nil || replacing && session.isAutoGeneratedTitle, let polisher else { return }
        let input = SessionTitleInput(session)
        titling = Task {
            let title = try? await polisher.summarizeSessionTitle(for: input)
            // Nothing is awaited from here until the title is in place, so no edit can slip in between.
            guard !Task.isCancelled else { return }
            titling = nil
            guard let title else { return }
            didRewriteOnDevice = true
            didRewriteSessionText = true
            session.title = title
            session.isAutoGeneratedTitle = true
            await saveEdits()
        }
    }

    /// Something said or captured was corrected or removed, so nothing made from all of it may stay or still arrive.
    private func dropGeneratedText() {
        speechRevision += 1
        titling?.cancel()
        titling = nil
        cancelCloudRewrites()
        session.clearGeneratedText()
    }

    /// Stops right away. A result still on its way is dropped.
    func cancelPolishing() {
        rewriteCount += 1
        outdateReview()
        cancelSynthesis()
        titling?.cancel()
        titling = nil
        polishing?.cancel()
        polishing = nil
        rewrites.values.forEach { $0.cancel() }
        polishQueue = []
    }

    private func withdrawPolish(of ids: Set<PinItem.ID>) {
        if let failedPolishID, ids.contains(failedPolishID) { self.failedPolishID = nil }
        synthesis?.pinIDs.subtract(ids)
        withdrawPolish { ids.contains($0.pinID) }
    }

    private func withdrawPolish(where isWithdrawn: (PolishRequest) -> Bool) {
        let withdrawn = polishQueue.filter(isWithdrawn)
        guard !withdrawn.isEmpty else { return }
        for request in withdrawn { rewrites[request.id]?.cancel() }
        polishQueue.removeAll(where: withdrawn.contains)
    }

    private func startPolishing() {
        guard polishing == nil, !polishQueue.isEmpty else { return }
        polishing = Task {
            while !Task.isCancelled, let request = polishQueue.first {
                await run(request, with: polisher)
                // Once cancelled, the queue belongs to whoever polishes next.
                guard !Task.isCancelled else { return }
                polishQueue.removeAll { $0 == request }
            }
            if !Task.isCancelled { polishing = nil }
        }
    }

    private func run(_ request: PolishRequest, with polisher: (any TicketPolishing)?) async {
        // Saving a corrected transcript rewrites the pins made from it on disk, which would undo a polish saved with it.
        // And a title the user cleared must be saved as cleared, or the stored pin takes the new one for the user's.
        while polishQueue.contains(request), hasUnsavedTranscript || unsavedPinIDs.contains(request.pinID) {
            guard await saveEdits() else { return }
        }
        guard !Task.isCancelled, polishQueue.contains(request),
              let pin = session.pins.first(where: { $0.id == request.pinID })
        else { return }
        let (session, directory, revision) = (session, directory, speechRevision)
        var isFromCloud = false
        var failure: String?
        let rewrite = Task { () -> StructuredTicketResult? in
            if let writer = request.writer {
                do {
                    if let written = try await writer.synthesize(session, in: directory, includingNoteOf: pin.id).highlights[pin.index] {
                        isFromCloud = true
                        return written
                    }
                    failure = "\(writer.api.name) left out this pin."
                } catch { failure = error.localizedDescription }
                guard !Task.isCancelled else { return nil }
            }
            return try? await polisher?.polish(TicketInput(pin))
        }
        rewrites[request.id] = rewrite
        let polished = await rewrite.value
        rewrites[request.id] = nil
        // Nothing is awaited from here until the text is in place, so no edit can slip in between.
        guard !Task.isCancelled, polishQueue.contains(request), request.writer == nil || revision == speechRevision,
              let index = self.session.pins.firstIndex(where: { $0.id == request.pinID })
        else { return }
        if let failure { showRewriteNotice(failure, isRewrittenOnDevice: polished != nil, for: request.pinID) }
        guard let polished else {
            if request.isManual { failedPolishID = request.pinID }
            return
        }
        if !isFromCloud { didRewriteOnDevice = true }
        rewrittenPinIDs.insert(request.pinID)
        self.session.pins[index].apply(polished, context: isFromCloud ? session.transcriptSegments.map(\.id) : nil)
        if self.session.pins[index] != pin {
            unsavedPinIDs.insert(request.pinID)
            await saveEdits()
        }
        if let revision = request.revision { updateIssuesAfterRewrite(of: IssueTracker.allCases.map { ($0, [request.pinID]) }, askedAt: revision) }
    }

    private func scheduleSave() {
        debounce?.cancel()
        guard !unsavedPinIDs.isEmpty || hasUnsavedTranscript || hasUnsavedText else { return }
        debounce = Task {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            await saveEdits()
        }
    }

    /// Saves pending edits now, then regenerates the bundle if needed. Returns once every earlier write has finished.
    /// A pin counts as saved only once its own write succeeds, so a failure never drops an edit. Returns whether
    /// everything was saved; if not, `errorMessage` says why.
    @discardableResult
    public func saveEdits() async -> Bool {
        debounce?.cancel()
        let isSaved = await scheduleWrite {
            if !self.hasUnsavedTranscript { try await self.saveGeneratedTextIfNeeded() }
            for pin in self.session.pins where self.unsavedPinIDs.contains(pin.id) {
                try await self.actions.onUpdatePin(pin)
                self.needsBundleExport = true
                // Typed into again while it saved: still unsaved.
                if self.session.pins.first(where: { $0.id == pin.id }) == pin { self.unsavedPinIDs.remove(pin.id) }
            }
            if self.hasUnsavedTranscript {
                let segments = self.session.transcriptSegments
                try await self.actions.onUpdateTranscript(segments)
                self.needsBundleExport = true
                if self.session.transcriptSegments == segments { self.hasUnsavedTranscript = false }
            }
            try await self.saveGeneratedTextIfNeeded()
            try await self.exportBundleIfNeeded()
        }.value
        if !isSaved {
            saveError = errorMessage
        } else if let saveError {
            if errorMessage == saveError { errorMessage = nil }
            self.saveError = nil
        }
        return isSaved
    }

    private var hasUnsavedText: Bool { session.title != savedTitle || session.summary != savedSummary }

    var hasUnsavedEdits: Bool {
        !unsavedPinIDs.isEmpty || hasUnsavedTranscript || hasUnsavedText || needsBundleExport
    }

    /// Everything is on disk. A deletion isn't an unsaved edit, but it may still be waiting for its turn.
    var isSettled: Bool { !hasUnsavedEdits && pendingWrites == 0 }

    /// Saves until nothing is left to save, including what is typed or deleted meanwhile. Returns false, with the edits
    /// still here, when any of that failed.
    func finishEditing() async -> Bool {
        let failures = failedWrites
        repeat {
            guard await saveEdits() else {
                // Whoever gives up the edits still wants the deletions.
                while pendingWrites > 0 { _ = await lastWrite?.value }
                return false
            }
        } while !isSettled
        return failures == failedWrites
    }

    /// The user would rather lose what couldn't be saved, so nobody asks about it again. Later edits count as usual.
    func giveUpEdits() {
        debounce?.cancel()
        unsavedPinIDs = []
        hasUnsavedTranscript = false
        (savedTitle, savedSummary) = (session.title, session.summary)
        needsBundleExport = false
    }

    /// Together with the unsaved pins, so a rewrite of the whole session lands on disk at once. After the transcript,
    /// whose own save clears what was made from what it no longer says.
    private func saveGeneratedTextIfNeeded() async throws {
        guard hasUnsavedText else { return }
        let (title, summary) = (session.title, session.summary)
        let pins = session.pins.filter { unsavedPinIDs.contains($0.id) }
        try await actions.onUpdateGeneratedText(title, summary, pins)
        needsBundleExport = true
        (savedTitle, savedSummary) = (title, summary)
        // Typed into again while they saved: still unsaved.
        for pin in pins where session.pins.contains(pin) { unsavedPinIDs.remove(pin.id) }
    }

    private func exportBundleIfNeeded() async throws {
        guard needsBundleExport else { return }
        try await actions.onReexportBundle()
        needsBundleExport = false
    }

    /// Queued before returning, so a save requested right after runs after this write. Its value is whether it worked.
    private func scheduleWrite(_ write: @escaping @MainActor () async throws -> Void) -> Task<Bool, Never> {
        let previous = lastWrite
        pendingWrites += 1
        let task = Task {
            defer { pendingWrites -= 1 }
            _ = await previous?.value
            do {
                try await write()
                return true
            } catch {
                errorMessage = error.localizedDescription
                failedWrites += 1
                return false
            }
        }
        lastWrite = task
        return task
    }

    /// Removes the pin right away; if the deletion fails it comes back with its unsaved edits still pending.
    @discardableResult
    func delete(_ id: PinItem.ID) -> Task<Bool, Never>? {
        guard let index = session.pins.firstIndex(where: { $0.id == id }) else { return nil }
        withdrawPolish(of: [id])
        noteEdit()
        cancelLinearWork()
        // Stays gone even if the deletion fails: by then, more of what it was made from may be gone too.
        dropGeneratedText()
        let pin = session.pins[index]
        session.removePin(id)
        // What was written about the others knowing this one may repeat it.
        unsavedPinIDs.formUnion(session.restoreOwnText())
        scheduleSave()
        let wasUnsaved = unsavedPinIDs.remove(id) != nil
        if selectedPinID == id {
            selectedPinID = session.pins.isEmpty ? nil : session.pins[min(index, session.pins.count - 1)].id
        }
        return scheduleWrite {
            do {
                // The store has to know that it was unchecked, since that outlives it.
                if wasUnsaved, !pin.isSelectedForExport { try await self.actions.onUpdatePin(pin) }
                try await self.actions.onDeletePin(id)
            } catch {
                self.session.pins.insert(pin, at: min(index, self.session.pins.count))
                if wasUnsaved { self.unsavedPinIDs.insert(id) }
                throw error
            }
            self.needsBundleExport = true
            try await self.saveGeneratedTextIfNeeded()
            try await self.exportBundleIfNeeded()
        }
    }

    /// Settles before returning what is copied, and that it outdates earlier copies. The value is whether the brief
    /// reached the clipboard; false too when a newer copy replaced this one.
    @discardableResult
    func copyBrief() -> Task<Bool, Never> {
        copy(session.pins.filter(\.isSelectedForExport).map(\.id), actions.onCopyBrief)
    }

    /// Copies one pin and nothing else, whether or not it is selected. Returns the same as `copyBrief()`.
    @discardableResult
    func copyPin(_ id: PinItem.ID) -> Task<Bool, Never> {
        copy([id]) { try await self.actions.onCopyPin($0, id, $1) }
    }

    /// Nil when it can't be read, which is not the same as nothing to remember. Throws only when cancelled.
    /// - Parameter pause: Waits this long first, so whoever cancels on every edit looks up once per pause.
    func memory(of pin: PinItem, after pause: Duration = .zero) async throws -> HighlightMemory? {
        if pause > .zero { try await Task.sleep(for: pause) }
        let memory = try? await actions.onRemember(pin)
        try Task.checkCancellation()
        return memory
    }

    /// Saves what the highlight says as a rule or, given the ID of the rule it is, removes that. Returns the ID it has now.
    func toggleRule(_ ruleID: String?, from pin: PinItem) async -> String? {
        do {
            guard let ruleID else { return try await actions.onSaveRule(pin) }
            try await actions.onDeleteRule(ruleID)
            return nil
        } catch {
            errorMessage = error.localizedDescription
            return ruleID
        }
    }

    /// Copies `text` right away, outdating any copy still being prepared. Returns the same as `copyBrief()`.
    func copyText(_ text: String) -> Bool {
        do {
            return try actions.onCopyText(text, actions.onBeginCopy())
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    /// One `ACME-1 https://…` line per issue.
    nonisolated static func linkText(for issues: [(identifier: String, url: URL)]) -> String {
        issues.map { "\($0.identifier) \($0.url.absoluteString)" }.joined(separator: "\n")
    }

    private func copy(
        _ ids: [PinItem.ID],
        _ write: @escaping @MainActor (_ reviewed: QASession, _ copyGeneration: Int) async throws -> Bool
    ) -> Task<Bool, Never> {
        guard !isTranscribing else { return Task { false } }
        // Outside the task, so copies rank in the order they were asked for.
        let copyGeneration = actions.onBeginCopy()
        let reviewed = freeze(ids)
        errorMessage = nil
        return Task {
            await saveEdits()
            guard errorMessage == nil else { return false }
            do {
                return try await write(reviewed, copyGeneration)
            } catch {
                errorMessage = error.localizedDescription
                return false
            }
        }
    }

    /// Settles before returning what is shipped. The task is done once that is filed, or has failed.
    @discardableResult
    func shipToLinear() -> Task<Void, Never> { ship(to: .linear) }

    @discardableResult
    func ship(to tracker: IssueTracker) -> Task<Void, Never> {
        guard !isShipping, !isUpdatingLinear, canShip(to: tracker) else { return Task {} }
        isShipping = true
        errorMessage = nil
        linearNotice = nil
        let pinIDs = unshippedSelection(for: tracker)
        let reviewed = freeze(pinIDs)
        let grouped = groupIssues
        let send = tracker == .linear ? actions.onShipToLinear : actions.onShipToGitHub
        return queueLinearWork(.ship) { [self] in
            defer { isShipping = false }
            await saveEdits()
            guard errorMessage == nil else { return }
            do {
                applyLinearLinks(from: try await send(reviewed, pinIDs, grouped))
            } catch {
                if Task.isCancelled { linearNotice = Self.stoppedNotice } else { errorMessage = error.localizedDescription }
            }
        }
    }

    private static let stoppedNotice = "Stopped, because you made a change. Send it again when you’re ready."

    /// Settles before returning what the issues will say, as shipping does. Every rewrite stops, so none can change
    /// what was sent or send something of its own right after.
    @discardableResult
    func updateInLinear() -> Task<Void, Never> { updateIssues(in: .linear) }

    @discardableResult
    func updateIssues(in tracker: IssueTracker) -> Task<Void, Never> {
        guard !isShipping, !isUpdatingLinear, canUpdate(in: tracker) else { return Task {} }
        isUpdatingLinear = true
        errorMessage = nil
        linearNotice = nil
        let pinIDs = updatablePinIDs
        let issues = session.linked(to: tracker).filedIssues(covering: pinIDs)
        cancelPolishing()
        let reviewed = freeze(issues.flatMap(\.pins).map(\.id))
        return queueLinearWork(.update) { [self] in
            defer { isUpdatingLinear = false }
            await saveEdits()
            guard errorMessage == nil else { return }
            let names = QASession.names(of: issues.map { ($0.identifier, $0.id) })
            switch await update(names, in: tracker, covering: pinIDs, as: reviewed) {
            case .updated(let notice): linearNotice = notice
            case .failed(let reason): errorMessage = reason
            case nil: if Task.isCancelled { linearNotice = Self.stoppedNotice }
            }
        }
    }

    /// Updates only issues whose highlights were all rewritten. The others may hold something nobody has looked at, so
    /// they wait for the user to click.
    private func updateIssuesAfterRewritingAll(askedAt revision: Int) {
        let rewritten = IssueTracker.allCases.compactMap { tracker -> RewrittenPins? in
            guard !session.pins.isEmpty else { return didRewriteSessionText ? (tracker, nil) : nil }
            let issues = session.linked(to: tracker).filedIssues().filter { $0.pins.allSatisfy { rewrittenPinIDs.contains($0.id) } }
            return issues.isEmpty ? nil : (tracker, issues.flatMap(\.pins).map(\.id))
        }
        updateIssuesAfterRewrite(of: rewritten, askedAt: revision)
    }

    /// Highlights whose issues in one place can be updated. Nil for the issue of the walkthrough.
    private typealias RewrittenPins = (tracker: IssueTracker, pinIDs: [PinItem.ID]?)

    /// Brings the issues of what the user just had rewritten up to date, unless they went on editing or left.
    private func updateIssuesAfterRewrite(of rewritten: [RewrittenPins], askedAt revision: Int) {
        guard revision == reviewRevision, !rewritten.isEmpty else { return }
        queueLinearWork(.automaticUpdate) { [self] in
            guard revision == reviewRevision, await saveEdits(), revision == reviewRevision, !Task.isCancelled else { return }
            defer { isUpdatingLinear = false }
            var notices: [String] = []
            for (tracker, pinIDs) in rewritten {
                let issues = session.linked(to: tracker).linearIssueIdentifiers(covering: pinIDs)
                guard !issues.isEmpty else { continue }
                isUpdatingLinear = true
                let outcome = await update(issues, in: tracker, covering: pinIDs, as: session)
                guard revision == reviewRevision, !Task.isCancelled else { return }
                switch outcome {
                case .updated(let notice): notices.append(notice)
                case .failed(let reason): notices.append("Rewritten — " + reason.prefix(1).lowercased() + reason.dropFirst())
                case nil: break
                }
            }
            if !notices.isEmpty { linearNotice = notices.joined(separator: "\n") }
        }
    }

    /// Both to be shown, naming the issues.
    private enum UpdateOutcome { case updated(String), failed(String) }

    /// Nil when there was nothing to update or it was cancelled.
    private func update(
        _ issues: [String], in tracker: IssueTracker, covering pinIDs: [PinItem.ID]?, as reviewed: QASession
    ) async -> UpdateOutcome? {
        do {
            let send = tracker == .linear ? actions.onUpdateInLinear : actions.onUpdateInGitHub
            let updated = try await send(reviewed, pinIDs)
            guard !updated.isEmpty, !Task.isCancelled else { return nil }
            return .updated("Updated \(updated.count == 1 ? updated[0].identifier : "\(updated.count) issues") in \(tracker.name)")
        } catch {
            if Task.isCancelled || error is CancellationError { return nil }
            return switch error as? NitError {
            case .linearUpdateFailed, .linearCommentsOutdated: .failed(error.localizedDescription)
            default: .failed("Couldn’t update \(issues.joined(separator: ", ")): \(error.localizedDescription)")
            }
        }
    }

    @discardableResult
    private func queueLinearWork(_ kind: IssueWork.Kind, _ work: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let previous = lastLinearWork
        let task = actions.issueWork.start(kind, for: session) {
            await previous?.value
            await work()
        }
        lastLinearWork = task
        return task
    }

    /// For when something of this session may no longer be sent, also by a review of it that is closed since.
    private func cancelLinearWork(where isCancelled: (IssueWork.Kind) -> Bool = { _ in true }) {
        let isStopped = actions.issueWork.cancel { $0.sessionID == session.id && isCancelled($0.kind) }
        // What was started here says so itself once it has ended.
        if isStopped, !isShipping, !isUpdatingLinear { linearNotice = Self.stoppedNotice }
    }

    /// What the user sees right now, for an export of `ids`. Their rewrites stop, and every one by a cloud service, so
    /// what is exported is also what stays in the window.
    private func freeze(_ ids: [PinItem.ID]) -> QASession {
        cancelCloudRewrites()
        withdrawPolish(of: Set(ids))
        return session
    }

    /// Takes only the issue links, keeping edits typed meanwhile. Call it directly to show links from a ship that
    /// failed partway.
    public func applyLinearLinks(from shipped: QASession) {
        session.walkthroughIssueIdentifier = shipped.walkthroughIssueIdentifier
        session.walkthroughIssueURL = shipped.walkthroughIssueURL
        session.walkthroughLinearIssueID = shipped.walkthroughLinearIssueID
        session.githubIssueNumber = shipped.githubIssueNumber
        session.githubIssueURL = shipped.githubIssueURL
        session.githubIssueRepo = shipped.githubIssueRepo
        session.githubIncludesWalkthrough = shipped.githubIncludesWalkthrough
        for pin in shipped.pins {
            guard let index = session.pins.firstIndex(where: { $0.id == pin.id }) else { continue }
            if pin.githubIssueNumber != nil {
                session.pins[index].githubIssueNumber = pin.githubIssueNumber
                session.pins[index].githubIssueURL = pin.githubIssueURL
                session.pins[index].githubIssueRepo = pin.githubIssueRepo
                session.pins[index].githubIncludesWalkthrough = pin.githubIncludesWalkthrough
            }
            guard pin.linearIssueIdentifier != nil else { continue }
            session.pins[index].linearIssueIdentifier = pin.linearIssueIdentifier
            session.pins[index].linearIssueURL = pin.linearIssueURL
            session.pins[index].linearIssueID = pin.linearIssueID
            session.pins[index].linearIncludesWalkthrough = pin.linearIncludesWalkthrough
        }
    }

    func openFolder() { actions.onOpenFolder() }

    func fileURL(_ relativePath: String?) -> URL? {
        relativePath.flatMap { SessionStore.safeAssetURL(relativePath: $0, in: directory) }
    }
}

// MARK: - Window

/// Owns the single review window. It closes, or shows another session, only once its edits are saved or the user gives
/// them up; closing releases its images.
@MainActor
public final class SessionReviewWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    public internal(set) var model: SessionReviewModel? {
        didSet { if oldValue !== model { oldValue?.cancelPolishing() } }
    }
    /// Called after the window closes and its edits are saved, e.g. to refresh the menubar's session list.
    public var onClose: (() -> Void)?
    /// Saving everything before the window closes or the session changes. Whoever asks meanwhile joins.
    private var finishing: Task<Bool, Never>?
    /// Told why saving failed, returns whether to give up the edits. Nil asks in the window.
    var confirmDiscard: ((String) async -> Bool)?
    /// Puts the window on screen. Tests keep it off.
    var present: (NSWindow) -> Void = { $0.bringToFront() }

    public override init() {
        super.init()
    }

    /// Brings the window forward if it already shows `sessionID`, keeping its unsaved edits. Returns whether it did.
    public func reveal(sessionID: String) -> Bool {
        guard let window, model?.session.id == sessionID else { return false }
        present(window)
        return true
    }

    /// Saves what was edited here. Returns whether the window may go: everything is on disk, or the user gave up what
    /// couldn't be saved. Otherwise the window stays, with the edits and the reason in it.
    public func finishEditing() async -> Bool {
        while let model {
            model.cancelPolishing()
            guard await (finishing ?? finish(model)).value else { return false }
            // Or something was typed or deleted in the moment until this went on.
            if model.isSettled { break }
        }
        return true
    }

    private func finish(_ model: SessionReviewModel) -> Task<Bool, Never> {
        let task = Task {
            defer { finishing = nil }
            if await model.finishEditing() { return true }
            window?.bringToFront()
            let reason = model.errorMessage ?? "Try again in a moment."
            let isGivenUp = if let confirmDiscard { await confirmDiscard(reason) } else { await askToDiscard(reason) }
            if isGivenUp { model.giveUpEdits() }
            return isGivenUp
        }
        finishing = task
        return task
    }

    private func askToDiscard(_ reason: String) async -> Bool {
        guard let window else { return false }
        let alert = NSAlert()
        alert.messageText = "Your edits couldn’t be saved"
        alert.informativeText = reason
        alert.addButton(withTitle: "Keep Editing")
        alert.addButton(withTitle: "Discard Edits").hasDestructiveAction = true
        return await alert.beginSheetModal(for: window) == .alertSecondButtonReturn
    }

    /// Opens the window, or swaps the session shown if it is already open. Call `finishEditing()` first.
    func show(
        session: QASession,
        directory: URL,
        totalBytes: Int,
        groupIssues: Bool,
        pinShortcut: String = HotKeyBindings().pinIssue.displayString,
        actions: SessionReviewActions,
        polisher: (any TicketPolishing)? = nil,
        writer: CloudTicketSynthesizer? = nil,
        isTranscribing: Bool = false,
        notice: String? = nil
    ) {
        let model = SessionReviewModel(
            session: session,
            directory: directory,
            totalBytes: totalBytes,
            groupIssues: groupIssues,
            actions: actions,
            polisher: polisher,
            isTranscribing: isTranscribing,
            notice: notice
        )
        model.writer = writer
        self.model = model

        let window = window ?? makeWindow()
        self.window = window
        let host = NSHostingView(rootView: SessionReviewView(model: model, pinShortcut: pinShortcut).id(session.id))
        host.sizingOptions = []
        window.contentView = host
        present(window)
    }

    /// Closes without saving.
    public func close() { window?.close() }

    public func windowShouldClose(_ sender: NSWindow) -> Bool {
        Task { if await finishEditing() { close() } }
        return false
    }

    private func makeWindow() -> NSWindow {
        let window = EditableWindow.onCanvas(
            title: "Renn Review",
            size: NSSize(width: 1000, height: 700),
            minSize: NSSize(width: 820, height: 540),
            styleMask: [.resizable, .miniaturizable]
        )
        window.delegate = self
        window.center()
        window.setFrameAutosaveName("RennReview")
        return window
    }

    public func windowWillClose(_ notification: Notification) {
        window?.contentView = nil
        window?.delegate = nil
        window = nil
        model = nil
        DiskImage.cache.removeAllObjects()
        onClose?()
    }
}

// MARK: - Root view

public struct SessionReviewView: View {
    @ObservedObject private var model: SessionReviewModel
    private let pinShortcut: String
    @State private var pinPendingDeletion: PinItem?

    public init(model: SessionReviewModel, pinShortcut: String = HotKeyBindings().pinIssue.displayString) {
        self.model = model
        self.pinShortcut = pinShortcut
    }

    public var body: some View {
        HStack(spacing: 0) {
            PinRail(model: model, onDelete: { pinPendingDeletion = $0 })
                .frame(width: 260)
                .background(SidebarBackground())

            RowDivider(isVertical: true).ignoresSafeArea()

            VStack(spacing: 0) {
                if let pin = model.selectedPin {
                    PinDetail(model: model, pin: pin, onDelete: { pinPendingDeletion = pin }).id(pin.id)
                } else {
                    DetailHeader(title: "Walkthrough", help: "") {
                        MoreMenu {
                            if model.canRewriteAll {
                                Button("Rewrite All", action: model.rewriteAll)
                                    .disabled(model.isRewriting)
                                    .help("Rewrite the title and every dictated pin with \(model.writerName). What you wrote yourself stays.")
                            }
                            Button("Open Folder", action: model.openFolder)
                        }
                    }
                    WalkthroughView(model: model, pinShortcut: pinShortcut)
                }
                RowDivider()
                ReviewActionBar(model: model)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(NitTheme.canvas.ignoresSafeArea())
        }
        .font(.system(size: 13))
        .foregroundStyle(NitTheme.ink)
        .tint(NitTheme.control)
        .confirmationDialog(
            "Delete “\(pinPendingDeletion?.displayTitle ?? "")”?",
            isPresented: Binding(get: { pinPendingDeletion != nil }, set: { if !$0 { pinPendingDeletion = nil } }),
            presenting: pinPendingDeletion
        ) { pin in
            Button("Delete", role: .destructive) { model.delete(pin.id) }
        } message: { _ in
            Text("Its screenshots are deleted from disk too.")
        }
    }
}

// MARK: - Pin rail

private struct PinRail: View {
    @ObservedObject var model: SessionReviewModel
    let onDelete: (PinItem) -> Void
    @FocusState private var isFocused: Bool
    private static let walkthroughID = "walkthrough"

    private static func issues(_ identifiers: [String?]) -> String? {
        let identifiers = identifiers.compactMap(\.self)
        return identifiers.isEmpty ? nil : identifiers.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(NitTheme.relativeDate(model.session.startedAt))
                        .font(.system(size: 14, weight: .semibold))
                    Spacer(minLength: 0)
                    if model.isTranscribing || model.isRewriting {
                        Text(model.isTranscribing ? "Transcribing…" : "Rewriting…").font(.system(size: 12)).foregroundStyle(NitTheme.inkSecondary)
                    }
                }
                Text("\(NitTheme.pinCount(model.session.pins.count)) in \(NitTheme.clock(model.session.durationSeconds))")
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(NitTheme.inkSecondary)
                    .help(NitTheme.byteCount(model.totalBytes))
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 16)

            RowDivider()

            ScrollViewReader { scroll in
                ScrollView {
                    VStack(spacing: 2) {
                        WalkthroughRow(
                            hasVideo: model.session.videoPath != nil,
                            isSelected: model.selectedPinID == nil,
                            issue: Self.issues([
                                model.session.walkthroughIssueIdentifier, model.session.linked(to: .github).walkthroughIssueIdentifier,
                            ])
                        ) {
                            model.selectedPinID = nil
                            isFocused = true
                        }
                        .id(Self.walkthroughID)
                        ForEach(model.session.pins) { pin in
                            PinRow(
                                pin: pin,
                                thumbnailURL: model.fileURL(pin.croppedImagePath ?? pin.annotatedImagePath),
                                issue: Self.issues([pin.linearIssueIdentifier, pin.githubIssueNumber.map { "#\($0)" }]),
                                isSelected: pin.id == model.selectedPinID,
                                isIncluded: model.binding(pin.id, \.isSelectedForExport, default: true),
                                onSelect: {
                                    model.selectedPinID = pin.id
                                    isFocused = true
                                },
                                onDelete: { onDelete(pin) }
                            )
                            .id(pin.id)
                        }
                    }
                    .padding(8)
                }
                .focusable()
                .focusEffectDisabled()
                .focused($isFocused)
                .onMoveCommand { direction in
                    model.moveSelection(by: direction == .up ? -1 : direction == .down ? 1 : 0)
                    if let id = model.selectedPinID { scroll.scrollTo(id) } else { scroll.scrollTo(Self.walkthroughID) }
                }
                .onDeleteCommand { model.selectedPin.map(onDelete) }
            }
        }
    }
}

/// The session itself, above its highlights.
private struct WalkthroughRow: View {
    let hasVideo: Bool
    let isSelected: Bool
    let issue: String?
    let onSelect: () -> Void

    var body: some View {
        HoverReader { isHovered in
            Button(action: onSelect) {
                HStack(spacing: 12) {
                    // Lines the icon up with the thumbnails below, which have a checkbox.
                    Toggle("", isOn: .constant(true)).toggleStyle(.checkbox).labelsHidden().hidden()
                    Image(systemName: hasVideo ? "play.fill" : "waveform")
                        .font(.system(size: 12))
                        .foregroundStyle(NitTheme.inkSecondary)
                        .frame(width: 56, height: 40)
                        .background(NitTheme.selection, in: .rect(cornerRadius: 6, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Walkthrough").font(.system(size: 12.5, weight: .medium))
                        if let issue {
                            Text(issue).font(.system(size: 11)).foregroundStyle(NitTheme.inkSecondary)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(8)
                .background { SidebarRowBackground(isSelected: isSelected, isHovered: isHovered) }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Walkthrough")
            .accessibilityAddTraits(isSelected ? .isSelected : [])
        }
    }
}

private struct PinRow: View {
    let pin: PinItem
    let thumbnailURL: URL?
    let issue: String?
    let isSelected: Bool
    @Binding var isIncluded: Bool
    let onSelect: () -> Void
    let onDelete: () -> Void

    var body: some View {
        HoverReader { isHovered in
            HStack(spacing: 12) {
                Toggle("Include “\(pin.displayTitle)”", isOn: $isIncluded)
                    .toggleStyle(.checkbox)
                    .labelsHidden()
                    .help("Include when copying and shipping")

                Button(action: onSelect) {
                    HStack(spacing: 12) {
                        DiskImage(url: thumbnailURL, maxPixelSize: 160, contentMode: .fill)
                            .frame(width: 56, height: 40)
                            .background(NitTheme.mat)
                            .clipShape(.rect(cornerRadius: 6, style: .continuous))
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(pin.displayTitle)
                                .font(.system(size: 12.5, weight: .medium))
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                            Text(issue ?? pin.type.shortLabel)
                                .font(.system(size: 11))
                                .foregroundStyle(NitTheme.inkSecondary)
                        }
                        Spacer(minLength: 0)
                    }
                    .opacity(isIncluded ? 1 : 0.5)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
            .padding(8)
            .background { SidebarRowBackground(isSelected: isSelected, isHovered: isHovered) }
        }
        .contextMenu { Button("Delete", role: .destructive, action: onDelete) }
    }
}

// MARK: - Detail

private struct PinHeader: View {
    @ObservedObject var model: SessionReviewModel
    let pin: PinItem
    /// Nil when it is already there.
    let onAddExpected: (() -> Void)?
    let onDelete: () -> Void
    @State private var didCopy = false

    var body: some View {
        DetailHeader(
            title: pin.placeTitle,
            help: pin.createdAt.formatted(date: .abbreviated, time: .standard)
        ) {
            if let rewriteStatus {
                Text(rewriteStatus)
                    .font(.system(size: 12))
                    .foregroundStyle(NitTheme.inkSecondary)
                    .padding(.trailing, 6)
                    .help(model.rewriteNotice ?? "")
            }
            Button(action: copy) {
                // Both labels take up the space, so the button keeps its width.
                ZStack {
                    HeaderLabel("Copy").opacity(didCopy ? 0 : 1)
                    HeaderLabel("Copied").opacity(didCopy ? 1 : 0)
                }
            }
            .buttonStyle(TactileButtonStyle(.ghost, fontSize: 12))
            .accessibilityLabel(didCopy ? "Copied" : "Copy")
            .help(model.isTranscribing ? "Ready once what you said is transcribed" : "Copy only this pin")
            .disabled(model.isTranscribing)
            Button(action: onDelete) { HeaderLabel("Delete") }
                .buttonStyle(TactileButtonStyle(.destructive, fontSize: 12))
                .help("Delete this pin")
            MoreMenu {
                if model.canPolish, !(pin.spokenText ?? pin.note).isEmpty {
                    Button("Rewrite") { model.polish(pin.id) }
                        .disabled(model.isPolishing(pin.id))
                        .help("Rewrite this pin with \(model.writerName)")
                }
                if let onAddExpected { Button("Add Expected Behavior", action: onAddExpected) }
                Button("Open Folder", action: model.openFolder)
            }
        }
    }

    private var rewriteStatus: String? {
        model.isPolishing(pin.id) ? "Rewriting…" : model.failedPolishID == pin.id ? "Couldn’t rewrite" : nil
    }

    private func copy() {
        let copying = model.copyPin(pin.id)
        Task {
            guard await copying.value else { return }
            didCopy = true
            try? await Task.sleep(for: .seconds(2))
            didCopy = false
        }
    }
}

private struct DetailHeader<Buttons: View>: View {
    let title: String
    let help: String
    @ViewBuilder let buttons: Buttons

    var body: some View {
        HStack(spacing: 4) {
            Text(title)
                .font(.system(size: 12))
                .foregroundStyle(NitTheme.inkSecondary)
                .lineLimit(1)
                .help(help)
            Spacer(minLength: 12)
            buttons
        }
        .padding(.leading, 24)
        .padding(.trailing, 14)
        .frame(height: 32)
    }
}

/// What is only needed now and then.
private struct MoreMenu<Items: View>: View {
    @ViewBuilder let items: Items

    var body: some View {
        Menu { items } label: { Image(systemName: "ellipsis").accessibilityLabel("More") }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(IconButtonStyle(size: 28))
            .fixedSize()
            .help("More")
    }
}

private struct HeaderLabel: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View { Text(text).padding(.horizontal, 10).frame(height: 28) }
}

private struct PinDetail: View {
    @ObservedObject var model: SessionReviewModel
    let pin: PinItem
    let onDelete: () -> Void

    private enum Field { case note, expected }
    @FocusState private var focusedField: Field?
    /// Set for as long as this pin is open, so clearing the field doesn't remove it mid-edit.
    @State private var showsExpected: Bool
    /// Nil when it can't be read.
    @State private var memory: HighlightMemory? = HighlightMemory()
    @State private var hasLookedUpMemory = false
    @State private var isChangingRule = false

    init(model: SessionReviewModel, pin: PinItem, onDelete: @escaping () -> Void) {
        self.model = model
        self.pin = pin
        self.onDelete = onDelete
        _showsExpected = State(initialValue: !pin.expectedBehavior.isEmpty)
    }

    var body: some View {
        VStack(spacing: 0) {
            PinHeader(model: model, pin: pin, onAddExpected: showsExpected ? nil : { addExpected() }, onDelete: onDelete)
            details
        }
    }

    private var details: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                VStack(alignment: .leading, spacing: 12) {
                    titleField
                    HStack(spacing: 8) {
                        typePicker
                        if let memory {
                            if memory.count > 0 { SeenBefore(memory: memory) }
                        } else {
                            Text("Memory unavailable")
                                .font(.system(size: 12))
                                .foregroundStyle(NitTheme.inkSecondary)
                                .help("Renn couldn’t look up earlier pins and rules")
                        }
                        if isInBoth {
                            Spacer(minLength: 4)
                            HStack(spacing: 12) { issueLinks }
                        }
                    }
                }
                if let notice = model.rewriteNotice, model.noticePinID == pin.id { Note(notice) }
                PinImageViewer(images: images)
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 16) {
                        field("Note", prompt: "What should change?", \.note, equals: .note)
                        if showsExpected {
                            field("Expected", prompt: "What should happen?", \.expectedBehavior, equals: .expected)
                        }
                    }
                    if !pin.ruleText.isEmpty { saveRuleButton.frame(maxWidth: .infinity, alignment: .trailing) }
                }
                if let transcript = MarkdownExporter.exportedRawVoice(of: pin) { rawVoice(transcript) }
                CapturedContext(model: model, pin: pin)
            }
            .padding(.horizontal, 24)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        // Right away when the pin opens, and from then on only once typing pauses.
        .task(id: pin.ruleText) {
            let pause: Duration = hasLookedUpMemory ? .milliseconds(350) : .zero
            hasLookedUpMemory = true
            do { memory = try await model.memory(of: pin, after: pause) } catch {}
        }
        // Until then, other words are not that rule.
        .onChange(of: pin.ruleText) { _, _ in memory?.ruleID = nil }
        // Polishing can fill it in while the pin is open.
        .onChange(of: pin.expectedBehavior) { _, expected in if !expected.isEmpty { showsExpected = true } }
    }

    private var titleField: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            TextField("Title", text: model.binding(pin.id, \.title, default: ""), prompt: Text(verbatim: ""))
                .textFieldStyle(.plain)
                .overlay(alignment: .leading) {
                    // A prompt is always grey on macOS, which makes the pin's name look disabled.
                    if pin.title.isEmpty {
                        Text(pin.displayTitle)
                            .lineLimit(1)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .font(.system(size: 20, weight: .semibold))
                .accessibilityLabel("Title")

            if !isInBoth { issueLinks }
        }
    }

    /// Links to two issues would leave no room for the title, so they move to the row below.
    private var isInBoth: Bool { pin.linearIssueURL != nil && pin.githubIssueURL != nil }

    @ViewBuilder
    private var issueLinks: some View {
        issueLinks(.linear, pin.linearIssueIdentifier, pin.linearIssueURL)
        issueLinks(.github, pin.githubIssueNumber.map { "#\($0)" }, pin.githubIssueURL)
    }

    @ViewBuilder
    private func issueLinks(_ tracker: IssueTracker, _ identifier: String?, _ url: String?) -> some View {
        if let identifier, let url = url.flatMap(URL.init(string:)) {
            HStack(spacing: 12) {
                IssueLink(identifier: identifier, url: url, tracker: tracker)
                CopyIssueLinksButton(model: model, issues: [(identifier, url)])
            }
        }
    }

    private var typePicker: some View {
        Menu {
            ForEach(PinType.allCases, id: \.self) { type in
                Toggle(type.label, isOn: Binding { pin.type == type } set: { _ in model.chooseType(type, for: pin.id) })
            }
        } label: {
            HStack(spacing: 5) {
                Text(pin.type.shortLabel)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)).foregroundStyle(NitTheme.inkSecondary)
            }
            .padding(.horizontal, 10)
            .frame(height: 24)
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(TactileButtonStyle(.quiet, fontSize: 12))
        .fixedSize()
        .accessibilityLabel("Type, \(pin.type.label)")
    }

    private func addExpected() {
        showsExpected = true
        // The field exists only after this update.
        Task { focusedField = .expected }
    }

    private var isRule: Bool { memory?.ruleID != nil }

    private var saveRuleButton: some View {
        Button {
            isChangingRule = true
            Task {
                let text = pin.ruleText
                let ruleID = await model.toggleRule(memory?.ruleID, from: pin)
                // Typed into meanwhile, it is no longer that rule.
                if text == model.session.pins.first(where: { $0.id == pin.id })?.ruleText { memory?.ruleID = ruleID }
                isChangingRule = false
            }
        } label: {
            Text(isRule ? "Saved as rule" : "Save as rule").padding(.horizontal, 10).frame(height: 24)
        }
        .buttonStyle(TactileButtonStyle(.ghost, fontSize: 12))
        .disabled(isChangingRule || memory == nil)
        .accessibilityLabel(isRule ? "Remove rule" : "Save as rule")
        .help(isRule ? "Click to remove this rule" : "Your AI apps follow the rules of a project whenever they work on it")
        // Lines the label up with the field above.
        .padding(.trailing, -10)
    }

    /// Visible whenever it is exported, because it goes out word for word.
    private func rawVoice(_ transcript: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                FieldLabel("Raw voice, exported with this pin")
                Spacer(minLength: 8)
                Button { model.removeRawVoice(pin.id) } label: {
                    Text("Remove").padding(.horizontal, 10).frame(height: 24)
                }
                .buttonStyle(TactileButtonStyle(.ghost, fontSize: 12))
                .help("Stop exporting the word-for-word transcript; your note stays")
            }
            Text(transcript)
                .textSelection(.enabled)
                .lineSpacing(3)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var images: [PinImage] {
        [("Annotated", pin.annotatedImagePath), ("Crop", pin.croppedImagePath), ("Before", pin.beforeKeyframePath)]
            .compactMap { label, path in model.fileURL(path).map { PinImage(label: label, url: $0) } }
    }

    private func field(
        _ label: String,
        prompt: String,
        _ keyPath: WritableKeyPath<PinItem, String>,
        equals focusTag: Field
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            FieldLabel(label)
            TextField(prompt, text: model.binding(pin.id, keyPath, default: ""), axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(3...12)
                .focused($focusedField, equals: focusTag)
                .padding(12)
                .background { Well(fill: NitTheme.card, isFocused: focusedField == focusTag) }
                .accessibilityLabel(label)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One quiet line, with the earlier pins a click away.
private struct SeenBefore: View {
    let memory: HighlightMemory
    @State private var showsEarlier = false

    var body: some View {
        Button { showsEarlier = true } label: {
            Text("\(memory.count) earlier \(memory.count == 1 ? "pin" : "pins") \(memory.place)")
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.horizontal, 10)
                .frame(height: 24)
        }
        .buttonStyle(TactileButtonStyle(.ghost, fontSize: 12))
        .popover(isPresented: $showsEarlier, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(memory.earlier.enumerated()), id: \.offset) { _, pin in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(pin.title).lineLimit(2)
                        Text(pin.date.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(NitTheme.inkSecondary)
                    }
                }
                if memory.count > memory.earlier.count {
                    Text("and \(memory.count - memory.earlier.count) more").foregroundStyle(NitTheme.inkSecondary)
                }
            }
            .font(.system(size: 12))
            .foregroundStyle(NitTheme.ink)
            .padding(14)
            .frame(width: 280, alignment: .leading)
        }
    }
}

struct FieldLabel: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(NitTheme.inkSecondary)
    }
}

private struct PinImage: Hashable {
    let label: String
    let url: URL
}

/// The screenshot lying on a recessed stage, with a tab for each view of it.
private struct PinImageViewer: View {
    let images: [PinImage]
    @State private var selected: PinImage?

    private var current: PinImage? { selected ?? images.first }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let current {
                HStack(spacing: 16) {
                    ForEach(images, id: \.self) { image in tab(image, isActive: image == current) }
                    Spacer()
                    Button("Open full size", systemImage: "arrow.up.left.and.arrow.down.right") {
                        NSWorkspace.shared.open(current.url)
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(IconButtonStyle(size: 28))
                    .help("Open full size")
                }
            }
            DiskImage(url: current?.url, maxPixelSize: 1600, contentMode: .fit, isLifted: true)
                .padding(20)
                .frame(maxWidth: .infinity)
                .containerRelativeFrame(.vertical) { height, _ in min(max(height * 0.5, 210), 500) }
                .background { Well(fill: NitTheme.mat, cornerRadius: NitTheme.cardRadius, depth: 3) }
                .accessibilityLabel("\(current?.label ?? "Missing") screenshot")
        }
    }

    private func tab(_ image: PinImage, isActive: Bool) -> some View {
        HoverReader { isHovered in
            Button { selected = image } label: {
                Text(image.label)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(isActive || isHovered ? NitTheme.ink : NitTheme.inkSecondary)
                    .frame(height: 30)
                    .overlay(alignment: .bottom) {
                        if isActive || isHovered {
                            Capsule().fill(isActive ? NitTheme.ink : NitTheme.divider).frame(height: 2)
                        }
                    }
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }
}

private struct IssueLink: View {
    let identifier: String
    let url: URL
    let tracker: IssueTracker

    var body: some View {
        HoverReader { isHovered in
            Link(destination: url) {
                HStack(spacing: 4) {
                    Text(identifier).monospacedDigit()
                    Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .semibold))
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(isHovered ? NitTheme.ink : NitTheme.inkSecondary)
                .contentShape(.rect)
            }
        }
        .fixedSize()
        .help("Open \(identifier) in \(tracker.name)")
    }
}

private struct CopyIssueLinksButton: View {
    let model: SessionReviewModel
    let issues: [(identifier: String, url: URL)]
    @State private var didCopy = false

    private var title: String { issues.count == 1 ? "Copy \(issues[0].identifier)" : "Copy \(issues.count) Links" }

    var body: some View {
        HoverReader { isHovered in
            Button(action: copy) {
                // Both labels take up the space, so the button keeps its width.
                ZStack(alignment: .leading) {
                    Text(title).monospacedDigit().opacity(didCopy ? 0 : 1)
                    if didCopy { Text("Copied") }
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(isHovered ? NitTheme.ink : NitTheme.inkSecondary)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
        .fixedSize()
        .accessibilityLabel(didCopy ? "Copied" : title)
        .help(issues.count == 1 ? "Copy the issue number and link" : "Copy every issue number and link")
    }

    private func copy() {
        guard model.copyText(SessionReviewModel.linkText(for: issues)) else { return }
        didCopy = true
        Task {
            try? await Task.sleep(for: .seconds(2))
            didCopy = false
        }
    }
}

private struct CapturedContext: View {
    let model: SessionReviewModel
    let pin: PinItem
    @State private var didCopyURL = false

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            group("Where") {
                if let url = pin.url {
                    row("Page") {
                        Group {
                            if let destination = URL(string: url) {
                                Link(url, destination: destination).foregroundStyle(NitTheme.ink)
                            } else {
                                Text(url)
                            }
                        }
                        .lineLimit(1)
                        .truncationMode(.middle)
                        Button("Copy URL", systemImage: didCopyURL ? "checkmark" : "doc.on.doc") { copy(url) }
                            .labelStyle(.iconOnly)
                            .buttonStyle(IconButtonStyle(size: 22))
                            .help("Copy URL")
                    }
                }
                row("App") { Text(pin.appName).textSelection(.enabled) }
                if let title = pin.windowTitle, !title.isEmpty {
                    row("Window") { Text(title).lineLimit(2).textSelection(.enabled) }
                }
                if let hint = pin.componentHint {
                    row("Component", onRemove: { model.removeComponentHint(from: pin.id) }) {
                        Text(hint).lineLimit(2).textSelection(.enabled)
                    }
                }
            }
            // Exported with the pin, so shown before it is shared.
            if !pin.consoleErrors.isEmpty {
                group("Console errors") {
                    ForEach(Array(pin.consoleErrors.enumerated()), id: \.offset) { offset, message in
                        row("\(offset + 1)", onRemove: { model.removeConsoleError(at: offset, from: pin.id) }) {
                            Text(message).lineLimit(4).textSelection(.enabled).help(message)
                        }
                    }
                }
            }
            if !pin.failedRequests.isEmpty {
                group("Failed requests") {
                    ForEach(Array(pin.failedRequests.enumerated()), id: \.offset) { offset, request in
                        row(
                            request.statusCode.map(String.init) ?? "Failed",
                            onRemove: { model.removeFailedRequest(at: offset, from: pin.id) }
                        ) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(request.method) \(request.url)").lineLimit(2).help(request.url)
                                if let snippet = request.snippet, !snippet.isEmpty {
                                    Text(snippet).foregroundStyle(NitTheme.inkSecondary)
                                }
                            }
                            .textSelection(.enabled)
                        }
                    }
                }
            }
            if !pin.reproSteps.isEmpty {
                group("Steps before this pin") {
                    ForEach(pin.reproSteps) { step in
                        row(step.timestamp.formatted(.dateTime.hour().minute().second())) {
                            Text(step.summary).textSelection(.enabled)
                        }
                    }
                }
            }
        }
    }

    private func group<Rows: View>(_ title: String, @ViewBuilder rows: () -> Rows) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            FieldLabel(title)
            VStack(spacing: 0) { rows() }
                // Cuts off the divider above the first row.
                .padding(.top, -1)
                .clipped()
                .modifier(CardChrome())
        }
    }

    /// - Parameter onRemove: For what the page reported, which may be private: takes it out of the pin and every export.
    private func row<Content: View>(
        _ label: String,
        onRemove: (() -> Void)? = nil,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(spacing: 0) {
            RowDivider()
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(label)
                    .monospacedDigit()
                    .foregroundStyle(NitTheme.inkSecondary)
                    .frame(width: 88, alignment: .leading)
                content()
                Spacer(minLength: 0)
                if let onRemove {
                    Button("Remove from this pin", systemImage: "xmark", action: onRemove)
                        .labelStyle(.iconOnly)
                        .buttonStyle(IconButtonStyle(size: 22))
                        .help("Remove from this pin")
                }
            }
            .font(.system(size: 12.5))
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .frame(minHeight: 36)
        }
    }

    private func copy(_ url: String) {
        guard model.copyText(url) else { return }
        didCopyURL = true
        Task {
            try? await Task.sleep(for: .seconds(2))
            didCopyURL = false
        }
    }
}

/// Decodes off the main thread at display size into a small shared cache, so the window never holds more than a
/// few downscaled bitmaps, and none once it closes. Leaving the view or changing its image cancels the decode.
private struct DiskImage: View {
    @MainActor static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.totalCostLimit = 24 * 1024 * 1024
        return cache
    }()

    let url: URL?
    let maxPixelSize: Int
    let contentMode: ContentMode
    /// Gives the picture itself an edge and a shadow, so it stands out on a page of its own color.
    var isLifted = false

    @State private var image: NSImage?
    @State private var didFail = false

    var body: some View {
        ZStack {
            if let image {
                let picture = Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: contentMode)
                if isLifted {
                    let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
                    picture
                        .clipShape(shape)
                        .background { Lifted(fill: NitTheme.mat, cornerRadius: 5, height: 10) }
                        .overlay { shape.strokeBorder(NitTheme.pictureEdge, lineWidth: 1) }
                } else {
                    picture
                }
            } else if didFail {
                Image(systemName: "photo.badge.exclamationmark").foregroundStyle(NitTheme.inkSecondary)
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
        .task(id: url) {
            image = nil
            didFail = false
            guard let url else { return didFail = true }
            let key = "\(maxPixelSize)|\(url.path)" as NSString
            if let cached = Self.cache.object(forKey: key) { return image = cached }
            let decoded = await Self.decode(url, maxPixelSize: maxPixelSize)
            guard !Task.isCancelled else { return }
            guard let decoded else { return didFail = true }
            let loaded = NSImage(cgImage: decoded, size: NSSize(width: decoded.width, height: decoded.height))
            Self.cache.setObject(loaded, forKey: key, cost: decoded.bytesPerRow * decoded.height)
            image = loaded
        }
        .onDisappear { image = nil }
    }

    private nonisolated static func decode(_ url: URL, maxPixelSize: Int) async -> CGImage? {
        let work = Task.detached(priority: .userInitiated) { () -> CGImage? in
            guard !Task.isCancelled,
                  let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
            else { return nil }
            return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            ] as CFDictionary)
        }
        return await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
    }
}

// MARK: - Action bar

private struct ReviewActionBar: View {
    @ObservedObject var model: SessionReviewModel
    /// What was just copied. Kept apart from the selection, which may change while this shows.
    @State private var copied: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let message = model.errorMessage { InlineError(message: message) }
            if let notice = model.linearNotice { Note(notice) }
            let filed = IssueTracker.allCases.map { (tracker: $0, issues: model.issues(in: $0)) }.filter { !$0.issues.isEmpty }
            if !filed.isEmpty {
                HStack(spacing: 12) {
                    ScrollView(.horizontal) {
                        HStack(spacing: 12) {
                            ForEach(filed, id: \.tracker) { tracker, issues in
                                FieldLabel("In \(tracker.name)")
                                ForEach(issues, id: \.url) {
                                    IssueLink(identifier: $0.identifier, url: $0.url, tracker: tracker)
                                }
                            }
                        }
                    }
                    .scrollIndicators(.never)
                    // Outside the scroll view, so many issues never push it out of sight.
                    CopyIssueLinksButton(model: model, issues: filed.flatMap(\.issues))
                }
            }
            HStack(spacing: 8) {
                if model.selectedCount > 0 {
                    Toggle("Group into one issue", isOn: $model.groupIssues)
                        .toggleStyle(.checkbox)
                        .font(.system(size: 12.5))
                        .disabled(model.isShipping || model.isUpdatingLinear)
                        .help(model.session.exportsWalkthrough
                            ? "Ship the walkthrough and every pin as a single issue"
                            : "Ship the checked pins as a single issue")
                }
                Spacer(minLength: 12)
                shipButton
                copyButton
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
    }

    private var isBusy: Bool { model.isShipping || model.isUpdatingLinear }

    private func canSend(to tracker: IssueTracker) -> Bool { model.canShip(to: tracker) || model.canUpdate(in: tracker) }

    private func send(to tracker: IssueTracker) {
        if model.canUpdate(in: tracker) { model.updateIssues(in: tracker) } else { model.ship(to: tracker) }
    }

    /// One button. With a choice of where to, it opens a menu, since two would crowd the smallest window.
    @ViewBuilder
    private var shipButton: some View {
        if model.trackers.count == 1, let tracker = model.trackers.first {
            Button { send(to: tracker) } label: { shipLabel(model.shipTitle(for: tracker)) }
                .buttonStyle(TactileButtonStyle(.quiet, fontSize: 13))
                .disabled(isBusy || !canSend(to: tracker))
                .fixedSize()
                .help(shipHelp(for: tracker))
        } else {
            Menu {
                ForEach(model.trackers, id: \.self) { tracker in
                    Button(model.shipTitle(for: tracker)) { send(to: tracker) }.disabled(!canSend(to: tracker))
                }
            } label: {
                shipLabel(model.trackers.contains(where: model.canShip) ? "Ship to…" : "Update…")
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(TactileButtonStyle(.quiet, fontSize: 13))
            .disabled(isBusy || !model.trackers.contains(where: canSend))
            .fixedSize()
            .help(model.trackers.contains(where: canSend) ? "Choose Linear or GitHub" : shipHelp(for: .linear))
        }
    }

    private func shipLabel(_ title: String) -> some View {
        HStack(spacing: 8) {
            if isBusy {
                ProgressView().controlSize(.small)
                Text(model.isShipping ? "Shipping…" : "Updating…")
            } else {
                Text(title).monospacedDigit()
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 34)
    }

    private func shipHelp(for tracker: IssueTracker) -> String {
        if model.canShip(to: tracker) { return "Create \(tracker.name) issues" }
        if model.canUpdate(in: tracker) { return "Rewrite what is already in \(tracker.name) with what you see here" }
        if model.isTranscribing { return "Ready once what you said is transcribed" }
        return model.session.pins.isEmpty ? "There is nothing to ship" : "Check a pin to ship it"
    }

    private var copyTitle: String { model.isTranscribing ? "Transcribing…" : "Copy \(model.copySubject)" }

    private var copyButton: some View {
        Button {
            let subject = model.copySubject
            let copying = model.copyBrief()
            Task {
                guard await copying.value else { return }
                copied = "Copied \(subject)"
                try? await Task.sleep(for: .seconds(2))
                copied = nil
            }
        } label: {
            // Both labels take up the space, so the button keeps its width.
            ZStack {
                HStack(spacing: 8) {
                    Text(copyTitle).monospacedDigit()
                    ShortcutBadge("⌘⇧C", fontSize: 11, opacity: 0.6)
                }
                .opacity(copied == nil ? 1 : 0)
                if let copied {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold))
                        Text(copied).monospacedDigit()
                    }
                }
            }
            .padding(.horizontal, 16)
            .frame(height: 34)
        }
        .buttonStyle(TactileButtonStyle(.strong, fontSize: 13))
        .fixedSize()
        .keyboardShortcut("c", modifiers: [.command, .shift])
        .disabled(!model.canCopy)
        .accessibilityLabel(copied ?? copyTitle)
        .help(model.session.exportsWalkthrough
            ? "Copy the whole session for your AI agent"
            : "Copy only the checked pins for your AI agent")
    }
}
