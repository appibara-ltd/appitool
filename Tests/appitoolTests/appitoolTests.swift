import Testing
import ArgumentParser
@testable import appitool

@Test func testFlowAndroidRejectsApkForAppStore() throws {
    #expect(throws: (any Error).self) {
        _ = try appitool.parseAsRoot(["flow", "android", "-d", "appstore", "--format", "apk"])
    }
    let adhocApk = try #require(
        try appitool.parseAsRoot(["flow", "android", "-d", "adhoc", "--format", "apk"]) as? FlowAndroidCommand
    )
    #expect(adhocApk.format == .apk)
    let appstoreAab = try #require(
        try appitool.parseAsRoot(["flow", "android", "-d", "appstore", "--format", "aab"]) as? FlowAndroidCommand
    )
    #expect(appstoreAab.format == .aab)
}

@Test func testAndroidMaxWorkersOption() throws {
    let build = try #require(try appitool.parseAsRoot(["build", "android", "--max-workers", "2"]) as? BuildAndroidCommand)
    #expect(build.maxWorkers == 2)
    #expect(try BuildAndroidCommand.resolveMaxWorkers(2) == 2)
    let flow = try #require(try appitool.parseAsRoot(["flow", "android", "-d", "adhoc", "--max-workers", "3"]) as? FlowAndroidCommand)
    #expect(flow.maxWorkers == 3)
    let defaults = try #require(try appitool.parseAsRoot(["build", "android"]) as? BuildAndroidCommand)
    #expect(defaults.maxWorkers == nil)
    for args in [["build", "android", "--max-workers", "0"], ["flow", "android", "--max-workers", "-1"], ["build", "android", "--max-workers", "x"]] {
        #expect(throws: (any Error).self) { _ = try appitool.parseAsRoot(args) }
    }
    #expect(throws: (any Error).self) { _ = try BuildAndroidCommand.resolveMaxWorkers(0) }
}

@Test func testBuildNumberPolicyUsesMaxOfRemoteAndLocalPlusOne() {
    #expect(BuildNumberPolicy.next(remote: "41", local: "10") == .init(value: "42", base: 41))
    // Local was bumped manually but never uploaded: never go below it.
    #expect(BuildNumberPolicy.next(remote: "41", local: "50") == .init(value: "51", base: 50))
    #expect(BuildNumberPolicy.next(remote: nil, local: "7") == .init(value: "8", base: 7))
    #expect(BuildNumberPolicy.next(remote: "7", local: nil) == .init(value: "8", base: 7))
    // Non-integer values (e.g. unresolved `$(VAR)`) are ignored.
    #expect(BuildNumberPolicy.next(remote: " 12 ", local: "$(CURRENT_PROJECT_VERSION)") == .init(value: "13", base: 12))
    #expect(BuildNumberPolicy.next(remote: nil, local: "abc") == nil)
    #expect(BuildNumberPolicy.next(remote: nil, local: nil) == nil)
}

@Test func testAndroidBumpVersionCodeUsesMax() {
    var context = FlowContext(platform: .android, distribution: .adhoc)
    context.buildNumber = "20"
    AndroidPresetHelpers.bumpVersionCode(context: &context, remoteVersionCode: "15", sourceLabel: "Firebase")
    #expect(context.buildNumber == "21")

    context.buildNumber = "3"
    AndroidPresetHelpers.bumpVersionCode(context: &context, remoteVersionCode: "15", sourceLabel: "Google Play")
    #expect(context.buildNumber == "16")
}

@Test func testExplicitVersionOverridesWinOverProjectAndBump() {
    var context = FlowContext(platform: .android, distribution: .appstore, versionOverride: "2.0.0", buildNumberOverride: "100")
    context.version = "1.0.2"
    context.buildNumber = "59"
    context.applyVersionOverrides(versionLabel: "versionName", buildNumberLabel: "versionCode")
    #expect(context.version == "2.0.0")
    #expect(context.buildNumber == "100")

    // The bump keeps an explicit versionCode above the store's latest...
    AndroidPresetHelpers.bumpVersionCode(context: &context, remoteVersionCode: "90", sourceLabel: "Google Play")
    #expect(context.buildNumber == "100")
    // ...and uses latest + 1 when the store is already at or above it.
    AndroidPresetHelpers.bumpVersionCode(context: &context, remoteVersionCode: "150", sourceLabel: "Google Play")
    #expect(context.buildNumber == "151")

    var untouched = FlowContext(platform: .ios, distribution: .appstore)
    untouched.version = "1.0.0"
    untouched.buildNumber = "7"
    untouched.applyVersionOverrides(versionLabel: "marketing version", buildNumberLabel: "build number")
    #expect(untouched.version == "1.0.0" && untouched.buildNumber == "7")
}

@Test func testFlowVersionOptionsParseAndValidate() throws {
    let ios = try #require(
        try appitool.parseAsRoot(["flow", "ios", "--app-version", "1.2.0", "--build-number", "42"]) as? FlowIOSCommand
    )
    #expect(ios.appVersion == "1.2.0" && ios.buildNumber == "42")
    #expect(ios.versionCheck)
    let iosNoCheck = try #require(try appitool.parseAsRoot(["flow", "ios", "--no-version-check"]) as? FlowIOSCommand)
    #expect(!iosNoCheck.versionCheck)
    #expect(FlowContext(platform: .ios, distribution: .appstore).checkStoreVersion)
    _ = try appitool.parseAsRoot(["flow", "ios", "--build-number", "1.0.42"])
    #expect(throws: (any Error).self) { _ = try appitool.parseAsRoot(["flow", "ios", "--app-version", "1.2.0-beta"]) }
    #expect(throws: (any Error).self) { _ = try appitool.parseAsRoot(["flow", "ios", "--build-number", "abc"]) }

    let android = try #require(
        try appitool.parseAsRoot(["flow", "android", "--app-version", "1.2.0-rc1", "--build-number", "60"]) as? FlowAndroidCommand
    )
    #expect(android.appVersion == "1.2.0-rc1" && android.buildNumber == "60")
    #expect(android.versionCheck)
    let androidNoCheck = try #require(try appitool.parseAsRoot(["flow", "android", "--no-version-check"]) as? FlowAndroidCommand)
    #expect(!androidNoCheck.versionCheck)
    #expect(throws: (any Error).self) { _ = try appitool.parseAsRoot(["flow", "android", "--build-number", "0"]) }
    #expect(throws: (any Error).self) { _ = try appitool.parseAsRoot(["flow", "android", "--build-number", "1.0"]) }
    #expect(throws: (any Error).self) { _ = try appitool.parseAsRoot(["flow", "android", "--build-number", "2100000001"]) }

    #expect(FlowCommand.trimmedVersionOption("  ") == nil)
    #expect(FlowCommand.trimmedVersionOption(" 60 ") == "60")
}

@Test func testAndroidMatchKeystoreIsSkippedWhenNotConfiguredAndFailsWithoutPackageName() async throws {
    var unconfigured = FlowContext(platform: .android, distribution: .adhoc)
    try await AndroidPresetHelpers.resolveMatchKeystore(context: &unconfigured)
    #expect(unconfigured.androidSigningConfig == nil)

    var missingPackage = FlowContext(
        platform: .android,
        distribution: .adhoc,
        matchGitUrl: "https://example.com/certs.git",
        matchPassword: "secret"
    )
    await #expect(throws: AndroidPresetHelpers.MatchKeystoreError.self) {
        try await AndroidPresetHelpers.resolveMatchKeystore(context: &missingPackage)
    }
}

@Test func testSigningIdentityMapping() {
    #expect(IOSPresetHelpers.signingIdentity(from: "Apple Distribution: Acme (ABCDE12345)", isDevelopment: false) == "Apple Distribution")
    #expect(IOSPresetHelpers.signingIdentity(from: "iPhone Distribution: Acme (ABCDE12345)", isDevelopment: false) == "iPhone Distribution")
    #expect(IOSPresetHelpers.signingIdentity(from: "Apple Development: Jane Doe (ABCDE12345)", isDevelopment: true) == "Apple Development")
    #expect(IOSPresetHelpers.signingIdentity(from: "iPhone Developer: Jane Doe (ABCDE12345)", isDevelopment: true) == "iPhone Developer")
    #expect(IOSPresetHelpers.signingIdentity(from: nil, isDevelopment: true) == "Apple Development")
    #expect(IOSPresetHelpers.signingIdentity(from: nil, isDevelopment: false) == "Apple Distribution")
}

@Test func testDevelopmentDistributionUsesDevelopmentPresets() {
    #expect(IOSDevelopmentPreset().name == "iOS Development")
    #expect(AndroidDevelopmentPreset().name == "Android Development")
    #expect(GradleTask.resolveTaskName(format: .apk, buildType: "debug", flavor: "staging") == "assembleStagingDebug")
    #expect(AppitoolPaths.androidArtifactName(target: "MyApp", flavor: nil, buildType: "debug") == "MyApp_debug")
}

@Test func testAndroidArtifactNaming() {
    #expect(AppitoolPaths.androidArtifactName(target: "MyApp", flavor: nil, buildType: "Release") == "MyApp_release")
    #expect(AppitoolPaths.androidArtifactName(target: "MyApp", flavor: "staging", buildType: "release") == "MyApp_staging_release")
    #expect(AppitoolPaths.androidArtifactName(target: "MyApp", flavor: "  ", buildType: "Debug") == "MyApp_debug")
}

@Test func testRemovedTopLevelCommandsAreRejected() throws {
    #expect(throws: (any Error).self) { _ = try appitool.parseAsRoot(["status"]) }
    #expect(throws: (any Error).self) { _ = try appitool.parseAsRoot(["verify", "-f", "a.tar.gz"]) }
    #expect(try appitool.parseAsRoot(["attestation", "verify", "-f", "a.tar.gz"]) is AttestationVerifyCommand)
}

@Test func testBuildCommandConfiguration() throws {
    #expect(BuildCommand.configuration.commandName == "build")
    #expect(BuildCommand.configuration.abstract == "Builds the project for a specified platform and distribution.")
    #expect(appitool.configuration.subcommands.contains(where: { $0 == BuildCommand.self }))
    #expect(BuildCommand.configuration.subcommands.contains(where: { $0 == BuildIOSCommand.self }))
    #expect(BuildCommand.configuration.subcommands.contains(where: { $0 == BuildAndroidCommand.self }))
}

@Test func testBuildCommandValidPlatformsAndDistributions() throws {
    let iosCommand = try #require(
        try BuildCommand.parseAsRoot(["ios", "--distribution", "appstore"]) as? BuildIOSCommand
    )
    #expect(iosCommand.distribution == .appstore)

    let androidCommand = try #require(
        try BuildCommand.parseAsRoot(["android", "-d", "development"]) as? BuildAndroidCommand
    )
    #expect(androidCommand.distribution == .development)

    let adhocCommand = try BuildIOSCommand.parse(["--distribution", "adhoc"])
    #expect(adhocCommand.distribution == .adhoc)
}

@Test func testBuildCommandInvalidPlatformFails() throws {
    #expect(throws: (any Error).self) {
        try BuildCommand.parseAsRoot(["windows", "--distribution", "appstore"])
    }
}

@Test func testBuildCommandInvalidDistributionFails() throws {
    #expect(throws: (any Error).self) {
        try BuildCommand.parseAsRoot(["ios", "--distribution", "store"])
    }
}

@Test func testCleanCommandConfiguration() async throws {
    #expect(CleanCommand.configuration.commandName == "clean")
    #expect(appitool.configuration.subcommands.contains(where: { $0 == CleanCommand.self }))
}

@Test func testCleanCommandDerivedDataOnlyFlags() throws {
    let cmd1 = try CleanCommand.parse(["--derived-data-only"])
    #expect(cmd1.derivedDataOnly == true)
    #expect(cmd1.derivedData == false)

    let cmd2 = try CleanCommand.parse(["--derived-data"])
    #expect(cmd2.derivedData == true)

    #expect(try CleanCommand.parse(["--dd"]).derivedData == true)
    #expect(try CleanCommand.parse(["--ddo"]).derivedDataOnly == true)

    for removed in [["-D"], ["-d"], ["--only-derived-data"]] {
        #expect(throws: (any Error).self) {
            _ = try CleanCommand.parse(removed)
        }
    }
}

@Test func testCleanCommandAssetsFlag() throws {
    #expect(try CleanCommand.parse([]).assets == false)
    let cmd = try CleanCommand.parse(["--assets", "-p", "ios", "--dry-run"])
    #expect(cmd.assets == true)
    #expect(cmd.platform == "ios")
    #expect(cmd.dryRun == true)
    #expect(throws: (any Error).self) {
        _ = try CleanCommand.parse(["-a"])
    }
}

@Test func testCleanCommandSourcePackagesFlag() throws {
    #expect(try CleanCommand.parse([]).sourcePackages == false)
    let cmd = try CleanCommand.parse(["--source-packages", "--ddo", "-p", "ios"])
    #expect(cmd.sourcePackages == true)
    #expect(cmd.derivedDataOnly == true)
    #expect(cmd.platform == "ios")
    #expect(try CleanCommand.parse(["--sp"]).sourcePackages == true)
}

@Test func testUnifiedSilentFlagDefaults() throws {
    #expect(try BuildIOSCommand.parse([]).silent == true)
    #expect(try BuildIOSCommand.parse(["--no-silent"]).silent == false)
    #expect(try BuildAndroidCommand.parse([]).silent == true)
    #expect(try BuildAndroidCommand.parse(["--no-silent"]).silent == false)
    #expect(try MatchAndroidSyncCommand.parse([]).silent == true)
    #expect(try MatchAndroidSyncCommand.parse(["--no-silent"]).silent == false)
}

@Test func testRemovedShortFlagsAreRejected() throws {
    let removed: [[String]] = [
        ["build", "ios", "-w", "App.xcworkspace"],
        ["build", "ios", "-p", "App.xcodeproj"],
        ["build", "ios", "-t", "TEAM123"],
        ["build", "android", "-p", "com.example.app"],
        ["flow", "android", "-p", "com.example.app"],
        ["match", "android", "-a", "release"],
        ["match", "android", "--store-password", "secret"],
        ["match", "android", "--add", "./release.keystore"],
        ["match", "ios", "--app-identifiers", "com.example.app"],
        ["apple", "identifiers", "create", "--app-identifier", "com.example.app"],
        ["apple", "identifiers", "delete", "--app-identifier", "com.example.app"],
        ["match", "ios", "-A"],
        ["notes", "-p", "v"],
        ["apple", "profiles", "prune", "-d"],
        ["apple", "assets", "upload", "--no-wait"],
        // Shorthands removed by the global short-flag scheme.
        ["apple", "identifiers", "list", "-i", "com.example.app"],
        ["apple", "identifiers", "list", "--identifier", "com.example.app"],
        ["apple", "users", "delete", "-u", "a@b.com"],
        ["apple", "users", "update", "-v", "com.example.app"],
        ["apple", "assets", "list", "-l", "en-US"],
        ["apple", "assets", "list", "-v", "1.0.0"],
        ["apple", "assets", "upload", "-r"],
        ["notes", "-f", "v1.0.0"],
        ["notes", "-t", "v2.0.0"],
        ["self-update", "-f"],
        ["kokono", "-m", "hi", "-u", "https://example.com"],
        ["kokono", "-m", "hi", "-e", "KEY"],
        ["kokono", "-m", "hi", "-t", "Title"],
        ["slack", "-m", "hi", "-u", "https://example.com"],
        ["firebase", "firestore", "set", "--path", "users/a", "--data", "{}", "-m"],
        ["firebase", "firestore", "list", "--path", "users", "-o", "createdAt desc"],
    ]
    for args in removed {
        #expect(throws: (any Error).self) {
            _ = try appitool.parseAsRoot(args)
        }
    }

    // `-c` is the global --configuration shorthand (for -p ios templates), never --channel.
    let slack = try #require(try appitool.parseAsRoot(["slack", "-m", "hi", "-c", "C123"]) as? SlackCommand)
    #expect(slack.templateOptions.configuration == "C123")
    #expect(slack.channel == nil)

    let renamed = try #require(
        try appitool.parseAsRoot(["build", "ios", "--workspace-path", "App.xcworkspace", "--team-id", "TEAM123"]) as? BuildIOSCommand
    )
    #expect(renamed.workspacePath == "App.xcworkspace")
    #expect(renamed.teamId == "TEAM123")

    let matchAndroid = try #require(
        try appitool.parseAsRoot(["match", "android", "--keystore-password", "secret"]) as? MatchAndroidSyncCommand
    )
    #expect(matchAndroid.keystorePassword == "secret")

    let matchAndroidAdd = try #require(
        try appitool.parseAsRoot(["match", "android", "-k", "./release.keystore"]) as? MatchAndroidSyncCommand
    )
    #expect(matchAndroidAdd.keystore == "./release.keystore")

    let matchIOS = try #require(
        try appitool.parseAsRoot(["match", "ios", "--identifiers", "com.example.app,com.example.app.widget"]) as? MatchIOSSyncCommand
    )
    #expect(matchIOS.identifiers == "com.example.app,com.example.app.widget")

    let deleteIdentifier = try #require(
        try appitool.parseAsRoot(["apple", "identifiers", "delete", "-b", "com.example.app"]) as? AppleDeleteIdentifierCommand
    )
    #expect(deleteIdentifier.bundleId == "com.example.app")

    let kokono = try #require(
        try appitool.parseAsRoot(["kokono", "-m", "hi", "--url", "https://example.com", "--e2e", "KEY"]) as? KokonoCommand
    )
    #expect(kokono.url == "https://example.com")
    #expect(kokono.e2e == "KEY")

    let listIdentifiers = try #require(
        try appitool.parseAsRoot(["apple", "identifiers", "list", "-b", "com.example.app", "-l", "5"]) as? AppleListIdentifiersCommand
    )
    #expect(listIdentifiers.bundleId == "com.example.app")
    #expect(listIdentifiers.limit == 5)

    let notes = try #require(
        try appitool.parseAsRoot(["notes", "--from", "v1.0.0", "--to", "v2.0.0", "-o", "notes.md"]) as? NotesCommand
    )
    #expect(notes.from == "v1.0.0")
    #expect(notes.to == "v2.0.0")
    #expect(notes.output == "notes.md")
}
