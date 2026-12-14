import Foundation
import Testing
@testable import Compliance

/// Remote Config defaults shipped in a repository, read as text.
@Suite("Remote Config defaults")
struct RemoteConfigDefaultsTests {
    static func read(_ files: [String: String]) throws -> [String: RemoteConfigDefaults.Value] {
        let project = try TemporaryProject()
        for (path, text) in files { try project.write(path, text) }
        return RemoteConfigDefaults.read(CodeInventory.take(root: project.url, deadline: Date().addingTimeInterval(60)))
    }

    @Test("JSON: nested keys dotted, a string holding JSON flattened under its key, arrays compact")
    func json() throws {
        let values = try Self.read(["src/prodDefaultConfig.json": """
        {
          "appBuildNumber": 10,
          "review": { "enabled": true, "ids": ["a", "b"] },
          "paywall": "{\\"closeDelay\\": 3}"
        }
        """])
        #expect(values["appBuildNumber"] == .init(key: "appBuildNumber", value: "10", path: "src/prodDefaultConfig.json", line: 2))
        #expect(values["review.enabled"]?.value == "true")
        #expect(values["review.ids"]?.value == #"["a","b"]"#)
        #expect(values["paywall.closeDelay"]?.value == "3")
        #expect(values["paywall.closeDelay"]?.line == 4)
    }

    @Test("a constants file: only the defaults object, with the constants it names or spreads")
    func constants() throws {
        let values = try Self.read(["src/constants/index.ts": """
        export const PLAN = { trialDays: 3 };
        const SHARED = { theme: 'dark' };
        export const OTHER = { appBuildNumber: 1 };
        export const REMOTE_CONFIG_DEFAULTS: Record<string, unknown> = {
          ...SHARED,
          appBuildNumber: 999999,
          plan: PLAN,
          fetch: () => { return 1; },
        };
        """])
        #expect(values["appBuildNumber"]?.value == "999999")
        #expect(values["appBuildNumber"]?.line == 6)
        #expect(values["theme"] == .init(key: "theme", value: "dark", path: "src/constants/index.ts", line: 2))
        #expect(values["plan.trialDays"]?.value == "3")
        #expect(values.count == 3)
    }

    @Test("Dart maps and property lists")
    func dartAndPlist() throws {
        let values = try Self.read([
            "lib/remote_config_defaults.dart": """
            const defaults = <String, dynamic>{
              'app_build_number': 11,
              'review': {'message': '''Hi, reviewer'''},
            };
            """,
            "ios/App/RemoteConfigDefaults.plist": """
            <?xml version="1.0" encoding="UTF-8"?>
            <plist version="1.0">
            <dict>
              <!-- <key>hidden</key><string>no</string> -->
              <key>appVersion</key>
              <string>1.1.7</string>
              <key>flags</key>
              <dict>
                <key>debug</key>
                <false/>
                <key>ids</key>
                <array><string>a</string><integer>2</integer></array>
              </dict>
            </dict>
            </plist>
            """,
        ])
        #expect(values["app_build_number"]?.value == "11")
        #expect(values["review.message"]?.value == "Hi, reviewer")
        #expect(values["appVersion"] == .init(key: "appVersion", value: "1.1.7", path: "ios/App/RemoteConfigDefaults.plist", line: 5))
        #expect(values["flags.debug"]?.value == "false")
        #expect(values["flags.ids"]?.value == #"["a","2"]"#)
        #expect(values["hidden"] == nil)
    }

    @Test("a prod file wins; dev files are read only when there is no prod one, and say so")
    func environments() throws {
        var values = try Self.read([
            "config/prodDefaultConfig.json": #"{ "appBuildNumber": 10 }"#,
            "config/defaultConfig.json": #"{ "appBuildNumber": 5, "other": 1 }"#,
            "config/devDefaultConfig.json": #"{ "onlyDev": 1 }"#,
        ])
        #expect(values["appBuildNumber"]?.path == "config/prodDefaultConfig.json")
        #expect(values["other"]?.value == "1")
        #expect(values["onlyDev"] == nil)
        values = try Self.read(["config/devDefaultConfig.json": #"{ "appBuildNumber": 1 }"#])
        #expect(values["appBuildNumber"]?.fromNonProd == true)
        #expect(RemoteConfigDefaults.isNonProdDefaultsFile("config/stagingDefaultConfig.json"))
        #expect(!RemoteConfigDefaults.isNonProdDefaultsFile("config/prodDefaultConfig.json"))
    }

    @Test("a broken property list is skipped whole")
    func broken() throws {
        let values = try Self.read(["RemoteConfigDefaults.plist": "<plist><dict><key>a</key><string>open"])
        #expect(values.isEmpty)
    }
}
