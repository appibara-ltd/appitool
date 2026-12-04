import Foundation

/// What an SLSA provenance predicate must say, checked after its Sigstore signature verifies:
/// `buildDefinition.buildType` and string-valued `buildDefinition.externalParameters`.
///
/// For appitool's own build types (https://appitool.appibara.com/buildtypes/ios/v1 and
/// …/android/v1), external parameters the spec does not define are rejected, as the specs require.
struct ProvenanceExpectations: Equatable, Sendable {
    static let appitoolIOSBuildType = "https://appitool.appibara.com/buildtypes/ios/v1"
    static let appitoolAndroidBuildType = "https://appitool.appibara.com/buildtypes/android/v1"

    /// The external parameters each appitool build type defines (its spec's "External parameters").
    static let appitoolExternalParameters: [String: Set<String>] = [
        appitoolIOSBuildType: ["command", "distribution", "bundleId", "scheme", "configuration", "source"],
        appitoolAndroidBuildType: ["command", "distribution", "packageName", "format", "flavor", "source"],
    ]

    enum ResolutionError: LocalizedError, Equatable, Sendable {
        case bundleIdAndPackageName
        case buildTypeConflict(option: String, buildType: String)
        case distributionNeedsAppitoolBuildType
        case invalidBuildType(String)

        var errorDescription: String? {
            switch self {
            case .bundleIdAndPackageName:
                return "--bundle-id (iOS) and --package-name (Android) cannot be combined."
            case .buildTypeConflict(let option, let buildType):
                return "\(option) needs the matching appitool build type, not '\(buildType)'."
            case .distributionNeedsAppitoolBuildType:
                return "--distribution needs an appitool build type: pass --bundle-id, --package-name, or --build-type \(ProvenanceExpectations.appitoolIOSBuildType) (or …/android/v1)."
            case .invalidBuildType(let value):
                return "--build-type must be an absolute URI, got '\(value)'."
            }
        }
    }

    /// The build type `buildDefinition.buildType` must equal.
    let buildType: String
    /// External parameters that must be present with exactly these string values.
    let externalParameters: [String: String]

    /// Resolves `appitool attestation verify`'s provenance options. Returns `nil` when none is set. `--bundle-id`
    /// implies the appitool iOS build type and `--package-name` the Android one.
    static func resolve(
        buildType: String?, bundleId: String?, packageName: String?, distribution: String?
    ) throws(ResolutionError) -> ProvenanceExpectations? {
        if bundleId != nil, packageName != nil {
            throw .bundleIdAndPackageName
        }
        if let buildType {
            guard let url = URL(string: buildType), let scheme = url.scheme, !scheme.isEmpty, url.host != nil else {
                throw .invalidBuildType(buildType)
            }
        }
        var resolvedBuildType = buildType
        var parameters: [String: String] = [:]
        if let bundleId {
            if let buildType, buildType != appitoolIOSBuildType {
                throw .buildTypeConflict(option: "--bundle-id", buildType: buildType)
            }
            resolvedBuildType = appitoolIOSBuildType
            parameters["bundleId"] = bundleId
        }
        if let packageName {
            if let buildType, buildType != appitoolAndroidBuildType {
                throw .buildTypeConflict(option: "--package-name", buildType: buildType)
            }
            resolvedBuildType = appitoolAndroidBuildType
            parameters["packageName"] = packageName
        }
        if let distribution {
            guard let resolvedBuildType, appitoolExternalParameters[resolvedBuildType] != nil else {
                throw .distributionNeedsAppitoolBuildType
            }
            parameters["distribution"] = distribution
        }
        guard let resolvedBuildType else {
            return nil
        }
        return ProvenanceExpectations(buildType: resolvedBuildType, externalParameters: parameters)
    }

    /// Returns why the SLSA provenance predicate (as JSON) does not meet the expectations, or `nil`
    /// when it does. A missing or malformed predicate never meets them.
    func mismatch(predicateJSON: Data?) -> String? {
        guard let predicateJSON,
              let predicate = try? JSONSerialization.jsonObject(with: predicateJSON) as? [String: Any],
              let definition = predicate["buildDefinition"] as? [String: Any] else {
            return "the provenance has no buildDefinition"
        }
        let actualBuildType = definition["buildType"] as? String
        guard actualBuildType == buildType else {
            return "build type \(actualBuildType.map { "'\($0)'" } ?? "missing") is not '\(buildType)'"
        }
        let external: [String: Any]
        switch definition["externalParameters"] {
        case nil:
            external = [:]
        case let object as [String: Any]:
            external = object
        default:
            return "externalParameters is not an object"
        }
        for (name, expected) in externalParameters.sorted(by: { $0.key < $1.key }) {
            guard let actual = external[name] as? String else {
                return "external parameter '\(name)' is missing or not a string, expected '\(expected)'"
            }
            guard actual == expected else {
                return "external parameter '\(name)' is '\(actual)', expected '\(expected)'"
            }
        }
        if let known = Self.appitoolExternalParameters[buildType] {
            let unknown = Set(external.keys).subtracting(known)
            guard unknown.isEmpty else {
                return "unknown external parameter(s) \(unknown.sorted().joined(separator: ", ")) for \(buildType)"
            }
        }
        return nil
    }
}
