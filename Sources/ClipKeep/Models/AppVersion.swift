import Foundation

/// Marketing and build version from the app bundle (`AppInfo.plist` / Info.plist).
enum AppVersion {
    /// e.g. "1.2.5" — `CFBundleShortVersionString`
    static var short: String {
        value(for: "CFBundleShortVersionString") ?? "1.2.5"
    }

    /// e.g. "12" — `CFBundleVersion`
    static var build: String {
        value(for: "CFBundleVersion") ?? "12"
    }

    /// Settings / About display string, e.g. "1.2.5 (12)"
    static var display: String {
        "\(short) (\(build))"
    }

    private static func value(for key: String) -> String? {
        let raw = Bundle.main.object(forInfoDictionaryKey: key) as? String
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (trimmed?.isEmpty == false) ? trimmed : nil
    }
}
