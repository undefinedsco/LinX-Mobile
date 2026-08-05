import Foundation
import OSLog

@MainActor
protocol PodSPARQLAuthProviding: AnyObject {
    func accessToken(forceRefresh: Bool) async throws -> String
    func podAccessCredential(forceRefresh: Bool) async throws -> PodAccessCredential
    func expireSession(message: String)
}

extension PodSPARQLAuthProviding {
    func podAccessCredential(forceRefresh: Bool) async throws -> PodAccessCredential {
        PodAccessCredential(value: try await accessToken(forceRefresh: forceRefresh))
    }
}

extension AuthSessionController: PodSPARQLAuthProviding {}

struct PodHTTPTransport: Sendable {
    let data: @Sendable (URLRequest) async throws -> (Data, URLResponse)
    let uploadFile: @Sendable (URLRequest, URL) async throws -> (Data, URLResponse)
    let downloadFile: @Sendable (URLRequest) async throws -> (URL, URLResponse)

    init(_ data: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse)) {
        self.data = data
        self.uploadFile = { request, fileURL in
            var request = request
            request.httpBody = try Data(contentsOf: fileURL, options: .mappedIfSafe)
            return try await data(request)
        }
        self.downloadFile = { request in
            let (body, response) = try await data(request)
            let temporaryURL = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString, isDirectory: false)
            try body.write(to: temporaryURL, options: .atomic)
            return (temporaryURL, response)
        }
    }

    init(
        data: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse),
        uploadFile: @escaping @Sendable (URLRequest, URL) async throws -> (Data, URLResponse)
    ) {
        self.init(
            data: data,
            uploadFile: uploadFile,
            downloadFile: { request in
                let (body, response) = try await data(request)
                let temporaryURL = FileManager.default.temporaryDirectory
                    .appendingPathComponent(UUID().uuidString, isDirectory: false)
                try body.write(to: temporaryURL, options: .atomic)
                return (temporaryURL, response)
            }
        )
    }

    init(
        data: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse),
        uploadFile: @escaping @Sendable (URLRequest, URL) async throws -> (Data, URLResponse),
        downloadFile: @escaping @Sendable (URLRequest) async throws -> (URL, URLResponse)
    ) {
        self.data = data
        self.uploadFile = uploadFile
        self.downloadFile = downloadFile
    }

    static let shared = PodHTTPTransport(
        data: { request in
            try await PodHTTPURLSession.shared.data(for: request)
        },
        uploadFile: { request, fileURL in
            try await PodHTTPURLSession.shared.upload(for: request, fromFile: fileURL)
        },
        downloadFile: { request in
            let (downloadedURL, response) = try await PodHTTPURLSession.shared.download(for: request)
            let stagedURL = FileManager.default.temporaryDirectory
                .appendingPathComponent(UUID().uuidString, isDirectory: false)
            try FileManager.default.moveItem(at: downloadedURL, to: stagedURL)
            return (stagedURL, response)
        }
    )
}

/// Authentication is scoped to one Pod root, so redirects must be surfaced to
/// the repository instead of being followed by URLSession. Otherwise a same-host
/// redirect to a path outside that root could receive the Bearer credential before
/// the client has an opportunity to validate the redirected URL.
final class PodHTTPRedirectBlocker: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

private enum PodHTTPURLSession {
    private static let redirectBlocker = PodHTTPRedirectBlocker()

    static let shared: URLSession = {
        // Pod resources are edited with ETags, so a cached GET/HEAD can both show
        // stale contents and supply the wrong validator for the next mutation.
        // Keep authenticated Pod traffic out of the shared URL cache entirely.
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.httpShouldSetCookies = false
        return URLSession(
            configuration: configuration,
            delegate: redirectBlocker,
            delegateQueue: nil
        )
    }()
}

struct AuthenticatedPodHTTPResponse: Sendable {
    let data: Data
    let statusCode: Int
    let headers: [String: String]
    let url: URL?

    func value(forHTTPHeaderField field: String) -> String? {
        headers.first { key, _ in key.caseInsensitiveCompare(field) == .orderedSame }?.value
    }
}

struct AuthenticatedPodHTTPDownloadResponse: Sendable {
    let fileURL: URL
    let statusCode: Int
    let headers: [String: String]
    let url: URL?

    func value(forHTTPHeaderField field: String) -> String? {
        headers.first { key, _ in key.caseInsensitiveCompare(field) == .orderedSame }?.value
    }
}

@MainActor
final class AuthenticatedPodHTTPClient {
    typealias PodRootProvider = @MainActor () throws -> URL

    private enum RequestScope: Equatable {
        case podResource
        case notificationService
    }

    private let authProvider: PodSPARQLAuthProviding
    private let transport: PodHTTPTransport
    private let requestTimeout: TimeInterval
    private let podRootProvider: PodRootProvider

    convenience init(
        authController: AuthSessionController,
        transport: PodHTTPTransport = .shared,
        requestTimeout: TimeInterval = AppConstants.podRequestTimeout
    ) {
        self.init(
            authProvider: authController,
            podRootProvider: {
                guard let podRootURL = authController.session?.selectedPodRootURL else {
                    throw LinxAppError.notAuthenticated
                }
                return podRootURL
            },
            transport: transport,
            requestTimeout: requestTimeout
        )
    }

    convenience init(
        authProvider: PodSPARQLAuthProviding,
        podRootURL: URL,
        transport: PodHTTPTransport = .shared,
        requestTimeout: TimeInterval = AppConstants.podRequestTimeout
    ) {
        self.init(
            authProvider: authProvider,
            podRootProvider: { podRootURL },
            transport: transport,
            requestTimeout: requestTimeout
        )
    }

    init(
        authProvider: PodSPARQLAuthProviding,
        podRootProvider: @escaping PodRootProvider,
        transport: PodHTTPTransport = .shared,
        requestTimeout: TimeInterval = AppConstants.podRequestTimeout
    ) {
        self.authProvider = authProvider
        self.podRootProvider = podRootProvider
        self.transport = transport
        self.requestTimeout = requestTimeout
    }

    func send(_ request: URLRequest, bodyFileURL: URL? = nil) async throws -> AuthenticatedPodHTTPResponse {
        try await send(
            request,
            bodyFileURL: bodyFileURL,
            hasRetriedAuthorization: false,
            scope: .podResource
        )
    }

    /// Authorizes only the same-origin Solid Notifications endpoint. This is
    /// intentionally narrower than a general same-origin escape from Pod scope.
    func sendNotificationService(
        _ request: URLRequest
    ) async throws -> AuthenticatedPodHTTPResponse {
        try await send(
            request,
            bodyFileURL: nil,
            hasRetriedAuthorization: false,
            scope: .notificationService
        )
    }

    func download(_ request: URLRequest) async throws -> AuthenticatedPodHTTPDownloadResponse {
        try await download(request, hasRetriedAuthorization: false)
    }

    private func send(
        _ request: URLRequest,
        bodyFileURL: URL?,
        hasRetriedAuthorization: Bool,
        scope: RequestScope
    ) async throws -> AuthenticatedPodHTTPResponse {
        try Task.checkCancellation()
        guard let requestURL = request.url else { throw PodFileError.outsidePod }
        let authorizedRequest = try await authorizedRequest(
            from: request,
            hasRetriedAuthorization: hasRetriedAuthorization,
            scope: scope
        )

        let startedAt = Date()
        LinxDiagnostics.podNetwork.info("request start method=\(authorizedRequest.httpMethod ?? "GET", privacy: .public) host=\(requestURL.host ?? "-", privacy: .private) path=\(requestURL.path, privacy: .private) urlHash=\(LinxDiagnostics.fingerprint(url: requestURL), privacy: .public) retried=\(hasRetriedAuthorization, privacy: .public)")

        let data: Data
        let response: URLResponse
        do {
            if let bodyFileURL {
                (data, response) = try await transport.uploadFile(authorizedRequest, bodyFileURL)
            } else {
                (data, response) = try await transport.data(authorizedRequest)
            }
        } catch {
            throw Self.mapTransportError(error)
        }

        guard let httpResponse = response as? HTTPURLResponse else {
            return AuthenticatedPodHTTPResponse(data: data, statusCode: 200, headers: [:], url: response.url)
        }

        let durationMilliseconds = Int(Date().timeIntervalSince(startedAt) * 1_000)
        LinxDiagnostics.podNetwork.info("request response method=\(authorizedRequest.httpMethod ?? "GET", privacy: .public) status=\(httpResponse.statusCode, privacy: .public) bytes=\(data.count, privacy: .public) host=\(requestURL.host ?? "-", privacy: .private) path=\(requestURL.path, privacy: .private) urlHash=\(LinxDiagnostics.fingerprint(url: requestURL), privacy: .public) durationMs=\(durationMilliseconds, privacy: .public) retried=\(hasRetriedAuthorization, privacy: .public)")

        if httpResponse.statusCode == 401 {
            if hasRetriedAuthorization == false {
                return try await send(
                    request,
                    bodyFileURL: bodyFileURL,
                    hasRetriedAuthorization: true,
                    scope: scope
                )
            }

            authProvider.expireSession(message: AppConstants.loginExpiredMessage)
            throw PodFileError.unauthorized
        }

        return AuthenticatedPodHTTPResponse(
            data: data,
            statusCode: httpResponse.statusCode,
            headers: Self.headers(from: httpResponse),
            url: httpResponse.url
        )
    }

    private func download(
        _ request: URLRequest,
        hasRetriedAuthorization: Bool
    ) async throws -> AuthenticatedPodHTTPDownloadResponse {
        try Task.checkCancellation()
        let authorizedRequest = try await authorizedRequest(
            from: request,
            hasRetriedAuthorization: hasRetriedAuthorization,
            scope: .podResource
        )

        let downloadedURL: URL
        let response: URLResponse
        do {
            (downloadedURL, response) = try await transport.downloadFile(authorizedRequest)
        } catch {
            throw Self.mapTransportError(error)
        }

        guard let httpResponse = response as? HTTPURLResponse else {
            return AuthenticatedPodHTTPDownloadResponse(
                fileURL: downloadedURL,
                statusCode: 200,
                headers: [:],
                url: response.url
            )
        }

        if httpResponse.statusCode == 401 {
            try? FileManager.default.removeItem(at: downloadedURL)
            if hasRetriedAuthorization == false {
                return try await download(request, hasRetriedAuthorization: true)
            }

            authProvider.expireSession(message: AppConstants.loginExpiredMessage)
            throw PodFileError.unauthorized
        }

        return AuthenticatedPodHTTPDownloadResponse(
            fileURL: downloadedURL,
            statusCode: httpResponse.statusCode,
            headers: Self.headers(from: httpResponse),
            url: httpResponse.url
        )
    }

    private func authorizedRequest(
        from request: URLRequest,
        hasRetriedAuthorization: Bool,
        scope: RequestScope
    ) async throws -> URLRequest {
        guard let requestURL = request.url else { throw PodFileError.outsidePod }

        // These checks intentionally happen before asking Auth for a credential. A bad
        // request or Destination can therefore never cause a token to be minted or attached.
        let podRootURL = try podRootProvider()
        switch scope {
        case .podResource:
            try PodURLScope.validate(requestURL, within: podRootURL)
        case .notificationService:
            try Self.validateNotificationServiceURL(requestURL, podRootURL: podRootURL)
        }
        if let destinationValue = request.value(forHTTPHeaderField: "Destination") {
            guard scope == .podResource else { throw PodFileError.outsidePod }
            guard let destinationURL = URL(string: destinationValue) else {
                throw PodFileError.outsidePod
            }
            try PodURLScope.validate(destinationURL, within: podRootURL)
        }

        let credential = try await authProvider.podAccessCredential(forceRefresh: hasRetriedAuthorization)
        guard credential.scheme.caseInsensitiveCompare("Bearer") == .orderedSame else {
            throw PodFileError.unsupportedProvider
        }

        var authorizedRequest = request
        authorizedRequest.timeoutInterval = requestTimeout
        authorizedRequest.cachePolicy = .reloadIgnoringLocalCacheData
        authorizedRequest.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        authorizedRequest.setValue("Bearer \(credential.value)", forHTTPHeaderField: "Authorization")
        return authorizedRequest
    }

    private nonisolated static func validateNotificationServiceURL(
        _ requestURL: URL,
        podRootURL: URL
    ) throws {
        guard requestURL.user == nil,
              requestURL.password == nil,
              requestURL.fragment == nil,
              requestURL.scheme?.caseInsensitiveCompare(podRootURL.scheme ?? "") == .orderedSame,
              requestURL.host?.caseInsensitiveCompare(podRootURL.host ?? "") == .orderedSame,
              normalizedPort(requestURL) == normalizedPort(podRootURL),
              requestURL.path.hasPrefix("/.notifications/")
        else { throw PodFileError.outsidePod }
    }

    private nonisolated static func normalizedPort(_ url: URL) -> Int? {
        if let port = url.port { return port }
        switch url.scheme?.lowercased() {
        case "https", "wss": return 443
        case "http", "ws": return 80
        default: return nil
        }
    }

    private nonisolated static func headers(from response: HTTPURLResponse) -> [String: String] {
        var headers: [String: String] = [:]
        for (rawKey, rawValue) in response.allHeaderFields {
            guard let key = rawKey as? String else { continue }
            headers[key] = String(describing: rawValue)
        }
        return headers
    }

    private nonisolated static func mapTransportError(_ error: Error) -> PodFileError {
        if error is CancellationError { return .cancelled }
        guard let urlError = error as? URLError else { return .offline }
        switch urlError.code {
        case .cancelled:
            return .cancelled
        case .timedOut:
            return .timeout
        case .notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost,
             .cannotFindHost, .dnsLookupFailed, .internationalRoamingOff,
             .callIsActive, .dataNotAllowed:
            return .offline
        default:
            return .offline
        }
    }
}
