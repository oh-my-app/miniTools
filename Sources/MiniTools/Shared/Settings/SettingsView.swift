import SwiftUI

private enum SettingsCategory: String, CaseIterable, Identifiable {
    case general
    case encodingTools
    case clipboardHistory
    case defaultApplications
    case windowManagement
    case keyboard
    case closedLidRunning
    case dsStoreManagement
    case mouseBindings
    case cursorAnimation
    case usageStatistics

    var id: Self { self }

    var title: String {
        switch self {
        case .general: "通用"
        case .encodingTools: "编码与工具"
        case .clipboardHistory: "剪贴板历史"
        case .defaultApplications: "默认应用"
        case .windowManagement: "窗口管理"
        case .keyboard: "键盘映射"
        case .closedLidRunning: "合盖运行"
        case .dsStoreManagement: "DS_Store 管理"
        case .mouseBindings: "鼠标侧键"
        case .cursorAnimation: "定位动画"
        case .usageStatistics: "使用统计"
        }
    }

    var subtitle: String {
        switch self {
        case .general:
            "配置登录启动与可选诊断，查看授权状态和当前版本。"
        case .encodingTools:
            "配置编码与转换面板快捷键和 JPEG 压缩质量。"
        case .clipboardHistory:
            "配置本机剪贴板历史、保留期限和唤起快捷键。"
        case .defaultApplications:
            "查看文本与代码文件的当前默认应用，并按需改为 Sublime Text。"
        case .windowManagement:
            "配置窗口布局、跨屏操作与全局快捷键。"
        case .keyboard:
            "按需替代常用的 Karabiner 按键映射。"
        case .closedLidRunning:
            "控制合盖运行、防发热保护并查看系统状态。"
        case .dsStoreManagement:
            "清理磁盘中的 .DS_Store，并按需持续监控。"
        case .mouseBindings:
            "为 Button 4、Button 5 分配点击和方向拖动动作。"
        case .cursorAnimation:
            "一次查看并选择鼠标定位时轮换播放的视觉效果。"
        case .usageStatistics:
            "查看本机记录的成功操作次数。"
        }
    }

    var systemImage: String {
        switch self {
        case .general: "gearshape"
        case .encodingTools: "hammer"
        case .clipboardHistory: "clipboard"
        case .defaultApplications: "doc.text"
        case .windowManagement: "macwindow"
        case .keyboard: "keyboard"
        case .closedLidRunning: "laptopcomputer"
        case .dsStoreManagement: "doc.badge.gearshape"
        case .mouseBindings: "computermouse"
        case .cursorAnimation: "cursorarrow.rays"
        case .usageStatistics: "chart.bar"
        }
    }
}

struct SettingsSceneRoot: View {
    @ObservedObject var context: ApplicationContext

    var body: some View {
        if let shortcutCoordinator = context.shortcutCoordinator,
           let mouseBindingCoordinator = context.mouseBindingCoordinator,
           let closedLidRunningController = context.closedLidRunningController,
           let rustDeskXHeatProtectionController = context.rustDeskXHeatProtectionController,
           let dsStoreManagementController = context.dsStoreManagementController,
           let clipboardHistoryController = context.clipboardHistoryController {
            SettingsView(
                settings: context.settings,
                shortcutCoordinator: shortcutCoordinator,
                mouseBindingCoordinator: mouseBindingCoordinator,
                closedLidRunningController: closedLidRunningController,
                rustDeskXHeatProtectionController: rustDeskXHeatProtectionController,
                dsStoreManagementController: dsStoreManagementController,
                clipboardHistoryController: clipboardHistoryController,
                usageStatistics: context.usageStatistics
            )
        } else {
            ProgressView("正在载入设置…")
                .frame(minWidth: 760, minHeight: 520)
        }
    }
}

struct SettingsView: View {
    let settings: AppSettings
    let shortcutCoordinator: GlobalShortcutCoordinator
    let mouseBindingCoordinator: MouseBindingCoordinator
    let closedLidRunningController: ClosedLidRunningController
    let rustDeskXHeatProtectionController: RustDeskXHeatProtectionController
    let dsStoreManagementController: DSStoreManagementController
    let clipboardHistoryController: ClipboardHistoryPanelController
    let usageStatistics: UsageStatisticsStore
    @State private var selectedCategory: SettingsCategory? = .general

    var body: some View {
        NavigationSplitView {
            List(SettingsCategory.allCases, selection: $selectedCategory) { category in
                Label(category.title, systemImage: category.systemImage)
                    .tag(category)
                    .help(category.subtitle)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 180, ideal: 205, max: 240)
        } detail: {
            detail(for: selectedCategory ?? .general)
                .id(selectedCategory)
        }
        .navigationSplitViewStyle(.balanced)
        .frame(minWidth: 780, minHeight: 540)
    }

    private func detail(for category: SettingsCategory) -> some View {
        let shortcuts = shortcutCoordinator.shortcuts
        return Form {
            switch category {
            case .general:
                GeneralSettingsView(settings: settings, dsStoreManagementController: dsStoreManagementController)
            case .encodingTools:
                EncodingToolsSettingsView(shortcuts: shortcuts, settings: settings)
            case .clipboardHistory:
                ClipboardHistorySettingsView(
                    shortcuts: shortcuts, clipboardHistoryController: clipboardHistoryController, settings: settings
                )
            case .defaultApplications:
                DefaultApplicationSettingsView()
            case .windowManagement:
                WindowManagementSettingsView(shortcuts: shortcuts, settings: settings)
            case .keyboard:
                KeyboardRemappingSettingsView(settings: settings, shortcutCoordinator: shortcutCoordinator)
            case .closedLidRunning:
                ClosedLidRunningSettingsView(
                    closedLidRunningController: closedLidRunningController,
                    rustDeskXHeatProtectionController: rustDeskXHeatProtectionController
                )
            case .dsStoreManagement:
                DSStoreManagementSettingsView(settings: settings, dsStoreManagementController: dsStoreManagementController)
            case .mouseBindings:
                MouseBindingSettingsView(
                    settings: settings,
                    coordinator: mouseBindingCoordinator
                )
            case .cursorAnimation:
                Section {
                    CursorAnimationSettingsView(settings: settings)
                } footer: {
                    Text("可以全部关闭；启用多个时，每次定位会依次轮换。")
                }
            case .usageStatistics:
                UsageStatisticsSettingsView(usageStatistics: usageStatistics)
            }
        }
        .formStyle(.grouped)
        .scrollEdgeEffectStyle(.soft, for: .top)
        .navigationTitle(category.title)
    }
}
