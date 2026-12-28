import Carbon
import XCTest
@testable import MiniTools

final class ShortcutRegistryTests: XCTestCase {
    @MainActor
    private final class Key: ShortcutRegistration {
        let event: (Bool) -> Void
        let reserved: (KeyboardShortcut) -> Bool
        var registeredShortcut: KeyboardShortcut?
        var registrations = 0

        init(_ event: @escaping (Bool) -> Void, reserved: @escaping (KeyboardShortcut) -> Bool) {
            self.event = event
            self.reserved = reserved
        }

        func register(_ shortcut: KeyboardShortcut) -> OSStatus {
            registrations += 1
            if shortcut != registeredShortcut, reserved(shortcut) { return -1 }
            registeredShortcut = shortcut
            return noErr
        }

        func unregister() { registeredShortcut = nil }
    }

    @MainActor
    private final class Fixture {
        let defaults: UserDefaults
        let settings: AppSettings
        var keys: [UInt32: Key] = [:]
        var reserved: [KeyboardShortcut] = []
        var actions: [ShortcutTarget] = []
        lazy var registry = ShortcutRegistry(settings: settings, makeKey: { [unowned self] id, event in
            let key = Key(event) { [unowned self] shortcut in
                self.reserved.contains(shortcut) || self.keys.values.contains { $0.registeredShortcut == shortcut }
            }
            self.keys[id] = key
            return key
        }) { [weak self] target, _ in self?.actions.append(target) }

        init(_ defaults: UserDefaults) {
            self.defaults = defaults
            settings = AppSettings(defaults: defaults)
        }
    }

    @MainActor
    private func check(_ run: (Fixture, ShortcutRegistry) throws -> Void) throws {
        let suite = "ShortcutRegistryTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let fixture = Fixture(defaults)
        defer { fixture.registry.stop() }
        try run(fixture, fixture.registry)
    }

    @MainActor
    func testConflictKeepsLivePanelAndDoesNotRouteClipboardThroughCaps() throws {
        try check { fixture, shortcuts in
            shortcuts.start()
            let custom = KeyboardShortcut(keyCode: 9, carbonModifiers: KeyboardShortcut.panelDefault.carbonModifiers)
            XCTAssertTrue(shortcuts.update(custom, for: .clipboard))
            XCTAssertFalse(shortcuts.update(custom, for: .panel))
            XCTAssertNotNil(shortcuts.errors[.panel])
            XCTAssertEqual(shortcuts.active(.panel), .panelDefault)
            XCTAssertEqual(AppSettings(defaults: fixture.defaults).panelShortcut, .panelDefault)
            XCTAssertFalse(shortcuts.capsKeys.contains(9))
            shortcuts.routeCaps(9, pressed: true)
            shortcuts.routeCaps(UInt16(KeyboardShortcut.panelDefault.keyCode), pressed: true)
            XCTAssertEqual(fixture.actions, [.panel])
            XCTAssertTrue(shortcuts.update(.panelDefault, for: .panel))
            XCTAssertNil(shortcuts.errors[.panel])
        }
    }

    @MainActor
    func testStartupFallbackAndFailedBindingsUseActualRegistrations() throws {
        try check { fixture, shortcuts in
            fixture.settings.updatePanelShortcut(.legacySafariPanelDefault)
            fixture.reserved = [.legacySafariPanelDefault, .clipboardHistoryDefault]
            shortcuts.start()
            shortcuts.start()
            XCTAssertEqual(fixture.keys[1]?.registrations, 2)
            XCTAssertEqual(shortcuts.active(.panel), .panelDefault)
            XCTAssertEqual(AppSettings(defaults: fixture.defaults).panelShortcut, .panelDefault)
            XCTAssertNil(shortcuts.active(.clipboard))
            XCTAssertNotNil(shortcuts.errors[.clipboard])
            XCTAssertEqual(fixture.keys[2]?.registrations, 1)
        }
    }

    @MainActor
    func testSwappedWindowDefaultsAreRestoredAsOneSet() throws {
        try check { fixture, shortcuts in
            let screen = ShortcutTarget.screen(.moveWindowToNextScreen)
            let layout = ShortcutTarget.layout(.upperLeftPlacement)
            let a = shortcuts.configured(screen), b = shortcuts.configured(layout)
            fixture.settings.updateWindowControlShortcut(b, for: .moveWindowToNextScreen)
            fixture.settings.updateComposedWindowControlShortcut(a, for: .upperLeftPlacement)
            shortcuts.start()
            XCTAssertEqual(shortcuts.active(layout), a)
            shortcuts.restoreWindowDefaults()
            XCTAssertTrue(shortcuts.errors.isEmpty)
            XCTAssertEqual(shortcuts.active(screen), a)
            XCTAssertEqual(shortcuts.active(layout), b)
            let saved = AppSettings(defaults: fixture.defaults)
            XCTAssertEqual(saved.windowControlShortcut(for: .moveWindowToNextScreen), a)
            XCTAssertEqual(saved.composedWindowControlShortcut(for: .upperLeftPlacement), b)
        }
    }

    @MainActor
    func testFailedRestoreRollsBackLiveKeysWithoutChangingPreferences() throws {
        try check { fixture, shortcuts in
            let screen = ShortcutTarget.screen(.moveWindowToNextScreen)
            let layout = ShortcutTarget.layout(.upperLeftPlacement)
            let blocked = shortcuts.configured(layout)
            shortcuts.start()
            XCTAssertTrue(shortcuts.update(.legacyEncodingPanelDefault, for: screen))
            XCTAssertTrue(shortcuts.update(.legacySafariPanelDefault, for: layout))
            fixture.reserved = [blocked]
            shortcuts.restoreWindowDefaults()
            XCTAssertEqual(shortcuts.active(screen), .legacyEncodingPanelDefault)
            XCTAssertEqual(shortcuts.active(layout), .legacySafariPanelDefault)
            XCTAssertNotNil(shortcuts.errors[layout])
            let saved = AppSettings(defaults: fixture.defaults)
            XCTAssertEqual(saved.windowControlShortcut(for: .moveWindowToNextScreen), .legacyEncodingPanelDefault)
            XCTAssertEqual(saved.composedWindowControlShortcut(for: .upperLeftPlacement), .legacySafariPanelDefault)
            fixture.reserved.append(.legacyEncodingPanelDefault)
            shortcuts.restoreWindowDefaults()
            XCTAssertNil(shortcuts.active(screen))
            XCTAssertNotNil(shortcuts.errors[screen])
            XCTAssertEqual(shortcuts.configured(screen), .legacyEncodingPanelDefault)
        }
    }

    @MainActor
    func testCapsCancellationDoesNotReleasePhysicalPressAndReconfigurationCancelsHold() throws {
        try check { fixture, shortcuts in
            let target = ShortcutTarget.layout(.fullOrHalfHeight)
            let code = UInt16(shortcuts.configured(target).keyCode)
            shortcuts.start()
            let key = try XCTUnwrap(fixture.keys[300])
            key.event(true)
            shortcuts.cancelCaps()
            shortcuts.routeCaps(code, pressed: false)
            XCTAssertTrue(fixture.actions.isEmpty)
            key.event(false)
            XCTAssertEqual(fixture.actions, [target])
            shortcuts.routeCaps(code, pressed: true)
            shortcuts.cancelCaps()
            shortcuts.routeCaps(code, pressed: false)
            key.event(true)
            shortcuts.updateThreshold(400)
            key.event(false)
            key.event(true)
            XCTAssertTrue(shortcuts.update(.legacySafariPanelDefault, for: target))
            key.event(false)
            XCTAssertFalse(shortcuts.capsKeys.contains(code))
            key.event(true)
            shortcuts.stop()
            shortcuts.stop()
            key.event(false)
            fixture.keys[1]?.event(true)
            XCTAssertTrue(shortcuts.capsKeys.isEmpty)
            XCTAssertEqual(fixture.actions, [target])
            XCTAssertFalse(shortcuts.update(.panelDefault, for: target))
            shortcuts.start()
            key.event(false)
            XCTAssertEqual(fixture.actions, [target])
        }
    }
}
