import SwiftUI

struct MonitoringSettingsSection: View {
    @ObservedObject private var monitoring = SentryMonitoring.shared
    @State private var input = ""

    var body: some View {
        Section {
            switch monitoring.status {
            case .active(let environment, let release):
                LabeledContent("错误监控", value: "已启用 · \(environment)")
                LabeledContent("监控版本", value: release)
                Button("停用本次监控") { monitoring.disable() }
            case .disabled:
                LabeledContent("错误监控", value: "启动环境已禁止启用")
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
        } header: {
            Text("诊断")
        } footer: {
            Text("启用后向 Sentry 发送脱敏崩溃、存储错误、会话健康和 5% 的关键操作耗时。不发送剪贴板内容。DSN 不保存，退出后失效。请勿通过剪贴板传递。")
        }
        .onDisappear { input = "" }
    }
}
