import Darwin
import Foundation

struct LauncherCache {
    let home: String
    private var root: String { home + "/.local/share/omcli" }
    private var current: String { root + "/current" }

    private func safe(_ info: stat, directory: Bool) -> Bool {
        let kind = info.st_mode & mode_t(S_IFMT)
        return info.st_uid == getuid() && info.st_mode & 0o022 == 0 &&
            (directory ? kind == mode_t(S_IFDIR) : kind == mode_t(S_IFREG) && info.st_nlink == 1)
    }

    private func node(_ path: String, directory: Bool = false) -> stat? {
        var info = stat()
        guard lstat(path, &info) == 0, safe(info, directory: directory) else { return nil }
        return info
    }

    private func matches(_ path: String, _ expected: String) -> Bool {
        guard let file = node(path), file.st_size <= expected.utf8.count + 1,
              let bytes = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return false }
        return bytes == Data(expected.utf8) || bytes == Data((expected + "\n").utf8)
    }

    private func cached() -> String? {
        let manager = FileManager.default
        guard let link = try? manager.destinationOfSymbolicLink(atPath: current),
              let release = Release(String(link.dropFirst("releases/".count))),
              link == "releases/" + release.id else { return nil }
        let directory = root + "/" + link
        let executable = directory + "/bin/omcli"
        guard node(directory, directory: true) != nil, node(directory + "/bin", directory: true) != nil,
              (try? manager.contentsOfDirectory(atPath: directory + "/bin")) == ["omcli"],
              let file = node(executable), file.st_size > 0, file.st_mode & 0o100 != 0,
              matches(directory + "/VERSION", release.version), matches(directory + "/.release-tag", "v" + release.id)
        else { return nil }
        return executable
    }

    // Only replace a damaged release we recognize. Never discard a directory
    // containing unrelated files, extra executables, hard links or symlinks.
    private func replaceable(_ path: String, version: String) -> Bool {
        let manager = FileManager.default
        guard node(path, directory: true) != nil, node(path + "/bin", directory: true) != nil,
              matches(path + "/VERSION", version),
              let entries = try? manager.contentsOfDirectory(atPath: path),
              let binaries = try? manager.contentsOfDirectory(atPath: path + "/bin"),
              binaries.allSatisfy({ $0 == "omcli" && node(path + "/bin/omcli") != nil })
        else { return false }
        let allowed = ReleaseArchive.documents + ["VERSION", ".release-tag"]
        return entries.allSatisfy { $0 == "bin" || (allowed.contains($0) && node(path + "/" + $0) != nil) }
    }

    private func currentLink() throws -> String? {
        var info = stat()
        if lstat(current, &info) != 0, errno == ENOENT { return nil }
        guard info.st_mode & mode_t(S_IFMT) == mode_t(S_IFLNK), info.st_uid == getuid(),
              let link = try? FileManager.default.destinationOfSymbolicLink(atPath: current),
              link.hasPrefix("releases/"), Release(String(link.dropFirst("releases/".count))) != nil
        else { throw LauncherError.cache }
        return link
    }

    func resolve(download: () throws -> (Release, Data) = ReleaseDownload().stable,
                 verify: (String, String) throws -> Void = verifyExecutable) throws -> String {
        guard home.hasPrefix("/"), home != "/" else { throw LauncherError.cache }
        for path in [home + "/.local", home + "/.local/share", root, root + "/releases"] {
            if node(path, directory: true) != nil { continue }
            guard mkdir(path, 0o700) == 0 || errno == EEXIST, node(path, directory: true) != nil
            else { throw LauncherError.cache }
        }
        if let hit = cached() { return hit }

        let lock = open(root + "/.bootstrap.lock", O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0o600)
        guard lock >= 0 else { throw LauncherError.cache }
        defer { close(lock) }
        var info = stat()
        guard fstat(lock, &info) == 0, safe(info, directory: false), flock(lock, LOCK_EX) == 0
        else { throw LauncherError.cache }
        if let hit = cached() { return hit }
        let original = try currentLink()

        diagnostic("Preparing omcli from the latest stable release...")
        let (release, archive) = try download()
        guard release.id == release.version else { throw LauncherError.archive }
        let files = try ReleaseArchive.contents(ReleaseArchive.inflateGzip(archive), version: release.version)
        let temp = root + "/.bootstrap-" + UUID().uuidString
        let stage = temp + "/payload"
        guard mkdir(temp, 0o700) == 0 else { throw LauncherError.cache }
        var keepRecovery = false
        defer { if !keepRecovery { try? FileManager.default.removeItem(atPath: temp) } }
        guard mkdir(stage, 0o700) == 0, mkdir(stage + "/bin", 0o700) == 0 else { throw LauncherError.cache }
        for (name, data) in files {
            try data.write(to: URL(fileURLWithPath: stage + "/" + name), options: .withoutOverwriting)
            guard chmod(stage + "/" + name, 0o600) == 0 else { throw LauncherError.cache }
        }
        let binary = stage + "/bin/omcli"
        guard chmod(binary, 0o700) == 0 else { throw LauncherError.cache }
        try verify(binary, release.version)
        try Data("v\(release.id)\n".utf8).write(to: URL(fileURLWithPath: stage + "/.release-tag"))
        guard chmod(stage + "/.release-tag", 0o600) == 0 else { throw LauncherError.cache }

        // An explicit Go update can finish while the bootstrap lock is held.
        if let hit = cached() { return hit }
        let relative = "releases/" + release.id
        let target = root + "/" + relative
        let next = temp + "/current"
        guard try currentLink() == original, symlink(relative, next) == 0 else { throw LauncherError.cache }
        let replacing = lstat(target, &info) == 0
        guard replacing ? replaceable(target, version: release.version) : errno == ENOENT else { throw LauncherError.cache }
        // An incomplete same-version install stays in stage until activation succeeds.
        let flags = UInt32(replacing ? RENAME_SWAP : RENAME_EXCL)
        guard renamex_np(stage, target, flags) == 0 else { throw LauncherError.cache }
        do {
            guard !replacing || replaceable(stage, version: release.version),
                  try currentLink() == original else { throw LauncherError.cache }
            if original != relative {
                let action = UInt32(original == nil ? RENAME_EXCL : RENAME_SWAP)
                guard renamex_np(next, current, action) == 0 else { throw LauncherError.cache }
                if let original, (try? FileManager.default.destinationOfSymbolicLink(atPath: next)) != original {
                    keepRecovery = renamex_np(next, current, action) != 0
                    throw LauncherError.cache
                }
            }
        } catch {
            // If a concurrent reset prevents rollback, retain any displaced data.
            if renamex_np(target, stage, flags) != 0 { keepRecovery = true }
            throw error
        }
        return target + "/bin/omcli"
    }
}

private func verifyExecutable(_ path: String, version: String) throws {
    let process = Process()
    let output = Pipe()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = ["--version"]
    process.environment = ["OMCLI_USE_BUNDLED": "1", "OMCLI_SENTRY_DISABLED": "1"]
    process.standardInput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    process.standardOutput = output
    try process.run()
    let deadline = Date().addingTimeInterval(5)
    while process.isRunning, Date() < deadline { usleep(10_000) }
    if process.isRunning {
        kill(process.processIdentifier, SIGKILL)
        throw LauncherError.executable
    }
    let bytes = output.fileHandleForReading.readDataToEndOfFile()
    guard process.terminationStatus == 0,
          [Data("omcli \(version)".utf8), Data("omcli \(version)\n".utf8)].contains(bytes)
    else { throw LauncherError.executable }
}
