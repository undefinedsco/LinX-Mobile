import AppAuth
import Foundation
import OSLog
import UIKit
import UndefinedsModels

@MainActor
protocol AuthSessionStoring: AnyObject {
    func saveAuthState(_ data: Data) throws
    func loadAuthState() throws -> Data?
    func saveSessionMetadata(_ metadata: StoredAuthSessionMetadata) throws
    func loadSessionMetadata() throws -> StoredAuthSessionMetadata?
    func saveRegisteredClientID(_ clientID: String) throws
    func loadRegisteredClientID() throws -> String?
    func clearSession()
    func clearAll()
}

extension KeychainSessionStore: AuthSessionStoring {}

@MainActor
final class AuthSessionController: ObservableObject {
    typealias DiscoveryHandler = @MainActor () async throws -> OIDCDiscoveryDocument
    typealias DynamicRegistrationHandler = @MainActor (OIDServiceConfiguration) async throws -> String
    typealias PresenterProvider = @MainActor () throws -> UIViewController
    typealias AuthorizationPresenter = @MainActor (OIDAuthorizationRequest, UIViewController) async throws -> OIDAuthState
    typealias StorageDiscoveryHandler = @MainActor (String, String?, Bool) async throws -> PodStorageBindingDiscovery
    typealias AccessTokenCompletion = (String?, Error?) -> Void
    typealias AccessTokenAction = @MainActor (OIDAuthState, Bool, @escaping AccessTokenCompletion) -> Void

    @Published private(set) var phase: LinxLaunchPhase = .launching
    @Published private(set) var session: AuthenticatedSessionSnapshot?
    @Published var lastErrorMessage: String?

    private let discoverOIDC: DiscoveryHandler
    private let registerDynamicClient: DynamicRegistrationHandler
    private let keychain: AuthSessionStoring
    private let presenterProvider: PresenterProvider
    private let authorizationPresenter: AuthorizationPresenter?
    private let accessTokenAction: AccessTokenAction
    private let storageDiscoveryHandler: StorageDiscoveryHandler?

    private var authState: OIDAuthState?
    private var currentAuthorizationFlow: OIDExternalUserAgentSession?
    private var currentAuthorizationContinuation: CheckedContinuation<Void, Error>?
    private var completedAuthorizationState: OIDAuthState?
    private var tokenRequestTask: Task<String, Error>?
    private var tokenRequestForceRefresh = false
    private var tokenRequestID: UUID?
    private var tokenRequestContinuation: ThrowingContinuationBox<String>?

    init(
        discoverOIDC: @escaping DiscoveryHandler = { try await OIDCDiscoveryClient().discover() },
        registerDynamicClient: @escaping DynamicRegistrationHandler = { configuration in
            try await DynamicClientRegistrar().registerClient(configuration: configuration)
        },
        keychain: AuthSessionStoring = KeychainSessionStore(),
        presenterProvider: @escaping PresenterProvider = {
            guard let presenter = UIApplication.linxTopViewController() else {
                throw LinxAppError.missingPresenter
            }
            return presenter
        },
        authorizationPresenter: AuthorizationPresenter? = nil,
        accessTokenAction: AccessTokenAction? = nil,
        storageDiscoveryHandler: StorageDiscoveryHandler? = nil
    ) {
        self.discoverOIDC = discoverOIDC
        self.registerDynamicClient = registerDynamicClient
        self.keychain = keychain
        self.presenterProvider = presenterProvider
        self.authorizationPresenter = authorizationPresenter
        self.storageDiscoveryHandler = storageDiscoveryHandler
        self.accessTokenAction = accessTokenAction ?? { authState, _, completion in
            authState.performAction { accessToken, _, error in
                completion(accessToken, error)
            }
        }
    }

    var isAuthenticated: Bool {
        phase == .authenticated && session?.selectedPodRootURI != nil
    }

    func restore() async {
        do {
            guard
                let authStateData = try keychain.loadAuthState(),
                let metadata = try keychain.loadSessionMetadata()
            else {
                phase = .unauthenticated
                return
            }

            guard let authState = try NSKeyedUnarchiver.unarchivedObject(ofClass: OIDAuthState.self, from: authStateData) else {
                keychain.clearSession()
                phase = .unauthenticated
                lastErrorMessage = AppConstants.loginExpiredMessage
                return
            }

            guard Self.hasUsableRefreshToken(authState) else {
                LinxDiagnostics.auth.error("restore rejected persisted auth state without refresh token webIDHash=\(LinxDiagnostics.fingerprint(metadata.webID), privacy: .public)")
                keychain.clearSession()
                self.authState = nil
                session = nil
                phase = .unauthenticated
                lastErrorMessage = AppConstants.loginExpiredMessage
                return
            }

            self.authState = authState
            session = AuthenticatedSessionSnapshot(
                webID: metadata.webID,
                clientID: metadata.clientID,
                issuer: metadata.issuer ?? AppConstants.issuerURL.absoluteString,
                storageCandidates: metadata.storageCandidates ?? [],
                selectedPodRootURI: metadata.selectedPodRootURI,
                storageBindingSource: metadata.storageBindingSource
            )
            phase = .selectingStorage
            await resolveStorageBinding()
            LinxDiagnostics.auth.info("restore succeeded webIDHash=\(LinxDiagnostics.fingerprint(metadata.webID), privacy: .public)")
        } catch {
            LinxDiagnostics.auth.error("restore failed error=\(error.localizedDescription, privacy: .private) errorHash=\(LinxDiagnostics.fingerprint(error.localizedDescription), privacy: .public)")
            keychain.clearSession()
            phase = .unauthenticated
            lastErrorMessage = error.localizedDescription
        }
    }

    func login() async {
        guard phase != .authenticating else { return }

        do {
            phase = .authenticating
            lastErrorMessage = nil

            let discovery = try await discoverOIDC()
            let configuration = discovery.serviceConfiguration
            let clientID = try await clientID(for: configuration)
            let presenter = try presenterProvider()
            let request = PKCECoordinator.makeAuthorizationRequest(configuration: configuration, clientID: clientID)

            let authState = try await authorize(request: request, presenter: presenter)

            guard Self.hasUsableRefreshToken(authState) else {
                LinxDiagnostics.auth.error("login rejected auth state without refresh token")
                keychain.clearAll()
                throw LinxAppError.authFailed(AppConstants.loginExpiredMessage)
            }

            guard let idToken = authState.lastTokenResponse?.idToken else {
                throw LinxAppError.invalidIDToken
            }

            let webID = try JWTUtilities.extractWebID(fromIDToken: idToken)
            self.authState = authState
            session = AuthenticatedSessionSnapshot(
                webID: webID,
                clientID: clientID,
                issuer: discovery.issuer.absoluteString
            )
            try persistCurrentState(webID: webID, clientID: clientID)
            phase = .selectingStorage
            await resolveStorageBinding()
            LinxDiagnostics.auth.info("login succeeded webIDHash=\(LinxDiagnostics.fingerprint(webID), privacy: .public)")
        } catch {
            failLogin(with: error)
        }
    }

    func logout() {
        cancelAuthorizationFlow()
        cancelTokenRequest()
        authState = nil
        session = nil
        keychain.clearAll()
        phase = .unauthenticated
        lastErrorMessage = nil
    }

    func expireSession(message: String = AppConstants.loginExpiredMessage) {
        cancelAuthorizationFlow()
        cancelTokenRequest()
        authState = nil
        session = nil
        keychain.clearSession()
        phase = .unauthenticated
        lastErrorMessage = message
    }

    func retryStorageDiscovery() async {
        guard authState != nil, session != nil else {
            expireSession()
            return
        }
        lastErrorMessage = nil
        phase = .selectingStorage
        await resolveStorageBinding()
    }

    func selectStorage(_ storageURI: String) {
        guard let snapshot = session else { return }
        switch FilesContractURI.selectStorageBinding(
            solidStorageURIs: snapshot.storageCandidates,
            selectedPodRootURI: storageURI,
            selectedByServiceProvider: true
        ) {
        case .selected(let binding):
            session = AuthenticatedSessionSnapshot(
                webID: snapshot.webID,
                clientID: snapshot.clientID,
                issuer: snapshot.issuer,
                storageCandidates: snapshot.storageCandidates,
                selectedPodRootURI: binding.rootUri,
                storageBindingSource: binding.source
            )
            do {
                try persistCurrentState(webID: snapshot.webID, clientID: snapshot.clientID)
                lastErrorMessage = nil
                phase = .authenticated
            } catch {
                lastErrorMessage = error.localizedDescription
                phase = .selectingStorage
            }
        case .failure:
            lastErrorMessage = "The selected storage is no longer bound to this WebID."
            phase = .selectingStorage
        }
    }

    func handleRedirect(url: URL) {
        guard let currentAuthorizationFlow else { return }
        if currentAuthorizationFlow.resumeExternalUserAgentFlow(with: url) {
            self.currentAuthorizationFlow = nil
        }
    }

    func accessToken(forceRefresh: Bool = false) async throws -> String {
        guard let authState, let snapshot = session else {
            throw LinxAppError.notAuthenticated
        }

        guard Self.hasUsableRefreshToken(authState) else {
            LinxDiagnostics.auth.error("access token request rejected auth state without refresh token webIDHash=\(LinxDiagnostics.fingerprint(snapshot.webID), privacy: .public)")
            let error = LinxAppError.authFailed(AppConstants.loginExpiredMessage)
            expireSession(message: AppConstants.loginExpiredMessage)
            throw error
        }

        if let tokenRequestTask {
            if tokenRequestForceRefresh || forceRefresh == false {
                LinxDiagnostics.auth.debug("access token request joined forceRefresh=\(forceRefresh, privacy: .public) activeForceRefresh=\(self.tokenRequestForceRefresh, privacy: .public) webIDHash=\(LinxDiagnostics.fingerprint(snapshot.webID), privacy: .public)")
                return try await tokenRequestTask.value
            }

            LinxDiagnostics.auth.debug("access token force refresh superseded active non-refresh request webIDHash=\(LinxDiagnostics.fingerprint(snapshot.webID), privacy: .public)")
            cancelTokenRequest()
        }

        let requestID = UUID()
        tokenRequestID = requestID
        tokenRequestForceRefresh = forceRefresh
        let task = Task { @MainActor in
            try await self.performAccessTokenRequest(
                authState: authState,
                snapshot: snapshot,
                forceRefresh: forceRefresh,
                requestID: requestID
            )
        }
        tokenRequestTask = task

        do {
            let token = try await task.value
            clearTokenRequestIfCurrent(requestID)
            return token
        } catch {
            clearTokenRequestIfCurrent(requestID)
            throw error
        }
    }

    func podAccessCredential(forceRefresh: Bool = false) async throws -> PodAccessCredential {
        let token = try await accessToken(forceRefresh: forceRefresh)
        guard let scheme = authState?.lastTokenResponse?.tokenType,
              scheme.caseInsensitiveCompare("Bearer") == .orderedSame
        else {
            throw PodFileError.unsupportedProvider
        }
        return PodAccessCredential(scheme: scheme, value: token)
    }

    private func performAccessTokenRequest(
        authState: OIDAuthState,
        snapshot: AuthenticatedSessionSnapshot,
        forceRefresh: Bool,
        requestID: UUID
    ) async throws -> String {
        guard isCurrentTokenRequest(requestID) else {
            throw CancellationError()
        }

        if forceRefresh {
            authState.setNeedsTokenRefresh()
        }

        return try await withCheckedThrowingContinuation { continuation in
            let continuationBox = ThrowingContinuationBox<String>(continuation)
            tokenRequestContinuation = continuationBox
            let timeoutTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: Self.timeoutNanoseconds(from: AppConstants.tokenRefreshTimeout))
                guard Task.isCancelled == false else { return }
                guard self.isCurrentTokenRequest(requestID) else {
                    continuationBox.resume(throwing: CancellationError())
                    return
                }
                self.tokenRequestContinuation = nil
                continuationBox.resume(throwing: LinxAppError.requestTimedOut("Refreshing your LinX Cloud session timed out. Check your connection and try again."))
            }

            accessTokenAction(authState, forceRefresh) { accessToken, error in
                Task { @MainActor in
                    timeoutTask.cancel()

                    guard self.isCurrentTokenRequest(requestID) else {
                        continuationBox.resume(throwing: CancellationError())
                        return
                    }

                    if let error {
                        guard continuationBox.isPending else { return }
                        let mappedError = Self.mapTokenRefreshError(error)
                        LinxDiagnostics.auth.error("token refresh failed forceRefresh=\(forceRefresh, privacy: .public) webIDHash=\(LinxDiagnostics.fingerprint(snapshot.webID), privacy: .public) error=\(mappedError.localizedDescription, privacy: .private) errorHash=\(LinxDiagnostics.fingerprint(mappedError.localizedDescription), privacy: .public)")
                        self.tokenRequestContinuation = nil
                        continuationBox.resume(throwing: mappedError)
                        self.expireSession(message: mappedError.localizedDescription)
                        return
                    }

                    guard let accessToken else {
                        let error = LinxAppError.authFailed("Token refresh returned no access token.")
                        LinxDiagnostics.auth.error("token refresh returned empty access token forceRefresh=\(forceRefresh, privacy: .public) webIDHash=\(LinxDiagnostics.fingerprint(snapshot.webID), privacy: .public)")
                        self.tokenRequestContinuation = nil
                        continuationBox.resume(throwing: error)
                        self.expireSession(message: error.localizedDescription)
                        return
                    }

                    guard continuationBox.isPending else { return }

                    do {
                        try self.persistCurrentState(webID: snapshot.webID, clientID: snapshot.clientID)
                    } catch {
                        self.lastErrorMessage = error.localizedDescription
                    }

                    self.tokenRequestContinuation = nil
                    continuationBox.resume(returning: accessToken)
                }
            }
        }
    }

    private func isCurrentTokenRequest(_ requestID: UUID) -> Bool {
        tokenRequestID == requestID
    }

    private func clearTokenRequestIfCurrent(_ requestID: UUID) {
        guard tokenRequestID == requestID else { return }
        tokenRequestTask = nil
        tokenRequestContinuation = nil
        tokenRequestForceRefresh = false
        tokenRequestID = nil
    }

    private func cancelTokenRequest() {
        tokenRequestTask?.cancel()
        tokenRequestContinuation?.resume(throwing: CancellationError())
        tokenRequestTask = nil
        tokenRequestContinuation = nil
        tokenRequestForceRefresh = false
        tokenRequestID = nil
    }

    private nonisolated static func timeoutNanoseconds(from seconds: TimeInterval) -> UInt64 {
        UInt64(max(0, seconds) * 1_000_000_000)
    }

    nonisolated static func hasUsableRefreshToken(_ authState: OIDAuthState) -> Bool {
        guard let refreshToken = authState.refreshToken?.trimmingCharacters(in: .whitespacesAndNewlines) else {
            return false
        }
        return refreshToken.isEmpty == false
    }

    nonisolated static func mapTokenRefreshError(_ error: Error) -> Error {
        if isMissingOrInvalidRefreshTokenError(error) {
            return LinxAppError.authFailed(AppConstants.loginExpiredMessage)
        }
        return error
    }

    private nonisolated static func isMissingOrInvalidRefreshTokenError(_ error: Error) -> Bool {
        let nsError = error as NSError
        let values = [
            error.localizedDescription,
            nsError.domain,
            "\(nsError.code)",
        ]
        let normalized = values.joined(separator: " ").lowercased()

        return normalized.contains("without a refresh token")
            || normalized.contains("missing refresh")
            || normalized.contains("invalid refresh")
            || normalized.contains("invalid_grant")
            || normalized.contains("invalid_client")
            || normalized.contains("missing static client secret")
    }

    func webID() throws -> String {
        guard let webID = session?.webID else {
            throw LinxAppError.missingWebID
        }
        return webID
    }

    private func clientID(for configuration: OIDServiceConfiguration) async throws -> String {
        if let existing = try keychain.loadRegisteredClientID(), !existing.isEmpty {
            return existing
        }

        let clientID = try await registerDynamicClient(configuration)
        try keychain.saveRegisteredClientID(clientID)
        return clientID
    }

    private func authorize(
        request: OIDAuthorizationRequest,
        presenter: UIViewController
    ) async throws -> OIDAuthState {
        if let authorizationPresenter {
            return try await authorizationPresenter(request, presenter)
        }

        return try await presentAuthorization(request: request, presenter: presenter)
    }

    private func presentAuthorization(
        request: OIDAuthorizationRequest,
        presenter: UIViewController
    ) async throws -> OIDAuthState {
        completedAuthorizationState = nil

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            currentAuthorizationContinuation = continuation
            currentAuthorizationFlow = OIDAuthState.authState(
                byPresenting: request,
                presenting: presenter
            ) { authState, error in
                Task { @MainActor in
                    self.completeAuthorizationFlow(authState: authState, error: error)
                }
            }
        }

        guard let authState = completedAuthorizationState else {
            throw LinxAppError.authFailed("Authorization completed without auth state.")
        }

        completedAuthorizationState = nil
        return authState
    }

    private func completeAuthorizationFlow(authState: OIDAuthState?, error: Error?) {
        guard let continuation = currentAuthorizationContinuation else { return }

        currentAuthorizationContinuation = nil
        currentAuthorizationFlow = nil

        if let error {
            continuation.resume(throwing: error)
            return
        }

        guard let authState else {
            continuation.resume(throwing: LinxAppError.authFailed("Authorization completed without tokens."))
            return
        }

        completedAuthorizationState = authState
        continuation.resume()
    }

    private func cancelAuthorizationFlow() {
        currentAuthorizationFlow?.cancel()
        currentAuthorizationFlow = nil

        if let continuation = currentAuthorizationContinuation {
            currentAuthorizationContinuation = nil
            completedAuthorizationState = nil
            continuation.resume(throwing: CancellationError())
        }
    }

    private func failLogin(with error: Error) {
        LinxDiagnostics.auth.error("login failed error=\(error.localizedDescription, privacy: .private) errorHash=\(LinxDiagnostics.fingerprint(error.localizedDescription), privacy: .public)")
        cancelAuthorizationFlow()
        authState = nil
        session = nil
        phase = .unauthenticated
        lastErrorMessage = error.localizedDescription
    }

    private func resolveStorageBinding() async {
        guard let snapshot = session else { return }
        do {
            let selectedByServiceProvider = snapshot.storageBindingSource == .serviceProviderSelection
            let discovery: PodStorageBindingDiscovery
            if let storageDiscoveryHandler {
                discovery = try await storageDiscoveryHandler(
                    snapshot.webID,
                    snapshot.selectedPodRootURI,
                    selectedByServiceProvider
                )
            } else {
                discovery = try await PodStorageBindingService(authProvider: self).discover(
                    webID: snapshot.webID,
                    selectedPodRootURI: snapshot.selectedPodRootURI,
                    selectedByServiceProvider: selectedByServiceProvider
                )
            }
            switch discovery.selection {
            case .selected(let binding):
                session = AuthenticatedSessionSnapshot(
                    webID: snapshot.webID,
                    clientID: snapshot.clientID,
                    issuer: snapshot.issuer,
                    storageCandidates: discovery.candidates,
                    selectedPodRootURI: binding.rootUri,
                    storageBindingSource: binding.source
                )
                try persistCurrentState(webID: snapshot.webID, clientID: snapshot.clientID)
                lastErrorMessage = nil
                phase = .authenticated
            case .failure(let code, let candidates):
                session = AuthenticatedSessionSnapshot(
                    webID: snapshot.webID,
                    clientID: snapshot.clientID,
                    issuer: snapshot.issuer,
                    storageCandidates: candidates
                )
                try persistCurrentState(webID: snapshot.webID, clientID: snapshot.clientID)
                phase = .selectingStorage
                switch code {
                case .selectionRequired:
                    lastErrorMessage = nil
                case .missingStorage:
                    lastErrorMessage = "This WebID does not advertise a solid:storage location."
                case .invalidBinding:
                    lastErrorMessage = "The previously selected storage binding is no longer available."
                }
            }
        } catch is CancellationError {
            return
        } catch {
            guard phase != .unauthenticated else { return }
            lastErrorMessage = error.localizedDescription
            phase = .selectingStorage
        }
    }

    private func persistCurrentState(webID: String, clientID: String) throws {
        guard let authState else { return }
        let data = try NSKeyedArchiver.archivedData(withRootObject: authState, requiringSecureCoding: true)
        try keychain.saveAuthState(data)
        let snapshot = session
        try keychain.saveSessionMetadata(.init(
            webID: webID,
            clientID: clientID,
            issuer: snapshot?.issuer,
            storageCandidates: snapshot?.storageCandidates,
            selectedPodRootURI: snapshot?.selectedPodRootURI,
            storageBindingSource: snapshot?.storageBindingSource
        ))
        try keychain.saveRegisteredClientID(clientID)
    }
}

@MainActor
private final class ThrowingContinuationBox<Success: Sendable> {
    private var continuation: CheckedContinuation<Success, Error>?

    init(_ continuation: CheckedContinuation<Success, Error>) {
        self.continuation = continuation
    }

    var isPending: Bool {
        continuation != nil
    }

    @discardableResult
    func resume(returning value: Success) -> Bool {
        guard let continuation else { return false }
        self.continuation = nil
        continuation.resume(returning: value)
        return true
    }

    @discardableResult
    func resume(throwing error: Error) -> Bool {
        guard let continuation else { return false }
        self.continuation = nil
        continuation.resume(throwing: error)
        return true
    }
}
