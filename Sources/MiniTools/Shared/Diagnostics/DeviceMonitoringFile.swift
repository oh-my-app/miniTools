import Darwin
import Foundation

/// Only the main app reads this file. Provisioning is external; the app can only write an opt-out.
struct DeviceMonitoringFile {
    enum State {
        case missing, unsafe, malformed, disabled
        case configured(String)
    }

    private enum FileError: Error { case missing, unsafe }
    private let support: URL?
    private let owner: uid_t
    private let name = "sentry.conf"
    private let limit = 1024
    private let readFlags = O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW_ANY

    init(support: URL? = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
         owner: uid_t = geteuid()) {
        self.support = support
        self.owner = owner
    }

    func load() -> State {
        do {
            return try withDirectory(create: false) { directory in
                guard let file = try openFile(in: directory) else { return .missing }
                defer { close(file) }
                var info = stat()
                guard fstat(file, &info) == 0 else { return .unsafe }
                guard (1...limit).contains(Int(info.st_size)) else { return .malformed }
                var bytes = [UInt8](repeating: 0, count: limit + 1)
                let count = bytes.withUnsafeMutableBytes { read(file, $0.baseAddress, $0.count) }
                guard count == info.st_size, count <= limit else { return .unsafe }
                var line = bytes.prefix(count)
                if line.last == 10 { line = line.dropLast() }
                if line.elementsEqual("disabled".utf8) { return .disabled }
                let prefix = "SENTRY_DSN=".utf8
                guard line.starts(with: prefix),
                      let dsn = String(bytes: line.dropFirst(prefix.count), encoding: .utf8),
                      MiniToolsSentryConfiguration.validDSN(dsn) else { return .malformed }
                return .configured(dsn)
            }
        } catch FileError.missing {
            return .missing
        } catch {
            return .unsafe
        }
    }

    func disable() -> Bool {
        do {
            try withDirectory(create: true) { directory in
                if let existing = try openFile(in: directory) { close(existing) }
                let temporary = ".disabled-\(UUID().uuidString)"
                let file = openat(directory, temporary, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW,
                                  mode_t(0o600))
                guard file >= 0 else { throw FileError.unsafe }
                defer {
                    close(file)
                    unlinkat(directory, temporary, 0)
                }
                let bytes = Array("disabled\n".utf8)
                guard isPrivate(file, directory: false),
                      bytes.withUnsafeBytes({ write(file, $0.baseAddress, $0.count) }) == bytes.count,
                      fsync(file) == 0,
                      renameat(directory, temporary, directory, name) == 0 else { throw FileError.unsafe }
            }
            if case .disabled = load() { return true }
            return false
        } catch {
            return false
        }
    }

    private func withDirectory<T>(create: Bool, _ body: (Int32) throws -> T) throws -> T {
        guard let support else { throw FileError.unsafe }
        let root = open(support.path, readFlags | O_DIRECTORY)
        guard root >= 0 else { throw errno == ENOENT ? FileError.missing : FileError.unsafe }
        defer { close(root) }
        let app = try directory("com.omzcj.minitools", in: root, create: create)
        defer { close(app) }
        var info = stat()
        guard fstat(app, &info) == 0, info.st_uid == owner, info.st_mode & 0o022 == 0 else {
            throw FileError.unsafe
        }
        let folder = try directory("Monitoring", in: app, create: create)
        defer { close(folder) }
        guard isPrivate(folder, directory: true) else { throw FileError.unsafe }
        return try body(folder)
    }

    private func directory(_ component: String, in parent: Int32, create: Bool) throws -> Int32 {
        if create, mkdirat(parent, component, 0o700) != 0, errno != EEXIST { throw FileError.unsafe }
        let fd = openat(parent, component, readFlags | O_DIRECTORY)
        guard fd >= 0 else { throw errno == ENOENT ? FileError.missing : FileError.unsafe }
        return fd
    }

    private func openFile(in directory: Int32) throws -> Int32? {
        var info = stat()
        guard fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
            if errno == ENOENT { return nil }
            throw FileError.unsafe
        }
        guard info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else { throw FileError.unsafe }
        let fd = openat(directory, name, readFlags)
        guard fd >= 0 else { throw FileError.unsafe }
        guard isPrivate(fd, directory: false) else {
            close(fd)
            throw FileError.unsafe
        }
        return fd
    }

    private func isPrivate(_ fd: Int32, directory: Bool) -> Bool {
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == owner,
              info.st_mode & mode_t(S_IFMT) == (directory ? mode_t(S_IFDIR) : mode_t(S_IFREG)),
              info.st_mode & 0o7777 == (directory ? 0o700 : 0o600),
              directory || info.st_nlink == 1 else { return false }
        // POSIX mode bits alone do not rule out access granted through a macOS ACL.
        guard let acl = acl_get_fd(fd) else { return errno == ENOENT }
        defer { acl_free(UnsafeMutableRawPointer(acl)) }
        var entry: acl_entry_t?
        let first = Int32(truncatingIfNeeded: ACL_FIRST_ENTRY.rawValue)
        return acl_get_entry(acl, first, &entry) == -1 && errno == EINVAL
    }
}
