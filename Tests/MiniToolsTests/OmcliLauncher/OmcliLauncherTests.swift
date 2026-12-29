import Foundation
import XCTest
@testable import OmcliLauncher

final class OmcliLauncherTests: XCTestCase {
    private let version = "261229.3"
    private let manager = FileManager.default
    private var home: URL!
    private var root: URL { home.appendingPathComponent(".local/share/omcli") }
    private var cache: LauncherCache { LauncherCache(home: home.path) }

    override func setUpWithError() throws {
        home = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: home, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws { try manager.removeItem(at: home) }

    func testStableAndBetaIdentifiersAndProgress() {
        for id in ["261229.3", "261229.3-beta.123"] { XCTAssertEqual(Release(id)?.version, version) }
        for id in ["261229.0", "261229.03", "260229.1", "261229.3-beta.0", "../261229.3", "261229.3\n"] {
            XCTAssertNil(Release(id))
        }
        XCTAssertTrue(downloadProgress(50, total: 200).contains("25% (50/200 bytes)"))
        XCTAssertTrue(downloadProgress(50, total: -1).hasSuffix("50 bytes"))
        XCTAssertFalse(downloadProgress(50, total: 0).contains("%"))
    }

    func testOnlyStableOfficialAssetsWithMatchingChecksum() throws {
        let base = ReleaseDownload.base
        let asset = "https://release-assets.githubusercontent.com/github-production-release-asset/1362271028/ab-c?sig=ok"
        let name = "omcli-261229.3.tar.gz"
        let sha = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        var latest = base + "/tag/v261229.3"
        var redirect = asset
        var checksum = "\(sha)  \(name)\n"
        var calls = [String]()
        let client = ReleaseDownload { url, _, head in
            calls.append(url)
            switch url {
            case base + "/latest":
                XCTAssertTrue(head)
                return .init(status: 302, location: latest, body: Data())
            case base + "/download/v261229.3/" + name + ".sha256":
                return .init(status: 200, location: nil, body: Data(checksum.utf8))
            case base + "/download/v261229.3/" + name:
                return .init(status: 302, location: redirect, body: Data())
            case asset: return .init(status: 200, location: nil, body: Data("abc".utf8))
            default: XCTFail("Unexpected destination"); throw LauncherError.download
            }
        }
        XCTAssertEqual(try client.stable().1, Data("abc".utf8))
        for bad in ["https://example.invalid/a", asset.replacingOccurrences(of: "1362271028", with: "5"),
                    asset + "#fragment", asset.replacingOccurrences(of: "ab-c", with: "../ab-c")] {
            redirect = bad
            XCTAssertThrowsError(try client.stable())
            XCTAssertFalse(calls.contains(bad))
        }
        redirect = asset
        for invalid in ["\(sha)  other", "\(sha)  \(name) surprise", "\(String(repeating: "0", count: 64))  \(name)"] {
            checksum = invalid
            XCTAssertThrowsError(try client.stable())
        }
        latest += "-beta.5"
        calls = []
        XCTAssertThrowsError(try client.stable())
        XCTAssertEqual(calls, [base + "/latest"])
    }

    private func entry(_ path: String, _ contents: String, type: UInt8 = 48, executable: Bool = false) -> Data {
        var block = [UInt8](repeating: 0, count: 512)
        func set(_ index: Int, _ text: String) {
            block.replaceSubrange(index..<(index + text.utf8.count), with: text.utf8)
        }
        set(0, "omcli-\(version)/" + path)
        set(100, executable ? "0000755" : "0000644")
        set(124, String(format: "%011o", contents.utf8.count))
        set(148, "        ")
        block[156] = type
        set(257, "ustar")
        set(148, String(format: "%06o", block.map(Int.init).reduce(0, +)) + "\0 ")
        return Data(block) + Data(contents.utf8) + Data(count: (512 - contents.utf8.count % 512) % 512)
    }

    private func archive() throws -> Data {
        let probe = """
        #!/bin/sh
        test "$1" = --version && test "$OMCLI_SENTRY_DISABLED" = 1 && test "$OMCLI_USE_BUNDLED" = 1 || exit 7
        echo 'omcli 261229.3'
        """
        let tar = entry("VERSION", version + "\n") + entry("bin/", "", type: 53) +
            entry("bin/omcli", probe, executable: true) + Data(count: 1024)
        let file = home.appendingPathComponent("fixture.tar")
        try tar.write(to: file)
        let task = Process()
        let pipe = Pipe()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
        task.arguments = ["-nc", file.path]
        task.standardOutput = pipe
        try task.run()
        task.waitUntilExit()
        XCTAssertEqual(task.terminationStatus, 0)
        return pipe.fileHandleForReading.readDataToEndOfFile()
    }

    func testArchiveRejectsLinksDuplicatesWrongVersionTruncationAndTrailingData() throws {
        let valid = entry("VERSION", version) + entry("bin/omcli", "tool", executable: true)
        let zeroes = Data(count: 1024)
        for extra in [entry("bin/omcli", "again"), entry("README.md", "dest", type: 49),
                      entry("NOTICE", "target", type: 50), entry("../escape", "x"), entry("unknown", "y")] {
            XCTAssertThrowsError(try ReleaseArchive.contents(valid + extra + zeroes, version: version))
        }
        XCTAssertThrowsError(try ReleaseArchive.contents(valid, version: version))
        XCTAssertThrowsError(try ReleaseArchive.contents(valid + zeroes, version: "261229.4"))
        let gzip = try archive()
        XCTAssertThrowsError(try ReleaseArchive.inflateGzip(gzip + gzip))
        XCTAssertThrowsError(try ReleaseArchive.inflateGzip(gzip.dropLast()))
    }

    func testBootstrapVersionProbeOfflineHitResetAndCleanup() throws {
        let fixture = try archive()
        let release = try XCTUnwrap(Release(version))
        var requests = 0
        func download() -> (Release, Data) { requests += 1; return (release, fixture) }
        let path = try cache.resolve(download: download)
        XCTAssertEqual(path, root.appendingPathComponent("releases/\(version)/bin/omcli").path)
        XCTAssertEqual(try cache.resolve(download: download), path)
        XCTAssertEqual(requests, 1)
        try manager.removeItem(at: root.appendingPathComponent("current"))
        try manager.removeItem(at: root.appendingPathComponent("releases/\(version)"))
        XCTAssertThrowsError(try cache.resolve(download: download, verify: { _, _ in throw LauncherError.executable }))
        XCTAssertFalse(try manager.contentsOfDirectory(atPath: root.path).contains { $0.hasPrefix(".bootstrap-") })
        XCTAssertEqual(try cache.resolve(download: download), path)
        XCTAssertEqual(requests, 3)
    }

    func testBootstrapSerializesConcurrentCallers() throws {
        let fixture = try archive()
        let release = try XCTUnwrap(Release(version))
        let resolver = cache
        let once = home.appendingPathComponent("once")
        DispatchQueue.concurrentPerform(iterations: 4) { _ in
            do {
                _ = try resolver.resolve(download: {
                    try Data().write(to: once, options: .withoutOverwriting)
                    return (release, fixture)
                }, verify: { _, _ in })
            } catch { XCTFail("concurrent bootstrap failed: \(error)") }
        }
        XCTAssertTrue(manager.fileExists(atPath: once.path))
    }

    func testHostileNodesAndIncorrectMetadataNeverExecute() throws {
        let outside = home.appendingPathComponent("outside")
        try manager.createDirectory(at: outside, withIntermediateDirectories: false)
        let local = home.appendingPathComponent(".local")
        try manager.createSymbolicLink(at: local, withDestinationURL: outside)
        XCTAssertThrowsError(try cache.resolve(download: { XCTFail(); throw LauncherError.download }))
        XCTAssertEqual(try manager.contentsOfDirectory(atPath: outside.path), [])
        try manager.removeItem(at: local)
        let fixture = try archive()
        let release = try XCTUnwrap(Release(version))
        let binary = try cache.resolve(download: { (release, fixture) }, verify: { _, _ in })
        try Data("v261229.9".utf8).write(to: root.appendingPathComponent("releases/\(version)/.release-tag"))
        XCTAssertThrowsError(try cache.resolve(download: { throw LauncherError.download }))
        let userFile = root.appendingPathComponent("releases/\(version)/personal.txt")
        try Data("keep".utf8).write(to: userFile)
        XCTAssertThrowsError(try cache.resolve(download: { (release, fixture) }, verify: { _, _ in }))
        XCTAssertEqual(try Data(contentsOf: userFile), Data("keep".utf8))
        try manager.removeItem(at: userFile)
        XCTAssertEqual(try cache.resolve(download: { (release, fixture) }, verify: { _, _ in }), binary)
        try manager.setAttributes([.posixPermissions: 0o777], ofItemAtPath: binary)
        XCTAssertThrowsError(try cache.resolve(download: { throw LauncherError.download }))
        try manager.removeItem(atPath: binary)
        try manager.createSymbolicLink(atPath: binary, withDestinationPath: "/usr/bin/true")
        XCTAssertThrowsError(try cache.resolve(download: { throw LauncherError.download }))
        XCTAssertThrowsError(try cache.resolve(download: { (release, fixture) }, verify: { _, _ in }))
        XCTAssertEqual(try manager.destinationOfSymbolicLink(atPath: binary), "/usr/bin/true")
        let current = root.appendingPathComponent("current")
        try manager.removeItem(at: current)
        try manager.createSymbolicLink(at: current, withDestinationURL: outside)
        XCTAssertThrowsError(try cache.resolve(download: { XCTFail(); throw LauncherError.download }))
        XCTAssertEqual(try manager.destinationOfSymbolicLink(atPath: current.path), outside.path)
    }
}
