import Foundation

/// The GitHub Actions values `appitool flow --attest` needs: the OIDC token request (for the
/// Sigstore signing certificate) and the run's identity (for the provenance statement).
///
/// Resolved once by the flow commands from the environment GitHub Actions sets; the flow only
/// receives this value.
struct GitHubActionsAttestationEnvironment: Sendable, Equatable {
    /// The variables `resolve(environment:)` reads, all set by GitHub Actions.
    static let variables = [
        "ACTIONS_ID_TOKEN_REQUEST_URL", "ACTIONS_ID_TOKEN_REQUEST_TOKEN",
        "GITHUB_SERVER_URL", "GITHUB_REPOSITORY", "GITHUB_REF", "GITHUB_SHA",
        "GITHUB_WORKFLOW_REF", "GITHUB_RUN_ID", "GITHUB_RUN_ATTEMPT",
    ]

    struct MissingVariablesError: LocalizedError, Equatable, Sendable {
        let missing: [String]

        var errorDescription: String? {
            let list = missing.joined(separator: ", ")
            if missing.contains(where: { $0.hasPrefix("ACTIONS_ID_TOKEN_REQUEST_") }) {
                return "--attest needs a GitHub Actions job with `permissions: id-token: write` (missing \(list))."
            }
            return "--attest needs to run in GitHub Actions (missing \(list))."
        }
    }

    /// Where to request the job's OIDC token.
    let tokenRequestURL: String
    /// Bearer token for the OIDC token request.
    let tokenRequestToken: String
    /// e.g. `https://github.com`.
    let serverURL: String
    /// `owner/name`.
    let repository: String
    /// e.g. `refs/tags/v1.2.0`.
    let ref: String
    /// Full commit SHA.
    let sha: String
    /// `owner/name/.github/workflows/<file>@<ref>`.
    let workflowRef: String
    let runId: String
    let runAttempt: String

    static func resolve(environment: [String: String]) throws(MissingVariablesError) -> GitHubActionsAttestationEnvironment {
        func value(_ name: String) -> String? {
            guard let raw = environment[name]?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
                return nil
            }
            return raw
        }
        guard let tokenRequestURL = value("ACTIONS_ID_TOKEN_REQUEST_URL"),
              let tokenRequestToken = value("ACTIONS_ID_TOKEN_REQUEST_TOKEN"),
              let serverURL = value("GITHUB_SERVER_URL"),
              let repository = value("GITHUB_REPOSITORY"),
              let ref = value("GITHUB_REF"),
              let sha = value("GITHUB_SHA"),
              let workflowRef = value("GITHUB_WORKFLOW_REF"),
              let runId = value("GITHUB_RUN_ID"),
              let runAttempt = value("GITHUB_RUN_ATTEMPT") else {
            throw MissingVariablesError(missing: variables.filter { value($0) == nil })
        }
        return GitHubActionsAttestationEnvironment(
            tokenRequestURL: tokenRequestURL, tokenRequestToken: tokenRequestToken, serverURL: serverURL,
            repository: repository, ref: ref, sha: sha, workflowRef: workflowRef, runId: runId, runAttempt: runAttempt
        )
    }

    private var server: String { serverURL.hasSuffix("/") ? String(serverURL.dropLast()) : serverURL }

    /// The built source: `https://github.com/owner/name` at `ref` and `sha`.
    var source: BuildProvenance.Source {
        BuildProvenance.Source(repository: "\(server)/\(repository)", ref: ref, commit: sha)
    }

    /// `runDetails.builder.id`: the workflow, as in the signing certificate,
    /// e.g. `https://github.com/owner/name/.github/workflows/release.yml@refs/tags/v1.2.0`.
    var builderId: String { "\(server)/\(workflowRef)" }

    /// The run URL with its attempt.
    var invocationId: String { "\(server)/\(repository)/actions/runs/\(runId)/attempts/\(runAttempt)" }
}
