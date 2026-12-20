import SwiftUI
import AppKit

enum ThemeMode: String, Codable, CaseIterable, Identifiable {
    case dark
    case light
    case system

    var id: String { rawValue }

    var label: String {
        switch self {
        case .dark: return "深色"
        case .light: return "浅色"
        case .system: return "跟随系统"
        }
    }

    var preferredColorScheme: ColorScheme? {
        switch self {
        case .dark: return .dark
        case .light: return .light
        case .system: return nil
        }
    }
}

/// Authentic macOS NSVisualEffectView wrapper (sidebar / HUD / popover vibrancy like SenPlayer & Apple TV)
struct VisualEffectBlur: NSViewRepresentable {
    var material: NSVisualEffectView.Material
    var blendingMode: NSVisualEffectView.BlendingMode = .behindWindow
    var state: NSVisualEffectView.State = .followsWindowActiveState

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = state
        view.isEmphasized = true
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
        nsView.state = state
    }
}

struct LuminoPalette {
    let background: Color
    let backgroundElevated: Color
    let surface: Color
    let surfaceSecondary: Color
    let surfaceTertiary: Color
    let foreground: Color
    let secondaryText: Color
    let tertiaryText: Color
    /// Primary interactive accent (clean high-contrast white in dark mode, carbon black in light mode — SenPlayer / Apple TV style)
    let primary: Color
    let primaryHover: Color
    let primarySoft: Color
    let onPrimary: Color
    /// Subtle warm amber reserved only for star ratings & subtle highlights
    let glow: Color
    let glowSoft: Color
    let border: Color
    let borderStrong: Color
    let glassBackground: Color
    let glassBorder: Color
    let glassStrongBackground: Color
    let success: Color
    let warning: Color
    let danger: Color
    let shadow: Color
    let isDark: Bool

    static let dark = LuminoPalette(
        // Neutral cinema obsidian charcoal (#0C0C0E) — zero blue tint
        background: Color(red: 0.051, green: 0.051, blue: 0.059),
        backgroundElevated: Color(red: 0.082, green: 0.082, blue: 0.092),
        surface: Color(red: 0.110, green: 0.110, blue: 0.122),
        surfaceSecondary: Color.white.opacity(0.075),
        surfaceTertiary: Color.white.opacity(0.12),
        foreground: Color(red: 0.965, green: 0.965, blue: 0.972),
        secondaryText: Color.white.opacity(0.60),
        tertiaryText: Color.white.opacity(0.38),
        // High-contrast crisp silver-white primary accent (Apple TV / SenPlayer aesthetic)
        primary: Color(red: 0.96, green: 0.96, blue: 0.98),
        primaryHover: Color.white,
        primarySoft: Color.white.opacity(0.11),
        onPrimary: Color(red: 0.06, green: 0.06, blue: 0.07),
        // Warm cinema amber only for ratings & gentle badges
        glow: Color(red: 0.965, green: 0.775, blue: 0.345),
        glowSoft: Color(red: 0.965, green: 0.775, blue: 0.345).opacity(0.16),
        border: Color.white.opacity(0.085),
        borderStrong: Color.white.opacity(0.17),
        glassBackground: Color(red: 0.11, green: 0.11, blue: 0.125).opacity(0.68),
        glassBorder: Color.white.opacity(0.11),
        glassStrongBackground: Color(red: 0.10, green: 0.10, blue: 0.115).opacity(0.86),
        success: Color(red: 0.24, green: 0.80, blue: 0.49),
        warning: Color(red: 0.96, green: 0.75, blue: 0.32),
        danger: Color(red: 0.96, green: 0.34, blue: 0.34),
        shadow: Color.black.opacity(0.55),
        isDark: true
    )

    static let light = LuminoPalette(
        // Clean Apple neutral off-white (#F5F5F7)
        background: Color(red: 0.961, green: 0.961, blue: 0.969),
        backgroundElevated: Color(red: 0.985, green: 0.985, blue: 0.990),
        surface: Color.white,
        surfaceSecondary: Color.black.opacity(0.05),
        surfaceTertiary: Color.black.opacity(0.09),
        foreground: Color(red: 0.09, green: 0.09, blue: 0.10),
        secondaryText: Color.black.opacity(0.56),
        tertiaryText: Color.black.opacity(0.36),
        primary: Color(red: 0.11, green: 0.11, blue: 0.125),
        primaryHover: Color.black,
        primarySoft: Color.black.opacity(0.075),
        onPrimary: Color.white,
        glow: Color(red: 0.88, green: 0.64, blue: 0.16),
        glowSoft: Color(red: 0.88, green: 0.64, blue: 0.16).opacity(0.16),
        border: Color.black.opacity(0.08),
        borderStrong: Color.black.opacity(0.16),
        glassBackground: Color.white.opacity(0.76),
        glassBorder: Color.black.opacity(0.08),
        glassStrongBackground: Color.white.opacity(0.92),
        success: Color(red: 0.14, green: 0.66, blue: 0.38),
        warning: Color(red: 0.84, green: 0.56, blue: 0.12),
        danger: Color(red: 0.88, green: 0.24, blue: 0.24),
        shadow: Color.black.opacity(0.08),
        isDark: false
    )

    static func forScheme(_ scheme: ColorScheme) -> LuminoPalette {
        scheme == .dark ? .dark : .light
    }

    var brandGradient: LinearGradient {
        LinearGradient(
            colors: isDark
                ? [Color.white.opacity(0.96), Color.white.opacity(0.78)]
                : [Color(red: 0.16, green: 0.16, blue: 0.18), Color(red: 0.07, green: 0.07, blue: 0.08)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    /// Clean neutral cinema canvas without blue color cast
    var ambientBackground: some View {
        background.ignoresSafeArea()
    }
}

enum LuminoMetrics {
    static let cornerRadius: CGFloat = 12
    static let smallRadius: CGFloat = 9
    static let pillRadius: CGFloat = 999
    static let sidebarWidth: CGFloat = 212
}

private struct PaletteEnvironmentKey: EnvironmentKey {
    static let defaultValue: LuminoPalette = .dark
}

private struct ReduceTransparencyKey: EnvironmentKey {
    static let defaultValue: Bool = false
}

extension EnvironmentValues {
    var luminoPalette: LuminoPalette {
        get { self[PaletteEnvironmentKey.self] }
        set { self[PaletteEnvironmentKey.self] = newValue }
    }

    var luminoReduceTransparency: Bool {
        get { self[ReduceTransparencyKey.self] }
        set { self[ReduceTransparencyKey.self] = newValue }
    }
}

struct SurfaceCardModifier: ViewModifier {
    @Environment(\.luminoPalette) private var palette

    var radius: CGFloat = LuminoMetrics.cornerRadius
    var highlighted: Bool = false

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(palette.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(
                        highlighted ? palette.primary.opacity(0.65) : palette.glassBorder,
                        lineWidth: highlighted ? 1.25 : 0.75
                    )
            )
    }
}

struct GlassCardModifier: ViewModifier {
    @Environment(\.luminoPalette) private var palette
    @Environment(\.luminoReduceTransparency) private var reduceTransparency

    var radius: CGFloat = LuminoMetrics.cornerRadius
    var strong: Bool = false

    func body(content: Content) -> some View {
        content
            .background {
                if reduceTransparency {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(strong ? palette.surface : palette.backgroundElevated)
                } else {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(strong ? palette.surface : palette.glassBackground)
                        .background(
                            .ultraThinMaterial,
                            in: RoundedRectangle(cornerRadius: radius, style: .continuous)
                        )
                }
            }
            .overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(palette.glassBorder, lineWidth: 0.75)
            }
            .shadow(color: palette.shadow, radius: strong ? 16 : 10, x: 0, y: 6)
    }
}

extension View {
    /// Lightweight elevated card for repeating ScrollView/Grid items (zero CABackdropLayer / WindowServer blur cost).
    func luminoSurfaceCard(radius: CGFloat = LuminoMetrics.cornerRadius, highlighted: Bool = false) -> some View {
        modifier(SurfaceCardModifier(radius: radius, highlighted: highlighted))
    }

    /// True vibrancy glass card reserved strictly for transient floating overlays (toasts, modals, HUD).
    func luminoGlassCard(radius: CGFloat = LuminoMetrics.cornerRadius, strong: Bool = false) -> some View {
        modifier(GlassCardModifier(radius: radius, strong: strong))
    }
}

struct LuminoPrimaryButtonStyle: ButtonStyle {
    @Environment(\.luminoPalette) private var palette
    var compact: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: compact ? 13 : 14, weight: .semibold))
            .foregroundStyle(palette.onPrimary)
            .padding(.horizontal, compact ? 14 : 20)
            .padding(.vertical, compact ? 7.5 : 10)
            .background {
                RoundedRectangle(cornerRadius: LuminoMetrics.smallRadius, style: .continuous)
                    .fill(configuration.isPressed ? palette.primary.opacity(0.84) : palette.primary)
            }
            .shadow(color: Color.black.opacity(palette.isDark ? 0.35 : 0.14), radius: 10, x: 0, y: 4)
            .scaleEffect(configuration.isPressed ? 0.975 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct LuminoGlassButtonStyle: ButtonStyle {
    @Environment(\.luminoPalette) private var palette
    var compact: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: compact ? 13 : 14, weight: .medium))
            .foregroundStyle(palette.foreground)
            .padding(.horizontal, compact ? 12 : 16)
            .padding(.vertical, compact ? 7 : 9.5)
            .background {
                RoundedRectangle(cornerRadius: LuminoMetrics.smallRadius, style: .continuous)
                    .fill(configuration.isPressed ? palette.surfaceTertiary : palette.surfaceSecondary)
                    .overlay {
                        RoundedRectangle(cornerRadius: LuminoMetrics.smallRadius, style: .continuous)
                            .strokeBorder(palette.borderStrong, lineWidth: 0.75)
                    }
            }
            .scaleEffect(configuration.isPressed ? 0.975 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}
