import Darwin
import Foundation

do {
    guard let home = ProcessInfo.processInfo.environment["HOME"] else { throw LauncherError.cache }
    let executable = try LauncherCache(home: home).resolve()
    // Keep the original argument bytes and process identity, including signal handling.
    let argv = CommandLine.unsafeArgv
    argv[0] = strdup(executable)
    execv(executable, argv)
    throw LauncherError.executable
} catch {
    diagnostic("omcli launcher: " + ((error as? LauncherError)?.rawValue ?? "Bootstrap failed"))
    exit(1)
}
