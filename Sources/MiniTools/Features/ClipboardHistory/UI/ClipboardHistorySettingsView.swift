import SwiftUI

struct ClipboardHistorySettingsView: View {
    let shortcuts: ShortcutRegistry
    let clipboardHistoryController: ClipboardHistoryPanelController
    @ObservedObject var settings: AppSettings
    @State private var confirmsClipboardHistoryClear = false

    var body: some View {
        Section {
            Toggle(
                "记录剪贴板历史",
                isOn: Binding(
                    get: { settings.clipboardHistoryEnabled },
                    set: { clipboardHistoryController.setCaptureEnabled($0) }
                )
            )
            Picker(
                "保留历史",
                selection: Binding(
                    get: { settings.clipboardHistoryRetention },
                    set: { clipboardHistoryController.updateRetention($0) }
                )
            ) {
                ForEach(ClipboardHistoryRetention.allCases, id: \.self) { retention in
                    Text(retention.title).tag(retention)
                }
            }
            LabeledContent("清理") {
                Button("清除全部历史", role: .destructive) {
                    confirmsClipboardHistoryClear = true
                }
            }
        } header: {
            Text("记录")
        } footer: {
            Text("记录保存在本机。机密或临时剪贴板内容会自动跳过。")
        }
        .alert("清除全部剪贴板历史？", isPresented: $confirmsClipboardHistoryClear) {
            Button("取消", role: .cancel) {}
            Button("清除", role: .destructive) {
                Task { try? await clipboardHistoryController.deleteAll() }
            }
        } message: {
            Text("所有记录只保存在本机；清除后无法恢复。")
        }

        Section("快捷键") {
            ShortcutSettingsRow(
                shortcuts: shortcuts, target: .clipboard,
                title: "打开剪贴板历史",
                subtitle: "默认 ⌘⇧V；与其他应用冲突时可在这里修改"
            )
        }
    }
}
