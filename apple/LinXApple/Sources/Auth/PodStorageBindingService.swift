import Foundation
import UndefinedsModels

struct PodStorageBindingDiscovery: Equatable, Sendable {
    let candidates: [String]
    let selection: FilesStorageSelectionResult
}

@MainActor
struct PodStorageBindingService {
    private let authProvider: PodSPARQLAuthProviding
    private let transport: PodHTTPTransport
    private let requestTimeout: TimeInterval

    init(
        authProvider: PodSPARQLAuthProviding,
        transport: PodHTTPTransport = .shared,
        requestTimeout: TimeInterval = AppConstants.podRequestTimeout
    ) {
        self.authProvider = authProvider
        self.transport = transport
        self.requestTimeout = requestTimeout
    }

    func discover(
        webID: String,
        selectedPodRootURI: String?,
        selectedByServiceProvider: Bool
    ) async throws -> PodStorageBindingDiscovery {
        let profile = try await readProfile(webID: webID, retriedAuthorization: false)
        let candidates = FilesContractURI.storageURIs(in: profile, profileURI: profileDocumentURI(webID))
        return PodStorageBindingDiscovery(
            candidates: candidates,
            selection: FilesContractURI.selectStorageBinding(
                solidStorageURIs: candidates,
                selectedPodRootURI: selectedPodRootURI,
                selectedByServiceProvider: selectedByServiceProvider
            )
        )
    }

    private func readProfile(webID: String, retriedAuthorization: Bool) async throws -> String {
        guard let profileURL = URL(string: profileDocumentURI(webID)),
              ["http", "https"].contains(profileURL.scheme?.lowercased() ?? "")
        else { throw LinxAppError.missingWebID }

        let credential = try await authProvider.podAccessCredential(forceRefresh: retriedAuthorization)
        var request = URLRequest(url: profileURL, timeoutInterval: requestTimeout)
        request.httpMethod = "GET"
        request.setValue(
            "text/turtle, application/n-triples;q=0.9, application/ld+json;q=0.8",
            forHTTPHeaderField: "Accept"
        )
        request.setValue("\(credential.scheme) \(credential.value)", forHTTPHeaderField: "Authorization")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await transport.data(request)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw LinxAppError.authFailed("Unable to read the WebID storage binding: \(error.localizedDescription)")
        }
        guard let http = response as? HTTPURLResponse else {
            return String(decoding: data, as: UTF8.self)
        }
        if http.statusCode == 401, retriedAuthorization == false {
            return try await readProfile(webID: webID, retriedAuthorization: true)
        }
        if http.statusCode == 401 {
            authProvider.expireSession(message: AppConstants.loginExpiredMessage)
            throw PodFileError.unauthorized
        }
        guard 200 ..< 300 ~= http.statusCode else {
            let detail = String(decoding: data.prefix(300), as: UTF8.self)
            throw LinxAppError.authFailed(
                "Unable to read the WebID storage binding (\(http.statusCode)). \(detail)"
            )
        }
        return String(decoding: data, as: UTF8.self)
    }

    private func profileDocumentURI(_ webID: String) -> String {
        guard var components = URLComponents(string: webID) else { return webID }
        components.fragment = nil
        return components.url?.absoluteString ?? webID
    }
}
