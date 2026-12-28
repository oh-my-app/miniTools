import SwiftUI

struct EncodingToolsSettingsView: View {
    let shortcuts: ShortcutRegistry
    @ObservedObject var settings: AppSettings

    var body: some View {
        Section("唤起") {
            ShortcutSettingsRow(
                shortcuts: shortcuts, target: .panel,
                title: "打开编码与转换面板",
                subtitle: "默认 ⌃⌥⇧⌘Space；保留上次使用的面板页签"
            )
        }

        Section("图片处理") {
            LabeledContent {
                HStack(spacing: 10) {
                    Slider(value: $settings.compressionQuality, in: 0.4...0.95, step: 0.05)
                        .frame(width: 170)
                    Text("\(Int(settings.compressionQuality * 100))%")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 38, alignment: .trailing)
                }
            } label: {
                SettingsLabel(
                    title: "JPEG 压缩质量",
                    subtitle: "用于“压缩图片”操作；质量越高，文件通常越大"
                )
            }
        }
    }
}
