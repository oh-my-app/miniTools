import AppKit
import Carbon
import CoreGraphics
import Foundation

@MainActor
final class GlobalShortcutCoordinator: ObservableObject {
    @Published private(set) var keyboardRemappingError: String?
    @Published private(set) var capsInputSourceStatus: String?

    let shortcuts: ShortcutRegistry
    private let settings: AppSettings
    private var activationGeneration = 0
    private var remappingActivationObserver: NSObjectProtocol?
    private let capsInputSourceSwitcher = CapsInputSourceSwitcher()
    private var capsInputSourceCheckGeneration = 0
    private lazy var remappingMonitor = KeyboardRemappingMonitor(
        availableCapsKeys: { [weak self] in self?.shortcuts.capsKeys ?? [] },
        perform: { [weak self] action in self?.handleRemappingAction(action) }
    )

    init(
        settings: AppSettings,
        showPanel: @escaping () -> Void,
        showClipboardHistory: @escaping () -> Void,
        performWindowControl: @escaping (WindowControlID) -> Void,
        performComposedWindowControl: @escaping (
            ComposedWindowControlID,
            WindowShortcutPress
        ) -> Void
    ) {
        self.settings = settings
        shortcuts = ShortcutRegistry(settings: settings) { target, press in
            switch target {
            case .panel: showPanel()
            case .clipboard: showClipboardHistory()
            case let .screen(id): performWindowControl(id)
            case let .layout(id): performComposedWindowControl(id, press)
            }
        }
    }

    func start() {
        guard !shortcuts.isRunning else { return }
        shortcuts.start()
        let generation = activationGeneration
        remappingActivationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.activationGeneration == generation else { return }
                self.refreshKeyboardRemapping()
            }
        }
        refreshKeyboardRemapping()
    }

    func stop() {
        guard shortcuts.isRunning else { return }
        activationGeneration &+= 1
        cancelCapsInputSourceRequest()
        remappingMonitor.stop()
        if let remappingActivationObserver {
            NotificationCenter.default.removeObserver(remappingActivationObserver)
            self.remappingActivationObserver = nil
        }
        shortcuts.stop()
        WindowLayoutService.cancelPendingAdjustments()
    }

    func updateKeyboardRemappingRule(_ rule: KeyboardRemappingRule, enabled: Bool) {
        settings.updateKeyboardRemappingRule(rule, enabled: enabled)
        refreshKeyboardRemapping()
    }

    private func refreshKeyboardRemapping() {
        guard shortcuts.isRunning else { return }
        let rules = settings.keyboardRemappingRules
        if !rules.contains(.capsInputSourceSwitch) {
            cancelCapsInputSourceRequest()
            capsInputSourceStatus = nil
        }
        if rules.contains(.capsInputSourceSwitch) { capsInputSourceSwitcher.rememberCurrent() }
        guard !rules.isEmpty else {
            remappingMonitor.stop()
            keyboardRemappingError = nil
            return
        }
        guard AccessibilityAuthorization.isTrusted else {
            cancelCapsInputSourceRequest()
            remappingMonitor.stop()
            keyboardRemappingError = "需要在「通用」中授予辅助功能权限"
            return
        }
        guard CGPreflightListenEventAccess() else {
            cancelCapsInputSourceRequest()
            remappingMonitor.stop()
            keyboardRemappingError = "需要在「通用」中授予输入监控权限"
            return
        }
        if remappingMonitor.isRunning, remappingMonitor.enabled == rules,
           keyboardRemappingError == nil { return }
        cancelCapsInputSourceRequest()
        capsInputSourceStatus = nil
        remappingMonitor.stop()
        remappingMonitor.enabled = rules
        let running = remappingMonitor.start()
        if !rules.isDisjoint(with: [.capsShortcuts, .capsInputSourceSwitch]),
           !remappingMonitor.capsAvailable {
            keyboardRemappingError = "Caps Lock 物理按键监听不可用；其他已启用的映射仍可使用"
        } else {
            keyboardRemappingError = running ? nil : "键盘监听不可用，请检查系统授权"
        }
    }

    private func cancelCapsInputSourceRequest() {
        capsInputSourceCheckGeneration += 1
        capsInputSourceSwitcher.cancel()
    }

    private func enqueueMapping(_ action: @escaping @MainActor (GlobalShortcutCoordinator) -> Void) {
        let generation = remappingMonitor.generation
        DispatchQueue.main.async { [weak self] in
            guard let self, self.remappingMonitor.generation == generation,
                  self.remappingMonitor.isRunning else { return }
            action(self)
        }
    }

    private func handleRemappingAction(_ action: KeyboardRemappingState.Action) {
        switch action {
        case let .sendGrave(modifiers):
            enqueueMapping { _ in KeyboardRemappingMonitor.postGrave(modifiers) }
        case let .sendControlShortcut(code):
            enqueueMapping { _ in KeyboardRemappingMonitor.postControlShortcut(code) }
        case let .sendMediaKey(key, isRepeat):
            enqueueMapping { coordinator in
                guard coordinator.settings.keyboardRemappingRules.contains(key.rule) else { return }
                KeyboardRemappingMonitor.postMediaKey(key, isRepeat: isRepeat)
            }
        case .hideSafari:
            enqueueMapping { coordinator in
                guard let safari = NSWorkspace.shared.frontmostApplication,
                      safari.bundleIdentifier == "com.apple.Safari" else { return }
                if !safari.hide() {
                    coordinator.keyboardRemappingError = "Safari 未能隐藏"
                }
            }
        case .openCodex:
            let generation = remappingMonitor.generation
            enqueueMapping { coordinator in
                guard let url = NSWorkspace.shared.urlForApplication(
                    withBundleIdentifier: "com.openai.codex"
                ) else {
                    coordinator.keyboardRemappingError = "未找到 Codex 应用"
                    return
                }
                NSWorkspace.shared.openApplication(
                    at: url, configuration: NSWorkspace.OpenConfiguration()
                ) { [weak coordinator] _, error in
                    guard let error else { return }
                    let message = "Codex 打开失败：\(error.localizedDescription)"
                    Task { @MainActor in
                        guard let coordinator, coordinator.remappingMonitor.generation == generation else { return }
                        coordinator.keyboardRemappingError = message
                    }
                }
            }
        case .capsPressObserved:
            cancelCapsInputSourceRequest()
            let generation = capsInputSourceCheckGeneration
            DispatchQueue.main.async { [weak self] in
                guard let self, self.capsInputSourceCheckGeneration == generation,
                      self.settings.keyboardRemappingRules.contains(.capsInputSourceSwitch)
                else { return }
                self.capsInputSourceStatus = "检测到 Caps Lock 按下，等待松开"
            }
        case .switchInputSource:
            cancelCapsInputSourceRequest()
            let generation = capsInputSourceCheckGeneration
            DispatchQueue.main.async { [weak self] in
                guard let self, self.capsInputSourceCheckGeneration == generation,
                      self.remappingMonitor.isRunning,
                      self.settings.keyboardRemappingRules.contains(.capsInputSourceSwitch) else {
                    return
                }
                let result = self.capsInputSourceSwitcher.toggle()
                guard self.capsInputSourceCheckGeneration == generation,
                      self.remappingMonitor.isRunning,
                      self.settings.keyboardRemappingRules.contains(.capsInputSourceSwitch) else {
                    return
                }
                let request: CapsInputSourceSwitcher.Request
                switch result {
                case let .failure(failure):
                    self.keyboardRemappingError = failure.message
                    self.capsInputSourceStatus = "已识别单按；切换请求失败"
                    return
                case let .success(value):
                    self.keyboardRemappingError = nil
                    request = value
                }
                self.capsInputSourceStatus = request.pendingStatus
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                    guard let self, self.capsInputSourceCheckGeneration == generation,
                          self.remappingMonitor.isRunning,
                          self.settings.keyboardRemappingRules.contains(.capsInputSourceSwitch) else {
                        return
                    }
                    self.capsInputSourceStatus = request.confirmationStatus(
                        observed: self.capsInputSourceSwitcher.currentIdentifier()
                    )
                }
            }
        case let .capsTapBlocked(reason):
            cancelCapsInputSourceRequest()
            let generation = capsInputSourceCheckGeneration
            DispatchQueue.main.async { [weak self] in
                guard let self, self.capsInputSourceCheckGeneration == generation,
                      self.settings.keyboardRemappingRules.contains(.capsInputSourceSwitch)
                else { return }
                switch reason {
                case .heldModifier:
                    self.capsInputSourceStatus = "未识别为单按：按下 Caps Lock 时检测到其他修饰键"
                case .otherKey:
                    self.capsInputSourceStatus = "未识别为单按：按住 Caps Lock 时检测到其他按键"
                case let .modifierChanged(code):
                    self.capsInputSourceStatus =
                        "未识别为单按：按住 Caps Lock 时检测到修饰键变化（键码 \(code)）"
                case .latchNotRestored:
                    self.capsInputSourceStatus = "已识别单按，但无法确认 Caps Lock 状态已恢复；未切换输入法"
                }
            }
        case let .shortcutDown(code):
            shortcuts.routeCaps(code, pressed: true)
        case let .shortcutUp(code):
            shortcuts.routeCaps(code, pressed: false)
        case .cancelInputSourceSwitch:
            cancelCapsInputSourceRequest()
        case .cancelShortcuts:
            shortcuts.cancelCaps()
        }
    }
}
