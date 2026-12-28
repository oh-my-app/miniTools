import SwiftUI

struct ClosedLidRunningSettingsView: View {
    @ObservedObject var closedLidRunningController: ClosedLidRunningController
    @ObservedObject var rustDeskXHeatProtectionController: RustDeskXHeatProtectionController

    var body: some View {
        Section {
            Toggle(
                "启用合盖运行",
                isOn: Binding(
                    get: { closedLidRunningController.isFeatureEnabled },
                    set: { enabled in
                        if enabled {
                            closedLidRunningController.enable()
                        } else {
                            closedLidRunningController.disable()
                        }
                    }
                )
            )
            .disabled(closedLidRunningController.isBusy)

            LabeledContent {
                helperStatusControl
                    .frame(width: 190, alignment: .trailing)
            } label: {
                SettingsLabel(
                    title: "后台组件",
                    subtitle: "用于控制 MacBook 合盖后的系统睡眠"
                )
            }
            LabeledContent {
                Text(systemSleepStateTitle)
                    .foregroundStyle(.secondary)
            } label: {
                SettingsLabel(
                    title: "当前系统状态",
                    subtitle: "状态栏锤子旁的小点表示正在阻止睡眠"
                )
            }
        } header: {
            Text("后台服务")
        } footer: {
            VStack(alignment: .leading, spacing: 5) {
                Text("每分钟检查电量；低于 20% 时关闭，高于 25% 时自动恢复。")
                if let error = closedLidRunningController.lastError {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            }
        }

        Section {
            Toggle(
                "合盖或锁屏时强制关闭 RustDeskX",
                isOn: Binding(
                    get: { rustDeskXHeatProtectionController.isEnabled },
                    set: { rustDeskXHeatProtectionController.setEnabled($0) }
                )
            )
        } header: {
            Text("防发热")
        } footer: {
            VStack(alignment: .leading, spacing: 5) {
                Text("默认关闭。开启后仅在合盖或锁屏事件发生时检查并强制关闭正在运行的 RustDeskX。")
                if let lastAction = rustDeskXHeatProtectionController.lastAction {
                    Label(lastAction, systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                }
                if let lastError = rustDeskXHeatProtectionController.lastError {
                    Label(lastError, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            }
        }
    }

    @ViewBuilder
    private var helperStatusControl: some View {
        switch closedLidRunningController.helperState {
        case .enabled:
            Label("已启用", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .awaitingApproval:
            Button("前往批准") {
                closedLidRunningController.openHelperApproval()
            }
        case .notEnabled:
            Button("启用") {
                closedLidRunningController.enableHelper()
            }
        case .unavailable, .missing:
            Text(closedLidRunningController.helperState.title)
                .foregroundStyle(.secondary)
        }
    }

    private var systemSleepStateTitle: String {
        switch closedLidRunningController.actualSleepDisabled {
        case true: "阻止睡眠（SleepDisabled = 1）"
        case false: "允许睡眠（SleepDisabled = 0）"
        case nil: "未知"
        }
    }
}
