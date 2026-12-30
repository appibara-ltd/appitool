import Foundation

/// Libraries that can't be prebuilt, with the reason shown to the user.
enum PrebuildRules {
    static func skipReason(package name: String, platform: PrebuildPlatform, variant: PrebuildVariant) -> String? {
        switch (name, platform) {
        case ("react-native-google-mobile-ads", .android):
            "its package contains the app's ad ID"
        case (_, .android) where name.hasPrefix("@react-native-firebase/"):
            "Firebase sets the versions of its parts in the app"
        case (_, .ios) where name.hasPrefix("@react-native-firebase/"):
            "Firebase comes through Swift Package Manager"
        case ("react-native-nitro-google-signin", .ios):
            "parts of it come through Swift Package Manager"
        case ("react-native-notify-kit", .android):
            "its Gradle file needs the app before it"
        case ("expo", .android):
            "rnrepo always leaves it to the app"
        case ("expo-modules-core", .android) where !variant.gradleName.lowercased().contains("release"):
            "rnrepo leaves it to debug apps"
        default:
            nil
        }
    }

    /// Libraries compiled with the app need it as a dynamic framework, or the app would get two copies of it.
    static func isDynamicOnIOS(_ name: String) -> Bool { name == "react-native-nitro-modules" }

    /// A build file that reads the app's settings could put those of one app into another.
    static func readsAppConfiguration(_ buildFile: String) -> Bool {
        buildFile.contains("app.json")
    }
}
