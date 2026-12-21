import AppKit
import SwiftUI
import FreeJumpCore

/// Compact Skydive-style drag-to-grant helper. It docks under the System
/// Settings window and shows only what the user needs: the app to drag, where
/// to drop it, and a close button. It closes itself once access is granted.
struct PermissionSetupView: View {
    let kind: MacPermissionKind
    @ObservedObject var model: ChatWindowModel
    let onClose: () -> Void

    @State private var status: MacPermissionStatus

    init(kind: MacPermissionKind, model: ChatWindowModel, onClose: @escaping () -> Void) {
        self.kind = kind
        self.model = model
        self.onClose = onClose
        self._status = State(initialValue: MacPermissionService.status(for: kind))
    }

    private var permissionTitle: String {
        Localizer.string("mac_perm.\(kind.rawValue).title")
    }

    private var targetName: String {
        if kind == .accessibility {
            let paneName = MacPermissionService.accessibilityPaneDisplayName()
            if paneName != "Accessibility" {
                return "\(permissionTitle) / \(paneName)"
            }
        }
        return permissionTitle
    }

    var body: some View {
        HStack(spacing: 12) {
            if status.isGranted {
                GlideMascotView(pose: .done, size: 36)
            } else {
                DraggableAppIcon(size: 40)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(status.isGranted
                     ? Localizer.format("perm_drag.enabled", permissionTitle)
                     : Localizer.string("perm_drag.drag_hint"))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(FJTheme.textPrimary)
                Text(kind.requiresRelaunchAfterGrant
                     ? Localizer.string("settings.mac.relaunch_note")
                     : Localizer.format("perm_drag.target", targetName))
                    .font(.system(size: 11.5))
                    .foregroundStyle(FJTheme.textSecondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 4)

            if kind.requiresRelaunchAfterGrant {
                if model.requestedPermissions.contains(kind) || status.isGranted {
                    Button(Localizer.string("perm_drag.relaunch")) {
                        FreeJumpBundleLocator.relaunch()
                    }
                    .buttonStyle(FJPrimaryButtonStyle())
                } else {
                    Button(Localizer.string("perm_drag.relaunch")) {
                        FreeJumpBundleLocator.relaunch()
                    }
                    .buttonStyle(FJSecondaryButtonStyle())
                }
            }

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(FJTheme.textSecondary)
                    .fjHoverCircle(size: 24)
            }
            .buttonStyle(.plain)
            .help(Localizer.string("action.close"))
            .accessibilityLabel(Localizer.string("action.close"))
        }
        .padding(.vertical, 12)
        .padding(.leading, 13)
        .padding(.trailing, 11)
        .frame(width: 390)
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: FJTheme.radiusFloating, style: .continuous).fill(.regularMaterial)
                RoundedRectangle(cornerRadius: FJTheme.radiusFloating, style: .continuous).fill(FJTheme.bgPopover.opacity(0.86))
            }
        )
        .overlay(
            RoundedRectangle(cornerRadius: FJTheme.radiusFloating, style: .continuous)
                .strokeBorder(FJTheme.borderDefault, lineWidth: FJTheme.hairline)
        )
        .task {
            while !Task.isCancelled {
                let latest = MacPermissionService.status(for: kind)
                if latest != status {
                    status = latest
                    model.refreshPermissions()
                    if latest.isGranted && !kind.requiresRelaunchAfterGrant {
                        try? await Task.sleep(for: .seconds(1.5))
                        onClose()
                        return
                    }
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }
}
