import Foundation
import Sparkle
import XCTest
@testable import MiniTools

final class AppUpdateTests: XCTestCase {
    func testCompactVersionHidesOnlyTheApplePadding() {
        XCTAssertEqual(AppVersion.display("261229.1.0"), "261229.1")
        XCTAssertEqual(AppVersion.display("280229.101.0"), "280229.101")
        for unchanged in ["261229.1", "261229.01.0", "260229.1.0", "261229.1.4", "2026.12.28.2"] {
            XCTAssertEqual(AppVersion.display(unchanged), unchanged)
        }
        XCTAssertEqual(UpdateVersionDisplay().formatBundleDisplayVersion(
            "261229.1.0", withBundleVersion: "20261229.1.93", matchingUpdate: nil
        ), "261229.1")
    }

    func testCompactBuildsSortAfterInstalledReleaseAndAcrossDays() {
        let builds = ["20261228.2.92", "20261229.1.93", "20261229.9.101", "20261229.10.102", "20261230.11.103"]
        for (old, new) in zip(builds, builds.dropFirst()) {
            XCTAssertEqual(SUStandardVersionComparator.default.compareVersion(old, toVersion: new), .orderedAscending)
        }
    }

    func testCalendarBuildVersionSortsAfterLegacyWorkflowRunNumber() {
        let comparator = SUStandardVersionComparator.default

        XCTAssertEqual(
            comparator.compareVersion("41", toVersion: "20261019.4.1"),
            .orderedAscending
        )
        XCTAssertEqual(
            comparator.compareVersion("20261019.4.1", toVersion: "20261019.4.2"),
            .orderedAscending
        )
        XCTAssertEqual(
            comparator.compareVersion("20261019.4.2", toVersion: "20261020.1.1"),
            .orderedAscending
        )
    }

    @MainActor
    func testUpdateChannelsUseSeparateSignedFeedLocations() {
        XCTAssertEqual(
            AppUpdateChannel.stable.feedURL.absoluteString,
            "https://github.com/oh-my-brew/miniTools/releases/latest/download/appcast.xml"
        )
        XCTAssertEqual(
            AppUpdateChannel.beta.feedURL.absoluteString,
            "https://github.com/oh-my-brew/miniTools/releases/download/beta/appcast-beta.xml"
        )
    }
}
