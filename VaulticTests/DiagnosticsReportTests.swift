import XCTest
@testable import Vaultic

/// The diagnostics report is exported to a file a person may send to support.
/// These tests are mostly about what it must *not* contain.
final class DiagnosticsReportTests: XCTestCase {

    private func code(_ label: String,
                      account: String = "alice@example.com",
                      secret: String = "JBSWY3DPEHPK3PXP",
                      kind: OTPKind = .totp,
                      pinned: Bool = false,
                      icon: Data? = nil) -> OTPCode {
        OTPCode(label: label, account: account, secret: secret,
                kind: kind, customIcon: icon, isPinned: pinned)
    }

    private func settings() -> DiagnosticsReport.Settings {
        DiagnosticsReport.Settings(appLock: true, fetchIssuerLogos: false,
                                   privacyBlur: true, hideInAppSwitcher: true,
                                   hideWhenScreenCaptured: true, foldersEnabled: true,
                                   appearance: "system", accentTheme: "", sendCodesToWatch: false)
    }

    private func makeReport(_ codes: [OTPCode],
                            syncStatus: CloudSyncStatus = .synced(Date(timeIntervalSince1970: 1_000))) -> DiagnosticsReport {
        DiagnosticsReport.make(codes: codes,
                               appVersion: "3.3", appBuild: "33",
                               osName: "iOS", osVersion: "26.2",
                               deviceModel: "iPhone", locale: "en_US",
                               syncEnabled: true, syncStatus: syncStatus,
                               folderCount: 2, settings: settings())
    }

    func testTheReportNeverContainsACodeLabelAccountSecretOrIcon() throws {
        let icon = Data([0x89, 0x50, 0x4E, 0x47])
        let codes = [
            code("GitHub", account: "alice@example.com", secret: "JBSWY3DPEHPK3PXP", icon: icon),
            code("Bank", account: "bob@example.com", secret: "KRSXG5CTMVRXEZLU", kind: .hotp, pinned: true),
        ]

        let json = try XCTUnwrap(String(data: makeReport(codes).encodedJSON(), encoding: .utf8))

        for forbidden in ["GitHub", "Bank", "alice@example.com", "bob@example.com",
                          "JBSWY3DPEHPK3PXP", "KRSXG5CTMVRXEZLU"] {
            XCTAssertFalse(json.contains(forbidden), "the report must not contain \(forbidden)")
        }
        XCTAssertFalse(json.contains("iVBOR"), "icon bytes must not be encoded into the report")
    }

    func testTheCountsDescribeTheVaultWithoutNamingIt() {
        let codes = [
            code("A"),
            code("B", kind: .totp, pinned: true),
            code("C", kind: .hotp),
        ]

        let result = makeReport(codes)
        XCTAssertEqual(result.vault.codeCount, 3)
        XCTAssertEqual(result.vault.timeBasedCount, 2)
        XCTAssertEqual(result.vault.counterBasedCount, 1)
        XCTAssertEqual(result.vault.pinnedCount, 1)
        XCTAssertEqual(result.vault.folderCount, 2)
        XCTAssertEqual(result.vault.algorithms["SHA1"], 3)
        XCTAssertEqual(result.vault.digits["6"], 3)
        XCTAssertEqual(result.vault.periods["30"], 2)
    }

    func testSyncIsAStableCodeAndTheDateIsCarried() {
        let synced = makeReport([], syncStatus: .synced(Date(timeIntervalSince1970: 1_000)))
        XCTAssertEqual(synced.sync.status, "synced")
        XCTAssertEqual(synced.sync.lastSyncedAt, Date(timeIntervalSince1970: 1_000))

        let failed = makeReport([], syncStatus: .failed("account-specific text"))
        XCTAssertEqual(failed.sync.status, "failed")
    }

    func testTheReportIsVersionedAndValidJSON() throws {
        let data = try makeReport([code("A")]).encodedJSON()
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        XCTAssertEqual(object?["schemaVersion"] as? Int, DiagnosticsReport.currentSchemaVersion)
        XCTAssertNotNil(object?["app"])
        XCTAssertNotNil(object?["vault"])
        XCTAssertNotNil(object?["sync"])
        XCTAssertNotNil(object?["settings"])
        XCTAssertNotNil(object?["generatedAt"] as? String)
    }
}
