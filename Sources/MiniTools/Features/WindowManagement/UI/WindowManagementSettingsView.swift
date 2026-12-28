import SwiftUI

struct WindowManagementSettingsView: View {
    let shortcuts: ShortcutRegistry
    @ObservedObject var settings: AppSettings

    var body: some View {
        Section("长按") {
            LabeledContent {
                HStack(spacing: 10) {
                    Slider(
                        value: Binding(
                            get: {
                                Double(settings.windowLongPressThresholdMilliseconds)
                            },
                            set: { value in
                                shortcuts.updateThreshold(Int(value))
                            }
                        ),
                        in: Double(HotKeyLongPressRecognizer.minimumThresholdMilliseconds)...Double(HotKeyLongPressRecognizer.maximumThresholdMilliseconds),
                        step: Double(HotKeyLongPressRecognizer.thresholdStepMilliseconds)
                    )
                    .frame(width: 170)
                    Text("\(settings.windowLongPressThresholdMilliseconds)ms")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 52, alignment: .trailing)
                }
            } label: {
                SettingsLabel(
                    title: "长按触发时间",
                    subtitle: "用于全宽、满高窄窗和半高窄窗的长按尺寸动作"
                )
            }
        }

        layoutSection("窗口尺寸", ids: ComposedWindowControlCatalog.sizeIDs)
        layoutSection("窗口位置", ids: ComposedWindowControlCatalog.placementIDs)
        WindowCompatibilitySettingsView(settings: settings)

        Section {
            Toggle("跨屏时保持窗口布局比例", isOn: Binding(
                get: { settings.crossScreenPreservesLayout },
                set: { settings.updateCrossScreenPreservesLayout($0) }
            ))
            Text("开启后，窗口按目标屏幕的可用区域同比例调整位置和大小，例如上半屏跨屏后仍为上半屏。关闭时尽量保留原尺寸，超出目标屏幕时缩小。")
                .font(.caption)
                .foregroundStyle(.secondary)
            ForEach(WindowControlCatalog.crossScreenDescriptors) { descriptor in
                ShortcutSettingsRow(
                    shortcuts: shortcuts, target: .screen(descriptor.id),
                    title: descriptor.title, subtitle: descriptor.subtitle
                )
            }
        } header: {
            Text("跨屏操作")
        } footer: {
            HStack {
                Text(
                    "长按时间和快捷键修改后立即生效；窗口操作需要辅助功能权限。"
                )
                Spacer()
                Button("恢复默认快捷键") {
                    shortcuts.restoreWindowDefaults()
                }
            }
        }
    }

    private func layoutSection(_ title: String, ids: [ComposedWindowControlID]) -> some View {
        Section(title) {
            ForEach(ids.compactMap { ComposedWindowControlCatalog.descriptor(for: $0) }) { descriptor in
                ShortcutSettingsRow(
                    shortcuts: shortcuts, target: .layout(descriptor.id),
                    title: descriptor.title, subtitle: descriptor.subtitle
                )
            }
        }
    }
}
