import AppKit
import XCTest
import SentrySwift
@testable import MiniTools

final class SentryConfigurationTests: XCTestCase {
    private var fakeInput: String {
        let key = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        return "https://\(key)@o0.ingest.sentry.io/0"
    }

    private func configuration(_ injection: [String: String]) -> MiniToolsSentryConfiguration {
        MiniToolsSentryConfiguration.from(info: ["CFBundleShortVersionString": "261229.1.0"],
                                         environment: injection)
    }

    func testConfigurationUsesSafeDefaultsWithoutInjectedDSN() {
        let configuration = MiniToolsSentryConfiguration.from(
            info: [
                "CFBundleIdentifier": "com.omzcj.minitools",
                "CFBundleShortVersionString": "261229.1.0",
                "SentryDSN": "ignored-plist-value",
                "SentryEnvironment": "ignored-plist-environment"
            ],
            environment: [:]
        )

        XCTAssertNil(configuration.dsn)
        XCTAssertEqual(configuration.environment, "production")
        XCTAssertEqual(configuration.release, "com.omzcj.minitools@261229.1")
        XCTAssertEqual(configuration.sampleRate, 1.0)
        XCTAssertEqual(configuration.tracesSampleRate, 0.05)
    }

    func testProcessOverridesIgnorePlistMonitoringKeys() {
        let input = fakeInput
        let configuration = MiniToolsSentryConfiguration.from(
            info: [
                "CFBundleIdentifier": "com.omzcj.minitools",
                "CFBundleShortVersionString": "261229.1.0",
                "SentryDSN": "ignored-plist-value",
                "SentryEnvironment": "ignored-plist-environment"
            ],
            environment: [
                "SENTRY_DSN": input,
                "SENTRY_ENVIRONMENT": "staging",
                "SENTRY_RELEASE": "com.omzcj.minitools@261229.1-ci.abcdef012345"
            ]
        )

        XCTAssertTrue(configuration.dsn == input)
        XCTAssertEqual(configuration.environment, "staging")
        XCTAssertEqual(configuration.release, "com.omzcj.minitools@261229.1-ci.abcdef012345")
    }

    func testWhitespaceOnlyInjectionIsDisabled() {
        let configuration = MiniToolsSentryConfiguration.from(
            info: [
                "CFBundleIdentifier": "com.omzcj.minitools",
                "CFBundleShortVersionString": "261229.1.0"
            ],
            environment: [
                "SENTRY_DSN": " \n\t ",
                "SENTRY_ENVIRONMENT": " \n\t "
            ]
        )

        XCTAssertNil(configuration.dsn)
        XCTAssertEqual(configuration.environment, "production")
    }

    func testInvalidOverridesCannotReachSDK() {
        for injection in [
            ["SENTRY_DSN": "invalid"],
            ["SENTRY_DSN": fakeInput + "?data=private"],
            ["SENTRY_DSN": fakeInput, "SENTRY_ENVIRONMENT": "/Users/example"],
            ["SENTRY_DSN": fakeInput, "SENTRY_RELEASE": "private input"],
            ["SENTRY_DSN": fakeInput, "SENTRY_RELEASE": "com.omzcj.minitools@261229.1-ci.abcdef012345"]
        ] {
            XCTAssertNil(configuration(injection).makeOptions())
        }
    }

    func testCompactReleaseRejectsAppleSuffixInvalidDatesAndLegacyOverrides() {
        let config = configuration(["SENTRY_DSN": fakeInput])
        XCTAssertEqual(config.makeOptions()?.releaseName, "com.omzcj.minitools@261229.1")
        for invalid in ["261229.1.0", "260229.1", "261229.0", "261229.01", "2026.12.28.2"] {
            let result = configuration(["SENTRY_DSN": fakeInput, "SENTRY_RELEASE": "com.omzcj.minitools@\(invalid)"])
            XCTAssertNil(result.makeOptions())
        }
    }

    func testPastedConfigurationIsExcludedFromClipboardHistory() {
        let text = "SENTRY_DSN=" + fakeInput
        let result = ClipboardHistoryCaptureService.read(
            items: [0], types: { _ in [.string] },
            string: { _, _ in text }, data: { _, _ in Data(text.utf8) }
        )
        guard case .ignored = result else { return XCTFail("Monitoring credentials must not enter history") }
    }

    @MainActor
    func testOptInStopAndKillSwitchAreIdempotent() {
        var calls: [String] = []
        let monitor = SentryMonitoring(start: { _ in calls.append("start"); return true },
                                       stop: { calls.append("stop") })
        monitor.enable(configuration([:]))
        XCTAssertEqual(monitor.status, .off)
        let blocked = SentryMonitoring(start: { _ in calls.append("blocked"); return true })
        blocked.enable(configuration(["SENTRY_DSN": fakeInput, "SENTRY_DISABLED": "1"]))
        XCTAssertEqual(blocked.status, .disabled)
        blocked.startForSession(fakeInput)
        blocked.enable(configuration(["SENTRY_DSN": fakeInput]))
        XCTAssertTrue(calls.isEmpty)
        let valid = configuration(["SENTRY_DSN": fakeInput])
        monitor.enable(valid)
        monitor.enable(valid)
        XCTAssertEqual(monitor.status, .active(source: .process, environment: "production", release: valid.release))
        monitor.endSession()
        monitor.endSession()
        XCTAssertEqual(monitor.status, .off)
        XCTAssertEqual(calls, ["start", "stop"])
    }

    func testPrivacyOptionsAndProductionSmokeRejection() throws {
        let options = try XCTUnwrap(configuration(["SENTRY_DSN": fakeInput]).makeOptions())
        XCTAssertFalse(options.sendDefaultPii)
        XCTAssertFalse(options.enableAutoSessionTracking)
        XCTAssertFalse(options.enableAutoPerformanceTracing)
        XCTAssertFalse(options.enableNetworkTracking)
        XCTAssertFalse(options.enableCaptureFailedRequests)
        XCTAssertFalse(options.enableAutoBreadcrumbTracking)
        XCTAssertFalse(options.enableSwizzling)
        XCTAssertEqual(options.tracesSampleRate?.doubleValue, 0.05)
        XCTAssertEqual(options.sampleRate?.doubleValue, 1)
        let filter = try XCTUnwrap(options.beforeSend)
        XCTAssertNil(filter(MiniToolsTelemetry.Failure.smoke.event()))
        XCTAssertNil(filter(Event(level: .info)))
        XCTAssertNil(filter(Event(level: .error)))
        let arbitrary = Event(level: .info)
        arbitrary.type = "transaction"
        arbitrary.transaction = "/private/clipboard"
        XCTAssertNil(filter(arbitrary))
    }

    func testScrubbingPreservesCrashAddressesAndOriginalReleaseOnly() throws {
        let event = Event(level: .fatal)
        let sentinel = "PRIVATE_CANARY"
        event.releaseName = "com.omzcj.minitools@2026.11.24.3"
        event.user = User(userId: sentinel)
        event.serverName = sentinel
        event.message = SentryMessage(formatted: sentinel)
        event.request = SentryRequest()
        event.request?.cookies = sentinel
        event.context = ["clipboard": ["text": sentinel]]
        event.extra = ["environment": sentinel, "args": [sentinel]]
        event.tags = ["feature": sentinel, "source": sentinel, "url": sentinel]
        event.fingerprint = [sentinel]
        event.transaction = sentinel
        event.modules = [sentinel: sentinel]
        let frame = Frame()
        frame.instructionAddress = "0x1234"
        frame.vars = ["path": sentinel]
        frame.fileName = sentinel
        frame.contextLine = sentinel
        frame.function = sentinel
        frame.package = sentinel
        let exception = Exception(value: sentinel, type: sentinel)
        exception.stacktrace = SentryStacktrace(frames: [frame], registers: ["memory": sentinel])
        exception.mechanism = Mechanism(type: sentinel)
        exception.mechanism?.data = ["request": sentinel]
        event.exceptions = [exception]
        let image = DebugMeta()
        image.codeFile = "/Users/\(sentinel)/MiniTools"
        image.debugID = UUID().uuidString
        event.debugMeta = [image]
        let options = try XCTUnwrap(configuration(["SENTRY_DSN": fakeInput]).makeOptions())
        let filtered = try XCTUnwrap(options.beforeSend?(event))
        let data = try JSONSerialization.data(withJSONObject: filtered.serialize())
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains(sentinel))
        XCTAssertEqual(filtered.releaseName, "com.omzcj.minitools@2026.11.24.3")
        XCTAssertEqual(filtered.debugMeta?.first?.codeFile, "MiniTools")
        XCTAssertEqual(filtered.debugMeta?.first?.debugID, image.debugID)
        XCTAssertEqual(filtered.exceptions?.first?.stacktrace?.frames.first?.instructionAddress, "0x1234")
    }

    func testHandledFailuresUseOnlyFixedCodes() throws {
        let options = try XCTUnwrap(configuration(["SENTRY_DSN": fakeInput]).makeOptions())
        let event = MiniToolsTelemetry.Failure.historySave.event()
        event.exceptions?.first?.value = "/private/file"
        event.tags = ["feature": "clipboard text", "source": "window title"]
        let filtered = try XCTUnwrap(options.beforeSend?(event))
        XCTAssertEqual(filtered.tags, ["feature": "clipboard", "source": "store"])
        XCTAssertEqual(filtered.exceptions?.first?.value, "ClipboardHistorySave")
    }

    // Only the separate CI probe supplies a loopback receiver.
    @MainActor
    func testSDKProbe() throws {
        let env = ProcessInfo.processInfo.environment
        guard let port = env["MINITOOLS_PROBE_PORT"].flatMap(UInt16.init) else { return }
        let release = try XCTUnwrap(env["MINITOOLS_PROBE_RELEASE"])
        let config = configuration(["SENTRY_DSN": fakeInput, "SENTRY_ENVIRONMENT": "staging",
                                    "SENTRY_RELEASE": release])
        let options = try XCTUnwrap(config.makeOptions())
        options.dsn = "http://\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))@127.0.0.1:\(port)/1"
        options.cacheDirectoryPath = try XCTUnwrap(env["MINITOOLS_PROBE_CACHE"])
        options.enableCrashHandler = false
        options.tracesSampleRate = 1
        SentrySDK.start(options: options)
        defer { SentrySDK.close() }
        SentrySDK.startSession()
        let event = MiniToolsTelemetry.Failure.smoke.event()
        event.extra = ["clipboard": "PRIVATE_CANARY"]
        event.message = SentryMessage(formatted: "PRIVATE_CANARY")
        event.user = User(userId: "PRIVATE_CANARY")
        event.tags?["source"] = "PRIVATE_CANARY"
        let finishTrace = try XCTUnwrap(MiniToolsTelemetry.begin("ClipboardProcessing", test: true))
        SentrySDK.capture(event: event)
        finishTrace()
        SentrySDK.endSession()
        SentrySDK.flush(timeout: 10)
    }
}
