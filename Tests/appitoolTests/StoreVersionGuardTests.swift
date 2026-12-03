import Foundation
import Testing
@testable import appitool

@Suite("Store version guard and explicit build numbers")
struct StoreVersionGuardTests {
    @Test("Only App Store releases are checked")
    func appliesOnlyToAppStore() {
        #expect(StoreVersionGuard.applies(to: .appstore))
        #expect(!StoreVersionGuard.applies(to: .adhoc))
        #expect(!StoreVersionGuard.applies(to: .development))
    }

    @Test("Dotted versions compare numerically")
    func compareVersions() {
        #expect(StoreVersionGuard.compareVersions("1.2", "1.2.0") == .orderedSame)
        #expect(StoreVersionGuard.compareVersions("1.2.0", "1.10.0") == .orderedAscending)
        #expect(StoreVersionGuard.compareVersions("2.0", "1.9.9") == .orderedDescending)
        #expect(StoreVersionGuard.isNumericVersion("1.2.0"))
        #expect(!StoreVersionGuard.isNumericVersion("$(MARKETING_VERSION)"))
        #expect(!StoreVersionGuard.isNumericVersion("1.2.0-beta"))
    }

    @Test("App Store: an approved version that is the same or higher blocks; open versions do not")
    func appStoreConflict() throws {
        let versions: [StoreVersionGuard.AppStoreVersion] = [
            .init(version: "1.0.0", state: "READY_FOR_DISTRIBUTION"),
            .init(version: "1.1.0", state: "READY_FOR_SALE"),
            .init(version: "1.2.0", state: "PREPARE_FOR_SUBMISSION"),
        ]
        #expect(StoreVersionGuard.appStoreConflict(version: "1.1.0", storeVersions: versions)?.version == "1.1.0")
        #expect(StoreVersionGuard.appStoreConflict(version: "1.0.5", storeVersions: versions)?.version == "1.1.0")
        #expect(StoreVersionGuard.appStoreConflict(version: "1.2.0", storeVersions: versions) == nil)
        #expect(StoreVersionGuard.appStoreConflict(version: "1.3", storeVersions: versions) == nil)

        let same = StoreVersionGuard.appStoreConflictMessage(version: "1.1.0", conflict: .init(version: "1.1.0", state: "READY_FOR_SALE"))
        #expect(same.contains("already approved"))
        let lower = StoreVersionGuard.appStoreConflictMessage(version: "1.0.5", conflict: .init(version: "1.1.0", state: "READY_FOR_SALE"))
        #expect(lower.contains("lower than"))
    }

    @Test("Google Play: only a released production release with that versionName blocks")
    func playConflict() {
        let releases: [StoreVersionGuard.PlayRelease] = [
            .init(track: "production", name: "59 (1.0.2)", status: "completed", versionCodes: ["59"]),
            .init(track: "production", name: "1.0.3", status: "draft", versionCodes: ["61"]),
            .init(track: "internal", name: "1.0.4", status: "completed", versionCodes: ["62"]),
            .init(track: "production", name: "1.0.5", status: "inProgress", versionCodes: ["63"]),
        ]
        #expect(StoreVersionGuard.playConflict(versionName: "1.0.2", releases: releases)?.versionCodes == ["59"])
        #expect(StoreVersionGuard.playConflict(versionName: "1.0.5", releases: releases)?.versionCodes == ["63"])
        #expect(StoreVersionGuard.playConflict(versionName: "1.0.3", releases: releases) == nil)
        #expect(StoreVersionGuard.playConflict(versionName: "1.0.4", releases: releases) == nil)
        #expect(StoreVersionGuard.playConflict(versionName: "1.0", releases: releases) == nil)

        let message = StoreVersionGuard.playConflictMessage(versionName: "1.0.2", conflict: releases[0])
        #expect(message.contains("1.0.2") && message.contains("versionCode 59"))
    }

    @Test("An explicit build number not above the store's latest becomes latest + 1")
    func explicitBuildNumber() {
        func resolved(_ explicit: String, _ remote: String?) -> String {
            let result = BuildNumberPolicy.resolveExplicit(explicit, remote: remote)
            return "\(result.value)|\(result.adjusted)"
        }
        #expect(resolved("100", "90") == "100|false")
        #expect(resolved("100", "100") == "101|true")
        #expect(resolved("50", "150") == "151|true")
        #expect(resolved("50", nil) == "50|false")
        #expect(resolved("1.0.42", "150") == "1.0.42|false")
    }
}
