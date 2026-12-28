import Foundation

enum AppVersion {
    static var current: String? {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String).map(display)
    }

    static func display(_ version: String) -> String {
        guard version.hasSuffix(".0") else { return version }
        let compact = String(version.dropLast(2))
        return isCompact(compact) ? compact : version
    }

    static func isCompact(_ version: String) -> Bool {
        guard let match = version.wholeMatch(of: /([0-9]{2})([0-9]{2})([0-9]{2})\.[1-9][0-9]*/),
              let year = Int(match.1), let month = Int(match.2), let day = Int(match.3) else { return false }
        return DateComponents(year: 2000 + year, month: month, day: day)
            .isValidDate(in: Calendar(identifier: .gregorian))
    }
}
