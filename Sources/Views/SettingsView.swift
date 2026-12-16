import SwiftUI

/// 设置页：字号 / 深色模式 / 图片质量 / 视频自动播放，@AppStorage 持久化，
/// 各使用处直接读同一批键，改完立即生效。
struct SettingsView: View {
    @AppStorage(AppSettings.fontScaleKey) private var fontScale = 1.0
    @AppStorage(AppSettings.appearanceKey) private var appearance = "system"
    @AppStorage(AppSettings.imageQualityKey) private var imageQuality = "large"
    @AppStorage(AppSettings.videoAutoplayKey) private var videoAutoplay = false

    var body: some View {
        Form {
            Section("阅读") {
                Picker("正文字号", selection: $fontScale) {
                    Text("小").tag(0.9)
                    Text("标准").tag(1.0)
                    Text("大").tag(1.12)
                    Text("特大").tag(1.25)
                }
                Text("简微 · 微博正文预览")
                    .font(AppSettings.bodyFont(scale: fontScale))
                    .foregroundStyle(.secondary)
            }

            Section("外观") {
                Picker("深色模式", selection: $appearance) {
                    Text("跟随系统").tag("system")
                    Text("浅色").tag("light")
                    Text("深色").tag("dark")
                }
            }

            Section("媒体") {
                Picker("图片质量", selection: $imageQuality) {
                    Text("原图").tag("original")
                    Text("大图").tag("large")
                    Text("中图").tag("medium")
                }
                Toggle("视频自动播放", isOn: $videoAutoplay)
            }
        }
        .navigationTitle("设置")
        .navigationBarTitleDisplayMode(.inline)
    }
}
