import CZlib
import Foundation

enum ReleaseArchive {
    // Use the gzip size only as a bounded allocation hint. zlib must also
    // validate the stream, CRC, actual length and end of the single member.
    static func inflateGzip(_ data: Data) throws -> Data {
        guard (18...ReleaseDownload.limit).contains(data.count) else { throw LauncherError.archive }
        let size = data.suffix(4).reversed().reduce(0) { $0 * 256 + Int($1) }
        guard (1024...ReleaseDownload.limit).contains(size) else { throw LauncherError.archive }
        var result = Data(count: size)
        var stream = z_stream()
        guard inflateInit2_(&stream, 31, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK
        else { throw LauncherError.archive }
        defer { inflateEnd(&stream) }
        let status = data.withUnsafeBytes { input in
            result.withUnsafeMutableBytes { output in
                stream.next_in = UnsafeMutablePointer(mutating: input.bindMemory(to: UInt8.self).baseAddress)
                stream.avail_in = UInt32(input.count)
                stream.next_out = output.bindMemory(to: UInt8.self).baseAddress
                stream.avail_out = UInt32(output.count)
                return inflate(&stream, Z_FINISH)
            }
        }
        guard status == Z_STREAM_END, stream.avail_in == 0, stream.avail_out == 0 else { throw LauncherError.archive }
        return result
    }

    static let documents = ["LICENSE", "LICENSE-APACHE", "LICENSE-GO", "LICENSE-SIDECARLAUNCHER", "NOTICE", "README.md"]

    // Parse only the small ustar subset used by omcli. No archive path is
    // passed to an extractor, and no file is written until every header passes.
    static func contents(_ tar: Data, version: String) throws -> [String: Data] {
        guard tar.count <= ReleaseDownload.limit, tar.count.isMultiple(of: 512) else { throw LauncherError.archive }
        let root = "omcli-\(version)/"
        var files = [String: Data]()
        var seen = Set<String>()
        var offset = tar.startIndex
        while offset <= tar.endIndex - 512 {
            let header = Array(tar[offset..<(offset + 512)])
            if header.allSatisfy({ $0 == 0 }) { break }
            offset += 512
            func octal(_ range: Range<Int>) throws -> Int {
                let digits = header[range].prefix { $0 != 0 && $0 != 32 }
                guard digits.allSatisfy({ (48...55).contains($0) }),
                      header[range].dropFirst(digits.count).allSatisfy({ $0 == 0 || $0 == 32 }),
                      let value = Int(String(decoding: digits, as: UTF8.self), radix: 8)
                else { throw LauncherError.archive }
                return value
            }
            let name = header.prefix(100).prefix { $0 != 0 }
            let path = String(decoding: name, as: UTF8.self)
            let size = try octal(124..<136)
            let mode = try octal(100..<108)
            let sum = header.enumerated().reduce(0) { $0 + ((148..<156).contains($1.offset) ? 32 : Int($1.element)) }
            guard try octal(148..<156) == sum, header[257..<263].elementsEqual("ustar\0".utf8),
                  header[345..<500].allSatisfy({ $0 == 0 }), header[157..<257].allSatisfy({ $0 == 0 }),
                  header[name.count..<100].allSatisfy({ $0 == 0 }), path.hasPrefix(root),
                  seen.insert(path).inserted, size <= tar.endIndex - offset else { throw LauncherError.archive }
            let relative = String(path.dropFirst(root.count))
            if header[156] == 53, ["", "bin/"].contains(relative), size == 0 { continue }
            guard [0, 48].contains(header[156]),
                  documents.contains(relative) || relative == "VERSION" || relative == "bin/omcli"
            else { throw LauncherError.archive }
            if relative == "bin/omcli", size == 0 || mode & 0o100 == 0 { throw LauncherError.archive }
            files[relative] = tar.subdata(in: offset..<(offset + size))
            offset += (size + 511) / 512 * 512
        }
        guard tar.endIndex - offset >= 1024, tar[offset...].allSatisfy({ $0 == 0 }),
              let metadata = files["VERSION"], [Data(version.utf8), Data((version + "\n").utf8)].contains(metadata),
              files["bin/omcli"] != nil else { throw LauncherError.archive }
        return files
    }
}
