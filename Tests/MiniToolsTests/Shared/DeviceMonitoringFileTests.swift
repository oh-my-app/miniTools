import Darwin
import Foundation
import XCTest
@testable import MiniTools

final class DeviceMonitoringFileTests: XCTestCase {
    private let info = ["CFBundleIdentifier": "com.omzcj.minitools", "CFBundleShortVersionString": "2026.12.28.1"]
    private let files = FileManager.default
    private var input: String {
        let key = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        return "https://\(key)@o0.ingest.sentry.io/0"
    }

    private func fixture() throws -> (support: URL, file: URL, device: DeviceMonitoringFile) {
        // Foundation can shorten /private/var back to the /var symlink, which the reader must reject.
        let physical = try XCTUnwrap(realpath(files.temporaryDirectory.path, nil))
        defer { free(physical) }
        let support = URL(fileURLWithPath: String(cString: physical), isDirectory: true)
            .appendingPathComponent(UUID().uuidString)
        let folder = support.appendingPathComponent("com.omzcj.minitools/Monitoring")
        try files.createDirectory(at: folder, withIntermediateDirectories: true,
                                  attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try FileManager.default.removeItem(at: support) }
        let device = DeviceMonitoringFile(support: support)
        guard case .missing = device.load() else {
            XCTFail("The temporary directory must be accessible without following links")
            throw CocoaError(.fileReadNoPermission)
        }
        return (support, folder.appendingPathComponent("sentry.conf"), device)
    }

    private func provision(_ text: String, at url: URL) throws {
        try Data(text.utf8).write(to: url)
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    @MainActor
    func testPrivateFilePersistsAcrossLaunchAndExplicitOptOutReplacesIt() throws {
        let (_, file, device) = try fixture()
        let secret = input
        try provision("SENTRY_DSN=\(secret)\n", at: file)
        var starts = 0
        var stops = 0
        var diagnostics: [String] = []
        func launch() -> SentryMonitoring {
            let monitor = SentryMonitoring(device: device, log: { diagnostics.append($0) }, start: { configuration in
                starts += 1
                XCTAssertTrue(configuration.dsn == secret)
                return true
            }, stop: { stops += 1 })
            monitor.startAtLaunch(info: info, environment: ["SENTRY_DSN": input])
            return monitor
        }
        let first = launch()
        XCTAssertEqual(first.status, .active(source: .device, environment: "production",
                                             release: "com.omzcj.minitools@2026.12.28.1"))
        first.stopAtTermination()
        let second = launch()
        second.disableOnDevice()
        XCTAssertEqual(second.status, .deviceDisabled)
        XCTAssertTrue(try Data(contentsOf: file) == Data("disabled\n".utf8))
        let third = launch()
        third.startForSession(input)
        XCTAssertEqual(third.status, .deviceDisabled)
        XCTAssertEqual(starts, 2)
        XCTAssertEqual(stops, 2)
        let active = "event=launch status=active source=device environment=production release=com.omzcj.minitools@2026.12.28.1"
        XCTAssertTrue(diagnostics == [active, "event=exit status=off", active, "event=disable status=device_disabled",
                                      "event=launch status=device_disabled"])
    }

    @MainActor
    func testDefaultOffProcessOptInAndPersistedOptOutWithoutPriorFile() throws {
        let (support, file, device) = try fixture()
        try files.removeItem(at: support.appendingPathComponent("com.omzcj.minitools"))
        let monitor = SentryMonitoring(device: device, start: { _ in true }, stop: {})
        monitor.startAtLaunch(info: info, environment: [:])
        XCTAssertEqual(monitor.status, .off)
        XCTAssertTrue(try files.contentsOfDirectory(atPath: support.path).isEmpty)
        monitor.startAtLaunch(info: info, environment: ["SENTRY_DSN": input, "SENTRY_ENVIRONMENT": "staging"])
        XCTAssertEqual(monitor.status, .active(source: .process, environment: "staging",
                                               release: "com.omzcj.minitools@2026.12.28.1"))
        monitor.disableOnDevice()
        XCTAssertEqual(monitor.status, .deviceDisabled)
        XCTAssertTrue(try Data(contentsOf: file) == Data("disabled\n".utf8))
    }

    @MainActor
    func testKillSwitchAndOtherBundlesCannotStartFromPrivateFile() throws {
        let (_, file, device) = try fixture()
        try provision("SENTRY_DSN=\(input)", at: file)
        let monitor = SentryMonitoring(device: device, start: { _ in XCTFail("Unexpected SDK start"); return false })
        monitor.startAtLaunch(info: ["CFBundleIdentifier": "com.omzcj.minitools.power-helper"], environment: [:])
        XCTAssertEqual(monitor.status, .off)
        monitor.startAtLaunch(info: info, environment: ["SENTRY_DISABLED": "1"])
        monitor.startForSession(input)
        XCTAssertEqual(monitor.status, .disabled)
        guard case .configured = device.load() else { return XCTFail("Kill switch changed the file") }
    }

    @MainActor
    func testMalformedFilesNeverFallBackToProcessOrManualInput() throws {
        let (_, file, device) = try fixture()
        let line = "SENTRY_DSN=\(input)"
        for value in ["", "enabled", "disabled\r\n", "disabled\n\(line)", "\(line)\n\(line)", "\(line) ",
                      "\(line)\u{0}", "SENTRY_DSN=invalid", String(repeating: "x", count: 1025)] {
            try provision(value, at: file)
            let monitor = SentryMonitoring(device: device, start: { _ in XCTFail("Unexpected SDK start"); return false })
            monitor.startAtLaunch(info: info, environment: ["SENTRY_DSN": input])
            monitor.startForSession(input)
            XCTAssertEqual(monitor.status, .malformedFile)
        }
        try Data([0xff]).write(to: file)
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        guard case .malformed = device.load() else { return XCTFail("Invalid UTF-8 accepted") }
    }

    @MainActor
    func testUnsafePermissionsAndOwnerFailClosedWithoutRewriting() throws {
        let (support, file, device) = try fixture()
        let original = "SENTRY_DSN=\(input)"
        try provision(original, at: file)
        let otherOwner = DeviceMonitoringFile(support: support, owner: geteuid() &+ 1)
        guard case .unsafe = otherOwner.load() else { return XCTFail("Wrong owner accepted") }
        let folder = file.deletingLastPathComponent()
        for (url, mode) in [(file, 0o644), (file, 0o4600), (folder, 0o750),
                            (folder.deletingLastPathComponent(), 0o777)] {
            try files.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
            let monitor = SentryMonitoring(device: device, start: { _ in XCTFail("Unexpected SDK start"); return false })
            monitor.startAtLaunch(info: info, environment: ["SENTRY_DSN": input])
            XCTAssertEqual(monitor.status, .unsafeFile)
            XCTAssertFalse(device.disable())
            XCTAssertTrue(try Data(contentsOf: file) == Data(original.utf8))
            try files.setAttributes([.posixPermissions: url == file ? 0o600 : 0o700], ofItemAtPath: url.path)
        }
    }

    func testLinksAndNonRegularFilesCannotBeReadOrReplaced() throws {
        let (support, file, device) = try fixture()
        let original = support.appendingPathComponent("original")
        try provision("SENTRY_DSN=\(input)", at: original)
        try files.createSymbolicLink(at: file, withDestinationURL: original)
        func assertRejected() {
            guard case .unsafe = device.load() else { return XCTFail("Unsafe file accepted") }
            XCTAssertFalse(device.disable())
        }
        assertRejected()
        try files.removeItem(at: file)
        try files.linkItem(at: original, to: file)
        assertRejected()
        try files.removeItem(at: file)
        XCTAssertEqual(mkfifo(file.path, 0o600), 0)
        assertRejected()
        try files.removeItem(at: file)
        try files.moveItem(at: original, to: file)
        let folder = file.deletingLastPathComponent()
        let moved = support.appendingPathComponent("moved")
        try files.moveItem(at: folder, to: moved)
        try files.createSymbolicLink(at: folder, withDestinationURL: moved)
        assertRejected()
    }

    func testExtendedACLRejectsOtherwisePrivateFile() throws {
        let (_, file, device) = try fixture()
        try provision("SENTRY_DSN=\(input)", at: file)
        guard case .configured = device.load() else { return XCTFail("Private file rejected") }
        let chmod = Process()
        chmod.executableURL = URL(fileURLWithPath: "/bin/chmod")
        chmod.arguments = ["+a", "everyone allow read", file.path]
        try chmod.run()
        chmod.waitUntilExit()
        XCTAssertEqual(chmod.terminationStatus, 0)
        guard case .unsafe = device.load() else { return XCTFail("Extended ACL accepted") }
        XCTAssertFalse(device.disable())
    }

    @MainActor
    func testFailedPersistentOptOutStillEndsSessionAndReportsFailure() throws {
        let (_, file, device) = try fixture()
        try provision("SENTRY_DSN=\(input)", at: file)
        var stopped = false
        let monitor = SentryMonitoring(device: device, start: { _ in true }, stop: { stopped = true })
        monitor.startAtLaunch(info: info, environment: [:])
        try files.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        monitor.disableOnDevice()
        XCTAssertTrue(stopped)
        XCTAssertEqual(monitor.status, .disableFailed)
        monitor.startForSession(input)
        XCTAssertFalse(monitor.isActive)
    }
}
