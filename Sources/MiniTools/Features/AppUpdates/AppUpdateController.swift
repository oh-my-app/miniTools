import Foundation
import Sparkle

enum AppUpdateChannel: String, CaseIterable {
    case stable
    case beta

    var feedURL: URL {
        switch self {
        case .stable:
            URL(string: "https://github.com/oh-my-brew/miniTools/releases/latest/download/appcast.xml")!
        case .beta:
            URL(string: "https://github.com/oh-my-brew/miniTools/releases/download/beta/appcast-beta.xml")!
        }
    }
}

@MainActor
final class AppUpdateController: NSObject, SPUUpdaterDelegate, SPUStandardUserDriverDelegate {
    private var selectedChannel = AppUpdateChannel.stable
    private lazy var updaterController = SPUStandardUpdaterController(
        startingUpdater: true,
        updaterDelegate: self,
        userDriverDelegate: self
    )

    override init() {
        super.init()
        _ = updaterController
    }

    func checkForUpdates(channel: AppUpdateChannel = .stable) {
        selectedChannel = channel
        updaterController.checkForUpdates(nil)
    }

    nonisolated func standardUserDriverRequestsVersionDisplayer() -> (any SUVersionDisplay)? {
        UpdateVersionDisplay()
    }

    func feedURLString(for updater: SPUUpdater) -> String? {
        selectedChannel.feedURL.absoluteString
    }
}

final class UpdateVersionDisplay: NSObject, SUVersionDisplay {
    func formatUpdateVersion(
        fromUpdate update: SUAppcastItem,
        andBundleDisplayVersion current: AutoreleasingUnsafeMutablePointer<NSString>,
        withBundleVersion bundleVersion: String
    ) -> String {
        current.pointee = AppVersion.display(current.pointee as String) as NSString
        return AppVersion.display(update.displayVersionString)
    }

    func formatBundleDisplayVersion(
        _ version: String, withBundleVersion bundleVersion: String, matchingUpdate: SUAppcastItem?
    ) -> String {
        AppVersion.display(version)
    }
}
