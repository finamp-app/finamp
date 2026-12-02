import SwiftUI

extension Color {
    // Finamp's accent with accent colours on; the original fixed blue otherwise.
    static var finampBlue: Color { ThemeStore.shared.scheme?.primary ?? jellyfinBlue }
    static let jellyfinBlue = Color(red: 0x00 / 255, green: 0xA4 / 255, blue: 0xDC / 255)
    static let finampPurple = Color(red: 0xAA / 255, green: 0x5C / 255, blue: 0xC3 / 255)
}

extension ShapeStyle where Self == LinearGradient {
    static var finampGradient: LinearGradient {
        LinearGradient(colors: [.finampPurple, .jellyfinBlue], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

// The watch is always dark, like watchOS itself; only the accent follows Finamp.
@Observable
final class ThemeStore {
    static let shared = ThemeStore()

    // Finamp's accent colours and tinted backgrounds instead of the default design.
    var accentColors = UserDefaults.standard.bool(forKey: "accentColors") {
        didSet { UserDefaults.standard.set(accentColors, forKey: "accentColors") }
    }

    // Finamp's light and dark schemes as ARGB, kept for launches before the phone replies.
    private var schemes = UserDefaults.standard.dictionary(forKey: "accentSchemes") as? [String: [String: Int]] ?? [:] {
        didSet { UserDefaults.standard.set(schemes, forKey: "accentSchemes") }
    }

    // nil draws the default design.
    var scheme: AccentScheme? {
        guard accentColors, let colors = schemes["dark"] else { return nil }
        return AccentScheme(colors)
    }

    // watchOS draws a switch's knob white: tint switches with the light scheme's primary, which Material pairs with white.
    var switchTint: Color? {
        guard accentColors, let colors = schemes["light"] else { return nil }
        return AccentScheme(colors)?.primary
    }

    func applyAccent(_ value: Any?) {
        guard let value = value as? [String: Any] else { return }
        let parsed = value.compactMapValues { colors in
            (colors as? [String: Any])?.compactMapValues { ($0 as? NSNumber)?.intValue }
        }
        if parsed != schemes { schemes = parsed }
    }
}

// Clears cached data on logout or account change.
@Observable
final class AccountStore {
    static let shared = AccountStore()

    // nil until reported; empty means logged out.
    private(set) var account = UserDefaults.standard.string(forKey: "account")
    // Force pages to rebuild for a different account.
    private(set) var generation = 0

    var isLoggedOut: Bool { account == "" }

    func apply(_ value: Any?) {
        guard let new = value as? String, new != account else { return }
        let hadAccount = account != nil
        account = new
        UserDefaults.standard.set(new, forKey: "account")
        // Preserve data on first account discovery, but always clear on logout.
        guard hadAccount || new.isEmpty else { return }
        ArtworkStore.shared.removeAll()
        FavoriteOverrides.shared.removeAll()
        QuickAction.cached = nil
        NowPlayingStore.shared.nowPlaying = NowPlaying()
        generation += 1
    }
}

// The colours of Finamp's scheme the watch draws with, used in the same Material pairs as Finamp's screens.
struct AccentScheme {
    let primary, onPrimary, surface, onSurface, onSurfaceVariant: Color

    init?(_ argb: [String: Int]) {
        func color(_ name: String) -> Color? { argb[name].map(Color.init(argb:)) }
        guard let primary = color("primary"), let surface = color("surface"), let onSurface = color("onSurface"),
              let onSurfaceVariant = color("onSurfaceVariant") else { return nil }
        (self.primary, self.surface, self.onSurface) = (primary, surface, onSurface)
        onPrimary = color("onPrimary") ?? .white
        self.onSurfaceVariant = onSurfaceVariant
    }
}

extension Color {
    // Flutter's ARGB; the watch draws these opaque.
    init(argb: Int) {
        self.init(red: Double((argb >> 16) & 0xFF) / 255, green: Double((argb >> 8) & 0xFF) / 255, blue: Double(argb & 0xFF) / 255)
    }

    static var appBackground: Color { ThemeStore.shared.scheme?.surface ?? .black }
    static var fgPrimary: Color { ThemeStore.shared.scheme?.onSurface ?? .white }
    static var fgSecondary: Color { ThemeStore.shared.scheme?.onSurfaceVariant ?? Color(white: 0.62) }
    static var listFill: Color { .white.opacity(0.09) }
}

struct FinampLogoTile: View {
    var size: CGFloat = 34

    var body: some View {
        FinampLogoMark()
            .padding(size * LogoTile.insetShare)
            .frame(width: size, height: size)
            .background(
                Color(red: 0x0F / 255, green: 0x21 / 255, blue: 0x29 / 255),
                in: RoundedRectangle(cornerRadius: size * LogoTile.cornerShare)
            )
            .overlay {
                RoundedRectangle(cornerRadius: size * LogoTile.cornerShare)
                    .stroke(Color(red: 0x26 / 255, green: 0x35 / 255, blue: 0x3D / 255), lineWidth: 1)
            }
    }
}

extension View {
    // Avoid watchOS's default black navigation background.
    func themedBackground() -> some View {
        modifier(ThemedBackground())
    }
}

private struct ThemedBackground: ViewModifier {
    func body(content: Content) -> some View {
        content
            .containerBackground(Color.appBackground, for: .navigation)
            .accentTitle()
    }
}

extension View {
    // watchOS draws titles in the asset's fixed accent; with accent colours on, use Finamp's.
    // Always applied (the asset's colour when off), so flipping the setting doesn't rebuild the page and reset its scroll.
    func accentTitle() -> some View {
        toolbarForegroundStyle(ThemeStore.shared.scheme?.primary ?? Color("AccentColor"), for: .navigationBar)
    }
}

// Finamp's logo as vector shapes, sharp at any size (the bitmap asset pixelated on the tile): the complication's
// drawing (FinampComplication.swift, from images/finamp_cropped.svg), full colour only.
struct FinampLogoMark: View {
    var body: some View {
        ZStack {
            FinampLogoShape(part: .letter).fill(Self.rgb(0x4F87D3))
            FinampLogoShape(part: .letter).fill(Self.fade(Self.rgb(0x03A2DB), from: (783.228, 484.384), to: (278.88, 516.201)))
            FinampLogoShape(part: .play).fill(Self.rgb(0x8374D3).opacity(0.97647))
            FinampLogoShape(part: .play).fill(Self.fade(Self.rgb(0xAC5FC8), from: (714.565, 446.537), to: (528.174, 481.259)))
        }
        .aspectRatio(FinampLogoShape.bounds.width / FinampLogoShape.bounds.height, contentMode: .fit)
    }

    private static func rgb(_ hex: Int) -> Color {
        Color(red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }

    // SVG endpoints use the original 1024-point canvas.
    private static func fade(_ color: Color, from: (CGFloat, CGFloat), to: (CGFloat, CGFloat)) -> LinearGradient {
        let b = FinampLogoShape.bounds
        return LinearGradient(
            colors: [color, color.opacity(0)],
            startPoint: UnitPoint(x: (from.0 - b.minX) / b.width, y: (from.1 - b.minY) / b.height),
            endPoint: UnitPoint(x: (to.0 - b.minX) / b.width, y: (to.1 - b.minY) / b.height)
        )
    }
}

private struct FinampLogoShape: Shape {
    enum Part { case letter, play }
    let part: Part

    // Exclude canvas margins so logo fills frame.
    static let bounds = CGRect(x: 129, y: 42, width: 766, height: 940)

    // Start point, then cubic curves as (control 1, control 2, end).
    private static let letter: (CGPoint, [(CGPoint, CGPoint, CGPoint)]) = (
        CGPoint(x: 328.327, y: 981.999), [
            (CGPoint(x: 512.498, y: 769.508), CGPoint(x: 37.2345, y: 154.135), CGPoint(x: 515.922, y: 233.788)),
            (CGPoint(x: 574.611, y: 242.892), CGPoint(x: 624.828, y: 246.977), CGPoint(x: 710.922, y: 238.42)),
            (CGPoint(x: 830.701, y: 166.298), CGPoint(x: 817.98, y: 145.145), CGPoint(x: 895, y: 72.3472)),
            (CGPoint(x: 501.958, y: 77.1111), CGPoint(x: 650.674, y: 101.298), CGPoint(x: 434.486, y: 64.238)),
            (CGPoint(x: 362.004, y: 51.8126), CGPoint(x: 255.113, y: 22.3151), CGPoint(x: 186.481, y: 62.0322)),
            (CGPoint(x: 111.95, y: 105.162), CGPoint(x: 129.258, y: 240.433), CGPoint(x: 134.543, y: 311.906)),
            (CGPoint(x: 149.935, y: 520.03), CGPoint(x: 183.782, y: 822.738), CGPoint(x: 328.31, y: 982)),
        ]
    )

    private static let play: (CGPoint, [(CGPoint, CGPoint, CGPoint)]) = (
        CGPoint(x: 714.529, y: 446.555), [
            (CGPoint(x: 723.715, y: 468.075), CGPoint(x: 705.091, y: 496.347), CGPoint(x: 630.419, y: 574.243)),
            (CGPoint(x: 550.375, y: 657.745), CGPoint(x: 527.954, y: 672.343), CGPoint(x: 494.87, y: 662.493)),
            (CGPoint(x: 461.781, y: 652.644), CGPoint(x: 450.992, y: 628.162), CGPoint(x: 429.643, y: 514.478)),
            (CGPoint(x: 397.081, y: 341.096), CGPoint(x: 408.151, y: 331.222), CGPoint(x: 578.394, y: 381.894)),
            (CGPoint(x: 664.658, y: 407.572), CGPoint(x: 706.343, y: 427.379), CGPoint(x: 714.529, y: 446.555)),
        ]
    )

    func path(in rect: CGRect) -> Path {
        let bounds = Self.bounds
        let scale = min(rect.width / bounds.width, rect.height / bounds.height)
        let offset = CGPoint(x: rect.midX - bounds.midX * scale, y: rect.midY - bounds.midY * scale)
        func point(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * scale + offset.x, y: p.y * scale + offset.y) }

        let (start, curves) = part == .letter ? Self.letter : Self.play
        var path = Path()
        path.move(to: point(start))
        for (control1, control2, end) in curves {
            path.addCurve(to: point(end), control1: point(control1), control2: point(control2))
        }
        path.closeSubpath()
        return path
    }
}
