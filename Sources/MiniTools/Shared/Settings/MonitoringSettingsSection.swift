import SwiftUI

struct MonitoringSettingsSection: View {
    @ObservedObject private var monitoring = SentryMonitoring.shared
    @State private var input = ""
    @State private var confirmDisable = false

    var body: some View {
        Section {
            switch monitoring.status {
            case .active(let source, let environment, let release):
                LabeledContent("错误监控", value: "已启用 · \(environment)")
                LabeledContent("授权来源", value: source == .device ? "此设备的私有配置" :
                    (source == .process ? "启动进程" : "本次手动授权"))
                LabeledContent("监控版本", value: release)
                if source != .device {
                    Button("停用本次监控") { monitoring.endSession() }
                }
            case .disabled:
                LabeledContent("错误监控", value: "启动环境已禁止启用")
            case .deviceDisabled:
                LabeledContent("错误监控", value: "此设备已停用")
                Text("重新配置私有文件并重启 miniTools 后才能启用。")
            case .unsafeFile:
                LabeledContent("错误监控", value: "未启用 · 私有文件不安全或无法读取")
                Text("请检查属主、访问权限和链接。")
            case .malformedFile:
                LabeledContent("错误监控", value: "未启用 · 私有文件格式无效")
            case .disableFailed:
                LabeledContent("错误监控", value: "本次已停止")
                Text("无法保存停用状态。请在下次启动前检查私有文件。").foregroundStyle(.red)
            case .off, .unavailable, .invalid:
                LabeledContent("错误监控", value: "未启用")
                HStack {
                    SecureField("本次运行的 Sentry DSN", text: $input)
                    Button("仅本次启用") {
                        monitoring.startForSession(input)
                        input = ""
                    }
                    .disabled(input.isEmpty)
                }
                if monitoring.status == .invalid {
                    Text("请检查 DSN、环境或监控版本格式。").foregroundStyle(.red)
                } else if monitoring.status == .unavailable {
                    Text("监控未能启动。").foregroundStyle(.red)
                }
            }
            if monitoring.status != .disabled && monitoring.status != .deviceDisabled && monitoring.status != .unsafeFile {
                Button("在此设备上停用…") { confirmDisable = true }
                    .confirmationDialog("在此设备上停用错误监控？", isPresented: $confirmDisable) {
                        Button("停用并移除已配置的 DSN", role: .destructive) {
                            input = ""
                            monitoring.disableOnDevice()
                        }
                    } message: {
                        Text("立即停止，并用停用标记替换此设备的私有配置。重启后仍停用。")
                    }
            }
        } header: {
            Text("诊断")
        } footer: {
            Text("启用后向 Sentry 发送脱敏崩溃、存储错误、会话健康和 5% 的关键操作耗时。不发送剪贴板内容。手动输入不会保存，请勿通过剪贴板传递。仅设备私有配置可跨启动生效。")
        }
        .onDisappear { input = "" }
    }
}
