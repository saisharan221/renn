import Carbon.HIToolbox
import CoreGraphics
import Foundation

public enum PinType: String, Codable, CaseIterable, Sendable {
    case bug, uxPolish, idea

    public var label: String {
        switch self {
        case .bug: "Bug"
        case .uxPolish: "UX Polish"
        case .idea: "Idea"
        }
    }
}

/// A rectangle in `0...1` image space with a **top-left** origin, independent of display scale.
public struct NormalizedRect: Codable, Equatable, Sendable {
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double

    /// Clamps to the unit square.
    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = min(max(x, 0), 1)
        self.y = min(max(y, 0), 1)
        self.width = min(max(x + width, 0), 1) - self.x
        self.height = min(max(y + height, 0), 1) - self.y
    }

    /// Normalizes a top-left-origin `rect` (any drag direction) against its container. Nil if `size` is empty.
    public init?(_ rect: CGRect, in size: CGSize) {
        guard size.width > 0, size.height > 0 else { return nil }
        self.init(
            x: rect.minX / size.width,
            y: rect.minY / size.height,
            width: rect.width / size.width,
            height: rect.height / size.height
        )
    }

    /// Top-left-origin rect scaled to `size` (pixels or points).
    public func rect(in size: CGSize) -> CGRect {
        CGRect(x: x * size.width, y: y * size.height, width: width * size.width, height: height * size.height)
    }
}

/// A point in `0...1` image space with a **top-left** origin, independent of display scale.
public struct NormalizedPoint: Codable, Equatable, Sendable {
    public let x: Double
    public let y: Double

    /// Clamps to the unit square.
    public init(x: Double, y: Double) {
        self.x = min(max(x, 0), 1)
        self.y = min(max(y, 0), 1)
    }

    /// Normalizes a top-left-origin `point` against its container. Nil if `size` is empty.
    public init?(_ point: CGPoint, in size: CGSize) {
        guard size.width > 0, size.height > 0 else { return nil }
        self.init(x: point.x / size.width, y: point.y / size.height)
    }

    /// Top-left-origin point scaled to `size` (pixels or points).
    public func point(in size: CGSize) -> CGPoint {
        CGPoint(x: x * size.width, y: y * size.height)
    }
}

/// One freehand pen stroke, in drawing order.
public struct SketchStroke: Codable, Equatable, Sendable {
    public let points: [NormalizedPoint]

    public init(points: [NormalizedPoint]) {
        self.points = points
    }
}

/// An arrow whose head is at `end`.
public struct ArrowAnnotation: Codable, Equatable, Sendable {
    public let start: NormalizedPoint
    public let end: NormalizedPoint

    public init(start: NormalizedPoint, end: NormalizedPoint) {
        self.start = start
        self.end = end
    }
}

/// Something said during a session, placed on its timeline.
public struct TranscriptSegment: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    /// Seconds from `QASession.startedAt` to the first word.
    public let offsetSeconds: TimeInterval
    public var text: String

    public init(id: UUID = UUID(), offsetSeconds: TimeInterval, text: String) {
        self.id = id
        self.offsetSeconds = offsetSeconds
        self.text = text
    }
}

/// How far what was said in a session has been turned into words. Saved together with those words.
public enum TranscriptionStatus: String, Codable, Sendable {
    /// Nothing was recorded.
    case none
    /// Recorded, and still to be read.
    case pending
    case completed
    /// Some of it couldn't be read.
    case partial
    /// None of it could be read.
    case failed

    /// For anyone reading the session. Nil when nothing is missing.
    var explanation: String? {
        switch self {
        case .none, .completed: nil
        case .pending: "Still being written. Read this session again in a moment."
        case .partial: "Incomplete. Some of what was said couldn’t be transcribed."
        case .failed: "Missing. What was said couldn’t be transcribed."
        }
    }
}

public enum ActionKind: String, Codable, Sendable {
    case click, rightClick, appSwitch, navigation, textEdit, pin
}

/// One step of the repro trail. `url` and text must already be scrubbed with `SecretRedactor`.
public struct ActionEvent: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public let timestamp: Date
    public let kind: ActionKind
    public let appName: String
    public let windowTitle: String?
    public let url: String?
    public let elementRole: String?
    public let elementTitle: String?
    public let summary: String

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        kind: ActionKind,
        appName: String,
        windowTitle: String? = nil,
        url: String? = nil,
        elementRole: String? = nil,
        elementTitle: String? = nil,
        summary: String
    ) {
        self.id = id
        self.timestamp = timestamp
        self.kind = kind
        self.appName = appName
        self.windowTitle = windowTitle
        self.url = url
        self.elementRole = elementRole
        self.elementTitle = elementTitle
        self.summary = summary
    }
}

public struct KeyframeRef: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public let timestamp: Date
    /// Relative to the session directory, e.g. `keyframes/kf-001.jpg`.
    public let relativePath: String
    public var appName: String
    public var url: String?
    public var isPinned: Bool
    public let byteSize: Int

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        relativePath: String,
        appName: String,
        url: String? = nil,
        isPinned: Bool = false,
        byteSize: Int
    ) {
        self.id = id
        self.timestamp = timestamp
        self.relativePath = relativePath
        self.appName = appName
        self.url = url
        self.isPinned = isPinned
        self.byteSize = byteSize
    }
}

/// A request the page made that failed, reported by the web bridge.
public struct FailedRequestSummary: Codable, Equatable, Sendable {
    public let method: String
    public let url: String
    public let statusCode: Int?
    public let timestamp: Date
    public let snippet: String?

    public init(method: String, url: String, statusCode: Int?, timestamp: Date, snippet: String? = nil) {
        self.method = method
        self.url = url
        self.statusCode = statusCode
        self.timestamp = timestamp
        self.snippet = snippet
    }
}

public struct PinItem: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    /// 1-based. Assigned by `SessionStore.addPin`.
    public var index: Int
    /// The freeze-frame moment, not the moment the drawing was done.
    public let createdAt: Date
    public var type: PinType
    /// The user picked `type`, even if it is the one a pin starts with, so nothing else may change it.
    public var hasExplicitType: Bool
    public var title: String
    /// True while `title` is still the one generated from dictation, so editing the note regenerates it.
    public var isAutoGeneratedTitle: Bool
    public var note: String
    public var expectedBehavior: String
    public var appName: String
    public var windowTitle: String?
    public var url: String?
    /// Numbered highlight boxes in drawing order; empty for a full-screen pin.
    public var selectionRects: [NormalizedRect] {
        didSet { selectionRect = selectionRects.first }
    }
    /// Always the first box. Stored so it stays in the JSON for readers that predate `selectionRects`.
    public private(set) var selectionRect: NormalizedRect?
    public var sketchStrokes: [SketchStroke]
    public var arrows: [ArrowAnnotation]
    /// Where the user dropped the note on the screen, marked with a dot and the number after the last box.
    public internal(set) var noteAnchor: NormalizedPoint?
    /// The user typed the note while pinning. Speech never replaces it, only comes along as `rawVoiceTranscript`.
    public internal(set) var hasTypedNote = false
    /// Seconds from the session's start to the freeze-frame. Nil in sessions saved before walkthroughs.
    public var sessionOffsetSeconds: TimeInterval?
    /// Exactly what was dictated, before any cleanup. Nil when the pin was typed.
    public var rawVoiceTranscript: String?
    /// The parts of the session's transcript `note` was generated from, so editing those regenerates it. Empty when
    /// the user wrote the note in Review. With `hasTypedNote`, only `rawVoiceTranscript` is from them.
    public var sourceSegmentIDs: [TranscriptSegment.ID]
    /// The same for `expectedBehavior`: editing those clears it.
    public var expectedSourceSegmentIDs: [TranscriptSegment.ID]
    /// The same for a generated `title`, which can outlive the note it was made with.
    public var titleSourceSegmentIDs: [TranscriptSegment.ID]
    /// What this pin said before a cloud service rewrote it knowing the whole session, field by field.
    public internal(set) var ownText = OwnText()
    /// Asset paths are relative to the session directory.
    public var annotatedImagePath: String?
    public var croppedImagePath: String?
    public var beforeKeyframePath: String?
    public var reproSteps: [ActionEvent]
    public var consoleErrors: [String]
    public var failedRequests: [FailedRequestSummary]
    /// What was last clicked on the page, e.g. `SaveBar (button.primary)`. Nil without the web bridge.
    public var componentHint: String?
    public var linearIssueIdentifier: String?
    public var linearIssueURL: String?
    /// Linear's own ID of the issue, which names the same issue in every workspace. Nil when an older version filed it.
    public var linearIssueID: String?
    /// Whether the issue was filed with the story of the whole session. An issue filed without it never gets it later,
    /// not even once the highlights it left out are deleted. Nil when an older version filed it.
    public var linearIncludesWalkthrough: Bool?
    /// Embedded in the issue description and saved before `issueCreate`, so a retry can find an issue whose
    /// creation succeeded but wasn't saved, instead of filing it again.
    public var linearSubmissionKey: String?
    /// Linear-hosted copies of this pin's screenshots, keyed by relative path, so a retried ship never uploads twice.
    public var uploadedAssetURLs: [String: String]
    /// The same for GitHub, where the repository and the number together name an issue. See `linked(to:)`.
    public var githubIssueNumber: Int?
    public var githubIssueURL: String?
    public var githubIssueRepo: String?
    public var githubIncludesWalkthrough: Bool?
    var githubSubmissionKey: String?
    /// The context comment Renn wrote, the only one an update may change.
    var githubCommentID: Int?
    var githubAssetURLs: [String: String]?
    public var isSelectedForExport: Bool

    /// - Parameter selectionRect: Shorthand for a single box; ignored when `selectionRects` isn't empty.
    public init(
        id: UUID = UUID(),
        index: Int = 0,
        createdAt: Date = Date(),
        type: PinType = .bug,
        hasExplicitType: Bool = false,
        title: String = "",
        isAutoGeneratedTitle: Bool = false,
        note: String = "",
        expectedBehavior: String = "",
        appName: String,
        windowTitle: String? = nil,
        url: String? = nil,
        selectionRect: NormalizedRect? = nil,
        selectionRects: [NormalizedRect] = [],
        sketchStrokes: [SketchStroke] = [],
        arrows: [ArrowAnnotation] = [],
        sessionOffsetSeconds: TimeInterval? = nil,
        rawVoiceTranscript: String? = nil,
        sourceSegmentIDs: [TranscriptSegment.ID] = [],
        expectedSourceSegmentIDs: [TranscriptSegment.ID] = [],
        titleSourceSegmentIDs: [TranscriptSegment.ID] = [],
        annotatedImagePath: String? = nil,
        croppedImagePath: String? = nil,
        beforeKeyframePath: String? = nil,
        reproSteps: [ActionEvent] = [],
        consoleErrors: [String] = [],
        failedRequests: [FailedRequestSummary] = [],
        componentHint: String? = nil,
        linearIssueIdentifier: String? = nil,
        linearIssueURL: String? = nil,
        linearIssueID: String? = nil,
        linearIncludesWalkthrough: Bool? = nil,
        linearSubmissionKey: String? = nil,
        uploadedAssetURLs: [String: String] = [:],
        isSelectedForExport: Bool = true
    ) {
        self.id = id
        self.index = index
        self.createdAt = createdAt
        self.type = type
        self.hasExplicitType = hasExplicitType
        self.title = title
        self.isAutoGeneratedTitle = isAutoGeneratedTitle
        self.note = note
        self.expectedBehavior = expectedBehavior
        self.appName = appName
        self.windowTitle = windowTitle
        self.url = url
        self.selectionRects = selectionRects.isEmpty ? [selectionRect].compactMap(\.self) : selectionRects
        self.selectionRect = self.selectionRects.first
        self.sketchStrokes = sketchStrokes
        self.arrows = arrows
        self.sessionOffsetSeconds = sessionOffsetSeconds
        self.rawVoiceTranscript = rawVoiceTranscript
        self.sourceSegmentIDs = sourceSegmentIDs
        self.expectedSourceSegmentIDs = expectedSourceSegmentIDs
        self.titleSourceSegmentIDs = titleSourceSegmentIDs
        self.annotatedImagePath = annotatedImagePath
        self.croppedImagePath = croppedImagePath
        self.beforeKeyframePath = beforeKeyframePath
        self.reproSteps = reproSteps
        self.consoleErrors = consoleErrors
        self.failedRequests = failedRequests
        self.componentHint = componentHint
        self.linearIssueIdentifier = linearIssueIdentifier
        self.linearIssueURL = linearIssueURL
        self.linearIssueID = linearIssueID
        self.linearIncludesWalkthrough = linearIncludesWalkthrough
        self.linearSubmissionKey = linearSubmissionKey
        self.uploadedAssetURLs = uploadedAssetURLs
        self.isSelectedForExport = isSelectedForExport
    }

    /// By hand so sessions saved by an older version load, with defaults for whatever they lack.
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try values.decode(UUID.self, forKey: .id),
            index: try values.decode(Int.self, forKey: .index),
            createdAt: try values.decode(Date.self, forKey: .createdAt),
            type: try values.decode(PinType.self, forKey: .type),
            hasExplicitType: try values.decodeIfPresent(Bool.self, forKey: .hasExplicitType) ?? false,
            title: try values.decode(String.self, forKey: .title),
            isAutoGeneratedTitle: try values.decodeIfPresent(Bool.self, forKey: .isAutoGeneratedTitle) ?? false,
            note: try values.decode(String.self, forKey: .note),
            expectedBehavior: try values.decode(String.self, forKey: .expectedBehavior),
            appName: try values.decode(String.self, forKey: .appName),
            windowTitle: try values.decodeIfPresent(String.self, forKey: .windowTitle),
            url: try values.decodeIfPresent(String.self, forKey: .url),
            selectionRect: try values.decodeIfPresent(NormalizedRect.self, forKey: .selectionRect),
            selectionRects: try values.decodeIfPresent([NormalizedRect].self, forKey: .selectionRects) ?? [],
            sketchStrokes: try values.decodeIfPresent([SketchStroke].self, forKey: .sketchStrokes) ?? [],
            arrows: try values.decodeIfPresent([ArrowAnnotation].self, forKey: .arrows) ?? [],
            sessionOffsetSeconds: try values.decodeIfPresent(TimeInterval.self, forKey: .sessionOffsetSeconds),
            rawVoiceTranscript: try values.decodeIfPresent(String.self, forKey: .rawVoiceTranscript),
            sourceSegmentIDs: try values.decodeIfPresent([UUID].self, forKey: .sourceSegmentIDs) ?? [],
            expectedSourceSegmentIDs: try values.decodeIfPresent([UUID].self, forKey: .expectedSourceSegmentIDs) ?? [],
            titleSourceSegmentIDs: try values.decodeIfPresent([UUID].self, forKey: .titleSourceSegmentIDs) ?? [],
            annotatedImagePath: try values.decodeIfPresent(String.self, forKey: .annotatedImagePath),
            croppedImagePath: try values.decodeIfPresent(String.self, forKey: .croppedImagePath),
            beforeKeyframePath: try values.decodeIfPresent(String.self, forKey: .beforeKeyframePath),
            reproSteps: try values.decode([ActionEvent].self, forKey: .reproSteps),
            consoleErrors: try values.decode([String].self, forKey: .consoleErrors),
            failedRequests: try values.decode([FailedRequestSummary].self, forKey: .failedRequests),
            componentHint: try values.decodeIfPresent(String.self, forKey: .componentHint),
            linearIssueIdentifier: try values.decodeIfPresent(String.self, forKey: .linearIssueIdentifier),
            linearIssueURL: try values.decodeIfPresent(String.self, forKey: .linearIssueURL),
            linearIssueID: try values.decodeIfPresent(String.self, forKey: .linearIssueID),
            linearIncludesWalkthrough: try values.decodeIfPresent(Bool.self, forKey: .linearIncludesWalkthrough),
            linearSubmissionKey: try values.decodeIfPresent(String.self, forKey: .linearSubmissionKey),
            uploadedAssetURLs: try values.decodeIfPresent([String: String].self, forKey: .uploadedAssetURLs) ?? [:],
            isSelectedForExport: try values.decode(Bool.self, forKey: .isSelectedForExport)
        )
        githubIssueNumber = try values.decodeIfPresent(Int.self, forKey: .githubIssueNumber)
        githubIssueURL = try values.decodeIfPresent(String.self, forKey: .githubIssueURL)
        githubIssueRepo = try values.decodeIfPresent(String.self, forKey: .githubIssueRepo)
        githubIncludesWalkthrough = try values.decodeIfPresent(Bool.self, forKey: .githubIncludesWalkthrough)
        githubSubmissionKey = try values.decodeIfPresent(String.self, forKey: .githubSubmissionKey)
        githubCommentID = try values.decodeIfPresent(Int.self, forKey: .githubCommentID)
        githubAssetURLs = try values.decodeIfPresent([String: String].self, forKey: .githubAssetURLs)
        noteAnchor = try values.decodeIfPresent(NormalizedPoint.self, forKey: .noteAnchor)
        hasTypedNote = try values.decodeIfPresent(Bool.self, forKey: .hasTypedNote) ?? false
        ownText = try values.decodeIfPresent(OwnText.self, forKey: .ownText)
            ?? ownText(before: decoder.container(keyedBy: OldKeys.self).decodeIfPresent([UUID].self, forKey: .contextSegmentIDs) ?? [])
    }

    private enum OldKeys: CodingKey { case contextSegmentIDs }

    /// The first version only noted that the text was rewritten, and from which `context`. The speech still tells what
    /// it was. Without speech it is empty until `recoverOwnText` finds it, unless the user certainly wrote it.
    private func ownText(before context: [TranscriptSegment.ID]) -> OwnText {
        guard !context.isEmpty else { return OwnText() }
        let expectation = context.allSatisfy(expectedSourceSegmentIDs.contains) ? OwnText.Expectation(text: "", sourceSegmentIDs: []) : nil
        // Only typing unlinks a rewritten title while leaving it generated. With the generated expectation still there,
        // what was typed is the note.
        let isNoteTyped = rawVoiceTranscript == nil && sourceSegmentIDs.isEmpty
            && isAutoGeneratedTitle && titleSourceSegmentIDs.isEmpty && expectation != nil
        guard !isNoteTyped else { return OwnText(expectedBehavior: expectation) }
        let spoken = rawVoiceTranscript.map(VoiceFeedbackStructurer.structure)
        return OwnText(
            note: spoken?.note ?? "",
            title: isAutoGeneratedTitle ? .init(text: spoken?.title ?? "", isAutoGenerated: true, sourceSegmentIDs: sourceSegmentIDs) : nil,
            expectedBehavior: expectation
        )
    }

    /// Fills in own text that is missing because the first version didn't keep it, from what was said about this pin.
    /// - Parameter segments: Without those that were also about another pin.
    fileprivate mutating func recoverOwnText(from segments: [TranscriptSegment]) {
        guard rawVoiceTranscript == nil, ownText.note == "" else { return }
        let speech = segments.filter { sourceSegmentIDs.contains($0.id) }.map(\.text).joined(separator: " ")
        let spoken = VoiceFeedbackStructurer.structure(speech)
        ownText.note = spoken.note
        if ownText.title?.text == "" { ownText.title?.text = spoken.title }
    }

    /// The text a rewrite of the whole session replaced. A field is nil unless what the pin says there now is from such
    /// a rewrite, and so may repeat what was said about other highlights.
    public struct OwnText: Codable, Equatable, Sendable {
        struct Title: Codable, Equatable, Sendable {
            var text: String
            let isAutoGenerated: Bool
            let sourceSegmentIDs: [TranscriptSegment.ID]
        }
        struct Expectation: Codable, Equatable, Sendable {
            var text: String
            let sourceSegmentIDs: [TranscriptSegment.ID]
        }

        var note: String?
        var title: Title?
        var expectedBehavior: Expectation?
    }

    /// Whether any of the text may repeat what was said about other highlights.
    var drawsOnWholeSession: Bool { ownText != OwnText() }

    /// Takes back what a rewrite of the whole session wrote. What the user wrote since stays.
    mutating func restoreOwnText() {
        if let own = ownText.note { note = own }
        if let own = ownText.title {
            (title, isAutoGeneratedTitle, titleSourceSegmentIDs) = (own.text, own.isAutoGenerated, own.sourceSegmentIDs)
        }
        if let own = ownText.expectedBehavior { (expectedBehavior, expectedSourceSegmentIDs) = (own.text, own.sourceSegmentIDs) }
        ownText = OwnText()
    }

    /// For wherever the rest of the session doesn't go along.
    func inOwnText() -> PinItem {
        var pin = self
        pin.restoreOwnText()
        return pin
    }

    /// Names the pin after its note or, without one, after what was expected.
    mutating func retitle() {
        let quotesNote = !note.isEmpty
        let drawsOnWholeSession = quotesNote ? ownText.note != nil : ownText.expectedBehavior != nil
        ownText.title = nil
        if drawsOnWholeSession {
            var own = inOwnText()
            own.retitle()
            ownText.title = .init(text: own.title, isAutoGenerated: true, sourceSegmentIDs: own.titleSourceSegmentIDs)
        }
        title = VoiceFeedbackStructurer.title(from: quotesNote ? note : expectedBehavior)
        titleSourceSegmentIDs = quotesNote ? sourceSegmentIDs : expectedSourceSegmentIDs
    }

    /// `title`, else the first line of `note`, else e.g. "Bug 3". Redacted before it is cut, so a secret straddling
    /// the cut can't survive in part.
    public var displayTitle: String {
        for candidate in [title, note] {
            let line = SecretRedactor.redactLabelled(candidate)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .prefix { !$0.isNewline }
            if !line.isEmpty { return String(line.prefix(120)) }
        }
        return "\(type.label) \(index)"
    }

    /// For example "Pin 1 in Acme". Names the app or the site, never the browser.
    var placeTitle: String {
        let place = AppContextNaming.Place(appName: appName, windowTitle: windowTitle, url: url)
        let product = AppContextNaming.productNames(in: [place]).first
        return "Pin \(index)" + (product.map { " in \($0)" } ?? "")
    }

    /// Takes what the review window may change. Issue links and asset paths stay as stored. A raw transcript, a
    /// generated-title flag or a link to the transcript can be cleared but never brought back, except that a pin
    /// without a title can get a generated one.
    public mutating func applyEditableFields(from edited: PinItem) {
        isAutoGeneratedTitle = edited.isAutoGeneratedTitle && (isAutoGeneratedTitle || title.isEmpty)
        title = edited.title
        titleSourceSegmentIDs = edited.titleSourceSegmentIDs
        note = edited.note
        expectedBehavior = edited.expectedBehavior
        expectedSourceSegmentIDs = edited.expectedSourceSegmentIDs
        ownText = edited.ownText
        type = edited.type
        hasExplicitType = edited.hasExplicitType
        isSelectedForExport = edited.isSelectedForExport
        consoleErrors = edited.consoleErrors
        failedRequests = edited.failedRequests
        componentHint = edited.componentHint
        if rawVoiceTranscript != nil { rawVoiceTranscript = edited.rawVoiceTranscript }
        if edited.sourceSegmentIDs.isEmpty { sourceSegmentIDs = [] }
    }

    /// Fills in the note, and the title unless the user wrote it.
    /// - Parameter titleSource: The part that names the issue. Nil takes the title from all of it.
    mutating func takeSpeech(_ speech: String, titleSource: String?) {
        let feedback = VoiceFeedbackStructurer.structure(speech)
        note = feedback.note
        guard isAutoGeneratedTitle else { return }
        let named = titleSource.map { VoiceFeedbackStructurer.structure($0).title } ?? ""
        title = named.isEmpty ? feedback.title : named
    }

    fileprivate var hasNoText: Bool { title.isEmpty && note.isEmpty && expectedBehavior.isEmpty && rawVoiceTranscript == nil }

    /// Replaces what a dictated pin quotes from the transcript.
    mutating func requote(_ narration: PinNarration, from segments: [TranscriptSegment.ID]) {
        rawVoiceTranscript = narration.text
        sourceSegmentIDs = segments
        guard !hasTypedNote else { return }
        takeSpeech(narration.text, titleSource: narration.titleSource)
        if isAutoGeneratedTitle { titleSourceSegmentIDs = segments }
    }

    /// Rewrites what was generated from the transcript, except a title the user wrote. Empty speech clears it.
    mutating func regenerate(from speech: String) {
        if rawVoiceTranscript != nil { rawVoiceTranscript = speech.isEmpty ? nil : SecretRedactor.redactLabelled(speech) }
        guard !hasTypedNote else { return }
        let feedback = VoiceFeedbackStructurer.structure(speech)
        note = feedback.note
        if isAutoGeneratedTitle {
            title = feedback.title
            titleSourceSegmentIDs = sourceSegmentIDs
        }
    }

    /// What was dictated, if that is what the note is made from.
    var spokenText: String? { hasTypedNote ? nil : rawVoiceTranscript }

    /// Dictated, and nothing about it was written by the user yet.
    var isUntouchedSpeech: Bool {
        spokenText?.isEmpty == false && isAutoGeneratedTitle && expectedBehavior.isEmpty
    }

    /// Takes the polished text as generated text: it stays linked to the transcript it came from, and a title or an
    /// expectation the user wrote stays theirs.
    /// - Parameter context: Everything said in the session, if whoever wrote this knew it. Nil when they only knew this
    ///   pin.
    mutating func apply(_ polished: StructuredTicketResult, context: [TranscriptSegment.ID]? = nil) {
        let sources = sourceSegmentIDs + (context ?? []).filter { !sourceSegmentIDs.contains($0) }
        let own = context == nil ? nil : self
        ownText.note = own.map { $0.ownText.note ?? $0.note }
        note = polished.note
        if isAutoGeneratedTitle || title.isEmpty {
            ownText.title = own.map {
                $0.ownText.title
                    ?? .init(text: $0.title, isAutoGenerated: $0.isAutoGeneratedTitle, sourceSegmentIDs: $0.titleSourceSegmentIDs)
            }
            title = polished.title
            titleSourceSegmentIDs = sources
            isAutoGeneratedTitle = true
        }
        let isExpectationGenerated = !expectedSourceSegmentIDs.isEmpty || ownText.expectedBehavior != nil
        if !polished.expectedBehavior.isEmpty, expectedBehavior.isEmpty || isExpectationGenerated {
            ownText.expectedBehavior = own.map {
                $0.ownText.expectedBehavior ?? .init(text: $0.expectedBehavior, sourceSegmentIDs: $0.expectedSourceSegmentIDs)
            }
            expectedBehavior = polished.expectedBehavior
            expectedSourceSegmentIDs = sources
        }
        // Bug is what a pin starts as, so on its own it says nothing about what the user wants.
        if !hasExplicitType, type == .bug, let polishedType = polished.type { type = polishedType }
    }
}

public struct QASession: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let startedAt: Date
    public var endedAt: Date?
    /// What the session is about in a few words. Nil until it has a name.
    public var title: String?
    /// True while `title` is generated, so it goes when what it was made from goes.
    public var isAutoGeneratedTitle: Bool
    /// What the whole walkthrough comes down to, in a few sentences. Nil until a cloud service wrote one.
    public var summary: String?
    public var isAutoGeneratedSummary = false
    public var pins: [PinItem]
    /// An unchecked highlight was deleted. What it left out stays out, though nothing else shows that anymore.
    private(set) var excludesWalkthrough = false
    public var keyframes: [KeyframeRef]
    /// The latest actions, plus every page navigation and app switch of the session.
    public var recentEvents: [ActionEvent]
    /// Everything said during the session, in order.
    public var transcriptSegments: [TranscriptSegment]
    public var transcriptionStatus: TranscriptionStatus
    /// The screen recording, relative to the session directory. Nil when there is none.
    public var videoPath: String?
    /// Relative to the session directory; set once finalized.
    public var bundleMarkdownPath: String?
    /// The key of a grouped Linear issue that was requested but not yet saved as created.
    public var groupedLinearSubmissionKey: String?
    /// The same for the issue of the walkthrough itself.
    public var walkthroughLinearSubmissionKey: String?
    /// The Linear-hosted recording, so a retried ship never uploads it twice.
    public var uploadedVideoURL: String?
    /// The issue filed for the walkthrough itself, when it was shipped without highlights.
    public var walkthroughIssueIdentifier: String?
    public var walkthroughIssueURL: String?
    public var walkthroughLinearIssueID: String?
    /// The same for the walkthrough's own issue in GitHub.
    public var githubIssueNumber: Int?
    public var githubIssueURL: String?
    public var githubIssueRepo: String?
    public var githubIncludesWalkthrough: Bool?
    var githubSubmissionKey: String?
    var githubCommentID: Int?

    public init(
        id: String,
        startedAt: Date = Date(),
        endedAt: Date? = nil,
        title: String? = nil,
        isAutoGeneratedTitle: Bool = false,
        pins: [PinItem] = [],
        keyframes: [KeyframeRef] = [],
        recentEvents: [ActionEvent] = [],
        transcriptSegments: [TranscriptSegment] = [],
        transcriptionStatus: TranscriptionStatus = .none,
        videoPath: String? = nil,
        bundleMarkdownPath: String? = nil
    ) {
        self.id = id
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.title = title
        self.isAutoGeneratedTitle = isAutoGeneratedTitle
        self.pins = pins
        self.keyframes = keyframes
        self.recentEvents = recentEvents
        self.transcriptSegments = transcriptSegments
        self.transcriptionStatus = transcriptionStatus
        self.videoPath = videoPath
        self.bundleMarkdownPath = bundleMarkdownPath
    }

    /// By hand so sessions saved by an older version load, with defaults for whatever they lack.
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        startedAt = try values.decode(Date.self, forKey: .startedAt)
        endedAt = try values.decodeIfPresent(Date.self, forKey: .endedAt)
        title = try values.decodeIfPresent(String.self, forKey: .title)
        isAutoGeneratedTitle = try values.decodeIfPresent(Bool.self, forKey: .isAutoGeneratedTitle) ?? false
        summary = try values.decodeIfPresent(String.self, forKey: .summary)
        isAutoGeneratedSummary = try values.decodeIfPresent(Bool.self, forKey: .isAutoGeneratedSummary) ?? false
        pins = try values.decode([PinItem].self, forKey: .pins)
        excludesWalkthrough = try values.decodeIfPresent(Bool.self, forKey: .excludesWalkthrough) ?? false
        keyframes = try values.decode([KeyframeRef].self, forKey: .keyframes)
        recentEvents = try values.decode([ActionEvent].self, forKey: .recentEvents)
        transcriptSegments = try values.decodeIfPresent([TranscriptSegment].self, forKey: .transcriptSegments) ?? []
        transcriptionStatus = try values.decodeIfPresent(TranscriptionStatus.self, forKey: .transcriptionStatus)
            ?? (transcriptSegments.isEmpty ? .none : .completed)
        let uses = pins.flatMap { Set($0.sourceSegmentIDs) }.reduce(into: [:]) { $0[$1, default: 0] += 1 }
        let unshared = transcriptSegments.filter { uses[$0.id] == 1 }
        for index in pins.indices { pins[index].recoverOwnText(from: unshared) }
        videoPath = try values.decodeIfPresent(String.self, forKey: .videoPath)
        bundleMarkdownPath = try values.decodeIfPresent(String.self, forKey: .bundleMarkdownPath)
        groupedLinearSubmissionKey = try values.decodeIfPresent(String.self, forKey: .groupedLinearSubmissionKey)
        walkthroughLinearSubmissionKey = try values.decodeIfPresent(String.self, forKey: .walkthroughLinearSubmissionKey)
        uploadedVideoURL = try values.decodeIfPresent(String.self, forKey: .uploadedVideoURL)
        walkthroughIssueIdentifier = try values.decodeIfPresent(String.self, forKey: .walkthroughIssueIdentifier)
        walkthroughIssueURL = try values.decodeIfPresent(String.self, forKey: .walkthroughIssueURL)
        walkthroughLinearIssueID = try values.decodeIfPresent(String.self, forKey: .walkthroughLinearIssueID)
        githubIssueNumber = try values.decodeIfPresent(Int.self, forKey: .githubIssueNumber)
        githubIssueURL = try values.decodeIfPresent(String.self, forKey: .githubIssueURL)
        githubIssueRepo = try values.decodeIfPresent(String.self, forKey: .githubIssueRepo)
        githubIncludesWalkthrough = try values.decodeIfPresent(Bool.self, forKey: .githubIncludesWalkthrough)
        githubSubmissionKey = try values.decodeIfPresent(String.self, forKey: .githubSubmissionKey)
        githubCommentID = try values.decodeIfPresent(Int.self, forKey: .githubCommentID)
    }

    /// Whether anything was said or recorded, so the session is worth keeping even without a highlight.
    public var hasNarrationOrVideo: Bool { !transcriptSegments.isEmpty || videoPath != nil }

    /// Whether exports tell the whole story or only the chosen highlights. Leaving a highlight out leaves out the
    /// speech and video too, since they cover the same moment, even once it is deleted. Without highlights, the walkthrough
    /// is all there is.
    public var exportsWalkthrough: Bool { !excludesWalkthrough && pins.allSatisfy(\.isSelectedForExport) }

    mutating func removePin(_ id: PinItem.ID) {
        if pins.contains(where: { $0.id == id && !$0.isSelectedForExport }) { excludesWalkthrough = true }
        pins.removeAll { $0.id == id }
    }

    /// Whether there is anything to export: a chosen highlight, or a walkthrough that never had one.
    public var hasExportableContent: Bool {
        pins.isEmpty ? hasNarrationOrVideo && exportsWalkthrough : pins.contains(where: \.isSelectedForExport)
    }

    /// Whether the walkthrough can become a Linear issue of its own: only without highlights, and only once.
    public var canShipWalkthrough: Bool {
        pins.isEmpty && exportsWalkthrough && hasNarrationOrVideo && walkthroughIssueIdentifier == nil
    }

    /// An issue already in Linear, and the checked highlights it is about. Without any, it is about the walkthrough.
    struct FiledIssue {
        let identifier: String
        let id: String?
        var pins: [PinItem] = []
    }

    /// The issues filed for these pins, or for the whole session when nil, each once. Unchecked highlights don't count,
    /// neither as a reason to touch an issue nor as part of one.
    func filedIssues(covering pinIDs: [PinItem.ID]? = nil) -> [FiledIssue] {
        guard !pins.isEmpty else {
            guard pinIDs == nil, let walkthroughIssueIdentifier else { return [] }
            return [FiledIssue(identifier: walkthroughIssueIdentifier, id: walkthroughLinearIssueID)]
        }
        var issues: [FiledIssue] = []
        for pin in pins where pin.isSelectedForExport {
            guard let identifier = pin.linearIssueIdentifier else { continue }
            if let index = issues.firstIndex(where: { $0.identifier == identifier && $0.id == pin.linearIssueID }) {
                issues[index].pins.append(pin)
            } else {
                issues.append(FiledIssue(identifier: identifier, id: pin.linearIssueID, pins: [pin]))
            }
        }
        guard let pinIDs else { return issues }
        return issues.filter { $0.pins.contains { pinIDs.contains($0.id) } }
    }

    func linearIssueIdentifiers(covering pinIDs: [PinItem.ID]? = nil) -> [String] {
        var seen: Set<String> = []
        return Self.names(of: filedIssues(covering: pinIDs).map { ($0.identifier, $0.id) }).filter { seen.insert($0).inserted }
    }

    /// Whether there is anything `withoutWalkthrough` would leave out.
    var hasWalkthroughContent: Bool {
        hasNarrationOrVideo || !recentEvents.isEmpty || summary != nil || (title != nil && isAutoGeneratedTitle)
    }

    /// `title` as exports show it. A generated one sums up everything that was said, so it stays out along with the
    /// walkthrough.
    var exportedTitle: String? {
        guard let title, exportsWalkthrough || !isAutoGeneratedTitle, WhisperTextFilter.hasWords(title) else { return nil }
        return SecretRedactor.redactLabelled(title).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// `summary` as exports show it. It covers every highlight, so it stays out as soon as one is unchecked.
    var exportedSummary: String? {
        guard let summary, exportsWalkthrough, WhisperTextFilter.hasWords(summary) else { return nil }
        return SecretRedactor.redactLabelled(summary).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Whether there are spoken words to write tickets from.
    var hasSpeech: Bool {
        !transcriptSegments.isEmpty || pins.contains { $0.rawVoiceTranscript?.isEmpty == false }
    }

    /// What a generated title is made from: everything said or, without speech, the highlights' own words.
    var titleSource: String {
        let speech = transcriptSegments.map { WhisperTextFilter.removingBrackets(from: $0.text) }
        let words = speech.contains { !$0.isEmpty } ? speech : pins.map { $0.rawVoiceTranscript ?? $0.note }
        return WhisperTextFilter.join(words)
    }

    /// The apps used, by how much was done in them.
    var appNames: [String] {
        let apps = (recentEvents.map(\.appName) + pins.map(\.appName) + keyframes.map(\.appName)).map(SecretRedactor.redactLabelled)
        let counts = apps.filter { !$0.isEmpty && $0 != "Unknown" }.reduce(into: [:]) { $0[$1, default: 0] += 1 }
        return counts.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.map(\.key)
    }

    /// What was tested, most used first: native apps, and the sites open in a browser instead of the browser.
    var productNames: [String] {
        AppContextNaming.productNames(
            in: recentEvents.map { .init(appName: $0.appName, windowTitle: $0.windowTitle, url: $0.url) }
                + pins.map { .init(appName: $0.appName, windowTitle: $0.windowTitle, url: $0.url) }
                + keyframes.map { .init(appName: $0.appName, url: $0.url) }
        )
    }

    /// The title unless the user wrote it, and the summary.
    mutating func clearGeneratedText() {
        summary = nil
        isAutoGeneratedSummary = false
        guard isAutoGeneratedTitle else { return }
        title = nil
        isAutoGeneratedTitle = false
    }

    /// Brings back the own text of every highlight that a rewrite of the whole session changed. Returns those.
    mutating func restoreOwnText() -> Set<PinItem.ID> {
        let rewritten = pins.indices.filter { pins[$0].drawsOnWholeSession }
        for index in rewritten { pins[index].restoreOwnText() }
        return Set(rewritten.map { pins[$0].id })
    }

    /// Only the highlights, in their own text: no speech, trail or video, nor anything made from them.
    func withoutWalkthrough() -> QASession {
        var session = self
        session.clearGeneratedText()
        _ = session.restoreOwnText()
        session.transcriptSegments = []
        session.recentEvents = []
        session.videoPath = nil
        return session
    }

    /// This stored session with the words and choices the user had in front of them in `reviewed`. Issue links and
    /// uploads stay as stored, and pins deleted since are left out.
    func asReviewed(_ reviewed: QASession) -> QASession {
        // Decided before any pin is left out: an unchecked one keeps the speech and video out even once it is deleted.
        var session = self
        session.title = reviewed.title
        session.isAutoGeneratedTitle = reviewed.isAutoGeneratedTitle
        session.summary = reviewed.summary
        session.isAutoGeneratedSummary = reviewed.isAutoGeneratedSummary
        session.excludesWalkthrough = excludesWalkthrough || !reviewed.exportsWalkthrough
        session.pins = reviewed.pins.compactMap { pin in
            guard var stored = pins.first(where: { $0.id == pin.id }) else { return nil }
            stored.applyEditableFields(from: pin)
            return stored
        }
        if session.exportsWalkthrough {
            session.transcriptSegments = reviewed.transcriptSegments.filter { !$0.text.allSatisfy(\.isWhitespace) }
        } else {
            session = session.withoutWalkthrough()
        }
        return session.redacted()
    }

    /// Fills in what was said, once that is known. A highlight the user has written in keeps their words.
    /// - Parameter edited: Highlights the user has written in, even if they are empty again.
    mutating func take(_ transcript: SessionTranscript, except edited: Set<PinItem.ID>) {
        transcriptSegments = transcript.segments
        transcriptionStatus = transcript.status
        for index in pins.indices
        where !edited.contains(pins[index].id) && (pins[index].hasNoText || pins[index].hasTypedNote) {
            guard let quote = transcript.quotes[pins[index].id] else { continue }
            if !pins[index].hasTypedNote { pins[index].isAutoGeneratedTitle = true }
            pins[index].requote(quote.narration, from: quote.sources)
        }
    }

    /// Replaces the transcript, and with it the text of every pin generated from a part that changed, so nothing the
    /// user corrected or deleted lives on in a pin or in a generated session title or summary. Returns those pins.
    @discardableResult
    public mutating func setTranscript(_ segments: [TranscriptSegment]) -> Set<PinItem.ID> {
        func spoken(_ segments: [TranscriptSegment]) -> [TranscriptSegment.ID: String] {
            let texts = segments.map { ($0.id, $0.text.trimmingCharacters(in: .whitespacesAndNewlines)) }
            return Dictionary(texts.filter { !$0.1.isEmpty }) { first, _ in first }
        }
        let old = spoken(transcriptSegments)
        let new = spoken(segments)
        transcriptSegments = segments
        var changed: Set<PinItem.ID> = []
        if old != new {
            clearGeneratedText()
            changed = restoreOwnText()
        }
        func isEdited(_ sources: [TranscriptSegment.ID]) -> Bool { sources.contains { old[$0] != new[$0] } }
        for index in pins.indices where isEdited(pins[index].expectedSourceSegmentIDs) {
            pins[index].expectedBehavior = ""
            pins[index].expectedSourceSegmentIDs = []
            changed.insert(pins[index].id)
        }
        for index in pins.indices
        where pins[index].isAutoGeneratedTitle && isEdited(pins[index].titleSourceSegmentIDs) {
            pins[index].title = VoiceFeedbackStructurer.title(from: pins[index].note)
            pins[index].titleSourceSegmentIDs = pins[index].sourceSegmentIDs
            changed.insert(pins[index].id)
        }
        for index in pins.indices where isEdited(pins[index].sourceSegmentIDs) {
            let sources = pins[index].sourceSegmentIDs
            pins[index].regenerate(
                from: segments.filter { sources.contains($0.id) }.compactMap { new[$0.id] }.joined(separator: " ")
            )
            changed.insert(pins[index].id)
        }
        return changed
    }

    /// When `pin` was taken, in seconds from the start of the session.
    public func offset(of pin: PinItem) -> TimeInterval {
        pin.sessionOffsetSeconds ?? max(0, pin.createdAt.timeIntervalSince(startedAt))
    }

    /// Elapsed so far while the session is still live.
    public var durationSeconds: TimeInterval {
        max(0, (endedAt ?? Date()).timeIntervalSince(startedAt))
    }

    /// Keyframe bytes only. `SessionSummary.totalBytes` is the full on-disk size including pin PNGs.
    public var totalBytes: Int {
        keyframes.reduce(0) { $0 + $1.byteSize }
    }

    /// Saves one step of a Linear ship as soon as it happens, so a later failure can't orphan it.
    public mutating func record(_ event: LinearShipEvent) {
        switch event {
        case .uploaded(let path, let assetURL):
            if path == videoPath { uploadedVideoURL = assetURL }
            for index in pins.indices where [pins[index].annotatedImagePath, pins[index].croppedImagePath].contains(path) {
                pins[index].uploadedAssetURLs[path] = assetURL
            }
        case .submitting(let pinIDs, let key, let grouped, let includesWalkthrough):
            guard !pinIDs.isEmpty else { return walkthroughLinearSubmissionKey = key }
            for index in pins.indices where pinIDs.contains(pins[index].id) {
                pins[index].linearSubmissionKey = key
                pins[index].linearIncludesWalkthrough = includesWalkthrough
            }
            if grouped { groupedLinearSubmissionKey = key }
        case .created(let pinIDs, let issue):
            guard !pinIDs.isEmpty else {
                walkthroughIssueIdentifier = issue.identifier
                walkthroughIssueURL = issue.url
                walkthroughLinearIssueID = issue.id
                walkthroughLinearSubmissionKey = nil
                return
            }
            for index in pins.indices where pinIDs.contains(pins[index].id) {
                pins[index].linearIssueIdentifier = issue.identifier
                pins[index].linearIssueURL = issue.url
                pins[index].linearIssueID = issue.id
            }
            let key = groupedLinearSubmissionKey
            if !pins.contains(where: { $0.linearSubmissionKey == key && $0.linearIssueIdentifier == nil }) {
                groupedLinearSubmissionKey = nil
            }
        case .identified(let pinIDs, let issueID, let includesWalkthrough):
            guard !pinIDs.isEmpty else { return walkthroughLinearIssueID = issueID }
            for index in pins.indices where pinIDs.contains(pins[index].id) {
                pins[index].linearIssueID = issueID
                pins[index].linearIncludesWalkthrough = pins[index].linearIncludesWalkthrough ?? includesWalkthrough
            }
        case .commented: break
        }
    }
}

/// Lightweight listing row for the menubar, `--list`, and MCP; also the contents of `latest.json`. Titles are redacted
/// and cover only pins selected for export, since agents read them.
public struct SessionSummary: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let startedAt: Date
    public let endedAt: Date?
    /// What the session is about. Nil when it has no name, or when its name covers more than exports do.
    public let title: String?
    /// The app or website used most. Nil when exports leave the walkthrough out.
    public let appName: String?
    public let pinCount: Int
    public let pinTitles: [String]
    /// The first words of the narration, so a walkthrough without highlights can be told apart. Nil when nothing was
    /// said, or when exports leave the narration out.
    public let narrationPreview: String?
    /// Nil in a `latest.json` from before it was tracked.
    public let transcriptionStatus: TranscriptionStatus?
    /// Absolute paths, so agents can open them directly.
    public let directoryPath: String
    public let bundleMarkdownPath: String?
    public let totalBytes: Int

    public init(session: QASession, directory: URL, totalBytes: Int) {
        id = session.id
        startedAt = session.startedAt
        endedAt = session.endedAt
        title = session.exportedTitle
        appName = session.exportsWalkthrough ? session.productNames.first ?? session.appNames.first : nil
        pinCount = session.pins.count
        pinTitles = (session.exportsWalkthrough ? session : session.withoutWalkthrough()).pins
            .filter(\.isSelectedForExport).map(\.displayTitle)
        narrationPreview = session.exportsWalkthrough
            ? session.transcriptSegments.lazy
                .map { WhisperTextFilter.removingBrackets(from: SecretRedactor.redactLabelled($0.text)) }
                .first { !$0.isEmpty }.map { String($0.prefix(120)) }
            : nil
        transcriptionStatus = session.transcriptionStatus
        directoryPath = directory.path
        bundleMarkdownPath = session.bundleMarkdownPath.map { directory.appendingPathComponent($0).path }
        self.totalBytes = totalBytes
    }

    /// The best name there is for the session, never just punctuation.
    public var displayTitle: String {
        if let name = [title, pinTitles.first, narrationPreview].compactMap(\.self).first(where: WhisperTextFilter.hasWords) {
            return name
        }
        guard let appName else { return "Session" }
        // A browser says nothing about what was tested.
        return AppContextNaming.isBrowser(appName: appName) ? "Walkthrough" : "Walkthrough in \(appName)"
    }
}

public struct NitSettings: Codable, Equatable, Sendable {
    /// Empty picks the workspace's only team.
    public var linearTeamKey = ""
    /// Status and label names for new issues. Empty, or a name Linear doesn't have, leaves them out.
    public var linearDefaultStateName = ""
    public var linearDefaultLabelName = ""
    /// `owner/repo` for new GitHub issues. Empty hides GitHub in Review.
    public var githubRepo = ""
    public var githubLabel = ""
    public var maxUnpinnedKeyframes = 30
    public var keyframeMinIntervalSeconds = 2.5
    public var maxKeyframeWidth = 1280
    public var jpegQuality = 0.55
    public var groupLinearIssues = false
    /// With `autoNarrateOnStart` off, pinning listens while you draw, unless the user muted the session.
    public var autoListenOnPin = true
    /// Narration runs from the moment a session starts.
    public var autoNarrateOnStart = true
    /// Record the screen, without sound, for the whole session.
    public var recordSessionVideo = true
    /// Ending a session copies its walkthrough instead of opening Review. A Quick Pin is always copied.
    public var autoCopyWalkthroughOnEnd = false
    /// Rewrite dictated highlights with `writingProvider` once a session ends.
    public var structureTicketsOnDevice = true
    /// What turns narration into words when a session ends.
    public var transcriptionProvider = TranscriptionProvider.local
    /// The user picked this Mac for that themselves, so nothing else changes it.
    public var keepsTranscriptionLocal = false
    /// What turns those words into tickets.
    public var writingProvider = WritingProvider.appleOnDevice
    /// Whether OpenAI and Anthropic, which can look at them, also get the highlights' annotated screenshots.
    public var sendScreenshotsToCloudLLM = true
    /// The user picked Apple for that themselves, so a key for speech doesn't change it.
    public var keepsWritingOnDevice = false
    public var whisperModel = WhisperModelVariant.accurate
    /// The user removed the local model, so dictation must not download it again on its own.
    public var whisperModelRemoved = false
    public var hotKeys = HotKeyBindings()
    /// Listen on this Mac only, and only during a session, for errors sent by `web/renn-bridge.js`.
    public var webBridgeEnabled = true
    public var webBridgePort: UInt16 = 47892
    /// The user finished the welcome guide.
    public var hasCompletedOnboarding = false
    /// `AgentApp` raw values the user disconnected. Renn never connects these again on its own.
    public var disconnectedAgentApps: Set<String> = []
    /// Ask GitHub once a day whether there is a newer Renn. Installing one always takes a click.
    public var autoCheckForUpdates = true
    /// The version the user didn't want to hear about. A newer one is offered again.
    public var dismissedUpdateVersion: String?

    public init() {}

    /// By hand so settings saved by an older version load, with defaults for whatever they lack.
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = Self()
        linearTeamKey = try values.decodeIfPresent(String.self, forKey: .linearTeamKey) ?? defaults.linearTeamKey
        linearDefaultStateName = try values.decodeIfPresent(String.self, forKey: .linearDefaultStateName)
            ?? defaults.linearDefaultStateName
        linearDefaultLabelName = try values.decodeIfPresent(String.self, forKey: .linearDefaultLabelName)
            ?? defaults.linearDefaultLabelName
        githubRepo = try values.decodeIfPresent(String.self, forKey: .githubRepo) ?? defaults.githubRepo
        githubLabel = try values.decodeIfPresent(String.self, forKey: .githubLabel) ?? defaults.githubLabel
        maxUnpinnedKeyframes = try values.decodeIfPresent(Int.self, forKey: .maxUnpinnedKeyframes)
            ?? defaults.maxUnpinnedKeyframes
        keyframeMinIntervalSeconds = try values.decodeIfPresent(Double.self, forKey: .keyframeMinIntervalSeconds)
            ?? defaults.keyframeMinIntervalSeconds
        maxKeyframeWidth = try values.decodeIfPresent(Int.self, forKey: .maxKeyframeWidth) ?? defaults.maxKeyframeWidth
        jpegQuality = try values.decodeIfPresent(Double.self, forKey: .jpegQuality) ?? defaults.jpegQuality
        groupLinearIssues = try values.decodeIfPresent(Bool.self, forKey: .groupLinearIssues) ?? defaults.groupLinearIssues
        autoListenOnPin = try values.decodeIfPresent(Bool.self, forKey: .autoListenOnPin) ?? defaults.autoListenOnPin
        autoNarrateOnStart = try values.decodeIfPresent(Bool.self, forKey: .autoNarrateOnStart)
            ?? defaults.autoNarrateOnStart
        recordSessionVideo = try values.decodeIfPresent(Bool.self, forKey: .recordSessionVideo)
            ?? defaults.recordSessionVideo
        autoCopyWalkthroughOnEnd = try values.decodeIfPresent(Bool.self, forKey: .autoCopyWalkthroughOnEnd)
            ?? defaults.autoCopyWalkthroughOnEnd
        structureTicketsOnDevice = try values.decodeIfPresent(Bool.self, forKey: .structureTicketsOnDevice)
            ?? defaults.structureTicketsOnDevice
        transcriptionProvider = try values.decodeIfPresent(TranscriptionProvider.self, forKey: .transcriptionProvider)
            ?? defaults.transcriptionProvider
        keepsTranscriptionLocal = try values.decodeIfPresent(Bool.self, forKey: .keepsTranscriptionLocal)
            ?? defaults.keepsTranscriptionLocal
        writingProvider = try values.decodeIfPresent(WritingProvider.self, forKey: .writingProvider) ?? defaults.writingProvider
        // Whoever chose one of these services before it was sent screenshots only agreed to text.
        sendScreenshotsToCloudLLM = try values.decodeIfPresent(Bool.self, forKey: .sendScreenshotsToCloudLLM)
            ?? !writingProvider.seesScreenshots
        keepsWritingOnDevice = try values.decodeIfPresent(Bool.self, forKey: .keepsWritingOnDevice)
            ?? defaults.keepsWritingOnDevice
        whisperModel = try values.decodeIfPresent(WhisperModelVariant.self, forKey: .whisperModel) ?? defaults.whisperModel
        whisperModelRemoved = try values.decodeIfPresent(Bool.self, forKey: .whisperModelRemoved)
            ?? defaults.whisperModelRemoved
        hotKeys = try values.decodeIfPresent(HotKeyBindings.self, forKey: .hotKeys) ?? defaults.hotKeys
        webBridgeEnabled = try values.decodeIfPresent(Bool.self, forKey: .webBridgeEnabled) ?? defaults.webBridgeEnabled
        webBridgePort = try values.decodeIfPresent(UInt16.self, forKey: .webBridgePort) ?? defaults.webBridgePort
        hasCompletedOnboarding = try values.decodeIfPresent(Bool.self, forKey: .hasCompletedOnboarding)
            ?? defaults.hasCompletedOnboarding
        disconnectedAgentApps = try values.decodeIfPresent(Set<String>.self, forKey: .disconnectedAgentApps)
            ?? defaults.disconnectedAgentApps
        autoCheckForUpdates = try values.decodeIfPresent(Bool.self, forKey: .autoCheckForUpdates) ?? defaults.autoCheckForUpdates
        dismissedUpdateVersion = try values.decodeIfPresent(String.self, forKey: .dismissedUpdateVersion)
    }

    /// The service already used for speech, while tickets are still written on this Mac.
    var suggestedWritingProvider: WritingProvider? {
        guard writingProvider == .appleOnDevice else { return nil }
        return switch transcriptionProvider {
        case .local: nil
        case .groq: .groq
        case .openai: .openai
        }
    }

    /// Said next to an OpenAI speech key, which writes the tickets too unless the user chose otherwise.
    var speechKeyNote: String? {
        guard transcriptionProvider == .openai,
              writingProvider == .openai || (suggestedWritingProvider == .openai && !keepsWritingOnDevice)
        else { return nil }
        return "OpenAI also writes ticket summaries, \(sendScreenshotsToCloudLLM ? "with annotated" : "without") screenshots."
    }

    /// The user's own choice. Staying on this Mac is remembered as one, since it is also the default.
    mutating func chooseTranscriptionProvider(_ provider: TranscriptionProvider) {
        transcriptionProvider = provider
        keepsTranscriptionLocal = provider == .local
    }

    /// The user's own choice, which `useSpeechServiceForWriting` respects from then on.
    mutating func chooseWritingProvider(_ provider: WritingProvider) {
        writingProvider = provider
        keepsWritingOnDevice = provider == .appleOnDevice
    }

    /// Has the service used for speech write the tickets too, now that its key is saved.
    /// - Parameter account: Whose key that is. The user may have moved on to another service meanwhile.
    mutating func useSpeechServiceForWriting(keyAccount account: String) {
        guard !keepsWritingOnDevice, transcriptionProvider.cloudAPI?.keyAccount == account,
              let provider = suggestedWritingProvider
        else { return }
        writingProvider = provider
    }
}

/// A global shortcut: a physical key plus Carbon modifier flags.
public struct HotKeyBinding: Codable, Equatable, Sendable {
    public let keyCode: UInt32
    public let modifiers: UInt32
    /// What the key types on the user's own layout, for display only.
    public let key: String

    public init(keyCode: UInt32, modifiers: UInt32, key: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.key = key
    }

    /// ⌘, ⌥ or ⌃ is required: anything less would swallow ordinary typing in every app.
    public var isValid: Bool { !key.isEmpty && modifiers & UInt32(cmdKey | optionKey | controlKey) != 0 }

    /// For example "⌘⇧R".
    public var displayString: String {
        let symbols = [(controlKey, "⌃"), (optionKey, "⌥"), (cmdKey, "⌘"), (shiftKey, "⇧")]
        return symbols.filter { modifiers & UInt32($0.0) != 0 }.map(\.1).joined() + key
    }

    /// Whether both are the same keys to press; the label doesn't matter.
    func matches(_ other: HotKeyBinding) -> Bool { keyCode == other.keyCode && modifiers == other.modifiers }
}

/// The user's shortcut for every action.
public struct HotKeyBindings: Codable, Equatable, Sendable {
    public var toggleSession = commandShift(kVK_ANSI_R, "R")
    public var pinIssue = commandShift(kVK_ANSI_P, "P")
    public var endSession = commandShift(kVK_ANSI_E, "E")
    public var toggleVoice = commandShift(kVK_ANSI_M, "M")

    public init() {}

    /// A missing, unreadable or modifier-less shortcut falls back to its default instead of losing every setting.
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        func binding(_ key: CodingKeys, default fallback: HotKeyBinding) -> HotKeyBinding {
            guard let saved = try? values.decodeIfPresent(HotKeyBinding.self, forKey: key), saved.isValid else { return fallback }
            return saved
        }
        toggleSession = binding(.toggleSession, default: toggleSession)
        pinIssue = binding(.pinIssue, default: pinIssue)
        endSession = binding(.endSession, default: endSession)
        toggleVoice = binding(.toggleVoice, default: toggleVoice)
    }

    public subscript(action: HotKeyAction) -> HotKeyBinding {
        get { self[keyPath: Self.keyPath(action)] }
        set { self[keyPath: Self.keyPath(action)] = newValue }
    }

    /// The other action already using these keys.
    public func conflict(for binding: HotKeyBinding, assigning action: HotKeyAction) -> HotKeyAction? {
        HotKeyAction.allCases.first { $0 != action && self[$0].matches(binding) }
    }

    public var customizedCount: Int {
        let defaults = HotKeyBindings()
        return HotKeyAction.allCases.count { !self[$0].matches(defaults[$0]) }
    }

    private static func keyPath(_ action: HotKeyAction) -> WritableKeyPath<Self, HotKeyBinding> {
        switch action {
        case .toggleSession: \.toggleSession
        case .pinIssue: \.pinIssue
        case .endSession: \.endSession
        case .toggleVoice: \.toggleVoice
        }
    }

    private static func commandShift(_ keyCode: Int, _ key: String) -> HotKeyBinding {
        HotKeyBinding(keyCode: UInt32(keyCode), modifiers: UInt32(cmdKey | shiftKey), key: key)
    }
}

public enum HotKeyAction: Sendable, CaseIterable {
    case toggleSession, pinIssue, endSession, toggleVoice

    /// For settings and conflict messages.
    public var label: String {
        switch self {
        case .toggleSession: "Start or end session"
        case .pinIssue: "Add pin"
        case .endSession: "End and review"
        case .toggleVoice: "Toggle voice"
        }
    }
}

/// Who turns narration into words. The cloud ones need the user's own API key, kept in `CredentialsStore`.
public enum TranscriptionProvider: String, Codable, CaseIterable, Sendable {
    case local, groq, openai

    public var label: String {
        switch self {
        case .local: "Local (Offline)"
        case .groq: "Groq (Fast Cloud)"
        case .openai: "OpenAI (Cloud)"
        }
    }
}

public enum WritingProvider: String, Codable, CaseIterable, Sendable {
    case appleOnDevice, anthropic, openai, groq

    public var label: String {
        switch self {
        case .appleOnDevice: "Apple Intelligence (Offline)"
        case .anthropic: "Anthropic (Claude)"
        case .openai: "OpenAI"
        case .groq: "Groq"
        }
    }
}

/// Local Whisper models, run on the Neural Engine. Downloaded once into `~/.renn/models`.
public enum WhisperModelVariant: String, Codable, CaseIterable, Sendable {
    case accurate = "openai_whisper-small.en_217MB"
    case fast = "openai_whisper-base.en"

    public var label: String {
        switch self {
        case .accurate: "Accurate"
        case .fast: "Fast"
        }
    }

    public var approximateSize: String {
        switch self {
        case .accurate: "~218 MB"
        case .fast: "~147 MB"
        }
    }

    /// The Hugging Face repo WhisperKit reads this model's tokenizer from.
    var tokenizerRepo: String {
        switch self {
        case .accurate: "openai/whisper-small.en"
        case .fast: "openai/whisper-base.en"
        }
    }
}

// MARK: - JSON

extension JSONEncoder {
    /// Stable, human-readable JSON with ISO-8601 millisecond dates. Pair with `JSONDecoder.nit`.
    public static var nit: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            // Rounded by hand: the system formatter truncates, which drifts 1ms per load/save cycle.
            let (seconds, millis) = Int64((date.timeIntervalSince1970 * 1000).rounded())
                .quotientAndRemainder(dividingBy: 1000)
            let base = Date(timeIntervalSince1970: Double(seconds)).formatted(.iso8601).dropLast()
            var container = encoder.singleValueContainer()
            try container.encode(base + String(format: ".%03dZ", Int(millis)))
        }
        return encoder
    }
}

extension JSONDecoder {
    public static var nit: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let string = try decoder.singleValueContainer().decode(String.self)
            if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(string) { return date }
            return try Date.ISO8601FormatStyle().parse(string)
        }
        return decoder
    }
}
