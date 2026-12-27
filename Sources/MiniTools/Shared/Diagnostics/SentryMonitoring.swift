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
        let configuration = MiniToolsSentryConfiguration.from()
        // Do not forward the launch credential to child processes.
        unsetenv("SENTRY_DSN")
        enable(configuration)
    }

    func startForSession(_ input: String) {
        guard status != .disabled, !isActive, !input.contains("\0") else { return }
        // Consume the explicit injection immediately, before starting any SDK work.
        guard setenv("SENTRY_DSN", input, 1) == 0 else {
            status = .unavailable
            return
        }
        startAtLaunch()
    }

    func enable(_ configuration: MiniToolsSentryConfiguration) {
        guard !isActive else { return }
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
