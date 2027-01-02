import AppKit
import Combine
import SwiftUI

/// Everything Settings asks its host to do. Thrown errors are shown next to the control that caused them.
public struct SettingsActions {
    public var onSaveSettings: @MainActor (NitSettings) throws -> Void
    public var onRecordingShortcut: @MainActor (Bool) -> Void
    public var onSaveLinearKey: @MainActor (String) async throws -> Void
    public var onClearLinearKey: @MainActor () async throws -> Void
    public var onResolveKeyStatus: @MainActor () async -> APIKeyStatus
    /// A blank token deletes the saved one.
    var onSaveGitHubToken: @MainActor (String) async throws -> Void
    var onResolveGitHubSource: @MainActor () async -> KeySource
    var onSaveCloudKey: @MainActor (String, CloudAPI) async throws -> Void
    /// Has that service write the tickets too, unless the user chose otherwise.
    var onSpeechKeyReady: @MainActor (_ account: String) -> Void
    var onResolveCloudKeyStatus: @MainActor (CloudAPI) async -> APIKeyStatus
    /// Outlives the window, so reopening it can't overtake a change still under way.
    let keychain: KeychainAccounts
    let connections: AgentConnections
    let updater: AppUpdater
    /// Changes made in the menubar while the window is open.
    let recordsVideo: AnyPublisher<Bool, Never>
    public var onMeasureDiskUsage: @MainActor () async -> Int
    public var onPruneSessions: @MainActor (_ cutoff: Date) async throws -> Int
    public var onOpenDataFolder: @MainActor () -> Void
    var onOpenWelcomeGuide: @MainActor () -> Void

    /// - Parameters:
    ///   - onSaveSettings: Called on every change; also apply it to whatever is running, hotkeys included.
    ///   - onRecordingShortcut: True while the user is pressing a new shortcut; global hotkeys must be off meanwhile.
    ///   - onSaveCloudKey: A blank key deletes the saved one. Any other also does what `onSpeechKeyReady` does.
    ///   - onPruneSessions: Returns how many sessions were deleted.
    @MainActor
    init(
        keychain: KeychainAccounts = KeychainAccounts(),
        connections: AgentConnections,
        updater: AppUpdater,
        recordsVideo: AnyPublisher<Bool, Never> = Empty().eraseToAnyPublisher(),
        onSaveSettings: @escaping @MainActor (NitSettings) throws -> Void,
        onRecordingShortcut: @escaping @MainActor (Bool) -> Void,
        onSaveLinearKey: @escaping @MainActor (String) async throws -> Void,
        onClearLinearKey: @escaping @MainActor () async throws -> Void,
        onResolveKeyStatus: @escaping @MainActor () async -> APIKeyStatus,
        onSaveGitHubToken: @escaping @MainActor (String) async throws -> Void = { _ in },
        onResolveGitHubSource: @escaping @MainActor () async -> KeySource = { .none },
        onSaveCloudKey: @escaping @MainActor (String, CloudAPI) async throws -> Void = { _, _ in },
        onSpeechKeyReady: @escaping @MainActor (_ account: String) -> Void = { _ in },
        onResolveCloudKeyStatus: @escaping @MainActor (CloudAPI) async -> APIKeyStatus = { _ in APIKeyStatus(source: .none) },
        onMeasureDiskUsage: @escaping @MainActor () async -> Int,
        onPruneSessions: @escaping @MainActor (_ cutoff: Date) async throws -> Int,
        onOpenDataFolder: @escaping @MainActor () -> Void,
        onOpenWelcomeGuide: @escaping @MainActor () -> Void = {}
    ) {
        self.keychain = keychain
        self.connections = connections
        self.updater = updater
        self.recordsVideo = recordsVideo
        self.onSaveSettings = onSaveSettings
        self.onRecordingShortcut = onRecordingShortcut
        self.onSaveLinearKey = onSaveLinearKey
        self.onClearLinearKey = onClearLinearKey
        self.onResolveKeyStatus = onResolveKeyStatus
        self.onSaveGitHubToken = onSaveGitHubToken
        self.onResolveGitHubSource = onResolveGitHubSource
        self.onSaveCloudKey = onSaveCloudKey
        self.onSpeechKeyReady = onSpeechKeyReady
        self.onResolveCloudKeyStatus = onResolveCloudKeyStatus
        self.onMeasureDiskUsage = onMeasureDiskUsage
        self.onPruneSessions = onPruneSessions
        self.onOpenDataFolder = onOpenDataFolder
        self.onOpenWelcomeGuide = onOpenWelcomeGuide
    }
}

/// Changes each saved key one step at a time, in the order asked for, however many controls share it.
@MainActor
final class KeychainAccounts: ObservableObject {
    /// How many changes to an account are waiting or under way.
    @Published private var pending: [String: Int] = [:]
    private var revisions: [String: Int] = [:]
    private var lastChange: [String: Task<Void, Never>] = [:]

    func isChanging(_ account: String) -> Bool { pending[account, default: 0] > 0 }

    func change(_ account: String, _ work: @escaping @MainActor () async throws -> Void) async throws {
        pending[account, default: 0] += 1
        revisions[account, default: 0] += 1
        let previous = lastChange[account]
        let change = Task {
            await previous?.value
            try await work()
        }
        lastChange[account] = Task { _ = await change.result }
        defer { pending[account, default: 0] -= 1 }
        try await change.value
    }

    /// Reads again when the account changed meanwhile, so what this returns is never out of date.
    func status(of account: String, _ read: @MainActor () async -> APIKeyStatus) async -> APIKeyStatus {
        while true {
            while let change = lastChange[account] {
                await change.value
                if change == lastChange[account] { break }
            }
            let revision = revisions[account]
            let status = await read()
            if revision == revisions[account] { return status }
        }
    }
}

/// Owns the single Settings window.
@MainActor
public final class SettingsWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?

    public override init() {
        super.init()
    }

    public func show(
        settings: NitSettings,
        permissions: PermissionsManager,
        voiceModel: WhisperModelManager,
        polisher: any TicketPolishing = OnDeviceTicketStructurer(),
        actions: SettingsActions
    ) {
        permissions.refresh()
        if window == nil {
            let size = NSSize(width: 640, height: 520)
            let window = EditableWindow.onCanvas(title: "Renn Settings", size: size, minSize: size)
            window.contentMaxSize = NSSize(width: size.width, height: 900)
            window.delegate = self
            let host = NSHostingView(rootView: SettingsView(
                settings: settings,
                permissions: permissions,
                voiceModel: voiceModel,
                polisher: polisher,
                actions: actions
            ))
            host.sizingOptions = []
            window.contentView = host
            window.center()
            self.window = window
        }
        window?.bringToFront()
    }

    public func close() { window?.close() }

    public func windowWillClose(_ notification: Notification) {
        window?.contentView = nil
        window?.delegate = nil
        window = nil
    }
}

enum SettingsSection: CaseIterable {
    case aiApps, capture, shortcuts, integrations

    var title: String {
        switch self {
        case .aiApps: "AI Apps"
        case .capture: "Capture"
        case .shortcuts: "Shortcuts"
        case .integrations: "Integrations"
        }
    }
}

public struct SettingsView: View {
    @State private var settings: NitSettings
    @State private var section: SettingsSection
    @State private var keyStatus: APIKeyStatus?
    @State private var githubStatus: APIKeyStatus?
    @State private var saveError: String?
    @State private var isRestoringShortcuts = false
    @ObservedObject private var connections: AgentConnections
    @ObservedObject private var permissions: PermissionsManager
    @ObservedObject private var voiceModel: WhisperModelManager
    @State private var polishAvailability: OnDeviceAvailability
    private let polisher: any TicketPolishing
    private let actions: SettingsActions

    public init(
        settings: NitSettings,
        permissions: PermissionsManager,
        voiceModel: WhisperModelManager,
        polisher: any TicketPolishing = OnDeviceTicketStructurer(),
        actions: SettingsActions
    ) {
        self.init(
            settings: settings,
            permissions: permissions,
            voiceModel: voiceModel,
            polisher: polisher,
            actions: actions,
            section: .aiApps
        )
    }

    init(
        settings: NitSettings,
        permissions: PermissionsManager,
        voiceModel: WhisperModelManager,
        polisher: any TicketPolishing,
        actions: SettingsActions,
        section: SettingsSection
    ) {
        _settings = State(initialValue: settings)
        _section = State(initialValue: section)
        connections = actions.connections
        self.permissions = permissions
        self.voiceModel = voiceModel
        self.polisher = polisher
        _polishAvailability = State(initialValue: polisher.availability)
        self.actions = actions
    }

    public var body: some View {
        HStack(spacing: 0) {
            navigation
            RowDivider(isVertical: true).ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 24) { content }
                    .padding(.horizontal, 24)
                    .padding(.top, 8)
                    .padding(.bottom, 24)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .id(section)
            .background(NitTheme.canvas.ignoresSafeArea())
        }
        .font(.system(size: 13))
        .foregroundStyle(NitTheme.ink)
        .tint(NitTheme.control)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let saveError {
                VStack(alignment: .leading, spacing: 0) {
                    RowDivider()
                    InlineError(message: saveError).padding(12)
                }
                .background(NitTheme.canvas)
            }
        }
        .onChange(of: settings) { old, new in
            // Putting refused shortcuts back isn't a change to save, and the reason stays on screen.
            if isRestoringShortcuts { return isRestoringShortcuts = false }
            do {
                try actions.onSaveSettings(new)
                saveError = nil
            } catch {
                saveError = error.localizedDescription
                guard case NitError.shortcutsTaken = error else { return }
                isRestoringShortcuts = true
                settings.hotKeys = old.hotKeys
            }
        }
        .onReceive(actions.recordsVideo) { settings.recordSessionVideo = $0 }
        .task {
            connections.refresh()
            keyStatus = await actions.keychain.status(of: KeychainHelper.linearAccount, actions.onResolveKeyStatus)
            githubStatus = await actions.gitHubStatus()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            permissions.refresh()
            connections.refresh()
            // Apple Intelligence may have just been turned on in System Settings.
            polishAvailability = polisher.availability
        }
    }

    private var navigation: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(SettingsSection.allCases, id: \.self) { item in
                NavigationRow(title: item.title, status: status(of: item), isSelected: item == section) { section = item }
            }
            Spacer()
            Button(action: actions.onOpenWelcomeGuide) { Text("Welcome Guide").padding(.horizontal, 12).frame(height: 28) }
                .buttonStyle(TactileButtonStyle(.ghost, fontSize: 12))
            UpdateFooter(updater: actions.updater, checksAutomatically: $settings.autoCheckForUpdates)
        }
        .padding(8)
        .frame(width: 165)
        .background(SidebarBackground())
    }

    private func status(of section: SettingsSection) -> String {
        switch section {
        case .aiApps:
            if connections.statuses.isEmpty { return "Checking" }
            let count = connections.connectedCount
            return count == 0 ? "None connected" : "\(count) connected"
        case .shortcuts:
            let count = settings.hotKeys.customizedCount
            return count == 0 ? "Default" : "\(count) customized"
        case .capture:
            if let api = settings.transcriptionProvider.cloudAPI { return api.name }
            return switch voiceModel.status {
            case .notDownloaded: voiceModel.isRemovedByUser ? "Apple Speech" : "Whisper missing"
            case .downloading(let fraction): "Downloading \(Int(fraction * 100))%"
            case .loading: "Preparing Whisper"
            case .ready: "Whisper ready"
            case .failed: "Whisper failed"
            }
        case .integrations:
            guard let keyStatus, let githubStatus else { return "Checking" }
            let sources = [("Linear", keyStatus.source), ("GitHub", githubStatus.source)]
            if let unreadable = sources.first(where: { $0.1 == .denied }) { return "\(unreadable.0) key unreadable" }
            let connected = sources.filter { $0.1 != .none }.map(\.0)
            return connected.isEmpty ? "None connected" : connected.joined(separator: ", ")
        }
    }

    @ViewBuilder
    private var content: some View {
        switch section {
        case .aiApps: AIAppsSettings(connections: connections)
        case .shortcuts: ShortcutSettings(bindings: $settings.hotKeys, onRecording: actions.onRecordingShortcut)
        case .capture:
            CaptureSettings(settings: $settings)
            WebPageSettings()
            PermissionSettings(permissions: permissions)
            Disclosure(title: "Advanced") {
                SettingsGroup(title: "Sessions") {
                    ToggleRow("Auto-copy walkthrough when session ends", $settings.autoCopyWalkthroughOnEnd)
                        .help("From the next session on. Review stays closed until you open it.")
                }
                VoiceSettings(settings: $settings, model: voiceModel, polishAvailability: polishAvailability, actions: actions)
                WebBridgeSettings(settings: $settings)
                StorageSettings(settings: $settings, actions: actions)
            }
        case .integrations:
            LinearSettings(settings: $settings, keyStatus: $keyStatus, actions: actions, keychain: actions.keychain)
            GitHubSettings(settings: $settings, status: $githubStatus, actions: actions, keychain: actions.keychain)
        }
    }
}

// MARK: - Building blocks

private struct NavigationRow: View {
    let title: String
    let status: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        HoverReader { isHovered in
            Button(action: action) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 13, weight: .medium))
                    Text(status)
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(NitTheme.inkSecondary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                .background { SidebarRowBackground(isSelected: isSelected, isHovered: isHovered) }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// A heading with one card of rows under it.
private struct SettingsGroup<Accessory: View, Rows: View>: View {
    let title: String
    @ViewBuilder let accessory: Accessory
    @ViewBuilder let rows: Rows

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                accessory
            }
            .frame(height: 28)
            VStack(spacing: 0) { rows }.modifier(CardChrome())
        }
    }
}

private extension SettingsGroup where Accessory == EmptyView {
    init(title: String, @ViewBuilder rows: () -> Rows) {
        self.init(title: title, accessory: { EmptyView() }, rows: rows)
    }
}

struct CardChrome: ViewModifier {
    func body(content: Content) -> some View {
        content.background { Lifted(fill: NitTheme.card, cornerRadius: NitTheme.cardRadius) }
    }
}

private struct SettingsRow<Control: View>: View {
    let title: String
    @ViewBuilder let control: Control

    var body: some View {
        HStack(spacing: 12) {
            Text(title).layoutPriority(1)
            Spacer(minLength: 0)
            control
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(minHeight: 48)
    }
}

private struct ToggleRow: View {
    let title: String
    @Binding var isOn: Bool

    init(_ title: String, _ isOn: Binding<Bool>) {
        self.title = title
        _isOn = isOn
    }

    var body: some View {
        SettingsRow(title: title) {
            Toggle(title, isOn: $isOn)
                .toggleStyle(.switch)
                .controlSize(.small)
                .labelsHidden()
        }
    }
}

/// What few people ever change. Built only once opened, so nothing in it costs anything until then.
private struct Disclosure<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content
    @State private var isOpen = false

    var body: some View {
        Button { isOpen.toggle() } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .rotationEffect(.degrees(isOpen ? 90 : 0))
                    .frame(width: 10)
                Text(title)
            }
            .padding(.horizontal, 8)
            .frame(height: 28)
        }
        .buttonStyle(TactileButtonStyle(.ghost, fontSize: 13))
        .accessibilityValue(isOpen ? "Open" : "Closed")
        // Lines the chevron up with the headings.
        .padding(.leading, -8)
        if isOpen { content }
    }
}

struct SettingsButton: View {
    let title: String
    let prominence: TactileButtonStyle.Prominence
    let action: () -> Void

    init(_ title: String, _ prominence: TactileButtonStyle.Prominence = .quiet, action: @escaping () -> Void) {
        self.title = title
        self.prominence = prominence
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title).padding(.horizontal, 12).frame(height: 32)
        }
        .buttonStyle(TactileButtonStyle(prominence))
        .fixedSize()
    }
}

struct Note: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(NitTheme.inkSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct FieldChrome: ViewModifier {
    let isFocused: Bool

    func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background { Well(fill: NitTheme.canvas, isFocused: isFocused) }
    }
}

/// Enter, replace or clear an API key. It goes straight to `CredentialsStore` and is never shown again.
private struct APIKeyRow: View {
    var title = "API key"
    let placeholder: String
    let status: APIKeyStatus?
    /// A change is still being saved, and another one would race it.
    let isChanging: Bool
    let onSave: (String) -> Void
    let onClear: () -> Void
    @Binding var key: String
    @FocusState private var isFocused: Bool

    private var prompt: String {
        status?.source == .saved ? "Key saved" : status?.maskedKey ?? placeholder
    }

    private var trimmedKey: String { key.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        SettingsRow(title: title) {
            SecureField(title, text: $key, prompt: Text(prompt))
                .labelsHidden()
                .font(.system(size: 12, design: .monospaced))
                .focused($isFocused)
                .onSubmit(save)
                .modifier(FieldChrome(isFocused: isFocused))
                .frame(width: 208)
            if trimmedKey.isEmpty, status?.source == .saved {
                SettingsButton("Clear", .ghost, action: onClear)
                    .disabled(isChanging)
                    .help("Remove the saved key")
            } else {
                SettingsButton("Save", .strong, action: save).disabled(trimmedKey.isEmpty || isChanging)
            }
        }
    }

    private func save() {
        if !trimmedKey.isEmpty, !isChanging { onSave(trimmedKey) }
    }
}

// MARK: - AI Apps

/// Which AI apps are here and connected. Reads and writes their settings off the main thread, one change at a time, so
/// connecting at launch can't undo what the user clicks meanwhile. Settings and the welcome guide share it.
@MainActor
final class AgentConnections: ObservableObject {
    /// Empty until the first `refresh()`.
    @Published private(set) var statuses: [AgentApp: AgentConnectionStatus] = [:]
    @Published private(set) var errorMessage: String?
    /// Claude Desktop reads its settings only when it opens.
    @Published private(set) var needsClaudeRestart = false
    @Published private var pending = 0

    let connector: AgentConnector
    private let settingsStore: SettingsStore
    /// Where this copy of Renn really runs from. The connector may hand out the path it will have once installed.
    private let bundleURL: URL
    /// When the Claude Desktop that is open now was opened. Nil when it isn't.
    private let claudeOpenedAt: @MainActor () -> Date?
    private var claudeChangedAt: Date?
    private var lastChange: Task<Void, Never>?

    init(
        connector: AgentConnector,
        settingsStore: SettingsStore,
        bundleURL: URL = Bundle.main.bundleURL,
        claudeOpenedAt: @escaping @MainActor () -> Date? = AgentConnections.claudeOpenedAt
    ) {
        self.connector = connector
        self.settingsStore = settingsStore
        self.bundleURL = bundleURL
        self.claudeOpenedAt = claudeOpenedAt
    }

    var isBusy: Bool { pending > 0 }

    var connectedCount: Int { statuses.values.count { $0 == .connected } }

    var installedApps: [AgentApp] { AgentApp.allCases.filter { statuses[$0] ?? .notInstalled != .notInstalled } }

    /// Claude Desktop is always offered; the rest only when they are here.
    var visibleApps: [AgentApp] { AgentApp.allCases.filter { $0 == .claudeDesktop || installedApps.contains($0) } }

    var canConnectMore: Bool { statuses.values.contains { $0 == .available || $0 == .needsUpdate } }

    func refresh() {
        enqueue { [self] in await perform { _ in } }
    }

    /// At launch: everything that is here, except what the user disconnected. Only looks when this copy of Renn isn't
    /// installed for good, or when what the user disconnected can't be known.
    @discardableResult
    func connectDetected() -> Task<Void, Never> {
        enqueue { [self] in
            guard connector.isInstalledForGood, AppLocationGuard.temporaryLocation(of: bundleURL) == nil,
                  settingsStore.knowsUserChoices else { return await perform { _ in } }
            let disconnected = Set(settingsStore.load().disconnectedAgentApps.compactMap(AgentApp.init))
            report(await perform { $0.connectAtLaunch(disconnected: disconnected) })
        }
    }

    /// Returns once no app's settings are being changed.
    func finishChanges() async {
        while isBusy, let lastChange { await lastChange.value }
    }

    /// The user asked for all of them, including those they disconnected before.
    @discardableResult
    func connectAll() -> Task<Void, Never> {
        enqueue { [self] in
            report(await perform { $0.connectAllDetected() })
            allowConnecting(AgentApp.allCases.filter { statuses[$0] == .connected })
        }
    }

    @discardableResult
    func connect(_ app: AgentApp) -> Task<Void, Never> {
        enqueue { [self] in
            let failure = await perform { connector in Self.failure { try connector.connect(app) } }
            if statuses[app] == .connected { allowConnecting([app]) }
            finish(failure, changed: failure == nil ? [app] : [])
        }
    }

    /// Remembered first, so whatever happens next, Renn doesn't connect it again on its own.
    @discardableResult
    func disconnect(_ app: AgentApp) -> Task<Void, Never> {
        enqueue { [self] in
            do { try updateDisconnected { $0.insert(app.rawValue) } } catch {
                return finish(error.localizedDescription, changed: [])
            }
            let failure = await perform { connector in Self.failure { try connector.disconnect(app) } }
            finish(failure, changed: failure == nil ? [app] : [])
        }
    }

    private func allowConnecting(_ apps: [AgentApp]) {
        do { try updateDisconnected { $0.subtract(apps.map(\.rawValue)) } } catch { errorMessage = error.localizedDescription }
    }

    private func updateDisconnected(_ change: (inout Set<String>) -> Void) throws {
        var settings = settingsStore.load()
        let before = settings.disconnectedAgentApps
        change(&settings.disconnectedAgentApps)
        if settings.disconnectedAgentApps != before { try settingsStore.save(settings) }
    }

    private func report(_ result: AgentConnectionResult) {
        var failures = AgentApp.allCases.compactMap { result.failed[$0]?.localizedDescription }
        if let skillError = result.skillError { failures.append(skillError.localizedDescription) }
        finish(failures.isEmpty ? nil : failures.joined(separator: "\n"), changed: result.connected)
    }

    private func finish(_ failure: String?, changed: [AgentApp]) {
        errorMessage = failure
        if changed.contains(.claudeDesktop) { claudeChangedAt = Date() }
        updateClaudeRestart()
    }

    private func updateClaudeRestart() {
        guard let claudeChangedAt, let openedAt = claudeOpenedAt() else { return needsClaudeRestart = false }
        needsClaudeRestart = openedAt < claudeChangedAt
    }

    @discardableResult
    private func enqueue(_ work: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        pending += 1
        let previous = lastChange
        let change = Task {
            await previous?.value
            await work()
            pending -= 1
        }
        lastChange = change
        return change
    }

    private func perform<Value: Sendable>(_ work: @escaping @Sendable (AgentConnector) -> Value) async -> Value {
        let (value, statuses) = await Task.detached(priority: .userInitiated) { [connector] in
            (work(connector), Dictionary(uniqueKeysWithValues: AgentApp.allCases.map { ($0, connector.status(of: $0)) }))
        }.value
        self.statuses = statuses
        updateClaudeRestart()
        return value
    }

    private nonisolated static func failure(_ work: () throws -> Void) -> String? {
        do { try work(); return nil } catch { return error.localizedDescription }
    }

    /// An open Claude Desktop that doesn't say when it was opened counts as opened before any change.
    private static func claudeOpenedAt() -> Date? {
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.anthropic.claudefordesktop").first
            .map { $0.launchDate ?? .distantPast }
    }
}

private struct AIAppsSettings: View {
    @ObservedObject var connections: AgentConnections
    @State private var didCopy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsGroup(title: "Let your AI read your sessions") {
                if connections.canConnectMore {
                    SettingsButton("Connect All", .strong) { connections.connectAll() }.disabled(connections.isBusy)
                }
            } rows: {
                ForEach(connections.visibleApps) { app in
                    AgentAppRow(app: app, connections: connections) {
                        Note("Connected")
                        SettingsButton("Disconnect", .ghost) { connections.disconnect(app) }
                            .accessibilityLabel("Disconnect \(app.name)")
                    }
                    RowDivider()
                }
                HStack(spacing: 12) {
                    Image(systemName: "curlybraces")
                        .font(.system(size: 14))
                        .foregroundStyle(NitTheme.inkSecondary)
                        .frame(width: 24, height: 24)
                        .accessibilityHidden(true)
                    Text("Any other MCP app")
                    Spacer(minLength: 0)
                    SettingsButton(didCopy ? "Copied" : "Copy Config", .ghost, action: copyConfig)
                        .help("Copy the MCP server settings to paste into another app")
                }
                .padding(.horizontal, 12)
                .frame(height: 52)
            }
            if let message = connections.errorMessage {
                InlineError(message: message)
            } else if connections.needsClaudeRestart {
                Note("Restart Claude Desktop to finish.")
            }
        }
    }

    private func copyConfig() {
        let server = MCPServerConfig(command: connections.connector.executablePath, args: AgentConnector.arguments)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let json = try? encoder.encode(["mcpServers": [AgentConnector.serverName: server]]) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(String(decoding: json, as: UTF8.self), forType: .string)
        didCopy = true
        Task {
            try? await Task.sleep(for: .seconds(2))
            didCopy = false
        }
    }

    private struct MCPServerConfig: Encodable {
        let command: String
        let args: [String]
    }
}

/// An AI app and whether it can read sessions, with a button to connect it where `canConnect` says so.
struct AgentAppRow<Connected: View>: View {
    let app: AgentApp
    @ObservedObject var connections: AgentConnections
    var canConnect = true
    var height: CGFloat = 52
    /// Shown once the app is connected.
    @ViewBuilder let connected: Connected

    var body: some View {
        HStack(spacing: 12) {
            AppIcon(app: app, bundleURL: connections.connector.bundleURL(for: app))
            Text(app.name).fontWeight(.medium)
            Spacer(minLength: 0)
            switch connections.statuses[app] {
            case nil:
                EmptyView()
            case .notInstalled:
                Note("Not installed").padding(.trailing, 12)
            case .conflict:
                Note("Another MCP server named renn already exists")
                    .multilineTextAlignment(.trailing)
                    .padding(.trailing, 12)
            case .disabled:
                Note("Turned off in \(app.name)").padding(.trailing, canConnect ? 0 : 12)
                if canConnect {
                    SettingsButton("Connect") { connections.connect(app) }.accessibilityLabel("Connect \(app.name)")
                }
            case .available where !canConnect, .needsUpdate where !canConnect:
                Note("Not connected").padding(.trailing, 12)
            case .available:
                SettingsButton("Connect") { connections.connect(app) }
                    .accessibilityLabel("Connect \(app.name)")
            case .needsUpdate:
                SettingsButton("Update") { connections.connect(app) }
                    .help("Connected to another copy of Renn")
                    .accessibilityLabel("Update \(app.name)")
            case .connected:
                connected
            }
        }
        .disabled(connections.isBusy)
        .padding(.horizontal, 12)
        .frame(height: height)
    }
}

/// The installed app's own icon, or its logo for command line tools and apps that aren't here.
private struct AppIcon: View {
    /// macOS leaves a margin around the artwork, 824 of 1024 points wide. Scaled away so icons match the logo tiles.
    private static let artworkScale: CGFloat = 1024 / 824

    let app: AgentApp
    let bundleURL: URL?

    var body: some View {
        Group {
            if let bundleURL {
                Image(nsImage: NSWorkspace.shared.icon(forFile: bundleURL.path(percentEncoded: false)))
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 24 * Self.artworkScale, height: 24 * Self.artworkScale)
            } else {
                BrandTile(app: app)
            }
        }
        .frame(width: 24, height: 24)
        .accessibilityHidden(true)
    }
}

// MARK: - Shortcuts

/// Captures the next key press for one action. Works only while Settings is in front.
@MainActor
final class ShortcutRecorder: ObservableObject {
    @Published private(set) var action: HotKeyAction?
    @Published private(set) var problem: String?

    private var monitor: MainActorCleanup?
    private var onRecording: (Bool) -> Void = { _ in }

    func start(
        _ action: HotKeyAction,
        in bindings: @escaping () -> HotKeyBindings,
        onRecording: @escaping (Bool) -> Void,
        onCapture: @escaping (HotKeyBinding) -> Void
    ) {
        stop()
        self.action = action
        self.onRecording = onRecording
        onRecording(true)
        nonisolated(unsafe) let token = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            receive(HotKeyCapture.evaluate(event, for: action, in: bindings()), onCapture: onCapture)
            return nil
        }
        monitor = MainActorCleanup { if let token { NSEvent.removeMonitor(token) } }
    }

    /// A rejected shortcut explains why and keeps listening for another.
    func receive(_ capture: HotKeyCapture, onCapture: (HotKeyBinding) -> Void) {
        switch capture {
        case .cancelled: stop()
        case .rejected(let reason): problem = reason
        case .accepted(let binding):
            stop()
            onCapture(binding)
        }
    }

    func stop() {
        problem = nil
        guard action != nil else { return }
        action = nil
        monitor = nil
        onRecording(false)
    }
}

private struct ShortcutSettings: View {
    @Binding var bindings: HotKeyBindings
    let onRecording: (Bool) -> Void
    @StateObject private var recorder = ShortcutRecorder()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsGroup(title: "Shortcuts") {
                SettingsButton("Reset", .ghost) {
                    recorder.stop()
                    bindings = HotKeyBindings()
                }
                .disabled(bindings.customizedCount == 0)
                .help("Go back to the default shortcuts")
            } rows: {
                ForEach(HotKeyAction.allCases, id: \.self) { action in
                    if action != HotKeyAction.allCases.first { RowDivider() }
                    SettingsRow(title: action.label) { recorderButton(action) }
                }
            }
            if let problem = recorder.problem { InlineError(message: problem) }
        }
        .onDisappear(perform: recorder.stop)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in recorder.stop() }
    }

    private func recorderButton(_ action: HotKeyAction) -> some View {
        let isRecording = recorder.action == action
        return HoverReader { isHovered in
            Button {
                if isRecording { return recorder.stop() }
                recorder.start(action, in: { bindings }, onRecording: onRecording) { bindings[action] = $0 }
            } label: {
                Group {
                    if isRecording {
                        Text("Press shortcut…")
                            .font(.system(size: 12))
                            .foregroundStyle(NitTheme.inkSecondary)
                    } else {
                        ShortcutBadge(bindings[action].displayString, fontSize: 12, opacity: 0.85)
                    }
                }
                .frame(width: 128, height: 32)
                .background {
                    Lifted(fill: isHovered || isRecording ? NitTheme.raisedHover : NitTheme.raised, cornerRadius: NitTheme.controlRadius, height: 2)
                }
                .overlay {
                    if isRecording {
                        RoundedRectangle(cornerRadius: NitTheme.controlRadius, style: .continuous)
                            .strokeBorder(NitTheme.ember, lineWidth: 1)
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
        .help(isRecording ? "Esc to cancel" : "Click, then press a new shortcut")
        .accessibilityLabel("\(action.label), \(isRecording ? "press shortcut" : bindings[action].displayString)")
    }
}

// MARK: - Capture

private struct CaptureSettings: View {
    @Binding var settings: NitSettings

    var body: some View {
        SettingsGroup(title: "Capture") {
            ToggleRow("Auto-record voice on start", $settings.autoNarrateOnStart)
            if !settings.autoNarrateOnStart {
                RowDivider()
                ToggleRow("Listen while pinning", $settings.autoListenOnPin)
                    .help("Only while you draw. Muting a session keeps it muted until you unmute it.")
            }
            RowDivider()
            ToggleRow("Record video", $settings.recordSessionVideo)
                .help("The active display, without sound, about 3 MB a minute. It pauses while you type a password.")
        }
    }
}

private struct WebPageSettings: View {
    @State private var isAddingExtension = false

    var body: some View {
        SettingsGroup(title: "Web pages") {
            SettingsRow(title: "Add page errors to pins") {
                SettingsButton("Browser Extension…") { isAddingExtension = true }
                    .help("For Chrome, Arc, Brave and Edge")
            }
        }
        .sheet(isPresented: $isAddingExtension) { BrowserExtensionSheet() }
    }
}

// MARK: - Voice and writing

private struct VoiceSettings: View {
    @Binding var settings: NitSettings
    @ObservedObject var model: WhisperModelManager
    let polishAvailability: OnDeviceAvailability
    let actions: SettingsActions
    /// Goes up when a key changes, since speech and summaries may share it.
    @State private var keyRevision = 0

    private var canPolish: Bool { settings.writingProvider != .appleOnDevice || polishAvailability.isAvailable }

    var body: some View {
        SettingsGroup(title: "Voice") {
            SettingsRow(title: "Speech engine") {
                Picker("Speech engine", selection: Binding { settings.transcriptionProvider } set: { settings.chooseTranscriptionProvider($0) }) {
                    ForEach(TranscriptionProvider.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
            }
            RowDivider()
            if let api = settings.transcriptionProvider.cloudAPI {
                CloudKeySettings(
                    api: api, caption: "Audio is sent only when you end a session and deleted right after.",
                    // Already stored by then; this is what the window shows.
                    onKeySaved: { settings.useSpeechServiceForWriting(keyAccount: api.keyAccount) },
                    revision: $keyRevision, actions: actions, keychain: actions.keychain
                )
                .id(api.keyAccount)
                if let note = settings.speechKeyNote {
                    RowDivider()
                    CaptionRow(note)
                }
                if let provider = settings.suggestedWritingProvider {
                    RowDivider()
                    SettingsButton("Use \(provider.label) for ticket summaries too", .ghost) { settings.chooseWritingProvider(provider) }
                        .help("Uses the same key. \(privacyCaption(of: provider))")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 8)
                }
            } else {
                localRows
            }
        }
        .onChange(of: settings.transcriptionProvider) { _, provider in
            guard let api = provider.cloudAPI else { return }
            Task {
                let status = await actions.keychain.status(of: api.keyAccount) { await actions.onResolveCloudKeyStatus(api) }
                guard status.source == .saved else { return }
                // The window may be gone by now, and then only the first of these has an effect.
                actions.onSpeechKeyReady(api.keyAccount)
                settings.useSpeechServiceForWriting(keyAccount: api.keyAccount)
            }
        }
        SettingsGroup(title: "Writing") {
            SettingsRow(title: "Ticket summaries") {
                Picker("Ticket summaries", selection: Binding { settings.writingProvider } set: { settings.chooseWritingProvider($0) }) {
                    ForEach(WritingProvider.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
            }
            RowDivider()
            polishRow
            if settings.writingProvider.seesScreenshots {
                RowDivider()
                ToggleRow("Include annotated screenshots", $settings.sendScreenshotsToCloudLLM)
                    .help("Only those of pins checked for export.")
            }
            if let api = settings.writingProvider.cloudAPI {
                RowDivider()
                CloudKeySettings(
                    api: api,
                    caption: privacyCaption(of: settings.writingProvider),
                    // OpenAI and Groq use the key that speech may already have.
                    showsSavedKeyAsReady: settings.writingProvider != .anthropic,
                    revision: $keyRevision, actions: actions, keychain: actions.keychain
                )
                .id(api.keyAccount)
            }
        }
    }

    private func privacyCaption(of provider: WritingProvider) -> String {
        provider.privacyCaption(includingScreenshots: settings.sendScreenshotsToCloudLLM)
    }

    @ViewBuilder
    private var localRows: some View {
        SettingsRow(title: "Whisper model") {
            Picker("Whisper model", selection: $settings.whisperModel) {
                ForEach(WhisperModelVariant.allCases, id: \.self) { variant in
                    Text("\(variant.label) (\(variant.approximateSize))").tag(variant)
                }
            }
            .labelsHidden()
            .fixedSize()
            .help("What you say never leaves this Mac. Apple’s on-device recognizer stands in if you remove the model.")
        }
        RowDivider()
        modelRow
        RowDivider()
        CaptionRow("Transcribes once, when you end a session.")
    }

    private var polishRow: some View {
        SettingsRow(title: "Rewrite pins automatically") {
            if settings.writingProvider == .appleOnDevice {
                Note(polishAvailability.isAvailable
                    ? "Apple Intelligence ready"
                    : "Requires macOS 26 with Apple Intelligence enabled")
            }
            Toggle("Rewrite pins automatically", isOn: $settings.structureTicketsOnDevice)
                .toggleStyle(.switch)
                .controlSize(.small)
                .labelsHidden()
                .disabled(!canPolish)
        }
        .help(polishHelp)
    }

    private var polishHelp: String {
        if let api = settings.writingProvider.cloudAPI {
            return "When a session ends, \(api.name) turns what you said into a summary and clear pins."
        }
        return switch polishAvailability {
        case .available: "When a session ends, turns what you said into a clear title and note. Nothing leaves this Mac."
        case .unavailable(let reason): reason
        }
    }

    @ViewBuilder
    private var modelRow: some View {
        if model.isRemoving {
            statusRow("Removing…")
        } else {
            switch model.status {
            case .notDownloaded:
                statusRow("Not downloaded") { SettingsButton("Download", action: model.download) }
            case .downloading(let fraction):
                statusRow("Downloading \(Int(fraction * 100))%") {
                    ProgressView(value: fraction).frame(width: 80).tint(NitTheme.ink)
                    removeButton("Cancel")
                }
            case .loading: statusRow("Preparing…")
            case .ready: statusRow("Ready") { removeButton("Remove") }
            case .failed(let message):
                HStack(spacing: 12) {
                    InlineError(message: message)
                    Spacer(minLength: 0)
                    if model.hasFilesOnDisk { removeButton("Remove") }
                    SettingsButton("Retry", action: model.download)
                }
                .padding(12)
            }
        }
    }

    private func statusRow(_ status: String, @ViewBuilder control: () -> some View = { EmptyView() }) -> some View {
        SettingsRow(title: "Status") {
            Note(status).monospacedDigit()
            control()
        }
    }

    private func removeButton(_ title: String) -> some View {
        SettingsButton(title, .ghost) { Task { await model.remove() } }
    }
}

private struct CaptionRow: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Note(text).frame(maxWidth: .infinity, alignment: .leading).padding(12)
    }
}

/// The key of a cloud service, and what is sent there.
private struct CloudKeySettings: View {
    let api: CloudAPI
    let caption: String
    /// Says that a key is there instead of asking for one, until the user wants to change it.
    var showsSavedKeyAsReady = false
    var onKeySaved: @MainActor () -> Void = {}
    @Binding var revision: Int
    let actions: SettingsActions
    @ObservedObject var keychain: KeychainAccounts
    @State private var isChangingKey = false
    @State private var key = ""
    @State private var status: APIKeyStatus?
    @State private var error: String?

    var body: some View {
        VStack(spacing: 0) {
            if showsSavedKeyAsReady, status?.source == .saved, !isChangingKey {
                SettingsRow(title: "API key") {
                    Note("Using your saved \(api.name) key")
                    SettingsButton("Change", .ghost) { isChangingKey = true }
                }
            } else {
                APIKeyRow(
                    placeholder: api.keyPlaceholder, status: status, isChanging: keychain.isChanging(api.keyAccount),
                    onSave: save, onClear: { save("") }, key: $key
                )
            }
            if let message = error ?? deniedMessage { InlineError(message: message).padding([.horizontal, .bottom], 12) }
            RowDivider()
            HStack(spacing: 12) {
                Note(caption)
                Spacer(minLength: 0)
                SettingsButton("Get Key ↗", .ghost) { NSWorkspace.shared.open(api.keyPage) }
                    .help("Create an API key at \(api.name)")
            }
            .padding(12)
        }
        .task(id: revision) { status = await keychain.status(of: api.keyAccount) { await actions.onResolveCloudKeyStatus(api) } }
    }

    private var deniedMessage: String? {
        status?.source == .denied ? "Renn couldn’t read this key. Save it again." : nil
    }

    private func save(_ newKey: String) {
        Task {
            do {
                try await keychain.change(api.keyAccount) { try await actions.onSaveCloudKey(newKey, api) }
                key = ""
                error = nil
                isChangingKey = false
                if !newKey.isEmpty { onKeySaved() }
            } catch {
                self.error = error.localizedDescription
            }
            revision += 1
        }
    }
}

// MARK: - Web bridge

private struct WebBridgeSettings: View {
    @Binding var settings: NitSettings
    @State private var didCopy = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsGroup(title: "Web Bridge") {
                ToggleRow("Listen on localhost:\(String(settings.webBridgePort))", $settings.webBridgeEnabled)
                    .help("Add console errors, failed requests and React component names to pins. Listens on this Mac, only during a session.")
                RowDivider()
                SettingsRow(title: "Script for Safari and Firefox") {
                    SettingsButton(didCopy ? "Copied" : "Copy Snippet", action: copySnippet)
                        .help("Add it to your web app")
                }
            }
            if let error { InlineError(message: error) }
        }
    }

    private func copySnippet() {
        guard let snippet = WebBridgeSnippet.load(port: settings.webBridgePort) else {
            return error = "The snippet is missing from this build. Copy web/renn-bridge.js from the repository instead."
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(snippet, forType: .string)
        error = nil
        didCopy = true
        Task {
            try? await Task.sleep(for: .seconds(2))
            didCopy = false
        }
    }
}

/// `web/renn-bridge.js`, which `build-app.sh` puts in the app's resources.
enum WebBridgeSnippet {
    static func load(
        from url: URL? = Bundle.main.url(forResource: "renn-bridge", withExtension: "js"),
        port: UInt16
    ) -> String? {
        let source = url.flatMap { try? String(contentsOf: $0, encoding: .utf8) }
        return source?.replacingOccurrences(of: "127.0.0.1:\(NitSettings().webBridgePort)", with: "127.0.0.1:\(port)")
    }
}

struct BrowserExtensionSheet: View {
    var installer = BrowserExtensionInstaller()
    @State private var status: String?
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Add Renn to your browser").font(.system(size: 14, weight: .semibold))
                Note("Page errors and failed requests on localhost then reach your pins, with nothing to add to your app.")
            }
            VStack(alignment: .leading, spacing: 0) {
                step(1, "Open **\(ExtensionBrowser.extensionsPage)** in your browser.") {
                    HStack(spacing: 8) {
                        ForEach(ExtensionBrowser.installed) { browser in
                            SettingsButton(browser.name) { open(in: browser) }
                        }
                        SettingsButton("Copy Address", .ghost) {
                            copyAddress()
                            status = "Copied. Paste it into your browser’s address bar."
                        }
                    }
                    if let status { Note(status) }
                }
                RowDivider()
                step(2, "Turn on **Developer mode** at the top right, then click **Load unpacked**.") {}
                RowDivider()
                step(3, "Click **Reveal Folder** and drag **Extension** into the window your browser opened, then click **Select**.") {
                    SettingsButton("Reveal Folder", action: installer.reveal).disabled(error != nil)
                }
            }
            .modifier(CardChrome())
            if let error { InlineError(message: error) }
            HStack {
                Note("Renn keeps this folder up to date.")
                Spacer()
                SettingsButton("Done", .strong) { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 460)
        .font(.system(size: 13))
        .foregroundStyle(NitTheme.ink)
        .background(NitTheme.canvas)
        .onAppear {
            do { try installer.stage() } catch { self.error = error.localizedDescription }
        }
    }

    private func step(_ number: Int, _ text: LocalizedStringKey, @ViewBuilder controls: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("\(number)").fontWeight(.semibold).monospacedDigit().foregroundStyle(NitTheme.inkSecondary)
            VStack(alignment: .leading, spacing: 8) {
                Text(text).fixedSize(horizontal: false, vertical: true)
                controls()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
    }

    private func open(in browser: ExtensionBrowser) {
        copyAddress()
        Task {
            status = await browser.openExtensionsPage()
                ? "Opened \(browser.name). If you don’t see the page, paste the address: it’s copied."
                : "Couldn’t open \(browser.name). The address is copied, so you can paste it there."
        }
    }

    private func copyAddress() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(ExtensionBrowser.extensionsPage, forType: .string)
    }
}

// MARK: - Permissions

private struct PermissionSettings: View {
    @ObservedObject var permissions: PermissionsManager

    private var statuses: [(permission: Permission, status: PermissionStatus)] {
        [
            (.screenRecording, permissions.screenRecording), (.accessibility, permissions.accessibility),
            (.microphone, permissions.microphone), (.speechRecognition, permissions.speechRecognition),
        ]
    }

    /// A row each for what is missing, and one for all the rest.
    var body: some View {
        let missing = statuses.filter { $0.status != .granted }
        let granted = statuses.filter { $0.status == .granted }.map(\.permission.label)
        SettingsGroup(title: "Permissions") {
            ForEach(missing, id: \.permission) { permission, status in
                SettingsRow(title: permission.label) {
                    if status == .denied {
                        SettingsButton("Grant") { grant(permission) }.accessibilityLabel("Grant \(permission.label)")
                    } else {
                        Note("Asked when first used")
                    }
                }
                if permission != missing.last?.permission || !granted.isEmpty { RowDivider() }
            }
            if !granted.isEmpty {
                SettingsRow(title: granted.formatted(.list(type: .and, width: .narrow))) { Note("Allowed") }
            }
        }
    }

    private func grant(_ permission: Permission) {
        switch permission {
        case .screenRecording: permissions.requestScreenRecording()
        case .accessibility: permissions.openAccessibilitySettings()
        case .microphone, .speechRecognition: permissions.openSettings(for: permission)
        }
    }
}

// MARK: - Storage

private struct StorageSettings: View {
    private static let pruneDays = 14

    @Binding var settings: NitSettings
    let actions: SettingsActions

    @State private var keyframes = 30.0
    @State private var diskUsage: Int?
    @State private var isConfirmingPrune = false
    @State private var isPruning = false
    @State private var result: String?
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsGroup(title: "Storage") {
                SettingsRow(title: "Background screenshots") {
                    Slider(value: $keyframes, in: 10...60) { isEditing in
                        if !isEditing { settings.maxUnpinnedKeyframes = Int(keyframes.rounded()) }
                    }
                    .labelsHidden()
                    .frame(width: 128)
                    Text("\(Int(keyframes.rounded()))")
                        .monospacedDigit()
                        .foregroundStyle(NitTheme.inkSecondary)
                        .frame(width: 20, alignment: .trailing)
                }
                .help("How many screenshots a session keeps for the “before” view")
                RowDivider()
                SettingsRow(title: diskUsage.map { "\(NitTheme.byteCount($0)) used" } ?? "Measuring…") {
                    SettingsButton("Open Folder", .ghost, action: actions.onOpenDataFolder)
                    SettingsButton("Prune", .destructive) { isConfirmingPrune = true }
                        .disabled(isPruning)
                        .help("Delete sessions older than \(Self.pruneDays) days")
                }
            }
            if let result { Note(result) }
            if let error { InlineError(message: error) }
        }
        .onAppear { keyframes = Double(settings.maxUnpinnedKeyframes) }
        .task { diskUsage = await actions.onMeasureDiskUsage() }
        .confirmationDialog(
            "Delete sessions older than \(Self.pruneDays) days?",
            isPresented: $isConfirmingPrune
        ) {
            Button("Delete", role: .destructive, action: prune)
        } message: {
            Text("Their recordings, transcripts and screenshots are deleted from this Mac. Linear and GitHub issues are not affected.")
        }
    }

    private func prune() {
        guard let cutoff = Calendar.current.date(byAdding: .day, value: -Self.pruneDays, to: .now) else { return }
        isPruning = true
        Task {
            do {
                let count = try await actions.onPruneSessions(cutoff)
                result = count == 0 ? "No old sessions to delete." : "Deleted \(count) old session\(count == 1 ? "" : "s")."
                error = nil
            } catch {
                result = nil
                self.error = error.localizedDescription
            }
            diskUsage = await actions.onMeasureDiskUsage()
            isPruning = false
        }
    }
}

// MARK: - Linear

private struct LinearSettings: View {
    private static let keyPage = URL(string: "https://linear.app/settings/account/security")!

    @Binding var settings: NitSettings
    @Binding var keyStatus: APIKeyStatus?
    let actions: SettingsActions
    @ObservedObject var keychain: KeychainAccounts

    private enum Field { case team, state, label }

    @State private var key = ""
    @State private var teamKey = ""
    @State private var error: String?
    @FocusState private var focus: Field?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsGroup(title: "Linear") {
                SettingsButton("Get Key ↗", .ghost) { NSWorkspace.shared.open(Self.keyPage) }
                    .help("Create a personal API key in Linear")
            } rows: {
                APIKeyRow(
                    placeholder: "lin_api_…",
                    status: keyStatus,
                    isChanging: keychain.isChanging(KeychainHelper.linearAccount),
                    onSave: { key in update { try await actions.onSaveLinearKey(key) } },
                    onClear: { update { try await actions.onClearLinearKey() } },
                    key: $key
                )
                RowDivider()
                SettingsRow(title: "Team key") {
                    TextField("Team key", text: $teamKey, prompt: Text("Auto"))
                        .labelsHidden()
                        .font(.system(size: 12, design: .monospaced))
                        .focused($focus, equals: .team)
                        .onSubmit { teamKey = Self.cleaned(teamKey) }
                        .modifier(FieldChrome(isFocused: focus == .team))
                        .frame(width: 96)
                        .help("The letters before an issue number. Leave empty if your workspace has one team.")
                }
                RowDivider()
                nameRow("Default status", prompt: "Team default (e.g. Triage)", text: $settings.linearDefaultStateName, field: .state)
                    .help("The status new issues start in. Ignored if your team has no status with this name.")
                RowDivider()
                nameRow("Default label", prompt: "Optional (e.g. renn)", text: $settings.linearDefaultLabelName, field: .label)
                    .help("Added to every new issue. Ignored if Linear has no label with this name.")
                RowDivider()
                ToggleRow("Group pins into one issue", $settings.groupLinearIssues)
            }
            if let message = error ?? deniedMessage { InlineError(message: message) }
        }
        .onAppear { teamKey = settings.linearTeamKey }
        // Saved while typing, so closing the window right after loses nothing.
        .onChange(of: teamKey) { _, key in settings.linearTeamKey = Self.cleaned(key) }
        .onChange(of: focus) { old, _ in if old == .team { teamKey = Self.cleaned(teamKey) } }
    }

    private func nameRow(_ title: String, prompt: String, text: Binding<String>, field: Field) -> some View {
        SettingsRow(title: title) {
            TextField(title, text: text, prompt: Text(prompt))
                .labelsHidden()
                .font(.system(size: 12))
                .focused($focus, equals: field)
                .modifier(FieldChrome(isFocused: focus == field))
                .frame(width: 208)
        }
    }

    private var deniedMessage: String? {
        keyStatus?.source == .denied ? NitError.linearAPIKeyDenied.errorDescription : nil
    }

    private func update(_ change: @escaping @MainActor () async throws -> Void) {
        Task {
            do {
                try await keychain.change(KeychainHelper.linearAccount, change)
                key = ""
                error = nil
            } catch {
                self.error = error.localizedDescription
            }
            keyStatus = await keychain.status(of: KeychainHelper.linearAccount, actions.onResolveKeyStatus)
        }
    }

    private static func cleaned(_ teamKey: String) -> String {
        teamKey.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    }
}

// MARK: - GitHub

private extension SettingsActions {
    @MainActor
    func gitHubStatus() async -> APIKeyStatus {
        await keychain.status(of: KeychainHelper.githubAccount) { APIKeyStatus(source: await onResolveGitHubSource()) }
    }
}

private struct GitHubSettings: View {
    private static let tokenPage = URL(string: "https://github.com/settings/personal-access-tokens/new")!

    @Binding var settings: NitSettings
    @Binding var status: APIKeyStatus?
    let actions: SettingsActions
    @ObservedObject var keychain: KeychainAccounts

    private enum Field { case repo, label }

    @State private var token = ""
    @State private var repo = ""
    @State private var error: String?
    @FocusState private var focus: Field?

    static func label(for status: APIKeyStatus?) -> String {
        switch status?.source {
        case nil: "Checking"
        case .saved: "Saved"
        case .environment: "From \(KeychainHelper.githubVariable()?.name ?? "environment")"
        case .githubCLI: "Using GitHub CLI (gh)"
        case .denied: "Token unreadable"
        case .some(.none): "Not connected"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingsGroup(title: "GitHub") {
                SettingsButton("Get Token ↗", .ghost) { NSWorkspace.shared.open(Self.tokenPage) }
                    .help("Create a token that can read and write Issues and Contents of your repository")
            } rows: {
                row("Repository", prompt: "owner/repo", text: $repo, field: .repo)
                    .help("Where new issues go")
                RowDivider()
                row("Label", prompt: "Optional (e.g. feedback)", text: $settings.githubLabel, field: .label)
                    .help("Added to every new issue")
                RowDivider()
                SettingsRow(title: "Login") { Text(Self.label(for: status)).foregroundStyle(NitTheme.inkSecondary) }
                RowDivider()
                APIKeyRow(
                    title: "Access token",
                    placeholder: status?.source == .githubCLI ? "Not needed with gh" : "github_pat_…",
                    status: status,
                    isChanging: keychain.isChanging(KeychainHelper.githubAccount),
                    onSave: save,
                    onClear: { save("") },
                    key: $token
                )
            }
            if let message = error ?? problem { InlineError(message: message) }
            Note("Screenshots go to a separate \(GitHubClient.assetsBranch) branch, never to your code.")
        }
        .onAppear { repo = settings.githubRepo }
        // Saved while typing, so closing the window right after loses nothing.
        .onChange(of: repo) { _, repo in settings.githubRepo = Self.trimmed(repo) }
    }

    private func row(_ title: String, prompt: String, text: Binding<String>, field: Field) -> some View {
        SettingsRow(title: title) {
            TextField(title, text: text, prompt: Text(prompt))
                .labelsHidden()
                .font(.system(size: 12))
                .focused($focus, equals: field)
                .modifier(FieldChrome(isFocused: focus == field))
                .frame(width: 208)
        }
    }

    /// Nothing about a repository that is still being typed.
    private var problem: String? {
        if status?.source == .denied { return NitError.githubTokenDenied.errorDescription }
        let repo = Self.trimmed(repo)
        guard focus != .repo, !repo.isEmpty, GitHubRepository(repo) == nil else { return nil }
        return NitError.githubRepoInvalid.errorDescription
    }

    private func save(_ newToken: String) {
        Task {
            do {
                try await keychain.change(KeychainHelper.githubAccount) { try await actions.onSaveGitHubToken(newToken) }
                token = ""
                error = nil
            } catch {
                self.error = error.localizedDescription
            }
            status = await actions.gitHubStatus()
        }
    }

    private static func trimmed(_ repo: String) -> String { repo.trimmingCharacters(in: .whitespacesAndNewlines) }
}
