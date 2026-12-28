import Foundation
import SentrySwift

enum MiniToolsTelemetry {
    enum Failure: String {
        case historyRead = "ClipboardHistoryRead"
        case historySave = "ClipboardHistorySave"
        case smoke = "MiniToolsSDKSmoke"

        func event() -> Event {
            let event = Event(level: .error)
            event.exceptions = [Exception(value: rawValue, type: rawValue)]
            if self == .smoke { event.tags = ["sentry_test": "true"] }
            return event
        }
    }

    enum Operation: String {
        case historyIndex = "ClipboardHistoryIndex"
        case processing = "ClipboardProcessing"
        case recognition = "ClipboardOCR"
        case safariScan = "SafariWindowScan"
    }

    static func report(_ failure: Failure, unlessCancelled error: Error) {
        guard SentrySDK.isEnabled, !(error is CancellationError),
              (error as? CocoaError)?.code != .userCancelled else { return }
        SentrySDK.capture(event: failure.event())
    }

    static func begin(_ stage: StaticString, test: Bool = false) -> (() -> Void)? {
        guard SentrySDK.isEnabled, let operation = Operation(rawValue: stage.description) else { return nil }
        let trace = SentrySDK.startTransaction(name: operation.rawValue, operation: "minitools.task",
                                               bindToScope: false)
        if test { trace.setTag(value: "true", key: "sentry_test") }
        return {
            // Cocoa merges root span data (including the thread name) after beforeSend.
            for key in trace.data.keys { trace.removeData(key: key) }
            trace.finish()
        }
    }

    static func scrub(_ event: Event, environment: String, release: String) -> Event? {
        let test = event.tags?["sentry_test"] == "true"
        guard !test || environment == "staging" else { return nil }
        var tags = test ? ["sentry_test": "true"] : [:]
        if event.type == "transaction" {
            guard let name = event.transaction, Operation(rawValue: name) != nil else { return nil }
            event.exceptions = nil
        } else if event.level == .fatal {
            guard !test else { return nil }
            event.transaction = nil
            for exception in event.exceptions ?? [] {
                let types = ["EXC_BAD_ACCESS", "EXC_BREAKPOINT", "EXC_CRASH", "SIGABRT", "SIGTRAP", "SIGSEGV"]
                if !types.contains(exception.type ?? "") { exception.type = "NativeCrash" }
                exception.value = "Native crash"
                exception.module = nil
                let mechanism = Mechanism(type: "generic")
                mechanism.handled = false
                exception.mechanism = mechanism
            }
        } else {
            guard event.level == .error, let type = event.exceptions?.first?.type,
                  let failure = Failure(rawValue: type), (failure == .smoke) == test else { return nil }
            event.transaction = nil
            event.exceptions = failure.event().exceptions
            tags["feature"] = test ? "diagnostics" : "clipboard"
            tags["source"] = test ? "sdk" : "store"
        }

        event.message = nil
        event.error = nil
        event.logger = nil
        event.user = nil
        event.request = nil
        event.serverName = nil
        event.modules = nil
        event.extra = nil
        event.context = nil
        event.breadcrumbs = nil
        event.fingerprint = test ? ["minitools-sdk-smoke"] : nil
        event.tags = tags
        event.dist = nil
        if event.level != .fatal {
            event.threads = nil
            event.debugMeta = nil
            event.stacktrace = nil
        }
        // A crash can be sent on the first launch after an update.
        if event.level != .fatal || !MiniToolsSentryConfiguration.validCrashRelease(event.releaseName ?? "") {
            event.releaseName = release
        }
        if event.level != .fatal || !MiniToolsSentryConfiguration.environments.contains(event.environment ?? "") {
            event.environment = environment
        }

        // Keep native image UUIDs and instruction addresses for server-side symbolication.
        for image in event.debugMeta ?? [] {
            let name = (image.codeFile as NSString?)?.lastPathComponent
            image.codeFile = name == "MiniTools" || name == "MiniToolsPowerHelper" ? name : nil
        }
        for thread in event.threads ?? [] {
            thread.name = nil
            scrub(thread.stacktrace)
        }
        for exception in event.exceptions ?? [] { scrub(exception.stacktrace) }
        scrub(event.stacktrace)
        return event
    }

    private static func scrub(_ stack: SentryStacktrace?) {
        guard let stack else { return }
        stack.registers = [:]
        for frame in stack.frames {
            frame.fileName = nil
            frame.function = nil
            frame.module = nil
            frame.package = nil
            frame.contextLine = nil
            frame.preContext = nil
            frame.postContext = nil
            frame.vars = nil
        }
    }
}
