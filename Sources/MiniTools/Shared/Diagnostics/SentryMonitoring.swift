import Combine
import Foundation
import OSLog
import SentrySwift

@MainActor
final class SentryMonitoring: ObservableObject {
    enum Source: String {
        case device, process, session
    }

    enum Status: Equatable {
        case off, disabled, invalid, unavailable
        case deviceDisabled, unsafeFile, malformedFile, disableFailed
        case active(source: Source, environment: String, release: String)
    }

    static let shared = SentryMonitoring()
    @Published private(set) var status: Status = .off
    private let device: DeviceMonitoringFile
    private let start: (MiniToolsSentryConfiguration) -> Bool
    private let stop: () -> Void
    private let log: (String) -> Void

    init(device: DeviceMonitoringFile = DeviceMonitoringFile(),
         log: @escaping (String) -> Void = { line in
             Logger(subsystem: "com.omzcj.minitools", category: "SentryMonitoring")
                 .notice("\(line, privacy: .public)")
         },
         start: @escaping (MiniToolsSentryConfiguration) -> Bool = { configuration in
        guard let options = configuration.makeOptions() else { return false }
        SentrySDK.start(options: options)
        guard SentrySDK.isEnabled else { return false }
        SentrySDK.startSession()
        return true
    }, stop: @escaping () -> Void = {
        SentrySDK.endSession()
        SentrySDK.close()
    }) {
        self.device = device
        self.log = log
        self.start = start
        self.stop = stop
    }

    func startAtLaunch() {
        var environment = ProcessInfo.processInfo.environment
        environment["SENTRY_DSN"] = getenv("SENTRY_DSN").map { String(cString: $0) }
        // Do not forward the launch credential to child processes.
        unsetenv("SENTRY_DSN")
        startAtLaunch(info: Bundle.main.infoDictionary ?? [:], environment: environment)
    }

    func startAtLaunch(info: [String: Any], environment: [String: String]) {
        guard status == .off else { return }
        guard info["CFBundleIdentifier"] as? String == "com.omzcj.minitools" else { return }
        defer { log("event=launch \(diagnostic)") }
        guard environment["SENTRY_DISABLED"] != "1" else { status = .disabled; return }
        switch device.load() {
        case .missing:
            enable(.from(info: info, environment: environment), source: .process)
        case .unsafe:
            status = .unsafeFile
        case .malformed:
            status = .malformedFile
        case .disabled:
            status = .deviceDisabled
        case .configured(let dsn):
            var injection = environment
            injection["SENTRY_DSN"] = dsn
            enable(.from(info: info, environment: injection), source: .device)
        }
    }

    func startForSession(_ input: String) {
        guard canStart else { return }
        // Scope the explicit injection to this call, never to launchd or future child processes.
        var environment = ProcessInfo.processInfo.environment
        environment["SENTRY_DSN"] = input
        enable(.from(environment: environment), source: .session)
        log("event=session \(diagnostic)")
    }

    private var canStart: Bool {
        status == .off || status == .invalid || status == .unavailable
    }

    func enable(_ configuration: MiniToolsSentryConfiguration, source: Source = .process) {
        guard canStart else { return }
        if configuration.disabled { status = .disabled }
        else if configuration.invalid { status = .invalid }
        else if configuration.dsn == nil { status = .off }
        else if start(configuration) {
            status = .active(source: source, environment: configuration.environment, release: configuration.release)
        } else {
            status = .unavailable
        }
    }

    var isActive: Bool {
        if case .active = status { return true }
        return false
    }

    func endSession() {
        guard isActive else { return }
        status = .off
        stop()
    }

    func stopAtTermination() {
        endSession()
        log("event=exit \(diagnostic)")
    }

    func disableOnDevice() {
        guard status != .disabled, status != .deviceDisabled else { return }
        endSession()
        status = device.disable() ? .deviceDisabled : .disableFailed
        log("event=disable \(diagnostic)")
    }

    private var diagnostic: String {
        switch status {
        case .active(let source, let environment, let release):
            guard MiniToolsSentryConfiguration.environments.contains(environment),
                  MiniToolsSentryConfiguration.validRelease(release) else { return "status=invalid" }
            return "status=active source=\(source.rawValue) environment=\(environment) release=\(release)"
        case .off: return "status=off"
        case .disabled: return "status=process_disabled"
        case .deviceDisabled: return "status=device_disabled"
        case .unsafeFile: return "status=unsafe_file"
        case .malformedFile: return "status=malformed_file"
        case .disableFailed: return "status=disable_failed"
        case .invalid: return "status=invalid"
        case .unavailable: return "status=unavailable"
        }
    }
}
