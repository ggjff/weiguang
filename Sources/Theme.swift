import SwiftUI

/// Familiar card layout language in native materials, with 微光's own
/// identity: warm amber/gold accent (matching the icon's dawn glow),
/// soft gray backdrop, white (dark: elevated gray) rounded cards,
/// floating pill chrome.
enum Theme {
    static let accent = Color(red: 0.85, green: 0.55, blue: 0.05) // amber gold
    static let link = Color(red: 0.0, green: 0.48, blue: 1.0)
    static let cardRadius: CGFloat = 20

    static var backdrop: Color {
        Color(uiColor: .systemGroupedBackground)
    }

    static var card: Color {
        Color(uiColor: .secondarySystemGroupedBackground)
    }

    static var retweetBackground: Color {
        Color(uiColor: .tertiarySystemGroupedBackground)
    }
}

extension View {
    func cardStyle() -> some View {
        background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.cardRadius,
                                                    style: .continuous))
    }
}
