import Foundation
import OSLog

@MainActor
final class PodSPARQLClient {
    private let httpClient: AuthenticatedPodHTTPClient
    private let requestTimeout: TimeInterval

    convenience init(
        authController: AuthSessionController,
        transport: PodHTTPTransport = .shared,
        requestTimeout: TimeInterval = AppConstants.podRequestTimeout
    ) {
        self.init(
            httpClient: AuthenticatedPodHTTPClient(
                authController: authController,
                transport: transport,
                requestTimeout: requestTimeout
            ),
            requestTimeout: requestTimeout
        )
    }

    convenience init(
        authProvider: PodSPARQLAuthProviding,
        podRootURL: URL? = nil,
        transport: PodHTTPTransport = .shared,
        requestTimeout: TimeInterval = AppConstants.podRequestTimeout
    ) {
        let provider: AuthenticatedPodHTTPClient.PodRootProvider = {
            guard let podRootURL else { throw PodFileError.outsidePod }
            return podRootURL
        }
        self.init(
            httpClient: AuthenticatedPodHTTPClient(
                authProvider: authProvider,
                podRootProvider: provider,
                transport: transport,
                requestTimeout: requestTimeout
            ),
            requestTimeout: requestTimeout
        )
    }

    init(httpClient: AuthenticatedPodHTTPClient, requestTimeout: TimeInterval = AppConstants.podRequestTimeout) {
        self.httpClient = httpClient
        self.requestTimeout = requestTimeout
    }

    func head(_ url: URL) async throws -> Bool {
        var request = URLRequest(url: url, timeoutInterval: requestTimeout)
        request.httpMethod = "HEAD"

        let response = try await send(request)
        if 200 ..< 300 ~= response.statusCode { return true }
        if response.statusCode == 404 { return false }
        throw Self.legacyHTTPError(status: response.statusCode, data: response.data, operation: "HEAD")
    }

    func putContainer(_ url: URL) async throws {
        var request = URLRequest(url: url, timeoutInterval: requestTimeout)
        request.httpMethod = "PUT"
        request.setValue("text/turtle", forHTTPHeaderField: "Content-Type")
        request.setValue("<http://www.w3.org/ns/ldp#BasicContainer>; rel=\"type\"", forHTTPHeaderField: "Link")
        request.httpBody = Data("<> a <http://www.w3.org/ns/ldp#BasicContainer> .".utf8)
        _ = try await expectSuccess(for: request)
    }

    func putResource(_ url: URL, turtle: String) async throws {
        var request = URLRequest(url: url, timeoutInterval: requestTimeout)
        request.httpMethod = "PUT"
        request.setValue("text/turtle", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(turtle.utf8)
        _ = try await expectSuccess(for: request)
    }

    func patch(_ url: URL, sparql: String) async throws {
        var request = URLRequest(url: url, timeoutInterval: requestTimeout)
        request.httpMethod = "PATCH"
        request.setValue("application/sparql-update", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(sparql.utf8)
        _ = try await expectSuccess(for: request)
    }

    func query(endpoint: URL, sparql: String) async throws -> SPARQLQueryResponse {
        var request = URLRequest(url: endpoint, timeoutInterval: requestTimeout)
        request.httpMethod = "POST"
        request.setValue("application/sparql-query", forHTTPHeaderField: "Content-Type")
        request.setValue("application/sparql-results+json", forHTTPHeaderField: "Accept")
        request.httpBody = Data(sparql.utf8)

        let data = try await expectSuccess(for: request)
        do {
            return try JSONDecoder().decode(SPARQLQueryResponse.self, from: data)
        } catch {
            LinxDiagnostics.podNetwork.error("SPARQL decode failed bytes=\(data.count, privacy: .public) host=\(endpoint.host ?? "-", privacy: .private) path=\(endpoint.path, privacy: .private) urlHash=\(LinxDiagnostics.fingerprint(url: endpoint), privacy: .public) errorHash=\(LinxDiagnostics.fingerprint(error.localizedDescription), privacy: .public)")
            throw error
        }
    }

    private func expectSuccess(for request: URLRequest) async throws -> Data {
        let response = try await send(request)
        guard 200 ..< 300 ~= response.statusCode else {
            throw Self.legacyHTTPError(
                status: response.statusCode,
                data: response.data,
                operation: request.httpMethod ?? "request"
            )
        }
        return response.data
    }

    private func send(_ request: URLRequest) async throws -> AuthenticatedPodHTTPResponse {
        do {
            return try await httpClient.send(request)
        } catch let error as PodFileError {
            switch error {
            case .unauthorized:
                throw LinxAppError.authFailed(AppConstants.loginExpiredMessage)
            case .timeout:
                throw LinxAppError.requestTimedOut("Pod request timed out. Check your connection and try again.")
            case .cancelled:
                throw CancellationError()
            default:
                throw LinxAppError.podWriteFailed(error.localizedDescription)
            }
        }
    }

    private nonisolated static func legacyHTTPError(status: Int, data: Data, operation: String) -> LinxAppError {
        let detail = String(data: data, encoding: .utf8)
            ?? HTTPURLResponse.localizedString(forStatusCode: status)
        return .podWriteFailed("Pod \(operation) request failed (\(status)): \(detail)")
    }
}
