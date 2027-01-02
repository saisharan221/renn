import AppKit
import Combine
import SwiftUI
import Testing
@testable import NitKit

@MainActor
private final class MenuState: ObservableObject {
    @Published var live: LiveSessionStatus?
    @Published var recents: [SessionSummary] = []
    @Published var error: String?
    @Published var recordsVideo = true
    var isTrusted = true
    lazy var permissions = PermissionsManager(hasScreenRecording: { [unowned self] in isTrusted }, hasAccessibility: { [unowned self] in isTrusted })
    let updater: AppUpdater
    /// Called by Start Session.
    var dismiss: () -> Void = {}

    init(updater: AppUpdater = .idle()) { self.updater = updater }

    func setRecents(_ count: Int) {
        recents = (0..<count).map {
            SessionSummary(
                session: QASession(id: "\($0)", startedAt: Date(timeIntervalSince1970: 0)),
                directory: URL(filePath: "/nowhere"), totalBytes: 0
            )
        }
    }

    var view: MenuBarView {
        MenuBarView(
            permissions: permissions, updater: updater, liveSession: live, recentSessions: recents, errorMessage: error,
            recordsVideo: Binding { [unowned self] in recordsVideo } set: { [unowned self] in recordsVideo = $0 },
            onStartSession: { [weak self] in self?.dismiss() }, onEndSession: {}, onPinIssue: {}, onOpenReview: { _ in },
            onCopyBrief: { _ in Task { true } }, onDeleteSession: { _ in }, onOpenSettings: {}, onOpenWelcomeGuide: {}, onQuit: {}
        )
    }
}

private struct Menu: View {
    @ObservedObject var state: MenuState
    var body: some View { state.view }
}

@MainActor
@Suite(.serialized) struct MenuBarPanelTests {
    /// Off every screen, so nothing shows while testing.
    private static let anchor = NSRect(x: -30000, y: -20000, width: 30, height: 24)
    private static let visible = NSRect(x: -30500, y: -22000, width: 2000, height: 2000)

    private func makePanel(_ state: MenuState) -> MenuBarPanelController {
        MenuBarPanelController(onOpen: { state.permissions.refresh() }) { dismiss in
            state.dismiss = dismiss
            return AnyView(Menu(state: state))
        }
    }

    /// Measured apart from the panel, in a window like it: text heights depend on the pixels of the screen.
    private func contentHeight(_ state: MenuState) -> CGFloat {
        let window = NSWindow(contentRect: NSRect(x: -30000, y: -21000, width: MenuBarView.width, height: 100), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: state.view)
        window.contentView = host
        return host.fittingSize.height.rounded(.up)
    }

    /// The panel is exactly as tall as its content, still hangs from the menubar, and is painted from edge to edge.
    private func expectFit(_ controller: MenuBarPanelController, _ state: MenuState, _ step: Comment) async throws {
        let height = contentHeight(state)
        for _ in 0..<200 where controller.panel?.frame.height != height { try await Task.sleep(for: .milliseconds(5)) }
        let panel = try #require(controller.panel, step)
        #expect(panel.frame.height == height, step)
        #expect(panel.frame.width == MenuBarView.width, step)
        #expect(panel.frame.maxY == Self.anchor.minY - 4, step)
        let host = try #require(panel.contentView, step)
        host.layoutSubtreeIfNeeded()
        let image = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds), step)
        host.cacheDisplay(in: host.bounds, to: image)
        for y in [2, image.pixelsHigh / 2, image.pixelsHigh - 3] {
            #expect(image.colorAt(x: image.pixelsWide / 2, y: y)?.alphaComponent == 1, step)
        }
    }

    @Test func fitsItsContentThroughEveryChangeWhileOpen() async throws {
        let state = MenuState()
        state.isTrusted = false
        let controller = makePanel(state)
        controller.open(below: Self.anchor, in: Self.visible)
        defer { controller.close() }
        try await expectFit(controller, state, "permissions missing")
        let tallest = try #require(controller.panel).frame.height
        state.isTrusted = true
        state.permissions.refresh()
        try await expectFit(controller, state, "permissions granted")
        #expect(contentHeight(state) < tallest)
        for count in [1, 5, 1, 0] {
            state.setRecents(count)
            try await expectFit(controller, state, "\(count) sessions")
        }
        state.live = LiveSessionStatus(startedAt: Date())
        try await expectFit(controller, state, "recording")
        state.live = nil
        state.setRecents(1)
        try await expectFit(controller, state, "idle again")
        state.error = "Something went wrong, and saying so takes more than a single line in this narrow panel."
        try await expectFit(controller, state, "error")
        state.error = nil
        try await expectFit(controller, state, "error gone")
    }

    /// The bug: a height from an earlier opening was kept, with the shorter content centered in it.
    @Test func neverKeepsAHeightFromAnEarlierOpening() async throws {
        let state = MenuState()
        state.isTrusted = false
        let controller = makePanel(state)
        controller.open(below: Self.anchor, in: Self.visible)
        let before = try #require(controller.panel).frame.height
        controller.close()
        #expect(controller.panel == nil)

        state.isTrusted = true
        state.setRecents(1)
        controller.open(below: Self.anchor, in: Self.visible)
        defer { controller.close() }
        // Right from the first frame, permissions included.
        let height = try #require(controller.panel).frame.height
        #expect(height == contentHeight(state) && height < before)
        try await expectFit(controller, state, "reopened")
    }

    @Test func readsPermissionsOnceWhenItOpensAndRedrawsOnlyForChanges() async throws {
        var reads = 0, isTrusted = true, redraws = 0
        let permissions = PermissionsManager(hasScreenRecording: { reads += 1; return isTrusted }, hasAccessibility: { true })
        let observer = permissions.objectWillChange.sink { redraws += 1 }
        defer { observer.cancel() }
        let state = MenuState()
        state.permissions = permissions
        reads = 0
        let controller = makePanel(state)
        controller.open(below: Self.anchor, in: Self.visible)
        defer { controller.close() }
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: NSWindow())
        try await Task.sleep(for: .milliseconds(50))
        #expect(reads == 1 && redraws == 0)
        isTrusted = false
        permissions.refresh()
        #expect(redraws == 1 && permissions.screenRecording == .denied)
    }

    @Test func actionsAndEscapeTakeItOffTheScreenAtOnce() throws {
        let state = MenuState()
        let controller = makePanel(state)
        controller.open(below: Self.anchor, in: Self.visible)
        let first = try #require(controller.panel)
        #expect(first.isVisible && first.canBecomeKey && first.styleMask.contains(.nonactivatingPanel))
        state.dismiss()
        #expect(controller.panel == nil && !first.isVisible)

        controller.open(below: Self.anchor, in: Self.visible)
        let second = try #require(controller.panel)
        second.cancelOperation(nil)
        #expect(controller.panel == nil && !second.isVisible)
    }

    @Test func staysOnTheScreen() {
        let screen = NSRect(x: 0, y: 0, width: 1000, height: 800)
        let size = CGSize(width: 320, height: 200)
        let frame = { MenuBarPanelController.frame(for: size, below: NSRect(x: $0, y: 800, width: 30, height: 24), in: screen) }
        #expect(frame(500) == NSRect(x: 500, y: 596, width: 320, height: 200))
        #expect(frame(980).maxX == 992)
        #expect(frame(-50).minX == 8)
        let fraction = MenuBarPanelController.frame(
            for: CGSize(width: 320, height: 200.3), below: NSRect(x: 500, y: 800, width: 30, height: 24), in: screen
        )
        #expect(fraction.height == 201 && fraction.maxY == 796)
    }

    /// Too short for five sessions and an error: the panel fills the screen, and the footer is on it.
    @Test func keepsTheFooterOnAShortScreen() async throws {
        let state = MenuState()
        state.isTrusted = false
        state.setRecents(5)
        let short = NSRect(x: -30500, y: Self.anchor.minY - 300, width: 2000, height: 300)
        let controller = makePanel(state)
        controller.open(below: Self.anchor, in: short)
        defer { controller.close() }
        #expect(contentHeight(state) > 300)
        for _ in 0..<20 { try await Task.sleep(for: .milliseconds(5)) }
        let panel = try #require(controller.panel)
        #expect(panel.frame.height == 284 && panel.frame.minY >= short.minY && panel.frame.maxY <= Self.anchor.minY)
        let host = try #require(panel.contentView)
        #expect(host.fittingSize.height == 284)
        #expect(scrollView(in: host) != nil)

        // The footer's row looks the same as at the bottom of a panel with room for everything.
        let footer = try pixels(of: host, bottom: 36)
        controller.close()
        controller.open(below: Self.anchor, in: Self.visible)
        let tall = try #require(controller.panel?.contentView)
        #expect(scrollView(in: tall) == nil)
        #expect(try pixels(of: tall, bottom: 36) == footer)
    }

    private func scrollView(in view: NSView) -> NSScrollView? {
        view as? NSScrollView ?? view.subviews.lazy.compactMap { self.scrollView(in: $0) }.first
    }

    private func pixels(of view: NSView, bottom height: Int) throws -> [NSColor?] {
        view.layoutSubtreeIfNeeded()
        let image = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: image)
        let scale = image.pixelsHigh / Int(view.bounds.height)
        return (image.pixelsHigh - height * scale..<image.pixelsHigh).flatMap { y in
            stride(from: 20, to: image.pixelsWide - 20, by: 2).map { image.colorAt(x: $0, y: y) }
        }
    }

    // MARK: Icon

    /// The menubar's look follows the wallpaper, so the same image is drawn on light and dark ones.
    private func draw(_ icon: NSImage, scale: Int, on appearance: NSAppearance.Name) throws -> NSBitmapImageRep {
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 18 * scale, pixelsHigh: 18 * scale, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        bitmap.size = icon.size
        try #require(NSAppearance(named: appearance)).performAsCurrentDrawingAppearance {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
            icon.draw(in: NSRect(origin: .zero, size: icon.size))
            NSGraphicsContext.restoreGraphicsState()
        }
        return bitmap
    }

    @Test func theMenubarIconIsRennsMark() throws {
        let idle = NitMark.statusIcon(isRecording: false), recording = NitMark.statusIcon(isRecording: true)
        #expect(idle.size == NSSize(width: 18, height: 18) && recording.size == idle.size)
        #expect(idle.isTemplate && !recording.isTemplate)
        #expect(idle.accessibilityDescription == "Renn" && recording.accessibilityDescription == "Renn, recording")

        // A clear pixel or two on every side, and none of the edges half covered.
        for scale in [1, 2] {
            let bitmap = try draw(idle, scale: scale, on: .aqua), side = bitmap.pixelsWide
            let alphas = (0..<side).map { y in (0..<side).map { x in bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0 } }
            let rows = alphas.map { $0.max()! }, columns = (0..<side).map { x in alphas.map { $0[x] }.max()! }
            for line in [rows, columns] {
                #expect(line.indices.filter { line[$0] > 0.01 } == Array(scale..<side - scale))
                #expect(line[side - scale - 1] > 0.5)
            }
        }

        // While recording, the wave and the dot are red, and the pointer stays visible.
        for (appearance, isDark) in [(NSAppearance.Name.vibrantLight, false), (.vibrantDark, true)] {
            let bitmap = try draw(recording, scale: 2, on: appearance)
            for (x, y) in [(26, 26), (30, 6)] {
                let red = try #require(bitmap.colorAt(x: x, y: y))
                #expect(red.alphaComponent == 1 && red.redComponent > 0.75 && red.greenComponent < 0.35)
            }
            let pointer = try #require(bitmap.colorAt(x: 11, y: 11))
            #expect(pointer.alphaComponent == 1 && (isDark ? pointer.greenComponent > 0.95 : pointer.greenComponent < 0.15))
        }
    }

    // MARK: Video

    /// Just under Start Session, `y` points from the top.
    private func click(_ panel: NSPanel, x: CGFloat = 60, y: CGFloat = 101) throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            panel.sendEvent(try #require(NSEvent.mouseEvent(
                with: type, location: NSPoint(x: x, y: panel.frame.height - y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0
            )))
        }
    }

    @Test func theVideoSwitchIsOnlyThereWhileIdle() async throws {
        let state = MenuState()
        let controller = makePanel(state)
        controller.open(below: Self.anchor, in: Self.visible)
        defer { controller.close() }
        let panel = try #require(controller.panel)
        let idleHeight = panel.frame.height
        for isOn in [false, true] {
            try click(panel)
            for _ in 0..<200 where state.recordsVideo != isOn { try await Task.sleep(for: .milliseconds(5)) }
            #expect(state.recordsVideo == isOn)
            try await expectFit(controller, state, "video \(isOn)")
        }
        state.live = LiveSessionStatus(startedAt: Date())
        try await expectFit(controller, state, "recording")
        #expect(panel.frame.height < idleHeight)
    }

    @Test func theUpdateCardComesAndGoes() async throws {
        let server = StubbedGitHub.session { _ in .init(body: StubbedGitHub.release("0.2.0")) }
        let updates = UpdateEnvironment(currentVersion: AppVersion("0.1.0"), session: server)
        try await withController(SessionEnvironment(updates: updates)) { renn, _, _ in
            let state = MenuState(updater: renn.updater)
            let controller = makePanel(state)
            controller.open(below: Self.anchor, in: Self.visible)
            defer { controller.close() }
            let panel = try #require(controller.panel), height = panel.frame.height
            await state.updater.checkNow().value
            try await expectFit(controller, state, "available")
            #expect(panel.frame.height > height)

            state.live = LiveSessionStatus(startedAt: Date())
            try await expectFit(controller, state, "recording")
            state.live = nil
            state.updater.dismiss()
            try await expectFit(controller, state, "dismissed")
            #expect(panel.frame.height == height)
        }
    }

    /// Its next save would otherwise bring back what the menubar just changed.
    @Test func anOpenSettingsWindowFollowsTheMenubar() async throws {
        let changes = PassthroughSubject<Bool, Never>()
        var saved: [Bool] = [], isFollowing = false
        try await withController(SessionEnvironment()) { controller, _, _ in
            let actions = SettingsActions(
                connections: controller.agents, updater: controller.updater,
                recordsVideo: changes.handleEvents(receiveSubscription: { _ in isFollowing = true }).eraseToAnyPublisher(),
                onSaveSettings: { saved.append($0.recordSessionVideo) }, onRecordingShortcut: { _ in }, onSaveLinearKey: { _ in },
                onClearLinearKey: {}, onResolveKeyStatus: { APIKeyStatus(source: .none) }, onMeasureDiskUsage: { 0 },
                onPruneSessions: { _ in 0 }, onOpenDataFolder: {}
            )
            let window = NSWindow(contentRect: NSRect(x: -30000, y: -21000, width: 640, height: 480), styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: SettingsView(
                settings: NitSettings(), permissions: controller.permissions, voiceModel: controller.whisperModel, actions: actions
            ))
            window.orderFrontRegardless()
            defer { window.close() }
            for _ in 0..<200 where !isFollowing { try await Task.sleep(for: .milliseconds(5)) }
            for isOn in [false, true] {
                changes.send(isOn)
                for _ in 0..<200 where saved.last != isOn { try await Task.sleep(for: .milliseconds(5)) }
            }
            #expect(saved == [false, true])
        }
    }

    // MARK: Clicks

    @Test func onlyTheClickThatClosedThePanelIsIgnored() throws {
        let controller = makePanel(MenuState())
        defer { controller.close() }
        var mouse = (location: NSPoint(x: Self.anchor.midX, y: Self.anchor.midY), clicks: UInt32(1))
        controller.mouse = { mouse }
        let click = { controller.itemClicked(at: Self.anchor, in: Self.visible) }
        let resign = { controller.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification)) }

        click()
        #expect(controller.panel != nil)
        // The next click on the item takes the focus first, then arrives.
        mouse.clicks = 2
        resign()
        click()
        #expect(controller.panel == nil)
        // Any later one opens it, however soon.
        mouse.clicks = 3
        click()
        #expect(controller.panel != nil)

        // A click elsewhere, and right after it one on the item.
        mouse = (NSPoint(x: 0, y: 0), 4)
        resign()
        #expect(controller.panel == nil)
        mouse = (NSPoint(x: Self.anchor.midX, y: Self.anchor.midY), 5)
        click()
        #expect(controller.panel != nil)

        // The focus went away without a click while the mouse rests on the item.
        resign()
        mouse.clicks = 6
        click()
        #expect(controller.panel != nil)
    }
}

// MARK: - App shell

/// In the same serialized suite, because a window that takes the focus closes the panel. Everything on screen here is
/// closed again before the run loop could draw it.
extension MenuBarPanelTests {
    private func settingsWindows() -> [NSWindow] { NSApplication.shared.windows.filter { $0.title.contains("Settings") && $0.isVisible } }

    private func key(_ characters: String, _ modifiers: NSEvent.ModifierFlags = .command) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: 0
        ))
    }

    /// The bug: launching Renn while it ran opened an empty window called "Renn Settings".
    @Test func launchingAndReopeningNeverOpenABlankSettingsWindow() async throws {
        try await withController(SessionEnvironment(), configure: { $0.hasCompletedOnboarding = true }) { controller, _, _ in
            let app = NSApplication.shared
            let delegate = AppDelegate(controller: controller)
            let before = Set(app.windows.filter(\.isVisible).map(ObjectIdentifier.init))
            delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
            #expect(settingsWindows().isEmpty)

            for hasVisibleWindows in [false, true] {
                // `true` would let AppKit open a window of its own.
                #expect(!delegate.applicationShouldHandleReopen(app, hasVisibleWindows: hasVisibleWindows))
                let panel = try #require(delegate.menuBar.panel)
                #expect(panel.isVisible && panel.title == "Renn")
                #expect(settingsWindows().isEmpty)
                let opened = app.windows.filter { $0.isVisible && $0.styleMask.contains(.titled) && !before.contains(ObjectIdentifier($0)) }
                #expect(opened.isEmpty)
                // A second launch leaves the open panel alone.
                _ = delegate.applicationShouldHandleReopen(app, hasVisibleWindows: true)
                #expect(delegate.menuBar.panel === panel)
                delegate.menuBar.close()
            }
        }
    }

    @Test func commandCommaOpensTheRealSettingsWindow() async throws {
        try await withController(SessionEnvironment()) { controller, _, _ in
            let delegate = AppDelegate(controller: controller)
            let menu = delegate.makeMainMenu()
            #expect(settingsWindows().isEmpty)
            for _ in 0..<2 { #expect(menu.performKeyEquivalent(with: try key(","))) }
            let windows = settingsWindows()
            defer { windows.forEach { $0.close() } }
            #expect(windows.count == 1)
            let window = try #require(windows.first)
            #expect(window is EditableWindow)
            #expect(window.contentView is NSHostingView<SettingsView>)
        }
    }

    @Test func theMainMenuHasEveryStandardShortcut() async throws {
        try await withController(SessionEnvironment()) { controller, _, _ in
            let menu = AppDelegate(controller: controller).makeMainMenu()
            #expect(menu.items.map(\.title) == ["Renn", "Edit", "Window"])
            let shortcuts = menu.items.flatMap { $0.submenu?.items ?? [] }.filter { !$0.isSeparatorItem }.map {
                "\($0.title) \($0.keyEquivalentModifierMask.contains(.shift) ? "⇧" : "")⌘\($0.keyEquivalent.uppercased())"
            }
            #expect(shortcuts == [
                "Settings… ⌘,", "Quit Renn ⌘Q", "Undo ⌘Z", "Redo ⇧⌘Z", "Cut ⌘X", "Copy ⌘C", "Paste ⌘V", "Select All ⌘A", "Close ⌘W",
            ])
        }
    }
}
