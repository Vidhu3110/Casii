import SwiftUI
import UIKit

/// The app's design tokens: every color, the brand gradient, spacing, radii
/// and type. No other file defines a color. Each color has a light and a dark
/// value and follows the system appearance; the brand colors are the same in
/// both.
enum Theme {
    // MARK: Colors

    static let background = Color(light: 0xFFFFFF, dark: 0x0B1012)
    /// Quiet fills inside cards and grouped areas.
    static let surface = Color(light: 0xF6FAF9, dark: 0x151C1E)
    /// Cards: raised above the background with a hairline border and soft shadow.
    static let surfaceRaised = Color(light: 0xFFFFFF, dark: 0x1A2326)
    static let textPrimary = Color(light: 0x0F1A1C, dark: 0xE9F1F0)
    static let textSecondary = Color(light: 0x5E7073, dark: 0x9BADB0)
    static let textTertiary = Color(light: 0x94A8AB, dark: 0x667A7D)
    static let border = Color(light: 0xE4EDEB, dark: 0x243033)
    static let brandStart = Color(hex: 0x00C2A8)
    static let brandEnd = Color(hex: 0x3DDC97)
    /// Brand color for text and icons, where a gradient won't work.
    static let brandSolid = Color(hex: 0x00A88F)
    static let danger = Color(hex: 0xE5484D)
    /// Low-confidence marker: uncertainty is shown, never hidden.
    static let caution = Color(light: 0xE5A000, dark: 0xF2B53A)
    static let shadow = Color(light: 0x000000, dark: 0x000000).opacity(0.04)
    /// Dims content behind the drawer.
    static let scrim = Color(light: 0x0F1A1C, dark: 0x000000).opacity(0.32)
    /// Text on top of the brand gradient.
    static let onBrand = Color(hex: 0xFFFFFF)

    // MARK: Gradient

    /// The accent, never a background: selected nav pill, primary buttons,
    /// the timeline rail, the recording indicator, small progress bars and
    /// the Today summary card's top bar.
    static let brandGradient = LinearGradient(
        colors: [brandStart, brandEnd],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    static let brandGradientVertical = LinearGradient(
        colors: [brandStart, brandEnd],
        startPoint: .top,
        endPoint: .bottom
    )

    // MARK: Spacing

    enum Spacing {
        static let xs: CGFloat = 4
        static let s: CGFloat = 8
        static let m: CGFloat = 12
        static let l: CGFloat = 16
        static let xl: CGFloat = 24
        static let xxl: CGFloat = 32
        /// Horizontal padding of every screen.
        static let screen: CGFloat = 20
    }

    enum Radius {
        static let card: CGFloat = 16
        static let control: CGFloat = 12
    }

    static let drawerWidth: CGFloat = 280

    // MARK: Type (text styles, so Dynamic Type still scales them)

    enum Typography {
        /// 28 pt bold rounded.
        static let screenTitle = Font.system(.title, design: .rounded, weight: .bold)
        /// 13 pt semibold, shown uppercase with 0.5 tracking.
        static let sectionHeader = Font.footnote.weight(.semibold)
        /// 16 pt regular.
        static let body = Font.callout
        /// 13 pt medium with monospaced digits.
        static let timestamp = Font.footnote.weight(.medium).monospacedDigit()
        static let cardTitle = Font.headline
        static let caption = Font.caption
        static let mono = Font.caption.monospaced()
    }

    static let motion = Animation.spring(duration: 0.3, bounce: 0.12)
}

// MARK: - Color helpers

extension Color {
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }

    /// A color that follows the system light/dark appearance.
    init(light: UInt32, dark: UInt32) {
        func ui(_ hex: UInt32) -> UIColor {
            UIColor(
                red: CGFloat((hex >> 16) & 0xFF) / 255,
                green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255,
                alpha: 1
            )
        }
        self.init(uiColor: UIColor { $0.userInterfaceStyle == .dark ? ui(dark) : ui(light) })
    }
}

// MARK: - Components built only from tokens

extension View {
    /// White card, 16 pt corners, hairline border, 4% shadow (y 2, blur 12).
    func themedCard(padding: CGFloat = Theme.Spacing.l) -> some View {
        self
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surfaceRaised, in: .rect(cornerRadius: Theme.Radius.card))
            .overlay {
                RoundedRectangle(cornerRadius: Theme.Radius.card)
                    .strokeBorder(Theme.border, lineWidth: 1)
            }
            .shadow(color: Theme.shadow, radius: 6, y: 2)
    }

    /// Screen background and horizontal padding.
    func themedScreen() -> some View {
        self
            .background(Theme.background.ignoresSafeArea())
    }

    /// Lists and Forms: the page is `surface`, so the raised rows read as
    /// grouped cards (the system grouped background, from our tokens).
    func themedList() -> some View {
        self
            .scrollContentBackground(.hidden)
            .background(Theme.surface.ignoresSafeArea())
            .tint(Theme.brandSolid)
    }
}

/// "MORNING", "SPEECH TO TEXT": 13 pt semibold, uppercase, 0.5 tracking.
struct SectionHeader: View {
    let title: LocalizedStringKey

    init(_ title: LocalizedStringKey) {
        self.title = title
    }

    var body: some View {
        Text(title)
            .font(Theme.Typography.sectionHeader)
            .textCase(.uppercase)
            .tracking(0.5)
            .foregroundStyle(Theme.textTertiary)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Primary actions: brand gradient fill, white label.
struct BrandButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(Theme.onBrand)
            .padding(.vertical, Theme.Spacing.m + 2)
            .padding(.horizontal, Theme.Spacing.xl)
            .frame(maxWidth: .infinity)
            .background(Theme.brandGradient, in: .rect(cornerRadius: Theme.Radius.control))
            .opacity(isEnabled ? (configuration.isPressed ? 0.85 : 1) : 0.4)
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.snappy(duration: 0.15), value: configuration.isPressed)
    }
}

extension ButtonStyle where Self == BrandButtonStyle {
    static var brand: BrandButtonStyle { BrandButtonStyle() }
}

/// Small progress or confidence bar filled with the brand gradient.
struct GradientBar: View {
    let value: Double

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.border)
                Capsule()
                    .fill(Theme.brandGradient)
                    .frame(width: proxy.size.width * min(max(value, 0), 1))
            }
        }
        .frame(height: 4)
        .accessibilityElement()
        .accessibilityValue(Text("\(Int(value * 100)) percent"))
    }
}
