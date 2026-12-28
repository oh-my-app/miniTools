import SwiftUI

struct DSStoreManagementSettingsView: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var dsStoreManagementController: DSStoreManagementController

    var body: some View {
        Section {
            Toggle(
                "启用 DS_Store 管理",
                isOn: Binding(
                    get: { settings.dsStoreManagementEnabled },
                    set: { dsStoreManagementController.setFeatureEnabled($0) }
                )
            )
            LabeledContent("监控状态") {
                Text(dsStoreManagementController.isMonitoring ? "正在监控" : "未监控")
                    .foregroundStyle(
                        dsStoreManagementController.isMonitoring
                            ? Color.green
                            : Color.secondary
                    )
            }
            LabeledContent("本次删除") {
                Text("\(dsStoreManagementController.deletedCount) 个")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            HStack {
                Text("清理磁盘中的 .DS_Store")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("立即清理") {
                    dsStoreManagementController.cleanNow()
                }
                .disabled(dsStoreManagementController.isCleaning)
                if dsStoreManagementController.isCleaning {
                    ProgressView().controlSize(.small)
                }
            }
        } header: {
            Text("功能")
        } footer: {
            Text("默认关闭。监控和立即清理都从 / 开始，并跳过废纸篓、系统目录、应用包、符号链接和无法读取的目录。")
        }

        if let error = dsStoreManagementController.lastError {
            Section("最近一次错误") {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .textSelection(.enabled)
            }
        }
    }
}
