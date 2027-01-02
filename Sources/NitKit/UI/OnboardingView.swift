import AppKit
import SwiftUI

/// Owns the single welcome guide window.
@MainActor
final class OnboardingWindowController: NSObject, NSWindowDelegate {
    private(set) var window: NSWindow?

    func show(_ flow: OnboardingFlow, host: OnboardingHost) {
        if window == nil {
            let size = OnboardingView.size
            let window = EditableWindow.onCanvas(title: "Welcome to Renn", size: size, minSize: size, styleMask: [])
            window.standardWindowButton(.miniaturizeButton)?.isHidden = true
            window.standardWindowButton(.zoomButton)?.isHidden = true
            window.isMovableByWindowBackground = true
            window.delegate = self
            let view = NSHostingView(rootView: OnboardingView(flow: flow, host: host))
            view.sizingOptions = []
            window.contentView = view
            window.center()
            self.window = window
        }
        window?.bringToFront()
    }

    func close() { window?.close() }

    func windowWillClose(_ notification: Notification) {
        window?.contentView = nil
        window?.delegate = nil
        window = nil
    }
}

/// What the guide shows and does on behalf of the rest of Renn.
struct OnboardingHost {
    let shortcuts: HotKeyBindings
    let permissions: PermissionsManager
    let connections: AgentConnections
    let speechModel: WhisperModelManager
    /// Puts text on the clipboard. False when it didn't get there.
    let onCopy: @MainActor (String) -> Bool
    /// Returns once the copy in Applications is about to take over.
    let onMove: @MainActor () async throws -> Void
    let onFinish: @MainActor () -> Void
}

enum OnboardingStep: CaseIterable {
    case moveToApplications, howItWorks, permissions, aiApps, firstPin

    var label: String {
        switch self {
        case .moveToApplications: "Install"
        case .howItWorks: "How it works"
        case .permissions: "Permissions"
        case .aiApps: "AI apps"
        case .firstPin: "First pin"
        }
    }
}

/// Which step shows, and which ones the user can jump to.
struct OnboardingFlow: Equatable {
    let steps: [OnboardingStep]
    private(set) var current: OnboardingStep
    /// The last one reached so far, which going back doesn't change.
    private var furthest: Int
    private(set) var isForward = true
    private let start: OnboardingStep

    /// - Parameter start: Where the guide begins, or carries on once it is settled where Renn stays.
    init(startingAt start: OnboardingStep = .howItWorks, needsMove: Bool = false) {
        self.start = start
        steps = OnboardingStep.allCases.filter { needsMove || $0 != .moveToApplications }
        current = needsMove ? .moveToApplications : start
        furthest = steps.firstIndex(of: current) ?? 0
    }

    private var index: Int { steps.firstIndex(of: current) ?? 0 }

    var number: Int { index + 1 }
    var previous: OnboardingStep? { index > 0 ? steps[index - 1] : nil }
    var next: OnboardingStep? {
        if current == .moveToApplications { return start }
        return index + 1 < steps.count ? steps[index + 1] : nil
    }

    func canJump(to step: OnboardingStep) -> Bool {
        step != current && steps.firstIndex(of: step).map { $0 <= furthest } == true
    }

    mutating func jump(to step: OnboardingStep) {
        if canJump(to: step) { show(step) }
    }

    mutating func goBack() {
        if let previous { show(previous) }
    }

    mutating func advance() {
        if let next { show(next) }
    }

    private mutating func show(_ step: OnboardingStep) {
        guard let target = steps.firstIndex(of: step) else { return }
        isForward = target > index
        current = step
        furthest = max(furthest, target)
    }
}

struct OnboardingView: View {
    static let size = NSSize(width: 580, height: 560)

    private let host: OnboardingHost
    @State private var flow: OnboardingFlow
    @State private var isMoving = false
    @State private var moveError: String?
    @StateObject private var sandbox: FirstPinSandbox
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(flow: OnboardingFlow, host: OnboardingHost) {
        self.host = host
        _flow = State(initialValue: flow)
        _sandbox = StateObject(wrappedValue: FirstPinSandbox(onCopy: host.onCopy))
    }

    var body: some View {
        VStack(spacing: 0) {
            progress.frame(height: 48)
            ZStack(alignment: .top) {
                step
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .id(flow.current)
                    // Only what comes in moves. What goes out would still move in the direction it last came from.
                    .transition(.asymmetric(
                        insertion: .offset(x: flow.isForward ? 28 : -28).combined(with: .opacity),
                        removal: .opacity
                    ))
            }
            .padding(.horizontal, 36)
            controls
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .font(.system(size: 13))
        .foregroundStyle(NitTheme.ink)
        .background(NitTheme.canvas)
        .ignoresSafeArea()
        .task { host.connections.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            host.connections.refresh()
        }
    }

    @ViewBuilder
    private var step: some View {
        switch flow.current {
        case .moveToApplications: MoveToApplicationsStep(error: moveError)
        case .howItWorks: HowItWorksStep(shortcuts: host.shortcuts)
        case .permissions: PermissionsStep(permissions: host.permissions)
        case .aiApps: AIAppsStep(connections: host.connections, speechModel: host.speechModel)
        case .firstPin: FirstPinStep(sandbox: sandbox)
        }
    }

    /// Level with the close button.
    private var progress: some View {
        VStack(spacing: 1) {
            HStack(spacing: 0) {
                ForEach(flow.steps, id: \.self, content: pill)
            }
            Text(flow.current.label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(NitTheme.inkSecondary)
                .accessibilityLabel("Step \(flow.number) of \(flow.steps.count): \(flow.current.label)")
        }
        .padding(.top, 8)
    }

    private func pill(_ item: OnboardingStep) -> some View {
        HoverReader { isHovered in
            let isCurrent = item == flow.current
            let canJump = flow.canJump(to: item)
            Button { move { $0.jump(to: item) } } label: {
                Capsule()
                    .fill(NitTheme.ink.opacity(isCurrent ? 0.78 : !canJump ? 0.13 : isHovered ? 0.55 : 0.32))
                    .frame(width: isCurrent ? 22 : 12, height: 4)
                    .padding(.horizontal, 3)
                    .frame(height: 18)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .allowsHitTesting(canJump)
            .help(canJump ? item.label : "")
            .accessibilityLabel("Go to \(item.label)")
            .accessibilityHidden(!canJump)
        }
    }

    private var controls: some View {
        HStack(spacing: 4) {
            if flow.previous != nil { button("Back", .ghost) { move { $0.goBack() } } }
            Spacer()
            switch flow.current {
            case .moveToApplications:
                button("Keep Here", .ghost) { move { $0.advance() } }.disabled(isMoving)
                button(isMoving ? "Moving…" : "Move to Applications & Relaunch", .strong, action: moveToApplications)
                    .keyboardShortcut(.defaultAction)
                    .disabled(isMoving)
            case .firstPin where sandbox.copiedBrief == nil:
                button("Skip", .ghost, action: host.onFinish).padding(.trailing, -16)
            case .firstPin:
                button("Start Using Renn", .strong, action: host.onFinish).keyboardShortcut(.defaultAction)
            default:
                button("Continue", .strong) { move { $0.advance() } }.keyboardShortcut(.defaultAction)
            }
        }
        // The labels of Back and Skip, not their invisible boxes, line up with the content.
        .padding(.leading, 20)
        .padding(.trailing, 36)
        .padding(.bottom, 24)
    }

    private func button(
        _ title: String,
        _ prominence: TactileButtonStyle.Prominence,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            // Holding Return would run through the whole guide.
            if let event = NSApp.currentEvent, event.type == .keyDown, event.isARepeat { return }
            action()
        } label: {
            Text(title).padding(.horizontal, 16).frame(height: 34)
        }
        .buttonStyle(TactileButtonStyle(prominence, fontSize: 13))
    }

    private func move(_ change: (inout OnboardingFlow) -> Void) {
        withAnimation(reduceMotion ? nil : .spring(duration: 0.32, bounce: 0)) { change(&flow) }
    }

    private func moveToApplications() {
        isMoving = true
        moveError = nil
        Task {
            do { try await host.onMove() } catch let error as AppLocationGuard.OtherCopyOpen {
                moveError = error.localizedDescription
            } catch {
                moveError = "\(error.localizedDescription) You can also drag Renn to Applications in Finder."
            }
            isMoving = false
        }
    }
}

struct StepHeading: View {
    let title: String
    let detail: String

    var body: some View {
        VStack(spacing: 6) {
            Text(title)
                .font(.system(size: 22, weight: .semibold))
                .tracking(-0.3)
                .accessibilityAddTraits(.isHeader)
            Text(detail).foregroundStyle(NitTheme.inkSecondary)
        }
        .multilineTextAlignment(.center)
        .padding(.top, 14)
        .padding(.bottom, 20)
    }
}

// MARK: - Move to Applications

private struct MoveToApplicationsStep: View {
    let error: String?

    var body: some View {
        VStack(spacing: 0) {
            StepHeading(title: "Move Renn to Applications", detail: "It is still running from where you downloaded it.")
            HStack(spacing: 28) {
                icon(NSApp.applicationIconImage)
                Image(systemName: "arrow.right")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(NitTheme.inkSecondary)
                icon(NSWorkspace.shared.icon(forFile: "/Applications"))
            }
            .frame(maxWidth: .infinity)
            .frame(height: 148)
            .background { Well(fill: NitTheme.mat, cornerRadius: 12, depth: 3) }
            .accessibilityHidden(true)
            VStack(spacing: 0) {
                reason("lock.shield", "Permissions stay granted", "macOS asks once, and updates keep what you allowed.")
                RowDivider()
                reason("point.3.connected.trianglepath.dotted", "AI apps stay connected", "Claude, Codex and the rest always find Renn in the same place.")
            }
            .modifier(CardChrome())
            .padding(.top, 14)
            if let error {
                InlineError(message: error)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 14)
            }
        }
    }

    private func icon(_ image: NSImage) -> some View {
        Image(nsImage: image).resizable().interpolation(.high).frame(width: 84, height: 84)
    }

    private func reason(_ symbol: String, _ title: String, _ detail: String) -> some View {
        HStack(spacing: 14) {
            StepSymbol(symbol)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).fontWeight(.medium)
                Note(detail)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .frame(height: 60)
    }
}

private struct StepSymbol: View {
    let name: String

    init(_ name: String) { self.name = name }

    var body: some View {
        Image(systemName: name)
            .font(.system(size: 17))
            .foregroundStyle(NitTheme.inkSecondary)
            .frame(width: 24)
            .accessibilityHidden(true)
    }
}

// MARK: - How it works

private struct HowItWorksStep: View {
    let shortcuts: HotKeyBindings

    var body: some View {
        VStack(spacing: 0) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 68, height: 68)
                .shadow(color: NitTheme.liftShade, radius: 8, y: 4)
                .accessibilityHidden(true)
                .padding(.top, 4)
            Text("Show it. Say it. Hand it to your AI.")
                .font(.system(size: 23, weight: .semibold))
                .tracking(-0.4)
                .accessibilityAddTraits(.isHeader)
                .padding(.top, 8)
                .padding(.bottom, 20)

            FrozenScreenPreview()

            HStack(alignment: .top, spacing: 20) {
                beat(shortcuts.toggleSession, "Record", "Voice and video record on their own. Use any app and talk.")
                beat(shortcuts.pinIssue, "Sketch & Point", "The screen freezes. Circle, box or arrow, then press ↵ to go on.")
                beat(shortcuts.endSession, "End & Share", "Review it, copy the brief, ship to Linear, or let your AI read it.")
            }
            .padding(.top, 20)
        }
    }

    private func beat(_ keys: HotKeyBinding, _ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            KeycapPill(keys.displayString).padding(.bottom, 4)
            Text(title).font(.system(size: 13, weight: .semibold))
            Text(detail)
                .font(.system(size: 12))
                .foregroundStyle(NitTheme.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// What ⌘⇧P looks like in use: a page with a problem, the user's circle and words, and the real drawing dock.
private struct FrozenScreenPreview: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var drawn: CGFloat = 0

    var body: some View {
        ZStack(alignment: .top) {
            HStack(alignment: .top, spacing: 24) {
                checkout
                spokenWords.padding(.top, 34)
            }
            .padding(.top, 20)
            dock.frame(maxHeight: .infinity, alignment: .bottom).padding(.bottom, 14)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 188)
        .background { Well(fill: NitTheme.mat, cornerRadius: 12, depth: 3) }
        .clipShape(.rect(cornerRadius: 12, style: .continuous))
        .onAppear {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.7).delay(0.35)) { drawn = 1 }
        }
        .accessibilityElement()
        .accessibilityLabel("Example: a Pay now button that is off center, circled while saying so.")
    }

    private var checkout: some View {
        VStack(spacing: 10) {
            HStack {
                Text("Total")
                Spacer()
                Text("$48.00").monospacedDigit()
            }
            .font(.system(size: 13, weight: .semibold))
            Text("Pay now")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(NitTheme.canvas)
                .frame(width: 92, height: 28)
                .background(NitTheme.ink, in: .rect(cornerRadius: 7, style: .continuous))
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(14)
        .frame(width: 196)
        .modifier(CardChrome())
        .overlay(alignment: .bottomTrailing) { circle.offset(x: 2, y: -3) }
    }

    /// Loose, like a hand: it starts above the button and overshoots where it began.
    private var circle: some View {
        let points = stride(from: -0.62, through: 0.5, by: 0.035).map { turn in
            let angle = turn * 2 * .pi
            let wobble = 1 + 0.05 * sin(angle * 1.5)
            return CGPoint(x: 62 + 60 * wobble * cos(angle), y: 25 + (23 + 2 * turn) * wobble * sin(angle))
        }
        return Path(AnnotationPath.sketch(through: points))
            .trim(from: 0, to: drawn)
            .stroke(NitTheme.pen, style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
            .frame(width: 124, height: 50)
    }

    private var spokenWords: some View {
        HStack(spacing: 8) {
            AudioWaveform(isActive: true, color: NitTheme.pen)
            Text("“This button isn’t centered.”")
        }
        .font(.system(size: 12, weight: .medium))
        .fixedSize()
    }

    private var dock: some View {
        HStack(spacing: 3) {
            ForEach(AnnotationTool.allCases, id: \.self) { tool in
                let isSelected = tool == .sketch
                DockItem(label: tool.label, symbol: tool.symbol, keys: tool.keys[0])
                    .foregroundStyle(.white.opacity(isSelected ? 0.96 : 0.60))
                    .background(.white.opacity(isSelected ? 0.14 : 0), in: .capsule)
            }
            DockDoneLabel()
                .fontWeight(.semibold)
                .foregroundStyle(Color(white: 0.08))
                .background(.white.opacity(0.92), in: .capsule)
                .padding(.leading, 4)
        }
        .font(.system(size: 12, weight: .medium))
        .modifier(DockChrome())
    }
}

// MARK: - Permissions

private struct PermissionsStep: View {
    @ObservedObject var permissions: PermissionsManager
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            StepHeading(title: "Quick permissions", detail: "What you record stays on this Mac until you share it.")
            VStack(spacing: 0) {
                row(
                    "Screen Recording", "Required", symbol: "rectangle.dashed.badge.record",
                    detail: "Captures your pins and session video.",
                    status: permissions.screenRecording, prominence: .strong, grant: permissions.requestScreenRecording
                )
                RowDivider()
                row(
                    "Microphone & Speech", "Recommended", symbol: "mic",
                    detail: "Turns what you say into text, offline on this Mac.",
                    status: permissions.voice
                ) { Task { await permissions.requestVoice() } }
                RowDivider()
                row(
                    "Accessibility", "Optional", symbol: "cursorarrow.click",
                    detail: "Adds button names and browser URLs to repro steps.",
                    status: permissions.accessibility, grant: permissions.openAccessibilitySettings
                )
            }
            .modifier(CardChrome())
            Note("If macOS asks to reopen Renn after Screen Recording, you’ll land right back here.\nNot listed in System Settings? Click + and pick Renn from Applications.")
                .multilineTextAlignment(.center)
                .padding(.top, 16)
        }
        // Switches are flipped in System Settings, which doesn't tell anyone.
        .task {
            while !Task.isCancelled {
                permissions.refresh()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func row(
        _ title: String,
        _ badge: String,
        symbol: String,
        detail: String,
        status: PermissionStatus,
        prominence: TactileButtonStyle.Prominence = .quiet,
        grant: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 14) {
            StepSymbol(symbol)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(title).fontWeight(.medium)
                    QuietBadge(badge)
                }
                Note(detail)
            }
            Spacer(minLength: 0)
            if status == .granted {
                SuccessMark("Granted").transition(.scale(scale: 0.7, anchor: .trailing).combined(with: .opacity))
            } else {
                SettingsButton("Grant", prominence, action: grant)
                    .accessibilityLabel("Grant \(title)")
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .spring(duration: 0.38, bounce: 0.4), value: status)
        .padding(.horizontal, 16)
        .frame(height: 80)
    }
}

private struct SuccessMark: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Label(text, systemImage: "checkmark.circle.fill")
            .labelStyle(.titleAndIcon)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(NitTheme.success)
            .fixedSize()
    }
}

// MARK: - AI apps

/// Renn connects what is here on its own at launch, so this shows the result rather than a list of chores.
private struct AIAppsStep: View {
    @ObservedObject var connections: AgentConnections
    /// The engine can be changed in Settings while this shows.
    @ObservedObject var speechModel: WhisperModelManager

    private var apps: [AgentApp] { connections.installedApps }

    var body: some View {
        VStack(spacing: 0) {
            heading
            if !apps.isEmpty || speechModel.isOffered {
                VStack(spacing: 0) {
                    AIAppRows(apps: apps, connections: connections)
                    if speechModel.isOffered {
                        if !apps.isEmpty { RowDivider() }
                        SpeechModelRow(model: speechModel)
                    }
                }
                .modifier(CardChrome())
            }
            // One row, no taller than the button: with every app listed there is no room for more.
            HStack(spacing: 12) {
                note.lineLimit(2)
                if connections.canConnectMore {
                    Spacer(minLength: 0)
                    SettingsButton("Connect All") { connections.connectAll() }.disabled(connections.isBusy)
                }
            }
            .frame(minHeight: 32)
            .padding(.top, 10)
        }
    }

    private var heading: StepHeading {
        if connections.connectedCount > 0 {
            StepHeading(title: "Connected to your AI apps", detail: "They can read every session you record.")
        } else if connections.statuses.isEmpty || connections.isBusy {
            StepHeading(title: "Connecting your AI apps", detail: "This takes a moment.")
        } else if apps.isEmpty {
            StepHeading(title: "Ready for your AI apps", detail: "None found on this Mac yet.")
        } else {
            StepHeading(title: "Connect your AI apps", detail: "They can then read every session you record.")
        }
    }

    @ViewBuilder
    private var note: some View {
        if let message = connections.errorMessage {
            InlineError(message: message)
        } else if connections.needsClaudeRestart {
            Note("Restart Claude Desktop once, then ask: “Grab my latest Renn session.”")
        } else if connections.connectedCount > 0 {
            Note("Just ask: “Grab my latest Renn session.” Change this anytime in Settings.")
        } else if apps.isEmpty, !connections.isBusy {
            Note("Install one, and Renn connects to it the next time Renn opens.")
        }
    }
}

/// Apart from the download's progress, so it doesn't look up every icon again.
private struct AIAppRows: View {
    let apps: [AgentApp]
    @ObservedObject var connections: AgentConnections

    var body: some View {
        ForEach(apps) { app in
            if app != apps.first { RowDivider() }
            AgentAppRow(app: app, connections: connections, canConnect: false, height: 42) {
                SuccessMark("Connected").padding(.trailing, 4)
            }
        }
    }
}

/// Fetches the model that turns speech into text while the user reads on, so the first pin needn't wait for it. Nothing
/// here ever holds up the guide: a download that fails is tried again with the first recording.
private struct SpeechModelRow: View {
    @ObservedObject var model: WhisperModelManager

    private var size: String { model.variant.approximateSize.replacing("~", with: "") }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "waveform")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(NitTheme.inkSecondary)
                .frame(width: 24)
                .accessibilityHidden(true)
            Text(label).font(.system(size: 12)).foregroundStyle(NitTheme.inkSecondary)
            Spacer(minLength: 0)
            indicator.padding(.trailing, 4)
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
        .accessibilityElement(children: .combine)
        .onAppear(perform: model.fetchAhead)
        // Choosing another model in Settings stops the download of this one.
        .onChange(of: model.generation) { if model.status == .notDownloaded { model.fetchAhead() } }
    }

    private var label: String {
        switch model.status {
        case .notDownloaded, .downloading: "Downloading offline speech model (\(size))…"
        case .loading: "Preparing offline speech…"
        case .ready: "Offline speech ready"
        case .failed: "Offline speech will download with your first recording"
        }
    }

    @ViewBuilder
    private var indicator: some View {
        switch model.status {
        case .notDownloaded: DownloadTrack(fraction: 0).frame(width: 96)
        case .downloading(let fraction): DownloadTrack(fraction: fraction).frame(width: 96)
        case .loading: ProgressView().controlSize(.small).scaleEffect(0.8)
        case .ready:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(NitTheme.success)
        case .failed: EmptyView()
        }
    }
}
