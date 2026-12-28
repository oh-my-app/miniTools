import Foundation
import SentrySwift

struct MiniToolsSentryConfiguration: Sendable {
    let dsn: String?
    let disabled: Bool
    let invalid: Bool
    let environment: String
    let release: String
    let sampleRate = 1.0
    let tracesSampleRate = 0.05

    static let environments = ["production", "staging", "development", "test"]
    private static var dsnPattern: Regex<Substring> {
        /https:\/\/[a-zA-Z0-9]+@o[0-9]+\.ingest(?:\.[a-z0-9-]+)?\.sentry\.io\/[0-9]+/
    }

    static func containsDSN(_ value: String) -> Bool {
        value.contains(".sentry.io/") && value.contains(dsnPattern)
    }

    static func validDSN(_ value: String) -> Bool {
        value.wholeMatch(of: dsnPattern) != nil
    }

    static func validRelease(_ value: String) -> Bool {
        guard let match = value.wholeMatch(of: /com\.omzcj\.minitools@([0-9.]+)(?:-ci\.[0-9a-f]{12})?/) else {
            return false
        }
        return AppVersion.isCompact(String(match.1))
    }

    static func validCrashRelease(_ value: String) -> Bool {
        validRelease(value) || value.wholeMatch(of: /com\.omzcj\.minitools@20[0-9]{2}\.[0-9]{2}\.[0-9]{2}\.[1-9][0-9]{0,7}/) != nil
    }

    static func from(
        info: [String: Any] = Bundle.main.infoDictionary ?? [:],
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> Self {
        let supplied = firstNonEmpty(environment["SENTRY_DSN"])
        let validDSN = supplied.map(Self.validDSN) ?? false
        let name = firstNonEmpty(environment["SENTRY_ENVIRONMENT"]) ?? "production"
        let version = (info["CFBundleShortVersionString"] as? String).map(AppVersion.display) ?? "unknown"
        let release = firstNonEmpty(environment["SENTRY_RELEASE"]) ?? "com.omzcj.minitools@\(version)"
        let invalid = (supplied != nil && !validDSN) || !environments.contains(name)
            || !validRelease(release) || (name == "production" && release.contains("-ci."))
        let disabled = environment["SENTRY_DISABLED"] == "1"
        return Self(dsn: invalid || disabled ? nil : supplied, disabled: disabled, invalid: invalid,
                    environment: environments.contains(name) ? name : "unknown",
                    release: validRelease(release) ? release : "unknown")
    }

    func makeOptions() -> Options? {
        guard let dsn else { return nil }
        let options = Options()
        options.dsn = dsn
        options.environment = environment
        options.releaseName = release
        options.sampleRate = NSNumber(value: sampleRate)
        options.tracesSampleRate = NSNumber(value: tracesSampleRate)
        options.sendDefaultPii = false
        options.enableSwizzling = false
        options.enableAutoPerformanceTracing = false
        options.enableCaptureFailedRequests = false
        options.enableNetworkTracking = false
        options.enableNetworkBreadcrumbs = false
        options.enableAutoBreadcrumbTracking = false
        options.maxBreadcrumbs = 0
        options.enableFileIOTracing = false
        options.enableCoreDataTracing = false
        options.enableAppHangTracking = false
        options.enableScopePersistence = false
        options.enableMemoryIntrospection = false
        options.enableLogs = false
        options.beforeSendMetric = { _ in nil }
        options.beforeSendSpan = { _ in nil }
        options.tracePropagationTargets = []
        options.attachStacktrace = false
        // A menu bar agent can stay inactive for its entire lifetime.
        options.enableAutoSessionTracking = false
        options.shutdownTimeInterval = 0.5
        options.beforeSend = { [environment, release] event in
            MiniToolsTelemetry.scrub(event, environment: environment, release: release)
        }
        return options
    }

    private static func firstNonEmpty(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
