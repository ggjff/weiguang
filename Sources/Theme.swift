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

/// 淡虚线分割（知简同款：1pt、dash 4/4、secondary 25%）。
struct DashedDivider: View {
    var body: some View {
        Line()
            .stroke(style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
            .foregroundStyle(Color.secondary.opacity(0.25))
            .frame(height: 1)
    }

    private struct Line: Shape {
        func path(in rect: CGRect) -> Path {
            var path = Path()
            path.move(to: CGPoint(x: rect.minX, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
            return path
        }
    }
}

extension View {
    /// 列表行样式：card 卡片背景 / dashed 无背景加底部淡虚线。
    @ViewBuilder
    func listRowStyle(_ style: String) -> some View {
        if style == "dashed" {
            self.overlay(alignment: .bottom) { DashedDivider() }
        } else {
            self.cardStyle()
        }
    }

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
    static let cacheLimitKey = "cacheLimitMB"
    static let searchHistoryKey = "searchHistoryEnabled"
    static let listStyleKey = "listStyle"

    /// 缓存上限（MB，0 = 不限制按 4GB 计），默认 500。
    static var cacheLimitMB: Int {
        let value = UserDefaults.standard.integer(forKey: cacheLimitKey)
        return value == 0 && UserDefaults.standard.object(
            forKey: cacheLimitKey) == nil ? 500 : value
    }

    /// 应用到图片共用的 URLCache.shared；接口会话在初始化时读同一上限。
    static func applyCacheLimit() {
        let mb = cacheLimitMB
        let disk = (mb == 0 ? 4096 : mb) * 1024 * 1024
        URLCache.shared.memoryCapacity = min(64 * 1024 * 1024, disk / 4)
        URLCache.shared.diskCapacity = disk
    }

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
