import CryptoKit
import Foundation

enum LauncherError: String, Error {
    case cache = "Unsafe or inaccessible omcli cache"
    case download = "Could not download the official omcli release"
    case checksum = "Invalid omcli release checksum"
    case archive = "Invalid omcli release archive"
    case executable = "Invalid omcli executable or version"
}

struct Release: Equatable {
    let id: String
    let version: String

    init?(_ id: String) {
        guard id.utf8.count < 80,
              let match = id.wholeMatch(of: /([0-9]{6}\.[1-9][0-9]*)(?:-beta\.[1-9][0-9]*)?/),
              let year = Int(id.prefix(2)), let month = Int(id.dropFirst(2).prefix(2)),
              let day = Int(id.dropFirst(4).prefix(2)),
              DateComponents(year: 2000 + year, month: month, day: day)
                .isValidDate(in: Calendar(identifier: .gregorian)) else { return nil }
        self.id = id
        version = String(match.1)
    }
}

struct ReleaseDownload {
    static let base = "https://github.com/oh-my-brew/omcli/releases"
    static let limit = 128 * 1024 * 1024
    // One response only. Validate Location before making a second request.
    struct Response {
        let status: Int
        let location: String?
        let body: Data
    }
    var request: (String, Int, Bool) throws -> Response = Transfer.request

    func fetch(_ address: String, limit: Int) throws -> Data {
        var result = try request(address, limit, false)
        if result.status == 302, let next = result.location {
            let prefix = "https://release-assets.githubusercontent.com/github-production-release-asset/1362271028/"
            guard next.hasPrefix(prefix),
                  next.dropFirst(prefix.count).wholeMatch(of: /[0-9a-f-]+\?[A-Za-z0-9_=%&.+~:;-]+/) != nil
            else { throw LauncherError.download }
            result = try request(next, limit, false)
        }
        guard result.status == 200, result.location == nil, (1...limit).contains(result.body.count)
        else { throw LauncherError.download }
        return result.body
    }

    func stable() throws -> (Release, Data) {
        let latest = try request(Self.base + "/latest", 65_536, true)
        let prefix = Self.base + "/tag/v"
        guard latest.status == 302, let location = latest.location, location.hasPrefix(prefix),
              let release = Release(String(location.dropFirst(prefix.count))), release.id == release.version
        else { throw LauncherError.download }
        let name = "omcli-\(release.version).tar.gz"
        let url = "\(Self.base)/download/v\(release.version)/\(name)"
        let check = try fetch(url + ".sha256", limit: 1024)
        let fields = String(decoding: check, as: UTF8.self).split(whereSeparator: \.isWhitespace)
        guard fields.count == 2, fields[1] == name, fields[0].wholeMatch(of: /[a-f0-9]{64}/) != nil
        else { throw LauncherError.checksum }
        let archive = try fetch(url, limit: Self.limit)
        let hash = SHA256.hash(data: archive).map { String(format: "%02x", $0) }.joined()
        guard fields[0] == hash else { throw LauncherError.checksum }
        return (release, archive)
    }
}

func diagnostic(_ message: String) {
    FileHandle.standardError.write(Data((message + "\n").utf8))
}

// One transfer per delegate. URLSession's serial delegate queue owns mutable
// response state until didComplete signals the waiting launcher.
private final class Transfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let done = DispatchSemaphore(value: 0)
    private let limit: Int
    private var body = Data()
    private var success = false
    private var lastUpdate = Date.distantPast

    private init(limit: Int) { self.limit = limit }

    static func request(_ address: String, limit: Int, head: Bool) throws -> ReleaseDownload.Response {
        guard let url = URL(string: address) else { throw LauncherError.download }
        let delegate = Transfer(limit: limit)
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = limit == ReleaseDownload.limit ? 90 : 20
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url)
        request.httpMethod = head ? "HEAD" : "GET"
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let task = session.dataTask(with: request)
        task.resume()
        delegate.done.wait()
        guard delegate.success, let response = task.response as? HTTPURLResponse else { throw LauncherError.download }
        if response.statusCode == 200, !head {
            guard response.expectedContentLength < 0 || response.expectedContentLength == Int64(delegate.body.count)
            else { throw LauncherError.download }
            if limit == ReleaseDownload.limit {
                diagnostic(downloadProgress(delegate.body.count, total: response.expectedContentLength))
            }
        }
        return .init(status: response.statusCode, location: response.value(forHTTPHeaderField: "Location"),
                     body: delegate.body)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let total = dataTask.response?.expectedContentLength ?? -1
        guard total <= Int64(limit), data.count <= limit - body.count else {
            dataTask.cancel()
            return
        }
        body.append(data)
        if limit == ReleaseDownload.limit, (dataTask.response as? HTTPURLResponse)?.statusCode == 200,
           Date().timeIntervalSince(lastUpdate) >= 0.5, Int64(body.count) != total {
            diagnostic(downloadProgress(body.count, total: total))
            lastUpdate = Date()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        success = error == nil
        done.signal()
    }
}

func downloadProgress(_ received: Int, total: Int64) -> String {
    let progress = total > 0 ? "\(Int64(received) * 100 / total)% (\(received)/\(total) bytes)" : "\(received) bytes"
    return "Downloading omcli: \(progress)"
}
