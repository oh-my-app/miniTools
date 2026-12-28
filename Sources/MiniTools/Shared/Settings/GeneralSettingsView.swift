import SwiftUI

struct GeneralSettingsView: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var dsStoreManagementController: DSStoreManagementController

    var body: some View {
        Section("应用") {
            Toggle(
                "登录时启动 miniTools",
                isOn: Binding(
                    get: { settings.launchAtLoginEnabled },
                    set: { dsStoreManagementController.setLaunchAtLoginEnabled($0) }
                )
            )
            if dsStoreManagementController.loginItemState == .requiresApproval {
                LabeledContent("登录项") {
                    Button("前往批准") {
                        dsStoreManagementController.openLoginItemSettings()
                    }
                }
            }
        }

        GeneralAuthorizationSettingsView()
        MonitoringSettingsSection()

        Section("版本") {
            LabeledContent(
                "当前版本",
                value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "未知"
            )
        }
    }
}
