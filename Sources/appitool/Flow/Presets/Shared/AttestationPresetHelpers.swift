import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Rainbow

/// `--attest`: signs SLSA build provenance for the built artifact with Sigstore, as the appitool
/// build types specify (https://appitool.appibara.com/buildtypes/ios/v1 and …/android/v1).
enum AttestationPresetHelpers {
    // MARK: - Postbuild: Attestation

    /// Signs the provenance of `artifact` and writes `<artifact>.sigstore.json` next to it, recording
    /// the path in `context.metadata["attestation_path"]`. Signs keyless as the GitHub Actions job, or
    /// with `context.attestationKey` (`--attest-key`). Does nothing unless `--attest` was given; in
    /// dry-run mode only logs what would be attested.
    static func attest(
        context: inout FlowContext,
        artifact: URL,
        urlSession: URLSession = HTTPDefaults.urlSession,
        signer: @escaping AttestArtifactTask.Signer = AttestArtifactTask.publicGoodSigner,
        keySigner: @escaping AttestArtifactTask.KeySigner = AttestArtifactTask.publicGoodTimestampedKeySigner
    ) async throws {
        guard let environment = context.attestation else {
            return
        }
        let bundleURL = artifact.appendingPathExtension("sigstore.json")
        let mode = context.attestationKey == nil ? "keyless, as \(environment.builderId)" : "with the --attest-key private key"
        if context.isDryRun {
            Log("🟡 Dry-run enabled: would sign build provenance for \(artifact.lastPathComponent) (\(mode)).".yellow)
            return
        }

        let signing: AttestArtifactTask.Signing
        if let key = context.attestationKey {
            signing = .privateKey(key, signer: keySigner)
        } else {
            guard let tokenRequestURL = environment.tokenRequestURL, let tokenRequestToken = environment.tokenRequestToken else {
                throw FlowArtifactError(message: "Cannot attest the build: the GitHub Actions OIDC token request is unavailable (`permissions: id-token: write`).")
            }
            signing = .keyless(tokenRequestURL: tokenRequestURL, tokenRequestToken: tokenRequestToken, signer: signer)
        }

        Log("🔏 Signing build provenance for \(artifact.lastPathComponent) with Sigstore (\(mode))...".dim)
        let provenance = try makeProvenance(
            context: context,
            artifact: artifact,
            environment: environment,
            finishedOn: Date(),
            executableSHA256: executableSHA256()
        )
        try await AttestArtifactTask().run(
            .init(provenance: provenance, bundleURL: bundleURL, signing: signing, urlSession: urlSession)
        )
        context.metadata["attestation_path"] = bundleURL.path
        Log("   ✅ Wrote \(bundleURL.lastPathComponent) (signed \(mode))".green)
    }

    /// The provenance statement for `artifact` (the first subject) and, on iOS, the exported
    /// `.dSYM.zip`, built from what the flow resolved.
    ///
    /// - Throws: `FlowArtifactError` when a field the build type requires is unknown.
    static func makeProvenance(
        context: FlowContext,
        artifact: URL,
        environment: GitHubActionsAttestationEnvironment,
        finishedOn: Date,
        executableSHA256: String?
    ) throws -> BuildProvenance {
        func required(_ value: String?, _ name: String) throws -> String {
            guard let value = CLIValues.trimmedNonEmpty(value) else {
                throw FlowArtifactError(message: "Cannot attest the build: \(name) is unknown.")
            }
            return value
        }

        var subjects = [BuildProvenance.Subject(name: artifact.lastPathComponent, sha256: try BuildProvenance.sha256(of: artifact))]
        var external: [String: String] = ["distribution": context.distribution.rawValue]
        var internalParameters: [String: String] = [:]
        let buildType: String

        switch context.platform {
        case .ios:
            buildType = ProvenanceExpectations.appitoolIOSBuildType
            external["command"] = "flow ios"
            external["bundleId"] = try required(context.bundleId, "the bundle ID")
            external["scheme"] = try required(context.scheme, "the Xcode scheme")
            external["configuration"] = CLIValues.trimmedNonEmpty(context.configuration) ?? "Release"
            internalParameters["version"] = try required(context.version, "the version")
            internalParameters["buildNumber"] = try required(context.buildNumber, "the build number")
            internalParameters["exportMethod"] = try required(context.metadata["export_method"], "the export method")
            if let teamId = CLIValues.trimmedNonEmpty(context.teamId) {
                internalParameters["teamId"] = teamId
            }
            // The exported debug symbols, when they are a single file.
            for path in context.artifactPaths where path.lastPathComponent.hasSuffix(".dSYM.zip") && path != artifact {
                var isDirectory: ObjCBool = false
                if FileManager.default.fileExists(atPath: path.path, isDirectory: &isDirectory), !isDirectory.boolValue {
                    subjects.append(.init(name: path.lastPathComponent, sha256: try BuildProvenance.sha256(of: path)))
                }
            }
        case .android:
            buildType = ProvenanceExpectations.appitoolAndroidBuildType
            let defaultFormat: GradleTask.BuildFormat = (context.distribution == .appstore) ? .aab : .apk
            external["command"] = "flow android"
            external["packageName"] = try required(context.bundleId, "the package name")
            external["format"] = (context.androidFormat ?? defaultFormat).rawValue
            if let flavor = CLIValues.trimmedNonEmpty(context.androidFlavor) {
                external["flavor"] = flavor
            }
            internalParameters["versionName"] = try required(context.version, "the version name")
            internalParameters["versionCode"] = try required(context.buildNumber, "the version code")
            internalParameters["buildType"] = try required(context.metadata["gradle_build_type"], "the Gradle build type")
            internalParameters["gradleTask"] = try required(context.metadata["gradle_task"], "the Gradle task")
            internalParameters["signing"] = context.androidSigningConfig != nil ? "match" : "gradle"
        }
        if let releaseTag = context.releaseTagName {
            internalParameters["releaseTag"] = releaseTag
        }

        return BuildProvenance(
            buildType: buildType,
            subjects: subjects,
            externalParameters: external,
            internalParameters: internalParameters,
            source: environment.source,
            tool: .init(version: appitool.configuration.version, executableSHA256: executableSHA256),
            prebuiltFiles: context.prebuiltFiles,
            run: .init(
                builderId: environment.builderId,
                invocationId: environment.invocationId,
                startedOn: context.startTime,
                finishedOn: finishedOn
            )
        )
    }

    /// SHA-256 of the running appitool executable, or nil if it cannot be read.
    static func executableSHA256() -> String? {
        guard let url = Foundation.Bundle.main.executableURL else {
            return nil
        }
        return try? BuildProvenance.sha256(of: url.resolvingSymlinksInPath())
    }
}
