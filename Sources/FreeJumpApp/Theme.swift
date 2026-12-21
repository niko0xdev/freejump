import AppKit
import SwiftUI

/// Adaptive Light / Dark tokens matching the FreeJump v0.4 Figma design
/// (Astryx Stone theme, `Foundations` and `09 · Dark backdrop`).
enum FJTheme {
    private static func dynamic(light: UInt32, lightAlpha: CGFloat = 1, dark: UInt32, darkAlpha: CGFloat = 1) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let hex = isDark ? dark : light
            let alpha = isDark ? darkAlpha : lightAlpha
            let r = CGFloat((hex >> 16) & 0xff) / 255.0
            let g = CGFloat((hex >> 8) & 0xff) / 255.0
            let b = CGFloat(hex & 0xff) / 255.0
            return NSColor(srgbRed: r, green: g, blue: b, alpha: alpha)
        })
    }

    // Surfaces
    static let bgBody = dynamic(light: 0xF0F0F7, dark: 0x101018)
    static let bgSurface = dynamic(light: 0xFFFFFF, dark: 0x1C1C23)
    static let bgPopover = dynamic(light: 0xFFFFFF, dark: 0x302F36)
    static let bgHover = dynamic(light: 0x25252A, lightAlpha: 0.05, dark: 0xF0F0F9, darkAlpha: 0.08)

    // Text
    static let textPrimary = dynamic(light: 0x25252A, dark: 0xF0F0F9)
    static let textSecondary = dynamic(light: 0x5F5F64, dark: 0xABABB3)
    static let textTertiary = dynamic(light: 0x8B8B92, dark: 0x7C7C84)

    // Borders & elevation
    static let borderDefault = dynamic(light: 0xE2E2E8, dark: 0xF0F0F9, darkAlpha: 0.10)
    static let borderSubtle = dynamic(light: 0x25252A, lightAlpha: 0.08, dark: 0xF0F0F9, darkAlpha: 0.08)
    static let borderHighlight = dynamic(light: 0xFFFFFF, lightAlpha: 0.70, dark: 0xFFFFFF, darkAlpha: 0.08)
    static let borderEmphasized = dynamic(light: 0x848489, dark: 0x5E5E64)
    static let shadowSoft = dynamic(light: 0x101018, lightAlpha: 0.07, dark: 0x000000, darkAlpha: 0.28)

    // Accent (Stone monochrome)
    static let accentDefault = dynamic(light: 0x25252A, dark: 0xF0F0F9)
    static let accentOn = dynamic(light: 0xFFFFFF, dark: 0x101018)

    // Status
    static let statusLive = dynamic(light: 0xC48A1C, dark: 0xE0B45A)
    static let statusInfo = dynamic(light: 0x516074, dark: 0x8EA4C0)
    static let statusSuccess = dynamic(light: 0x354F31, dark: 0x9EC498)
    static let statusSuccessBg = dynamic(light: 0x354F31, lightAlpha: 0.12, dark: 0xB3D0AF, darkAlpha: 0.14)
    static let statusWarning = dynamic(light: 0x524818, dark: 0xE9C46A)
    static let statusWarningBg = dynamic(light: 0xE9C46A, lightAlpha: 0.25, dark: 0xE9C46A, darkAlpha: 0.18)
    static let statusError = dynamic(light: 0x603C37, dark: 0xE88B8F)
    static let statusErrorBg = dynamic(light: 0xC9303A, lightAlpha: 0.12, dark: 0xC9303A, darkAlpha: 0.18)

    // Radii
    static let radiusInner: CGFloat = 6
    static let radiusElement: CGFloat = 11
    static let radiusContainer: CGFloat = 16
    static let radiusFloating: CGFloat = 20
    static let radiusComposer: CGFloat = 24
    static let radiusPage: CGFloat = 24
    static let radiusPill: CGFloat = 999

    // Spacing
    static let space2: CGFloat = 2
    static let space6: CGFloat = 6
    static let space8: CGFloat = 8
    static let space12: CGFloat = 12
    static let space16: CGFloat = 16
    static let space32: CGFloat = 32
}

enum FJAppearance: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: Self { self }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    var labelKey: String {
        switch self {
        case .system: return "appearance.system"
        case .light: return "appearance.light"
        case .dark: return "appearance.dark"
        }
    }
}

/// Official Figma `32:562` **Glide** flying-squirrel mascot poses.
enum GlideMascotPose: String, CaseIterable {
    case ready = "mascot-ready"
    case working = "mascot-working"
    case waiting = "mascot-waiting"
    case done = "mascot-done"
}

/// Normalized upward jump arc retained solely as a fallback if bundled PNG
/// brand assets are ever missing.
struct FreeJumpArcShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * w, y: rect.minY + (1.0 - y) * h)
        }
        var path = Path()
        path.move(to: pt(0.24, 0.30))
        path.addCurve(
            to: pt(0.76, 0.70),
            control1: pt(0.31, 0.64),
            control2: pt(0.54, 0.72)
        )
        path.move(to: pt(0.56, 0.78))
        path.addLine(to: pt(0.76, 0.70))
        path.addLine(to: pt(0.68, 0.49))
        return path
    }
}

/// Loads and caches the official Figma **Glide** brand PNG assets bundled in
/// `Sources/FreeJumpApp/Resources/` (with safe fallbacks).
enum FreeJumpBrandIcon {
    private static let lock = NSLock()
    private static var cache: [String: NSImage] = [:]

    static func loadPNG(_ name: String) -> NSImage? {
        lock.lock()
        if let existing = cache[name] {
            lock.unlock()
            return existing
        }
        lock.unlock()

        let url = Bundle.module.url(forResource: name, withExtension: "png")
            ?? Bundle.main.url(forResource: name, withExtension: "png")
        guard let url, let image = NSImage(contentsOf: url) else {
            return nil
        }

        lock.lock()
        cache[name] = image
        lock.unlock()
        return image
    }

    static var appIconImage: NSImage? {
        loadPNG("freejump-icon")
    }

    static func mascotImage(_ pose: GlideMascotPose) -> NSImage? {
        loadPNG(pose.rawValue)
    }

    static func menuBarTemplateImage(side: CGFloat = 18) -> NSImage {
        if let loaded = loadPNG("menubar-glide")?.copy() as? NSImage {
            loaded.size = NSSize(width: side, height: side)
            loaded.isTemplate = true
            return loaded
        }
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            let s = rect.width
            let lineWidth = max(1.65, s * 0.115)
            let arc = NSBezierPath()
            arc.move(to: NSPoint(x: s * 0.18, y: s * 0.25))
            arc.curve(
                to: NSPoint(x: s * 0.80, y: s * 0.74),
                controlPoint1: NSPoint(x: s * 0.27, y: s * 0.68),
                controlPoint2: NSPoint(x: s * 0.55, y: s * 0.77)
            )
            arc.move(to: NSPoint(x: s * 0.57, y: s * 0.84))
            arc.line(to: NSPoint(x: s * 0.80, y: s * 0.74))
            arc.line(to: NSPoint(x: s * 0.71, y: s * 0.49))
            arc.lineWidth = lineWidth
            arc.lineCapStyle = .round
            arc.lineJoinStyle = .round
            NSColor.black.setStroke()
            arc.stroke()
            return true
        }
        image.isTemplate = true
        return image
    }
}

/// Renders one of the 4 official Figma `33:571` **Glide** mascot poses.
struct GlideMascotView: View {
    let pose: GlideMascotPose
    var size: CGFloat = 26

    var body: some View {
        if let img = FreeJumpBrandIcon.mascotImage(pose) {
            Image(nsImage: img)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        } else {
            FreeJumpBrandMark(size: size)
        }
    }
}

/// Official FreeJump **Glide** squircle mark matching Figma `32:581`
/// and `Resources/FreeJump.icns`.
struct FreeJumpBrandMark: View {
    var size: CGFloat = 20

    var body: some View {
        if let img = FreeJumpBrandIcon.appIconImage {
            Image(nsImage: img)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                    .fill(FJTheme.accentDefault)
                FreeJumpArcShape()
                    .stroke(
                        FJTheme.accentOn,
                        style: StrokeStyle(lineWidth: max(1.6, size * 0.11), lineCap: .round, lineJoin: .round)
                    )
            }
            .frame(width: size, height: size)
            .accessibilityHidden(true)
        }
    }
}

enum StatusBadgeTone {
    case neutral, live, warning, success, error

    var foreground: Color {
        switch self {
        case .neutral: return FJTheme.textSecondary
        case .live: return FJTheme.statusLive
        case .warning: return FJTheme.statusWarning
        case .success: return FJTheme.statusSuccess
        case .error: return FJTheme.statusError
        }
    }

    var background: Color {
        switch self {
        case .neutral: return FJTheme.bgHover
        case .live: return FJTheme.statusWarningBg
        case .warning: return FJTheme.statusWarningBg
        case .success: return FJTheme.statusSuccessBg
        case .error: return FJTheme.statusErrorBg
        }
    }
}

struct FJStatusBadge: View {
    let text: String
    var tone: StatusBadgeTone = .neutral
    var showDot: Bool = false

    var body: some View {
        HStack(spacing: 5) {
            if showDot {
                Circle()
                    .fill(tone.foreground)
                    .frame(width: 6, height: 6)
            }
            Text(text)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
        }
        .foregroundStyle(tone.foreground)
        .padding(.horizontal, 9)
        .padding(.vertical, 3.5)
        .background(tone.background, in: Capsule())
    }
}

struct FJContextChip: View {
    let icon: String
    let label: String
    var muted: Bool = false

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .medium))
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .foregroundStyle(muted ? FJTheme.textTertiary : FJTheme.textSecondary)
        .padding(.horizontal, 10)
        .padding(.vertical, 4.5)
        .background(
            isHovered && !muted ? FJTheme.bgHover.opacity(1.6) : FJTheme.bgHover,
            in: Capsule()
        )
        .overlay(
            Capsule()
                .strokeBorder(FJTheme.borderSubtle, lineWidth: 1)
        )
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.15), value: isHovered)
    }
}

struct FJStepTimelineRow: View {
    enum StepState { case running, done, error }

    let state: StepState
    let title: String
    let meta: String?

    var body: some View {
        HStack(spacing: 8) {
            ZStack {
                switch state {
                case .running:
                    Circle()
                        .fill(FJTheme.statusLive)
                        .frame(width: 7, height: 7)
                case .done:
                    Image(systemName: "checkmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(FJTheme.statusSuccess)
                case .error:
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(FJTheme.statusError)
                }
            }
            .frame(width: 14, height: 14)

            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(state == .running ? FJTheme.textPrimary : FJTheme.textSecondary)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 4)

            if let meta, !meta.isEmpty {
                Text(meta)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(FJTheme.textTertiary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            state == .running ? FJTheme.bgHover : Color.clear,
            in: RoundedRectangle(cornerRadius: FJTheme.radiusElement, style: .continuous)
        )
    }
}

struct FJPrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(FJTheme.accentOn)
            .padding(.horizontal, 14)
            .padding(.vertical, 6.5)
            .background(
                FJTheme.accentDefault.opacity(isEnabled ? (configuration.isPressed ? 0.85 : 1.0) : 0.35),
                in: Capsule()
            )
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
            .animation(.spring(response: 0.22, dampingFraction: 0.8), value: configuration.isPressed)
    }
}

struct FJSecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(isEnabled ? FJTheme.textPrimary : FJTheme.textTertiary)
            .padding(.horizontal, 13)
            .padding(.vertical, 6.5)
            .background(
                configuration.isPressed ? FJTheme.bgHover : FJTheme.bgSurface,
                in: Capsule()
            )
            .overlay(
                Capsule()
                    .strokeBorder(FJTheme.borderDefault, lineWidth: 1)
            )
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
            .animation(.spring(response: 0.22, dampingFraction: 0.8), value: configuration.isPressed)
    }
}

private struct FJHoverCircleModifier: ViewModifier {
    let size: CGFloat
    @State private var isHovered = false

    func body(content: Content) -> some View {
        content
            .frame(width: size, height: size)
            .background(isHovered ? FJTheme.bgHover : Color.clear, in: Circle())
            .contentShape(Circle())
            .onHover { isHovered = $0 }
            .animation(.easeOut(duration: 0.15), value: isHovered)
    }
}

extension View {
    func fjHoverCircle(size: CGFloat = 26) -> some View {
        modifier(FJHoverCircleModifier(size: size))
    }
}
