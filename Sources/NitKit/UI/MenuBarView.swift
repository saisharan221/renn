import AppKit
import SwiftUI

/// What the menubar and HUD need to know about a session in progress.
public struct LiveSessionStatus: Equatable, Sendable {
    public var startedAt: Date
    public var pinCount: Int
    /// Started just for one pin, and over with it.
    var isQuickPin = false
    /// Ends on the clipboard instead of in Review.
    var copiesOnEnd = false

    public init(startedAt: Date, pinCount: Int = 0) {
        self.startedAt = startedAt
        self.pinCount = pinCount
    }
}

/// The menubar popover, as tall as what it shows. `MenuBarPanelController` hosts it.
public struct MenuBarView: View {
    static let width: CGFloat = 312
    private static let recentLimit = 5

    @Environment(\.menuBarMaxHeight) private var maxHeight
    @ObservedObject private var permissions: PermissionsManager
    private let updater: AppUpdater
    private let liveSession: LiveSessionStatus?
    private let recentSessions: [SessionSummary]
    private let transcribingSessionIDs: Set<String>
    private let errorMessage: String?
    private let shortcuts: HotKeyBindings
    @Binding private var recordsVideo: Bool
    private let onStartSession: () -> Void
    private let onEndSession: () -> Void
    private let onPinIssue: () -> Void
    private let onOpenReview: (String) -> Void
    private let onCopyBrief: (String) -> Task<Bool, Never>
    private let onDeleteSession: (String) -> Void
    private let onOpenSettings: () -> Void
    private let onOpenWelcomeGuide: () -> Void
    private let onQuit: () -> Void

    /// - Parameters:
    ///   - liveSession: Nil when idle.
    ///   - recentSessions: Finished sessions, newest first. Only the first five are shown.
    ///   - transcribingSessionIDs: Those that can't be copied yet.
    ///   - errorMessage: The last thing that went wrong, if it hasn't been resolved.
    ///   - recordsVideo: Shown while idle, for the next session.
    ///   - onPinIssue: Also the idle "Quick Pin".
    ///   - onCopyBrief: The value is whether the brief reached the clipboard; only then is "Copied" shown.
    init(
        permissions: PermissionsManager,
        updater: AppUpdater,
        liveSession: LiveSessionStatus?,
        recentSessions: [SessionSummary],
        transcribingSessionIDs: Set<String> = [],
        errorMessage: String? = nil,
        shortcuts: HotKeyBindings = HotKeyBindings(),
        recordsVideo: Binding<Bool>,
        onStartSession: @escaping () -> Void,
        onEndSession: @escaping () -> Void,
        onPinIssue: @escaping () -> Void,
        onOpenReview: @escaping (String) -> Void,
        onCopyBrief: @escaping (String) -> Task<Bool, Never>,
        onDeleteSession: @escaping (String) -> Void,
        onOpenSettings: @escaping () -> Void,
        onOpenWelcomeGuide: @escaping () -> Void,
        onQuit: @escaping () -> Void
    ) {
        self.permissions = permissions
        self.updater = updater
        self.liveSession = liveSession
        self.recentSessions = recentSessions
        self.transcribingSessionIDs = transcribingSessionIDs
        self.errorMessage = errorMessage
        self.shortcuts = shortcuts
        _recordsVideo = recordsVideo
        self.onStartSession = onStartSession
        self.onEndSession = onEndSession
        self.onPinIssue = onPinIssue
        self.onOpenReview = onOpenReview
        self.onCopyBrief = onCopyBrief
        self.onDeleteSession = onDeleteSession
        self.onOpenSettings = onOpenSettings
        self.onOpenWelcomeGuide = onOpenWelcomeGuide
        self.onQuit = onQuit
    }

    /// On a screen too short for all of it, what is above the footer scrolls.
    public var body: some View {
        HeightCap(maxHeight: maxHeight) {
            ViewThatFits(in: .vertical) {
                VStack(spacing: 0) {
                    main
                    footerBar
                }
                VStack(spacing: 0) {
                    ScrollView { main }
                    footerBar
                }
            }
        }
        .frame(width: Self.width)
        .fixedSize(horizontal: false, vertical: true)
        .foregroundStyle(NitTheme.ink)
        .background(NitTheme.canvas)
    }

    private var main: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                header
                VStack(alignment: .leading, spacing: 6) {
                    primaryActions
                    if liveSession == nil { videoToggle }
                }
                if liveSession == nil { UpdateCard(updater: updater) }
                if let errorMessage {
                    InlineError(message: errorMessage)
                }
                PermissionsSection(permissions: permissions)
            }
            .padding(12)

            RowDivider()
            recents
        }
    }

    private var footerBar: some View {
        VStack(spacing: 0) {
            RowDivider()
            footer
        }
    }

    private var header: some View {
        HStack(spacing: 7) {
            NitMark()
            Text("Renn")
                .font(.system(size: 13, weight: .semibold))
            Spacer()
            if let liveSession {
                HStack(spacing: 7) {
                    RecordingIndicator(diameter: 6)
                    ElapsedTime(since: liveSession.startedAt)
                    Text(NitTheme.pinCount(liveSession.pinCount))
                        .foregroundStyle(NitTheme.inkSecondary)
                        .monospacedDigit()
                }
                .font(.system(size: 12, weight: .medium))
                .accessibilityElement(children: .combine)
            } else if recentSessions.isEmpty {
                Button("Welcome Guide…", systemImage: "questionmark.circle", action: onOpenWelcomeGuide)
                    .labelStyle(.iconOnly)
                    .buttonStyle(IconButtonStyle())
                    .help("Welcome Guide")
            }
        }
        .padding(.leading, 4)
        .padding(.trailing, liveSession == nil ? 0 : 4)
        .frame(height: 24)
    }

    @ViewBuilder
    private var primaryActions: some View {
        if liveSession == nil {
            ActionPair {
                ActionButton("Start Session", icon: .record, shortcut: shortcuts.toggleSession.displayString, isPrimary: true, action: onStartSession)
            } secondary: {
                // No shortcut shown: it belongs to other apps until a session is live.
                ActionButton("Quick Pin", icon: .symbol("viewfinder"), action: onPinIssue)
            }
        } else {
            ActionPair {
                ActionButton("Add Pin", icon: .symbol("viewfinder"), shortcut: shortcuts.pinIssue.displayString, isPrimary: true, action: onPinIssue)
            } secondary: {
                ActionButton(
                    liveSession?.copiesOnEnd == true ? "End & Copy" : "End & Review",
                    shortcut: shortcuts.endSession.displayString, action: onEndSession
                )
            }
        }
    }

    private var videoToggle: some View {
        Button { recordsVideo.toggle() } label: {
            HStack(spacing: 5) {
                Image(systemName: recordsVideo ? "video" : "video.slash")
                    .font(.system(size: 10, weight: .medium))
                    .frame(width: 16)
                Text(recordsVideo ? "Video on" : "Steps only · no video")
            }
        }
        .buttonStyle(FooterButtonStyle())
        .help("Clicks, screenshots, pins and voice are kept either way. Video adds about 3 MB a minute.")
        .accessibilityLabel("Record video")
        .accessibilityValue(recordsVideo ? "On" : "Off")
        .accessibilityAddTraits(.isToggle)
    }

    private var recents: some View {
        VStack(alignment: .leading, spacing: 0) {
            if recentSessions.isEmpty {
                if liveSession == nil {
                    FirstUseSteps(shortcuts: shortcuts)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                } else {
                    Text("Press \(shortcuts.pinIssue.displayString) to pin anything you see.")
                        .font(.system(size: 12))
                        .foregroundStyle(NitTheme.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                }
            } else {
                Text("Recent sessions")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(NitTheme.inkSecondary)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 4)
                ForEach(recentSessions.prefix(Self.recentLimit)) { session in
                    RecentSessionRow(
                        session: session,
                        isTranscribing: transcribingSessionIDs.contains(session.id),
                        onReview: { onOpenReview(session.id) },
                        onCopy: { onCopyBrief(session.id) },
                        onDelete: { onDeleteSession(session.id) }
                    )
                }
            }
        }
        .padding(.horizontal, 6)
        .padding(.top, 10)
        .padding(.bottom, 6)
    }

    private var footer: some View {
        HStack(spacing: 0) {
            Button("Settings…", action: onOpenSettings).keyboardShortcut(",")
            Spacer()
            Button("Quit", action: onQuit).keyboardShortcut("q")
        }
        .buttonStyle(FooterButtonStyle())
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
    }
}

// MARK: - First use

/// Shown only while idle with nothing recorded yet.
private struct FirstUseSteps: View {
    let shortcuts: HotKeyBindings

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                GridRow {
                    KeycapPill(shortcuts.toggleSession.displayString)
                    Text("Start a session")
                }
                GridRow {
                    Image(systemName: "mic")
                        .font(.system(size: 12, weight: .medium))
                        .frame(height: 22)
                        .gridColumnAlignment(.center)
                        .accessibilityHidden(true)
                    Text("Talk while you browse")
                }
                GridRow {
                    KeycapPill(shortcuts.pinIssue.displayString)
                    Text("Pin anything you see")
                }
            }
            .font(.system(size: 12.5))

            Text("Finished sessions show up here, ready for your AI app or Linear.")
                .font(.system(size: 12))
                .foregroundStyle(NitTheme.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Permissions

private struct PermissionsSection: View {
    @ObservedObject var permissions: PermissionsManager

    private var isReady: Bool {
        permissions.screenRecording == .granted && permissions.accessibility == .granted
    }

    var body: some View {
        if !isReady {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("Permissions needed", systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(NitTheme.warning)
                    Spacer()
                    Button("Check again", systemImage: "arrow.clockwise", action: permissions.refresh)
                        .labelStyle(.iconOnly)
                        .buttonStyle(IconButtonStyle(size: 22))
                        .help("Check again")
                }
                if permissions.screenRecording != .granted {
                    row(.screenRecording, reason: "To freeze the screen. macOS may ask you to reopen Renn.") {
                        permissions.requestScreenRecording()
                    }
                }
                if permissions.accessibility != .granted {
                    row(.accessibility, reason: "To name what you clicked in the steps.") {
                        permissions.openAccessibilitySettings()
                    }
                }
                Text("Not listed? Click **+** in System Settings and pick Renn from Applications.")
                    .font(.system(size: 11))
                    .foregroundStyle(NitTheme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
            .background(NitTheme.warning.opacity(0.08), in: .rect(cornerRadius: NitTheme.cardRadius, style: .continuous))
        }
    }

    private func row(_ permission: Permission, reason: String, grant: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(permission.label).font(.system(size: 12, weight: .medium))
                Text(reason)
                    .font(.system(size: 11))
                    .foregroundStyle(NitTheme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Button("Grant", action: grant)
                .controlSize(.small)
                .accessibilityLabel("Grant \(permission.label)")
        }
    }
}

// MARK: - Recent sessions

private struct RecentSessionRow: View {
    let session: SessionSummary
    let isTranscribing: Bool
    let onReview: () -> Void
    let onCopy: () -> Task<Bool, Never>
    let onDelete: () -> Void

    @State private var isHovered = false
    @State private var isConfirmingDelete = false
    @State private var didCopy = false

    /// Room for either the count or the buttons, so the title never moves on hover.
    private static let trailingWidth: CGFloat = 54

    var body: some View {
        Button(action: onReview) {
            VStack(alignment: .leading, spacing: 1) {
                Text(session.displayTitle)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(session.title == nil && session.pinTitles.isEmpty ? NitTheme.inkSecondary : NitTheme.ink)
                    .lineLimit(1)
                Text(isTranscribing ? "Transcribing…" : NitTheme.compactDate(session.startedAt))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(NitTheme.inkSecondary)
            }
            .padding(.leading, 10)
            .padding(.trailing, Self.trailingWidth + 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 40)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .overlay(alignment: .trailing) {
            trailing.frame(width: Self.trailingWidth, alignment: .trailing).padding(.trailing, 8)
        }
        .background(isHovered ? NitTheme.hover : .clear, in: .rect(cornerRadius: 8, style: .continuous))
        .onHover { hovering in
            isHovered = hovering
            if !hovering { isConfirmingDelete = false }
        }
        .contextMenu {
            Button("Review", action: onReview)
            Button("Copy Brief", action: copy).disabled(isTranscribing)
            Divider()
            Button("Delete", role: .destructive, action: onDelete)
        }
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: "Copy Brief", copy)
        .accessibilityAction(named: "Delete", onDelete)
    }

    /// No tooltips here: they would cover the row below.
    @ViewBuilder
    private var trailing: some View {
        if isConfirmingDelete {
            Button("Delete", role: .destructive, action: onDelete)
                .buttonStyle(ConfirmDeleteButtonStyle())
        } else if isHovered || didCopy {
            HStack(spacing: 2) {
                Button(action: copy) {
                    if didCopy {
                        Label("Copied", systemImage: "checkmark").foregroundStyle(NitTheme.success)
                    } else {
                        Label("Copy Brief", systemImage: "doc.on.doc")
                    }
                }
                .disabled(isTranscribing)
                .opacity(isTranscribing ? 0.4 : 1)
                Button("Delete", systemImage: "trash") { isConfirmingDelete = true }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(IconButtonStyle())
        } else {
            Text(NitTheme.pinCount(session.pinCount))
                .font(.system(size: 11.5).monospacedDigit())
                .foregroundStyle(NitTheme.inkSecondary)
                .fixedSize()
                .padding(.trailing, 2)
                .allowsHitTesting(false)
        }
    }

    private func copy() {
        let copying = onCopy()
        Task {
            guard await copying.value else { return }
            didCopy = true
            try? await Task.sleep(for: .seconds(2))
            didCopy = false
        }
    }
}

// MARK: - Local Button Chrome

/// Both actions on one row, the first as wide as it can be. Stacked when longer shortcuts don't leave the room.
private struct ActionPair<Primary: View, Secondary: View>: View {
    @ViewBuilder let primary: Primary
    @ViewBuilder let secondary: Secondary

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                primary
                secondary.fixedSize(horizontal: true, vertical: false)
            }
            VStack(spacing: 6) {
                primary
                secondary
            }
        }
    }
}

private struct ActionButton: View {
    enum Icon {
        case record
        case symbol(String)
    }

    let title: String
    let icon: Icon?
    let shortcut: String?
    let isPrimary: Bool
    let action: () -> Void

    init(_ title: String, icon: Icon? = nil, shortcut: String? = nil, isPrimary: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.icon = icon
        self.shortcut = shortcut
        self.isPrimary = isPrimary
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 0) {
                switch icon {
                case .record:
                    Circle().fill(NitTheme.ember).frame(width: 8, height: 8).padding(.trailing, 8)
                case .symbol(let name):
                    Image(systemName: name)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(isPrimary ? NitTheme.ember : NitTheme.inkSecondary)
                        .padding(.trailing, 7)
                case nil:
                    EmptyView()
                }
                Text(title).fixedSize()
                Spacer(minLength: shortcut == nil ? 0 : 8)
                if let shortcut {
                    ShortcutBadge(shortcut, fontSize: 10, opacity: 0.9).fixedSize().foregroundStyle(NitTheme.inkSecondary)
                }
            }
            .padding(.horizontal, 11)
            .frame(maxWidth: .infinity)
            .frame(height: 34)
        }
        .buttonStyle(RaisedButtonStyle(isPrimary: isPrimary))
    }
}

/// A surface lit along its top edge. The primary one warms up under the pointer.
private struct RaisedButtonStyle: ButtonStyle {
    private static let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
    let isPrimary: Bool

    func makeBody(configuration: Configuration) -> some View {
        HoverReader { isHovered in
            let isActive = isHovered || configuration.isPressed
            configuration.label
                .font(.system(size: 12.5, weight: isPrimary ? .semibold : .medium))
                .foregroundStyle(NitTheme.ink)
                .background {
                    Self.shape.fill(isActive ? NitTheme.raisedHover : NitTheme.raised)
                    if isPrimary && isActive { Self.shape.fill(NitTheme.ember.opacity(0.06)) }
                }
                .overlay { Self.shape.strokeBorder(NitTheme.raisedEdge, lineWidth: 1) }
                .contentShape(Self.shape)
                .scaleEffect(configuration.isPressed ? 0.98 : 1)
                .animation(.easeOut(duration: 0.09), value: configuration.isPressed)
        }
    }
}

private struct ConfirmDeleteButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        HoverReader { isHovered in
            configuration.label
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(NitTheme.danger)
                .padding(.horizontal, 8)
                .frame(height: 24)
                .background(
                    NitTheme.danger.opacity(configuration.isPressed ? 0.26 : isHovered ? 0.20 : 0.13),
                    in: .rect(cornerRadius: 6, style: .continuous)
                )
                .contentShape(.rect)
                .fixedSize()
        }
    }
}

private struct FooterButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        HoverReader { isHovered in
            configuration.label
                .font(.system(size: 12))
                .foregroundStyle(isHovered ? NitTheme.ink : NitTheme.inkSecondary)
                .padding(.horizontal, 8)
                .frame(height: 26)
                .background(
                    configuration.isPressed ? NitTheme.selection : isHovered ? NitTheme.hover : .clear,
                    in: .rect(cornerRadius: 6, style: .continuous)
                )
                .contentShape(.rect)
        }
    }
}
