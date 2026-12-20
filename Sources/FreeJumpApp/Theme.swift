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

    // Borders
    static let borderDefault = dynamic(light: 0xE2E2E8, dark: 0xF0F0F9, darkAlpha: 0.10)
    static let borderEmphasized = dynamic(light: 0x848489, dark: 0x5E5E64)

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
    static let radiusInner: CGFloat = 4
    static let radiusElement: CGFloat = 8
    static let radiusContainer: CGFloat = 12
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

/// Normalized upward jump arc matching `scripts/render-icon.swift` and Figma `4:86`
/// (SwiftUI top-left origin: `y = 1 - appKitY`).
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

/// Generates crisp monochrome template icons for the macOS menu bar.
enum FreeJumpBrandIcon {
    static func menuBarTemplateImage(side: CGFloat = 18) -> NSImage {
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

            let dotR = s * 0.072
            let dotRect = NSRect(
                x: s * 0.17 - dotR,
                y: s * 0.14 - dotR,
                width: dotR * 2,
                height: dotR * 2
            )
            NSColor.black.setFill()
            NSBezierPath(ovalIn: dotRect).fill()
            return true
        }
        image.isTemplate = true
        return image
    }
}

/// Minimal geometric FreeJump mark matching Figma `brand/FreeJump mark` (`4:86`)
/// and the macOS app icon (`Resources/FreeJump.icns`).
struct FreeJumpBrandMark: View {
    var size: CGFloat = 20

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                .fill(FJTheme.accentDefault)
            FreeJumpArcShape()
                .stroke(
                    FJTheme.accentOn,
                    style: StrokeStyle(lineWidth: max(1.6, size * 0.11), lineCap: .round, lineJoin: .round)
                )
            if size >= 20 {
                GeometryReader { geo in
                    let dotSize = max(2.2, size * 0.11)
                    Circle()
                        .fill(FJTheme.statusLive)
                        .frame(width: dotSize, height: dotSize)
                        .position(x: geo.size.width * 0.24, y: geo.size.height * 0.80)
                }
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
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
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(tone.background, in: Capsule())
    }
}

struct FJContextChip: View {
    let icon: String
    let label: String
    var muted: Bool = false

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
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(FJTheme.bgHover, in: RoundedRectangle(cornerRadius: FJTheme.radiusInner + 2, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: FJTheme.radiusInner + 2, style: .continuous)
                .strokeBorder(FJTheme.borderDefault, lineWidth: 1)
        )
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
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            state == .running ? FJTheme.bgHover : Color.clear,
            in: RoundedRectangle(cornerRadius: FJTheme.radiusElement - 2, style: .continuous)
        )
    }
}

struct FJPrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(FJTheme.accentOn)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(
                FJTheme.accentDefault.opacity(isEnabled ? (configuration.isPressed ? 0.85 : 1.0) : 0.35),
                in: RoundedRectangle(cornerRadius: FJTheme.radiusElement, style: .continuous)
            )
    }
}

struct FJSecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(isEnabled ? FJTheme.textPrimary : FJTheme.textTertiary)
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(
                configuration.isPressed ? FJTheme.bgHover : FJTheme.bgSurface,
                in: RoundedRectangle(cornerRadius: FJTheme.radiusElement, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: FJTheme.radiusElement, style: .continuous)
                    .strokeBorder(FJTheme.borderDefault, lineWidth: 1)
            )
    }
}
