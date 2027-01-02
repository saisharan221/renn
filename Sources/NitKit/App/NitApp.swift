import AppKit
import Combine
import SwiftUI

public enum NitAppEntry {
    /// Runs the menubar app and never returns. Handle command-line flags before calling it.
    ///
    /// Plain AppKit on purpose. A SwiftUI `App` needs a scene, and macOS opens that scene as a blank window whenever Renn
    /// is launched again.
    @MainActor public static func run() {
        // Before the delegate, whose controller reads the settings this brings over.
        NitMigration.run()
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        app.mainMenu = delegate.makeMainMenu()
        // `NSApplication` doesn't retain its delegate.
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let controller: SessionController
    private(set) lazy var menuBar = MenuBarPanelController(
        onOpen: { [controller] in controller.permissions.refresh() },
        content: { [controller] in AnyView(MenuBarContent(controller: controller, dismiss: $0)) }
    )
    private var iconUpdates: AnyCancellable?

    init(controller: SessionController = SessionController()) {
        self.controller = controller
    }

    /// Never on screen, as Renn has no menu bar of its own, but its shortcuts work in every Renn window.
    func makeMainMenu() -> NSMenu {
        func item(_ title: String, _ action: Selector, _ key: String, shift: Bool = false, target: AnyObject? = nil) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = shift ? [.command, .shift] : .command
            item.target = target
            return item
        }
        let menus: [(title: String, items: [NSMenuItem])] = [
            ("Renn", [
                item("Settings…", #selector(openSettings), ",", target: self),
                .separator(),
                item("Quit Renn", #selector(NSApplication.terminate(_:)), "q"),
            ]),
            ("Edit", [
                item("Undo", Selector(("undo:")), "z"),
                item("Redo", Selector(("redo:")), "z", shift: true),
                .separator(),
                item("Cut", #selector(NSText.cut(_:)), "x"),
                item("Copy", #selector(NSText.copy(_:)), "c"),
                item("Paste", #selector(NSText.paste(_:)), "v"),
                item("Select All", #selector(NSText.selectAll(_:)), "a"),
            ]),
            ("Window", [item("Close", #selector(NSWindow.performClose(_:)), "w")]),
        ]
        let main = NSMenu()
        for (title, items) in menus {
            let submenu = NSMenu(title: title)
            submenu.items = items
            let holder = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            holder.submenu = submenu
            main.addItem(holder)
        }
        return main
    }

    @objc private func openSettings() {
        menuBar.close()
        controller.openSettings()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        iconUpdates = controller.$liveSession.map { $0 != nil }.removeDuplicates().sink { [menuBar] isLive in
            menuBar.setIcon(isRecording: isLive)
        }
        controller.activate()
        Task.detached(priority: .utility) { BrowserExtensionInstaller().updateIfStaged() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Opening Renn from Finder or Spotlight while it runs shows the menubar panel.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        menuBar.openFromItem()
        return false
    }

    /// Saves the live session and pending review edits before quitting. Stays open if the user wants to keep edits that
    /// couldn't be saved.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Task {
            sender.reply(toApplicationShouldTerminate: await controller.prepareToQuit())
        }
        return .terminateLater
    }
}

private struct MenuBarContent: View {
    @ObservedObject var controller: SessionController
    let dismiss: () -> Void

    var body: some View {
        MenuBarView(
            permissions: controller.permissions,
            updater: controller.updater,
            liveSession: controller.liveSession,
            recentSessions: controller.recentSessions,
            transcribingSessionIDs: controller.transcribingSessionIDs,
            errorMessage: controller.errorMessage,
            shortcuts: controller.shortcuts,
            recordsVideo: Binding { controller.recordsVideo } set: { controller.setRecordsVideo($0) },
            onStartSession: closing(controller.startSession),
            onEndSession: closing(controller.endSession),
            onPinIssue: closing(controller.pinIssue),
            onOpenReview: { id in closing { controller.openReview(id) }() },
            onCopyBrief: controller.copyBrief,
            onDeleteSession: controller.deleteSession,
            onOpenSettings: closing(controller.openSettings),
            onOpenWelcomeGuide: closing { controller.openOnboarding() },
            onQuit: { NSApp.terminate(nil) }
        )
    }

    private func closing(_ action: @escaping () -> Void) -> () -> Void {
        {
            dismiss()
            action()
        }
    }
}
