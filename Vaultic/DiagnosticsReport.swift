import Foundation

/// A snapshot of the app's state that a person can export for support.
///
/// Local and user-initiated only: nothing is sent anywhere. It is built from
/// counts and settings, never from a token's label, account, secret or picture,
/// so the file cannot leak a vault. `DiagnosticsReportTests` asserts that.
nonisolated struct DiagnosticsReport: Codable, Equatable, Sendable {
    /// Bumped if the shape changes, so a reader can tell two files apart.
    static let currentSchemaVersion = 1

    let schemaVersion: Int
    let generatedAt: Date
    let app: App
    let vault: Vault
    let sync: Sync
    let watch: Watch
    let settings: Settings

    struct App: Codable, Equatable, Sendable {
        let version: String
        let build: String
        let osName: String
        let osVersion: String
        let deviceModel: String
        let locale: String
    }

    /// Counts only. No label, account, secret or icon bytes.
    struct Vault: Codable, Equatable, Sendable {
        let codeCount: Int
        let timeBasedCount: Int
        let counterBasedCount: Int
        let pinnedCount: Int
        let customIconCount: Int
        let folderCount: Int?
        let algorithms: [String: Int]
        let digits: [String: Int]
        let periods: [String: Int]
    }

    /// Sync state as a stable code, never CloudKit's message (which can carry
    /// account-specific text).
    struct Sync: Codable, Equatable, Sendable {
        let enabled: Bool
        let status: String
        let lastSyncedAt: Date?
    }

    struct Watch: Codable, Equatable, Sendable {
        let sendCodes: Bool
    }

    struct Settings: Codable, Equatable, Sendable {
        let appLock: Bool
        let fetchIssuerLogos: Bool
        let privacyBlur: Bool
        let hideInAppSwitcher: Bool
        let hideWhenScreenCaptured: Bool
        let foldersEnabled: Bool
        let appearance: String
        let accentTheme: String
        let sendCodesToWatch: Bool
    }

    static func make(codes: [OTPCode],
                     appVersion: String,
                     appBuild: String,
                     osName: String,
                     osVersion: String,
                     deviceModel: String,
                     locale: String,
                     syncEnabled: Bool,
                     syncStatus: CloudSyncStatus,
                     folderCount: Int?,
                     settings: Settings,
                     now: Date = Date()) -> DiagnosticsReport {
        var algorithms: [String: Int] = [:]
        var digits: [String: Int] = [:]
        var periods: [String: Int] = [:]
        var timeBased = 0
        var counterBased = 0
        var pinned = 0
        var customIcons = 0

        for code in codes {
            algorithms[code.algorithm.rawValue, default: 0] += 1
            digits[String(code.digits), default: 0] += 1
            if code.isPinned { pinned += 1 }
            if code.customIcon != nil { customIcons += 1 }
            switch code.kind {
            case .totp:
                timeBased += 1
                periods[String(code.period), default: 0] += 1
            case .hotp:
                counterBased += 1
            }
        }

        var lastSyncedAt: Date?
        if case .synced(let date) = syncStatus { lastSyncedAt = date }

        return DiagnosticsReport(
            schemaVersion: currentSchemaVersion,
            generatedAt: now,
            app: App(version: appVersion, build: appBuild, osName: osName,
                     osVersion: osVersion, deviceModel: deviceModel, locale: locale),
            vault: Vault(codeCount: codes.count, timeBasedCount: timeBased,
                         counterBasedCount: counterBased, pinnedCount: pinned,
                         customIconCount: customIcons, folderCount: folderCount,
                         algorithms: algorithms, digits: digits, periods: periods),
            sync: Sync(enabled: syncEnabled, status: syncStatus.diagnosticName,
                       lastSyncedAt: lastSyncedAt),
            watch: Watch(sendCodes: settings.sendCodesToWatch),
            settings: settings
        )
    }

    /// Pretty, sorted, ISO-8601-dated JSON. Sorted keys make two reports easy to
    /// diff and keep the file's shape stable across releases.
    func encodedJSON() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }

    static var suggestedFileName: String {
        "autheris-diagnostics.json"
    }
}

extension CloudSyncStatus {
    /// The enum's case as a stable code. Deliberately not `title`/`detail`, which
    /// are localized and, for a failure, carry CloudKit's message.
    nonisolated var diagnosticName: String {
        switch self {
        case .disabled: return "disabled"
        case .syncing: return "syncing"
        case .synced: return "synced"
        case .waitingForNetwork: return "waitingForNetwork"
        case .accountUnavailable: return "accountUnavailable"
        case .unavailable: return "unavailable"
        case .failed: return "failed"
        }
    }
}
