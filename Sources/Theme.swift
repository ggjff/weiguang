import SwiftUI

/// Familiar card layout language in native materials, with 简微's own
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

    /// 液态玻璃胶囊（iOS 26+，新 SDK 编译）；低版本回退毛玻璃。
    @ViewBuilder
    func glassCapsule() -> some View {
        if #available(iOS 26.0, *) {
            self.glassEffect(.regular.interactive(), in: Capsule())
        } else {
            self.background(.ultraThinMaterial, in: Capsule())
        }
    }
}

/// 设置项的 @AppStorage 键与取值，设置页与各使用处共用。
enum AppSettings {
    static let fontScaleKey = "fontScale"
    static let appearanceKey = "appearance"
    static let imageQualityKey = "imageQuality"
    static let videoAutoplayKey = "videoAutoplay"

    /// 正文字号缩放：小 0.9 / 标准 1.0 / 大 1.12 / 特大 1.25。
    static func bodyFont(scale: Double) -> Font {
        let base = UIFont.preferredFont(forTextStyle: .body).pointSize
        return .system(size: base * CGFloat(scale > 0 ? scale : 1.0))
    }

    static func subheadlineFont(scale: Double) -> Font {
        let base = UIFont.preferredFont(forTextStyle: .subheadline).pointSize
        return .system(size: base * CGFloat(scale > 0 ? scale : 1.0))
    }

    /// 图片质量对应的 sinaimg 尺寸段：原图 large / 大图 mw690 / 中图 orj360。
    static func imageSegment(_ quality: String) -> String {
        switch quality {
        case "original": return "large"
        case "large": return "mw690"
        default: return "orj360"
        }
    }

    static func colorScheme(_ appearance: String) -> ColorScheme? {
        switch appearance {
        case "light": return .light
        case "dark": return .dark
        default: return nil
        }
    }
}
