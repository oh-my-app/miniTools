import Carbon
import Foundation

enum ShortcutTarget: Hashable {
    case panel, clipboard
    case screen(WindowControlID)
    case layout(ComposedWindowControlID)

    var name: String {
        switch self {
        case .panel: "面板唤起"
        case .clipboard: "剪贴板历史"
        case .screen, .layout: "窗口控制"
        }
    }
}

@MainActor
protocol ShortcutRegistration: AnyObject {
    var registeredShortcut: KeyboardShortcut? { get }
    func register(_ shortcut: KeyboardShortcut) -> OSStatus
    func unregister()
}

extension GlobalHotKey: ShortcutRegistration {}

@MainActor
final class ShortcutRegistry: ObservableObject {
    typealias Factory = (UInt32, @escaping (Bool) -> Void) -> any ShortcutRegistration

    @Published private(set) var errors: [ShortcutTarget: String] = [:]
    var onStateChanged: (() -> Void)?
    private let settings: AppSettings
    private let perform: (ShortcutTarget, WindowShortcutPress) -> Void
    private var keys: [ShortcutTarget: any ShortcutRegistration] = [:]
    private var recognizers: [ShortcutTarget: HotKeyLongPressRecognizer] = [:]
    private var heldByCaps: [ShortcutTarget: Bool] = [:]
    private(set) var isRunning = false

    private static let windows: [(ShortcutTarget, KeyboardShortcut)] =
        WindowControlCatalog.crossScreenDescriptors.map { (.screen($0.id), $0.defaultShortcut) }
        + ComposedWindowControlCatalog.descriptors.map { (.layout($0.id), $0.defaultShortcut) }

    init(
        settings: AppSettings,
        makeKey: Factory = { id, event in
            GlobalHotKey(identifier: id, onPressed: { event(true) }, onReleased: { event(false) })
        },
        perform: @escaping (ShortcutTarget, WindowShortcutPress) -> Void
    ) {
        self.settings = settings
        self.perform = perform
        func add(_ target: ShortcutTarget, _ identifier: UInt32) {
            keys[target] = makeKey(identifier) { [weak self] pressed in
                self?.handle(target, pressed: pressed, caps: false)
            }
        }
        add(.panel, 1)
        add(.clipboard, 2)
        for (index, descriptor) in WindowControlCatalog.crossScreenDescriptors.enumerated() {
            add(.screen(descriptor.id), UInt32(100 + index))
        }
        for (index, descriptor) in ComposedWindowControlCatalog.descriptors.enumerated() {
            let target = ShortcutTarget.layout(descriptor.id)
            add(target, UInt32(300 + index))
            if descriptor.supportsLongPress {
                recognizers[target] = HotKeyLongPressRecognizer(
                    threshold: .milliseconds(settings.windowLongPressThresholdMilliseconds),
                    onShortPress: { perform(target, .short) },
                    onLongPress: { perform(target, .long) }
                )
            }
        }
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        for target in [.panel, .clipboard] + Self.windows.map(\.0) {
            let shortcut = configured(target)
            if !register(shortcut, for: target), target == .panel, shortcut != .panelDefault,
               register(.panelDefault, for: target) {
                settings.updatePanelShortcut(.panelDefault)
            }
        }
        onStateChanged?()
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        for target in keys.keys {
            cancel(target)
            keys[target]?.unregister()
        }
        errors.removeAll()
    }

    func configured(_ target: ShortcutTarget) -> KeyboardShortcut {
        switch target {
        case .panel: settings.panelShortcut
        case .clipboard: settings.clipboardHistoryShortcut
        case let .screen(id): settings.windowControlShortcut(for: id)
        case let .layout(id): settings.composedWindowControlShortcut(for: id)
        }
    }

    func active(_ target: ShortcutTarget) -> KeyboardShortcut? {
        keys[target]?.registeredShortcut
    }

    private func register(_ shortcut: KeyboardShortcut, for target: ShortcutTarget) -> Bool {
        guard keys[target]?.register(shortcut) == noErr else {
            errors[target] = "\(target.name)快捷键 \(shortcut.displayName) 注册失败，可能已被其他功能或应用占用。"
            return false
        }
        errors[target] = nil
        return true
    }

    @discardableResult
    func update(_ shortcut: KeyboardShortcut, for target: ShortcutTarget) -> Bool {
        guard isRunning else { return false }
        defer { onStateChanged?() }
        cancel(target)
        guard register(shortcut, for: target) else { return false }
        switch target {
        case .panel: settings.updatePanelShortcut(shortcut)
        case .clipboard: settings.updateClipboardHistoryShortcut(shortcut)
        case let .screen(id): settings.updateWindowControlShortcut(shortcut, for: id)
        case let .layout(id): settings.updateComposedWindowControlShortcut(shortcut, for: id)
        }
        return true
    }

    func restoreWindowDefaults() {
        guard isRunning else { return }
        defer { onStateChanged?() }
        // Free swapped keys together. Do not change preferences until the entire set is live.
        let changed = Self.windows.filter { active($0.0) != $0.1 }
        let previous = changed.map { ($0.0, active($0.0)) }
        let oldErrors = errors
        for (target, _) in Self.windows {
            cancel(target)
            errors[target] = nil
        }
        for (target, _) in changed { keys[target]?.unregister() }
        for (target, shortcut) in changed {
            if register(shortcut, for: target) { continue }
            let conflict = errors[target]
            for (key, _) in changed { keys[key]?.unregister() }
            errors = oldErrors
            errors[target] = conflict
            for (key, old) in previous {
                if let old, keys[key]?.register(old) != noErr {
                    errors[key] = "无法恢复原快捷键 \(old.displayName)，请重新设置。"
                }
            }
            return
        }
        settings.restoreWindowShortcutDefaults()
    }

    func updateThreshold(_ milliseconds: Int) {
        settings.updateWindowLongPressThresholdMilliseconds(milliseconds)
        heldByCaps.removeAll()
        for recognizer in recognizers.values {
            recognizer.updateThreshold(.milliseconds(settings.windowLongPressThresholdMilliseconds))
        }
    }

    // A rejected edit can coexist with a working registration. Route only live Hyper keys.
    private var capsTargets: [UInt16: ShortcutTarget] {
        var result: [UInt16: ShortcutTarget] = [:]
        for (target, key) in keys where target != .clipboard {
            if let shortcut = key.registeredShortcut,
               shortcut.carbonModifiers == KeyboardShortcut.panelDefault.carbonModifiers,
               let code = UInt16(exactly: shortcut.keyCode) {
                result[code] = target
            }
        }
        return result
    }

    var capsKeys: Set<UInt16> { Set(capsTargets.keys) }

    func routeCaps(_ code: UInt16, pressed: Bool) {
        guard let target = capsTargets[code] else { return }
        handle(target, pressed: pressed, caps: true)
    }

    private func handle(_ target: ShortcutTarget, pressed: Bool, caps: Bool) {
        guard isRunning, active(target) != nil else { return }
        guard let recognizer = recognizers[target] else {
            if pressed { perform(target, .short) }
            return
        }
        if pressed {
            guard heldByCaps[target] == nil else { return }
            heldByCaps[target] = caps
            recognizer.press()
        } else if heldByCaps[target] == caps {
            heldByCaps[target] = nil
            recognizer.release()
        }
    }

    func cancelCaps() {
        for (target, caps) in heldByCaps where caps { cancel(target) }
    }

    private func cancel(_ target: ShortcutTarget) {
        heldByCaps[target] = nil
        recognizers[target]?.cancel()
    }
}
