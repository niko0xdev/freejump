import AppKit
import SwiftUI
import FreeJumpCore

/// Floating Skydive / Freefall-style drag-and-drop permission helper dialog.
/// Stays above System Settings so the user can drag `FreeJump.app` directly into
/// the Privacy & Security list.
struct PermissionSetupView: View {
    let kind: MacPermissionKind
    @ObservedObject var model: ChatWindowModel
    let onClose: () -> Void

    @State private var copiedPath = false
    @State private var status: MacPermissionStatus

    init(kind: MacPermissionKind, model: ChatWindowModel, onClose: @escaping () -> Void) {
        self.kind = kind
        self.model = model
        self.onClose = onClose
        self._status = State(initialValue: MacPermissionService.status(for: kind))
    }

    private var appPath: String {
        FreeJumpBundleLocator.appBundleURL().path
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Header
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(status.isGranted ? FJTheme.statusSuccessBg : FJTheme.statusWarningBg)
                        .frame(width: 36, height: 36)
                    Image(systemName: status.isGranted ? "checkmark.circle.fill" : kind.systemImage)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(status.isGranted ? FJTheme.statusSuccess : FJTheme.statusLive)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(Localizer.format("perm_drag.title", Localizer.string("mac_perm.\(kind.rawValue).title")))
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(FJTheme.textPrimary)
                    FJStatusBadge(
                        text: status.isGranted ? Localizer.string("perm_state.granted") : Localizer.string("perm_state.not_granted"),
                        tone: status.isGranted ? .success : .warning,
                        showDot: true
                    )
                }
                Spacer()
            }

            if status.isGranted {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.seal.fill")
                        .foregroundStyle(FJTheme.statusSuccess)
                    Text(Localizer.string("perm_drag.granted_message"))
                        .font(.system(size: 12.5))
                        .foregroundStyle(FJTheme.textPrimary)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(FJTheme.statusSuccessBg, in: RoundedRectangle(cornerRadius: FJTheme.radiusContainer, style: .continuous))
            } else {
                // Step 1
                stepRow(number: "1", text: Localizer.string("perm_drag.step1")) {
                    Button(Localizer.string("action.open_settings")) {
                        MacPermissionService.openSystemSettings(for: kind)
                    }
                    .buttonStyle(FJSecondaryButtonStyle())
                }

                // Step 2: Drag & Drop FreeJump.app tile
                VStack(alignment: .leading, spacing: 8) {
                    stepHeader(number: "2", text: Localizer.string("perm_drag.step2"))
                    DraggableAppTile()
                    HStack(spacing: 8) {
                        Button {
                            FreeJumpBundleLocator.revealInFinder()
                        } label: {
                            Label(Localizer.string("perm_drag.reveal_finder"), systemImage: "folder")
                        }
                        .buttonStyle(FJSecondaryButtonStyle())

                        Button {
                            FreeJumpBundleLocator.copyPath()
                            copiedPath = true
                        } label: {
                            Label(
                                copiedPath ? Localizer.string("doctor.copied") : Localizer.string("perm_drag.copy_path"),
                                systemImage: copiedPath ? "checkmark" : "doc.on.doc"
                            )
                        }
                        .buttonStyle(FJSecondaryButtonStyle())
                    }
                    Text(appPath)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(FJTheme.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                // Step 3
                stepHeader(number: "3", text: Localizer.string("perm_drag.step3"))
            }

            if kind.requiresRelaunchAfterGrant {
                HStack(spacing: 8) {
                    Text(Localizer.string("settings.mac.relaunch_note"))
                        .font(.system(size: 11))
                        .foregroundStyle(FJTheme.textSecondary)
                    Spacer()
                    Button(Localizer.string("perm_drag.relaunch")) {
                        FreeJumpBundleLocator.relaunch()
                    }
                    .buttonStyle(FJSecondaryButtonStyle())
                }
                .padding(10)
                .background(FJTheme.bgBody.opacity(0.65), in: RoundedRectangle(cornerRadius: FJTheme.radiusElement, style: .continuous))
            }

            Spacer(minLength: 0)

            HStack {
                Text(Localizer.string("perm_drag.float_hint"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(FJTheme.textTertiary)
                Spacer()
                Button(Localizer.string("action.done"), action: onClose)
                    .buttonStyle(FJPrimaryButtonStyle())
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 420)
        .background(FJTheme.bgPopover)
        .task {
            while !Task.isCancelled {
                let latest = MacPermissionService.status(for: kind)
                if latest != status {
                    status = latest
                    model.refreshPermissions()
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            status = MacPermissionService.status(for: kind)
            model.refreshPermissions()
        }
    }

    private func stepHeader(number: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(number)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(FJTheme.accentOn)
                .frame(width: 18, height: 18)
                .background(FJTheme.accentDefault, in: Circle())
            Text(text)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(FJTheme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func stepRow<Trailing: View>(number: String, text: String, @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(alignment: .center, spacing: 8) {
            stepHeader(number: number, text: text)
            Spacer()
            trailing()
        }
    }
}
