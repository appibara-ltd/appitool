import Testing
import Foundation
import HTTPTypes
import OpenAPIRuntime
@testable import appitool
import GoogleServices
import GooglePlayStoreAPI
import GooglePlayReportingAPI
import GooglePlayGamesConfigurationAPI
import GooglePlayIntegrityAPI
import GooglePlayCustomAppAPI
import GooglePlayGamesManagementAPI

@Suite("GooglePlayService Tests")
struct GooglePlayServiceTests {

    private var sampleServiceAccountJSON: String {
        let escapedKey = TestCredentials.rsaKeyPEM.replacingOccurrences(of: "\n", with: "\\n")
        return """
        {
          "type": "service_account",
          "project_id": "test-project-123",
          "private_key_id": "key_id_abc",
          "private_key": "\(escapedKey)",
          "client_email": "test-sa@test-project-123.iam.gserviceaccount.com",
          "client_id": "1122334455",
          "auth_uri": "https://accounts.google.com/o/oauth2/auth",
          "token_uri": "https://oauth2.googleapis.com/token",
          "auth_provider_x509_cert_url": "https://www.googleapis.com/oauth2/v1/certs",
          "client_x509_cert_url": "https://www.googleapis.com/robot/v1/metadata/x509/test"
        }
        """
    }

    final class MockTransport: ClientTransport, @unchecked Sendable {
        var lastRequest: HTTPRequest?
        var lastOperationID: String?
        var statusCode: HTTPResponse.Status
        var responseBody: Data?

        init(statusCode: HTTPResponse.Status = .ok, responseBody: Data? = "{}".data(using: .utf8)) {
            self.statusCode = statusCode
            self.responseBody = responseBody
        }

        func send(
            _ request: HTTPRequest,
            body: HTTPBody?,
            baseURL: URL,
            operationID: String
        ) async throws -> (HTTPResponse, HTTPBody?) {
            self.lastRequest = request
            self.lastOperationID = operationID

            let response = HTTPResponse(status: statusCode)
            let outBody = responseBody.map { HTTPBody($0) }
            return (response, outBody)
        }
    }

    @Test("Initializes GooglePlayService with raw Service Account JSON for all 6 Google Play APIs")
    func initWithRawJSON() throws {
        let mockTransport = MockTransport()
        let service = try GooglePlayService(
            key: sampleServiceAccountJSON,
            transport: mockTransport
        )

        #expect(service.client is GooglePlayStoreAPI.Client)
        #expect(service.reporting is GooglePlayReportingAPI.Client)
        #expect(service.games is GooglePlayGamesConfigurationAPI.Client)
        #expect(service.integrity is GooglePlayIntegrityAPI.Client)
        #expect(service.customApps is GooglePlayCustomAppAPI.Client)
        #expect(service.gamesManagement is GooglePlayGamesManagementAPI.Client)
    }

    @Test("Initializes GooglePlayService with a Service Account JSON file path")
    func initWithFilePath() throws {
        let tempFile = FileManager.default.temporaryDirectory.appendingPathComponent("sa_\(UUID().uuidString).json")
        try sampleServiceAccountJSON.write(to: tempFile, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: tempFile) }

        let mockTransport = MockTransport()
        let service = try GooglePlayService(
            key: tempFile.path,
            transport: mockTransport
        )

        #expect(service.client is GooglePlayStoreAPI.Client)
        #expect(service.reporting is GooglePlayReportingAPI.Client)
        #expect(service.games is GooglePlayGamesConfigurationAPI.Client)
        #expect(service.integrity is GooglePlayIntegrityAPI.Client)
        #expect(service.customApps is GooglePlayCustomAppAPI.Client)
        #expect(service.gamesManagement is GooglePlayGamesManagementAPI.Client)
    }

    @Test("Initializes GooglePlayService with Base64-encoded Service Account JSON")
    func initWithBase64JSON() throws {
        let base64 = Data(sampleServiceAccountJSON.utf8).base64EncodedString()
        let mockTransport = MockTransport()
        let service = try GooglePlayService(
            key: base64,
            transport: mockTransport
        )

        #expect(service.client is GooglePlayStoreAPI.Client)
        #expect(service.reporting is GooglePlayReportingAPI.Client)
        #expect(service.games is GooglePlayGamesConfigurationAPI.Client)
        #expect(service.integrity is GooglePlayIntegrityAPI.Client)
        #expect(service.customApps is GooglePlayCustomAppAPI.Client)
        #expect(service.gamesManagement is GooglePlayGamesManagementAPI.Client)
    }

    @Test("Initialization fails and throws when given invalid key data")
    func initFailsWithInvalidKey() {
        let mockTransport = MockTransport()
        #expect(throws: Error.self) {
            _ = try GooglePlayService(
                key: "CORRUPT_KEY_DATA",
                transport: mockTransport
            )
        }
    }
}
