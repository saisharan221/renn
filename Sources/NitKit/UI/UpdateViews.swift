import SwiftUI

private extension AppUpdater.Phase {
    /// "Renn 0.2.0 available", and how it is coming along from there.
    var summary: String? {
        switch self {
        case .idle: nil
        case .upToDate: "Up to date"
        case .available(let release): "Renn \(release.version) available"
        case .downloading(let release, let fraction): "Downloading Renn \(release.version)… \(Int(fraction * 100))%"
        case .verifying: "Verifying signature…"
        case .installing: "Installing…"
        case .failed(_, let reason): reason
        }
    }
}

@MainActor
private func compactButton(
    _ title: String, _ prominence: TactileButtonStyle.Prominence, isWide: Bool = false, action: @escaping () -> Void
) -> some View {
    Button(action: action) {
        Text(title).fixedSize().padding(.horizontal, isWide ? 0 : 10).frame(maxWidth: isWide ? .infinity : nil).frame(height: 26)
    }
    .buttonStyle(TactileButtonStyle(prominence, cornerRadius: 7, fontSize: 12))
}

/// In the menubar while there is something to update to. Nothing otherwise.
struct UpdateCard: View {
    /// The same before and during the download, so nothing below it moves.
    private static let contentHeight: CGFloat = 34

    @ObservedObject var updater: AppUpdater

    var body: some View {
        if updater.isOffering, let release = updater.phase.release {
            content(release)
                .padding(.leading, 12)
                .padding(.trailing, 8)
                .padding(.vertical, 9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .modifier(CardChrome())
        }
    }

    @ViewBuilder
    private func content(_ release: AppRelease) -> some View {
        switch updater.phase {
        case .idle, .upToDate: EmptyView()
        case .available:
            HStack(spacing: 4) {
                VStack(alignment: .leading, spacing: 1) {
                    title
                    Link(destination: release.page) { HoverReader { Text("Release notes").underline($0) } }
                        .font(.system(size: 11))
                        .foregroundStyle(NitTheme.inkSecondary)
                }
                Spacer(minLength: 8)
                compactButton("Update", .strong, action: updater.update)
                dismissButton
            }
            .frame(height: Self.contentHeight)
        case .downloading(_, let fraction): progress(fraction, isCancellable: true)
        case .verifying, .installing: progress(1, isCancellable: false)
        case .failed(_, let reason):
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 4) {
                    InlineError(message: reason).padding(.top, 3)
                    Spacer(minLength: 0)
                    dismissButton
                }
                HStack(spacing: 4) {
                    compactButton("Try Again", .quiet, action: updater.update)
                    compactButton("Open Download", .ghost) { NSWorkspace.shared.open(release.page) }
                }
            }
        }
    }

    private var title: some View {
        Text(updater.phase.summary ?? "").font(.system(size: 12.5, weight: .medium).monospacedDigit())
    }

    private func progress(_ fraction: Double, isCancellable: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                title
                Spacer(minLength: 0)
                if isCancellable { compactButton("Cancel", .ghost, action: updater.cancel) }
            }
            .frame(maxHeight: .infinity)
            DownloadTrack(fraction: fraction).padding(.trailing, 4).padding(.bottom, 2)
        }
        .frame(height: Self.contentHeight)
    }

    private var dismissButton: some View {
        Button("Not now", systemImage: "xmark", action: updater.dismiss)
            .labelStyle(.iconOnly)
            .buttonStyle(IconButtonStyle(size: 22))
            .help("Hide until the next version")
    }
}

/// At the bottom of the Settings sidebar: which version this is, and whether there is a newer one.
struct UpdateFooter: View {
    @ObservedObject var updater: AppUpdater
    @Binding var checksAutomatically: Bool

    private var name: String { updater.currentVersion.map { "Renn v\($0)" } ?? "Renn" }

    private var status: String {
        if updater.currentVersion == nil { return "Development build" }
        if updater.isChecking { return "Checking…" }
        return updater.checkError ?? updater.phase.summary ?? "Not checked yet"
    }

    var body: some View {
        RowDivider().padding(.top, 4)
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.system(size: 12, weight: .medium))
                Text(status)
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(NitTheme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            action
            Toggle("Check automatically", isOn: $checksAutomatically)
                .toggleStyle(.checkbox)
                .controlSize(.small)
                .font(.system(size: 11))
                .foregroundStyle(NitTheme.inkSecondary)
                .help("Asks GitHub once a day. Nothing is installed until you click Update.")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var action: some View {
        switch updater.phase {
        case .idle, .upToDate:
            compactButton("Check for Updates", .quiet, isWide: true) { updater.checkNow() }
                .disabled(updater.isChecking || updater.currentVersion == nil)
        case .available: compactButton("Update", .strong, isWide: true, action: updater.update)
        case .downloading: compactButton("Cancel", .quiet, isWide: true, action: updater.cancel)
        case .verifying, .installing: compactButton("Update", .strong, isWide: true) {}.disabled(true)
        case .failed(let release, _):
            compactButton("Try Again", .quiet, isWide: true, action: updater.update)
            compactButton("Open Download", .ghost, isWide: true) { NSWorkspace.shared.open(release.page) }
        }
    }
}
