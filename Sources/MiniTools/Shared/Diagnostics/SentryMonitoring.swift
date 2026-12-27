import Combine
import Foundation
import SentrySwift

@MainActor
final class SentryMonitoring: ObservableObject {
    enum Status: Equatable {
        case off, disabled, invalid, unavailable
        case active(environment: String, release: String)
    }

    static let shared = SentryMonitoring()
    @Published private(set) var status: Status = .off
    private let start: (MiniToolsSentryConfiguration) -> Bool
    private let stop: () -> Void

    init(start: @escaping (MiniToolsSentryConfiguration) -> Bool = { configuration in
        guard let options = configuration.makeOptions() else { return false }
        SentrySDK.start(options: options)
        guard SentrySDK.isEnabled else { return false }
        SentrySDK.startSession()
        return true
    }, stop: @escaping () -> Void = {
        SentrySDK.endSession()
        SentrySDK.close()
    }) {
        self.start = start
        self.stop = stop
    }

    func startAtLaunch() {
        var environment = ProcessInfo.processInfo.environment
        environment["SENTRY_DSN"] = getenv("SENTRY_DSN").map { String(cString: $0) }
        // Do not forward the launch credential to child processes.
        unsetenv("SENTRY_DSN")
        enable(.from(environment: environment))
    }

    func startForSession(_ input: String) {
        guard status != .disabled, !isActive else { return }
        // Scope the explicit injection to this call, never to launchd or future child processes.
        var environment = ProcessInfo.processInfo.environment
        environment["SENTRY_DSN"] = input
        enable(.from(environment: environment))
    }

    func enable(_ configuration: MiniToolsSentryConfiguration) {
        guard !isActive, status != .disabled else { return }
        if configuration.disabled { status = .disabled }
        else if configuration.invalid { status = .invalid }
        else if configuration.dsn == nil { status = .off }
        else if start(configuration) {
            status = .active(environment: configuration.environment, release: configuration.release)
        } else {
            status = .unavailable
        }
    }

    var isActive: Bool {
        if case .active = status { return true }
        return false
    }

    func disable() {
        guard isActive else { return }
        status = .off
        stop()
    }
}
