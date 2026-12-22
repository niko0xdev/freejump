import AppKit
import SwiftUI

/// Adaptive Light / Dark tokens for FreeJump's minimalist-modern macOS 14 design system
/// (Cool-Slate surfaces + Electric Indigo & Cyan accents, hairline borders, flat elevation).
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
    static let bgBody = dynamic(light: 0xF7F8FA, dark: 0x0D0E12)
    static let bgSurface = dynamic(light: 0xFFFFFF, dark: 0x13151B)
    static let bgPopover = dynamic(light: 0xFFFFFF, dark: 0x181B22)
    static let bgInput = dynamic(light: 0xF1F3F7, dark: 0x1B1E27)
    static let bgHover = dynamic(light: 0x0F172A, lightAlpha: 0.045, dark: 0xFFFFFF, darkAlpha: 0.06)
    static let bgSelected = dynamic(light: 0x4F46E5, lightAlpha: 0.08, dark: 0x6366F1, darkAlpha: 0.14)

    // Text
    static let textPrimary = dynamic(light: 0x0F172A, dark: 0xF4F5F8)
    static let textSecondary = dynamic(light: 0x525C6E, dark: 0x9CA3B4)
    static let textTertiary = dynamic(light: 0x8B95A7, dark: 0x687083)

    // Hairline borders & flat elevation
    static let hairline: CGFloat = 0.5
    static let strokeFocused: CGFloat = 1.0
    static let borderSubtle = dynamic(light: 0x0F172A, lightAlpha: 0.07, dark: 0xFFFFFF, darkAlpha: 0.07)
    static let borderDefault = dynamic(light: 0x0F172A, lightAlpha: 0.10, dark: 0xFFFFFF, darkAlpha: 0.11)
    static let borderHighlight = dynamic(light: 0xFFFFFF, lightAlpha: 0.65, dark: 0xFFFFFF, darkAlpha: 0.10)
    static let borderEmphasized = dynamic(light: 0x4F46E5, lightAlpha: 0.45, dark: 0x818CF8, darkAlpha: 0.55)
    static let shadowSoft: Color = .clear

    // Brand accent (Electric Indigo + Cyan)
    static let accentDefault = dynamic(light: 0x4F46E5, dark: 0x6366F1)
    static let accentHover = dynamic(light: 0x4338CA, dark: 0x818CF8)
    static let accentSecondary = dynamic(light: 0x06B6D4, dark: 0x38BDF8)
    static let accentSoft = dynamic(light: 0x4F46E5, lightAlpha: 0.09, dark: 0x818CF8, darkAlpha: 0.15)
    static let accentOn = dynamic(light: 0xFFFFFF, dark: 0xFFFFFF)
    static let accentGradient = LinearGradient(
        colors: [accentDefault, accentSecondary],
        startPoint: .leading,
        endPoint: .trailing
    )

    // Crisp semantic status colors
    static let statusLive = dynamic(light: 0x4F46E5, dark: 0x818CF8)
    static let statusLiveBg = dynamic(light: 0x4F46E5, lightAlpha: 0.10, dark: 0x818CF8, darkAlpha: 0.16)
    static let statusInfo = dynamic(light: 0x0284C7, dark: 0x38BDF8)
    static let statusInfoBg = dynamic(light: 0x0284C7, lightAlpha: 0.10, dark: 0x38BDF8, darkAlpha: 0.15)
    static let statusSuccess = dynamic(light: 0x059669, dark: 0x34D399)
    static let statusSuccessBg = dynamic(light: 0x059669, lightAlpha: 0.10, dark: 0x34D399, darkAlpha: 0.15)
    static let statusWarning = dynamic(light: 0xD97706, dark: 0xFBBF24)
    static let statusWarningBg = dynamic(light: 0xD97706, lightAlpha: 0.11, dark: 0xFBBF24, darkAlpha: 0.15)
    static let statusError = dynamic(light: 0xDC2626, dark: 0xF87171)
    static let statusErrorBg = dynamic(light: 0xDC2626, lightAlpha: 0.10, dark: 0xF87171, darkAlpha: 0.15)

    // Shared multi-agent worker palette (single source of truth for TargetOverlay & ParallelViews)
    static let workerPalette: [Color] = [
        Color(red: 0.388, green: 0.400, blue: 0.945), // Indigo 0x6366F1
        Color(red: 0.024, green: 0.714, blue: 0.831), // Cyan   0x06B6D4
        Color(red: 0.063, green: 0.725, blue: 0.506), // Emerald 0x10B981
        Color(red: 0.925, green: 0.282, blue: 0.600), // Rose   0xEC4899
    ]

    // Radii
    static let radiusInner: CGFloat = 6
    static let radiusElement: CGFloat = 9
    static let radiusContainer: CGFloat = 13
    static let radiusFloating: CGFloat = 16
    static let radiusComposer: CGFloat = 16
    static let radiusPage: CGFloat = 20
    static let radiusPill: CGFloat = 999

    // Spacing
    static let space2: CGFloat = 2
    static let space6: CGFloat = 6
    static let space8: CGFloat = 8
    static let space12: CGFloat = 12
    static let space16: CGFloat = 16
    static let space32: CGFloat = 32
}

/// Centralized motion curves and transitions for FreeJump UI.
enum FJMotion {
    static let snappy = Animation.spring(response: 0.24, dampingFraction: 0.84)
    static let smooth = Animation.spring(response: 0.34, dampingFraction: 0.86)
    static let bouncy = Animation.spring(response: 0.30, dampingFraction: 0.72)
    static let micro = Animation.easeOut(duration: 0.14)

    static let popIn: AnyTransition = .asymmetric(
        insertion: .opacity
            .combined(with: .scale(scale: 0.97, anchor: .top))
            .combined(with: .move(edge: .top)),
        removal: .opacity
            .combined(with: .scale(scale: 0.98, anchor: .top))
    )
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

        let url = FreeJumpResources.bundle.url(forResource: name, withExtension: "png")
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
        case .live: return FJTheme.statusLiveBg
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

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var sonarExpanded = false

    var body: some View {
        HStack(spacing: 5) {
            if showDot {
                ZStack {
                    if tone == .live && !reduceMotion {
                        Circle()
                            .stroke(tone.foreground.opacity(sonarExpanded ? 0.0 : 0.65), lineWidth: 1)
                            .frame(width: 6, height: 6)
                            .scaleEffect(sonarExpanded ? 2.4 : 1.0)
                    }
                    Circle()
                        .fill(tone.foreground)
                        .frame(width: 5.5, height: 5.5)
                }
                .frame(width: 8, height: 8)
                .onAppear {
                    guard tone == .live && !reduceMotion else { return }
                    sonarExpanded = false
                    withAnimation(.easeOut(duration: 1.4).repeatForever(autoreverses: false)) {
                        sonarExpanded = true
                    }
                }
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
        .foregroundStyle(muted ? FJTheme.textTertiary : (isHovered ? FJTheme.textPrimary : FJTheme.textSecondary))
        .padding(.horizontal, 8.5)
        .padding(.vertical, 3.5)
        .background(
            isHovered && !muted ? FJTheme.bgHover.opacity(1.8) : FJTheme.bgHover,
            in: Capsule()
        )
        .overlay(
            Capsule()
                .strokeBorder(isHovered && !muted ? FJTheme.borderDefault : FJTheme.borderSubtle, lineWidth: FJTheme.hairline)
        )
        .onHover { isHovered = $0 }
        .animation(FJMotion.micro, value: isHovered)
    }
}

struct FJStepTimelineRow: View {
    enum StepState { case running, done, error }

    let state: StepState
    let title: String
    let meta: String?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulsing = false

    var body: some View {
        HStack(spacing: 8) {
            ZStack {
                switch state {
                case .running:
                    ZStack {
                        if !reduceMotion {
                            Circle()
                                .stroke(FJTheme.statusLive.opacity(pulsing ? 0.0 : 0.65), lineWidth: 1)
                                .frame(width: 6, height: 6)
                                .scaleEffect(pulsing ? 2.4 : 1.0)
                        }
                        Circle()
                            .fill(FJTheme.statusLive)
                            .frame(width: 6, height: 6)
                    }
                    .onAppear {
                        guard !reduceMotion else { return }
                        pulsing = false
                        withAnimation(.easeOut(duration: 1.25).repeatForever(autoreverses: false)) {
                            pulsing = true
                        }
                    }
                case .done:
                    Image(systemName: "checkmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(FJTheme.statusSuccess)
                        .transition(.scale(scale: 0.5).combined(with: .opacity))
                case .error:
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(FJTheme.statusError)
                        .transition(.scale(scale: 0.5).combined(with: .opacity))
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
        .padding(.vertical, 5)
        .background(
            state == .running ? FJTheme.bgHover : Color.clear,
            in: RoundedRectangle(cornerRadius: FJTheme.radiusElement, style: .continuous)
        )
        .animation(FJMotion.snappy, value: state)
    }
}

private struct FJPrimaryButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let isEnabled: Bool
    @State private var isHovered = false

    var body: some View {
        let fill: Color = {
            if !isEnabled { return FJTheme.accentDefault.opacity(0.32) }
            if configuration.isPressed { return FJTheme.accentHover.opacity(0.92) }
            if isHovered { return FJTheme.accentHover }
            return FJTheme.accentDefault
        }()

        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(FJTheme.accentOn)
            .padding(.horizontal, 13)
            .padding(.vertical, 5.5)
            .background(fill, in: Capsule())
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
            .onHover { isHovered = $0 }
            .animation(FJMotion.micro, value: isHovered)
            .animation(.spring(response: 0.2, dampingFraction: 0.78), value: configuration.isPressed)
    }
}

struct FJPrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        FJPrimaryButtonBody(configuration: configuration, isEnabled: isEnabled)
    }
}

private struct FJSecondaryButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let isEnabled: Bool
    @State private var isHovered = false

    var body: some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(isEnabled ? FJTheme.textPrimary : FJTheme.textTertiary)
            .padding(.horizontal, 12)
            .padding(.vertical, 5.5)
            .background(
                configuration.isPressed
                    ? FJTheme.bgHover.opacity(1.6)
                    : (isHovered && isEnabled ? FJTheme.bgHover : FJTheme.bgSurface),
                in: Capsule()
            )
            .overlay(
                Capsule()
                    .strokeBorder(isHovered && isEnabled ? FJTheme.borderEmphasized.opacity(0.6) : FJTheme.borderDefault, lineWidth: FJTheme.hairline)
            )
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
            .onHover { isHovered = $0 }
            .animation(FJMotion.micro, value: isHovered)
            .animation(.spring(response: 0.2, dampingFraction: 0.78), value: configuration.isPressed)
    }
}

struct FJSecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        FJSecondaryButtonBody(configuration: configuration, isEnabled: isEnabled)
    }
}

/// Minimalist flat text field replacing raw Aqua `.roundedBorder` across settings and sheets.
struct FJTextFieldStyle: TextFieldStyle {
    func _body(configuration: TextField<Self._Label>) -> some View {
        configuration
            .textFieldStyle(.plain)
            .font(.system(size: 12.5))
            .foregroundStyle(FJTheme.textPrimary)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(
                FJTheme.bgInput,
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(FJTheme.borderDefault, lineWidth: FJTheme.hairline)
            )
    }
}

/// Unified interactive card with flat hairline border, hover tint, and crisp selected accent.
private struct FJInteractiveCardModifier: ViewModifier {
    let selected: Bool
    let cornerRadius: CGFloat
    @State private var isHovered = false

    func body(content: Content) -> some View {
        content
            .background(
                selected
                    ? FJTheme.bgSelected
                    : (isHovered ? FJTheme.bgHover : FJTheme.bgBody.opacity(0.55)),
                in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        selected
                            ? FJTheme.accentDefault.opacity(0.6)
                            : (isHovered ? FJTheme.borderDefault : FJTheme.borderSubtle),
                        lineWidth: selected ? FJTheme.strokeFocused : FJTheme.hairline
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .onHover { isHovered = $0 }
            .animation(FJMotion.micro, value: isHovered)
            .animation(FJMotion.snappy, value: selected)
    }
}

/// GPU-composited Indigo → Cyan border pulse for the active running pill.
/// Uses static sRGB colors and CoreAnimation opacity so it never triggers AppKit
/// dynamic-color resolution or layout passes on the Main Thread.
struct FJRunningBorderOverlay<S: InsettableShape>: View {
    let shape: S
    var isActive: Bool = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulsing = false

    private var indigo: Color { Color(red: 0.388, green: 0.400, blue: 0.945) }
    private var cyan: Color { Color(red: 0.024, green: 0.714, blue: 0.831) }

    var body: some View {
        if !isActive || reduceMotion {
            shape.strokeBorder(indigo.opacity(0.55), lineWidth: 0.75)
                .allowsHitTesting(false)
        } else {
            ZStack {
                shape.strokeBorder(indigo.opacity(0.20), lineWidth: FJTheme.hairline)
                shape.strokeBorder(
                    LinearGradient(
                        colors: [
                            indigo.opacity(0.95),
                            cyan.opacity(0.95),
                            indigo.opacity(0.35)
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    ),
                    lineWidth: 0.9
                )
                .opacity(pulsing ? 0.95 : 0.45)
            }
            .onAppear {
                pulsing = false
                withAnimation(.easeInOut(duration: 1.4).repeatForever(autoreverses: true)) {
                    pulsing = true
                }
            }
            .allowsHitTesting(false)
        }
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
            .animation(FJMotion.micro, value: isHovered)
    }
}

extension View {
    func fjHoverCircle(size: CGFloat = 24) -> some View {
        modifier(FJHoverCircleModifier(size: size))
    }

    func fjInteractiveCard(selected: Bool = false, cornerRadius: CGFloat = FJTheme.radiusContainer) -> some View {
        modifier(FJInteractiveCardModifier(selected: selected, cornerRadius: cornerRadius))
    }
}
