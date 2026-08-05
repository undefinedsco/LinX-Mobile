import AppAuth
import Foundation
import UndefinedsModels
import XCTest
@testable import LinXApple

final class PodFilesXpodIntegrationTests: XCTestCase {
    @MainActor
    func testCoreFileLifecycleAgainstSelfBootstrappedXpod() async throws {
        let configuration = try IntegrationConfiguration.load()
        let auth = IntegrationAuthProvider(accessToken: configuration.accessToken)
        let repository = PodFileRepository(
            podRootURL: configuration.podURL,
            authProvider: auth
        )

        let fileManager = FileManager.default
        let runID = UUID().uuidString.lowercased()
        let folderName = "ios-files-\(runID)"
        let textName = "notes-\(runID).txt"
        let binaryName = "payload-\(runID).bin"
        let copyName = "copy-\(runID).txt"
        let movedName = "moved-\(runID).txt"
        let renamedName = "renamed-\(runID).txt"
        let initialText = "LinXApple xpod integration \(runID)"
        let editedText = "\(initialText)\nEdited with an ETag."
        let binaryBytes = Data((0 ..< 4_096).map { UInt8($0 % 251) })
        let localDirectory = fileManager.temporaryDirectory
            .appendingPathComponent("LinXApple-xpod-\(runID)", isDirectory: true)
        let localTextURL = localDirectory.appendingPathComponent(textName)
        let localBinaryURL = localDirectory.appendingPathComponent(binaryName)
        var downloadedURL: URL?
        var remoteCleanup: [URL] = []

        try fileManager.createDirectory(at: localDirectory, withIntermediateDirectories: true)
        try Data(initialText.utf8).write(to: localTextURL, options: .atomic)
        try binaryBytes.write(to: localBinaryURL, options: .atomic)

        do {
            let initialEntries = try await repository.list(container: configuration.podURL)
            XCTAssertFalse(initialEntries.contains { $0.name == folderName })

            let folder = try await repository.createFolder(
                named: folderName,
                in: configuration.podURL
            )
            remoteCleanup.append(folder.url)

            let listedAfterCreate = try await repository.list(container: configuration.podURL)
            XCTAssertTrue(listedAfterCreate.contains { $0.url == folder.url && $0.isContainer })

            let text = try await repository.upload(file: localTextURL, to: folder.url)
            remoteCleanup.append(text.url)
            let binary = try await repository.upload(file: localBinaryURL, to: folder.url)
            remoteCleanup.append(binary.url)

            let folderEntries = try await repository.list(container: folder.url)
            XCTAssertTrue(folderEntries.contains { $0.url == text.url })
            XCTAssertTrue(folderEntries.contains { $0.url == binary.url })

            let document = try await repository.readText(text.url)
            XCTAssertEqual(document.text, initialText)
            XCTAssertFalse(document.etag.isEmpty, "The real xpod response must provide an ETag")

            let saved = try await repository.saveText(document, content: editedText)
            XCTAssertEqual(saved.text, editedText)
            XCTAssertFalse(saved.etag.isEmpty)
            let reloaded = try await repository.readText(text.url)
            XCTAssertEqual(reloaded.text, editedText)

            let copied = try await repository.copy(
                text.url,
                to: configuration.podURL,
                named: copyName
            )
            remoteCleanup.append(copied.url)

            let moved = try await repository.move(copied.url, to: folder.url, named: movedName)
            replace(copied.url, with: moved.url, in: &remoteCleanup)
            let renamed = try await repository.move(moved.url, to: folder.url, named: renamedName)
            replace(moved.url, with: renamed.url, in: &remoteCleanup)

            let renamedDocument = try await repository.readText(renamed.url)
            XCTAssertEqual(renamedDocument.text, editedText)

            downloadedURL = try await repository.download(binary.url)
            XCTAssertEqual(try Data(contentsOf: try XCTUnwrap(downloadedURL)), binaryBytes)

            try await repository.delete(renamed.url)
            remoteCleanup.removeAll { $0 == renamed.url }
            try await repository.delete(text.url)
            remoteCleanup.removeAll { $0 == text.url }
            try await repository.delete(binary.url)
            remoteCleanup.removeAll { $0 == binary.url }
            try await repository.delete(folder.url)
            remoteCleanup.removeAll { $0 == folder.url }

            let listedAfterCleanup = try await repository.list(container: configuration.podURL)
            XCTAssertFalse(listedAfterCleanup.contains { $0.url == folder.url })
            XCTAssertTrue(auth.expiredMessages.isEmpty)
        } catch {
            await removeRemoteArtifacts(remoteCleanup, using: repository)
            try? fileManager.removeItem(at: localDirectory)
            if let downloadedURL { try? fileManager.removeItem(at: downloadedURL) }
            throw error
        }

        await removeRemoteArtifacts(remoteCleanup, using: repository)
        try? fileManager.removeItem(at: localDirectory)
        if let downloadedURL { try? fileManager.removeItem(at: downloadedURL) }
    }

    @MainActor
    func testForbiddenWriteDoesNotExpireSession() async throws {
        let configuration = try IntegrationConfiguration.load()
        let keychain = KeychainSessionStore(
            service: "\(AppConstants.bundleIdentifier).files-integration.\(UUID().uuidString)"
        )
        defer { keychain.clearAll() }
        let webID = configuration.podURL
            .appendingPathComponent("profile/card", isDirectory: false)
            .absoluteString + "#me"
        let authState = try makeAuthState(accessToken: configuration.accessToken)
        try keychain.saveAuthState(
            try NSKeyedArchiver.archivedData(
                withRootObject: authState,
                requiringSecureCoding: true
            )
        )
        let storedMetadata = StoredAuthSessionMetadata(
            webID: webID,
            clientID: "linx-apple-files-integration",
            issuer: "https://integration.invalid/",
            storageCandidates: [configuration.podURL.absoluteString],
            selectedPodRootURI: configuration.podURL.absoluteString,
            storageBindingSource: .solidStorage
        )
        try keychain.saveSessionMetadata(storedMetadata)

        let authController = AuthSessionController(
            keychain: keychain,
            accessTokenAction: { _, _, completion in
                completion(configuration.accessToken, nil)
            },
            storageDiscoveryHandler: { _, _, _ in
                PodStorageBindingDiscovery(
                    candidates: [configuration.podURL.absoluteString],
                    selection: .selected(FilesStorageBinding(
                        rootUri: configuration.podURL.absoluteString,
                        source: .solidStorage
                    ))
                )
            }
        )
        await authController.restore()
        XCTAssertEqual(authController.phase, .authenticated)

        let client = AuthenticatedPodHTTPClient(
            authProvider: authController,
            podRootURL: configuration.deniedPodURL
        )
        let deniedResource = configuration.deniedPodURL
            .appendingPathComponent("forbidden-\(UUID().uuidString).txt", isDirectory: false)
        var request = URLRequest(url: deniedResource)
        request.httpMethod = "PUT"
        request.setValue("text/plain", forHTTPHeaderField: "Content-Type")
        request.setValue("*", forHTTPHeaderField: "If-None-Match")
        request.httpBody = Data("must not be written".utf8)

        let response = try await client.send(request)

        XCTAssertEqual(response.statusCode, 403)
        XCTAssertEqual(authController.phase, .authenticated)
        XCTAssertEqual(authController.session?.webID, webID)
        XCTAssertNotNil(try keychain.loadAuthState())
        XCTAssertEqual(try keychain.loadSessionMetadata(), storedMetadata)
    }

    @MainActor
    func testApprovesReactNativeStagedWorkflowAgainstSelfBootstrappedXpod() async throws {
        let configuration = try IntegrationConfiguration.load()
        let fixture = try XCTUnwrap(configuration.crossClient)
        let auth = IntegrationAuthProvider(accessToken: configuration.accessToken)
        let repository = PodFileRepository(
            podRootURL: configuration.podURL,
            authProvider: auth
        )
        let client = AuthenticatedPodHTTPClient(
            authProvider: auth,
            podRootURL: configuration.podURL
        )
        let transport = AppleFilesWorkflowTransport(
            client: client,
            podRootURL: configuration.podURL
        )

        let approved = try await loadProposal(fixture.approveProposalURI, transport: transport)
        let approvedResult = try await FilesWorkflow.approve(
            approved,
            podRootURI: configuration.podURL.absoluteString,
            actorWebID: fixture.actorWebID,
            transport: transport,
            decidedAt: fixture.approveDecidedAt
        )
        XCTAssertEqual(approvedResult.status, .applied)

        let rejected = try await loadProposal(fixture.rejectProposalURI, transport: transport)
        try await FilesWorkflow.reject(
            rejected,
            podRootURI: configuration.podURL.absoluteString,
            actorWebID: fixture.actorWebID,
            transport: transport,
            decidedAt: fixture.rejectDecidedAt
        )

        let wac = try await loadProposal(fixture.wacProposalURI, transport: transport)
        let recordingWACTransport = RecordingIntegrationWorkflowTransport(transport)
        let wacResult = try await FilesWorkflow.approve(
            wac,
            podRootURI: configuration.podURL.absoluteString,
            actorWebID: fixture.actorWebID,
            transport: recordingWACTransport,
            decidedAt: fixture.wacDecidedAt
        )
        let wacWrites = await recordingWACTransport.writes(to: fixture.wacURI)
        XCTAssertEqual(
            wacResult.status,
            .applied,
            "WAC operations: \(wacResult.operations); writes: \(wacWrites)"
        )

        let acrBeforeReview = try await transport.readResource(fixture.acrURI)
        let acr = try await loadProposal(fixture.acrProposalURI, transport: transport)
        let acrResult = try await FilesWorkflow.approve(
            acr,
            podRootURI: configuration.podURL.absoluteString,
            actorWebID: fixture.actorWebID,
            transport: transport,
            decidedAt: fixture.acrDecidedAt
        )
        XCTAssertEqual(acrResult.status, .reviewed)
        XCTAssertEqual(acrResult.operations.first?.state, .reviewedNoWrite)
        let acrAfterReview = try await transport.readResource(fixture.acrURI)
        XCTAssertEqual(acrAfterReview.status, acrBeforeReview.status)
        XCTAssertEqual(acrAfterReview.content, acrBeforeReview.content)
        XCTAssertEqual(acrAfterReview.etag, acrBeforeReview.etag)

        let canonical = try await transport.readResource(fixture.targetURI)
        XCTAssertEqual(canonical.content, fixture.expectedContent)
        let wacPolicy = try await transport.readResource(fixture.wacURI)
        XCTAssertTrue(wacPolicy.content.contains(fixture.actorWebID))

        let favorites = try await FilesFavoriteService(
            repository: repository,
            client: client
        ).list()
        XCTAssertTrue(favorites.contains { favorite in
            favorite.targetUri == fixture.targetURI
                && favorite.scene.resourceUri == fixture.targetURI
        })
        XCTAssertTrue(auth.expiredMessages.isEmpty)
    }

    @MainActor
    private func loadProposal(
        _ uri: String,
        transport: AppleFilesWorkflowTransport
    ) async throws -> FilesProposal {
        let resource = try await transport.readResource(uri)
        XCTAssertTrue(200 ..< 300 ~= resource.status)
        return try XCTUnwrap(
            FilesWorkflow.parseProposal(resource.content, resourceURI: uri)
        )
    }

    private func makeAuthState(accessToken: String) throws -> OIDAuthState {
        let serviceConfiguration = OIDServiceConfiguration(
            authorizationEndpoint: try XCTUnwrap(URL(string: "https://integration.invalid/authorize")),
            tokenEndpoint: try XCTUnwrap(URL(string: "https://integration.invalid/token"))
        )
        let tokenRequest = OIDTokenRequest(
            configuration: serviceConfiguration,
            grantType: OIDGrantTypeAuthorizationCode,
            authorizationCode: "integration-code",
            redirectURL: AppConstants.redirectURL,
            clientID: "linx-apple-files-integration",
            clientSecret: nil,
            scopes: AppConstants.loginScopes,
            refreshToken: nil,
            codeVerifier: "integration-verifier",
            additionalParameters: nil
        )
        let parameters: [String: NSObject & NSCopying] = [
            "access_token": accessToken as NSString,
            "token_type": "Bearer" as NSString,
            "expires_in": NSNumber(value: 3_600),
            "refresh_token": "integration-refresh-token" as NSString,
        ]
        let tokenResponse = OIDTokenResponse(request: tokenRequest, parameters: parameters)
        return OIDAuthState(
            authorizationResponse: nil,
            tokenResponse: tokenResponse,
            registrationResponse: nil
        )
    }

    @MainActor
    private func removeRemoteArtifacts(
        _ urls: [URL],
        using repository: PodFileRepository
    ) async {
        for url in urls.reversed() {
            try? await repository.delete(url)
        }
    }

    private func replace(_ oldURL: URL, with newURL: URL, in urls: inout [URL]) {
        urls.removeAll { $0 == oldURL }
        urls.append(newURL)
    }
}

private struct IntegrationConfiguration {
    let podURL: URL
    let deniedPodURL: URL
    let accessToken: String
    let crossClient: CrossClientFixture?

    static func load(environment: [String: String] = ProcessInfo.processInfo.environment) throws -> Self {
        guard environment["LINX_XPOD_INTEGRATION"] == "1" else {
            throw XCTSkip(
                "Real xpod Files integration is opt-in. Run "
                    + "node apple/scripts/run-files-xpod-integration.mjs from apps/mobile."
            )
        }

        guard let podValue = environment["LINX_XPOD_POD_URL"],
              let podURL = URL(string: podValue),
              podURL.hasDirectoryPath,
              let deniedValue = environment["LINX_XPOD_DENIED_POD_URL"],
              let deniedPodURL = URL(string: deniedValue),
              deniedPodURL.hasDirectoryPath,
              let accessToken = environment["LINX_XPOD_ACCESS_TOKEN"],
              accessToken.isEmpty == false
        else {
            throw IntegrationConfigurationError.missingRuntimeConfiguration
        }

        let crossClient: CrossClientFixture?
        if let encodedFixture = environment["LINX_XPOD_CROSS_CLIENT_FIXTURE"],
           let data = encodedFixture.data(using: .utf8)
        {
            crossClient = try JSONDecoder().decode(CrossClientFixture.self, from: data)
        } else {
            crossClient = nil
        }

        return Self(
            podURL: podURL,
            deniedPodURL: deniedPodURL,
            accessToken: accessToken,
            crossClient: crossClient
        )
    }
}

private struct CrossClientFixture: Codable {
    let actorWebID: String
    let targetURI: String
    let expectedContent: String
    let approveProposalURI: String
    let approveDecidedAt: String
    let rejectProposalURI: String
    let rejectDecidedAt: String
    let wacProposalURI: String
    let wacDecidedAt: String
    let wacURI: String
    let acrProposalURI: String
    let acrDecidedAt: String
    let acrURI: String
}

private enum IntegrationConfigurationError: LocalizedError {
    case missingRuntimeConfiguration

    var errorDescription: String? {
        "The xpod integration runner did not provide a complete ephemeral test configuration."
    }
}

private actor RecordingIntegrationWorkflowTransport: FilesWorkflowTransport {
    private let upstream: any FilesWorkflowTransport
    private var inputs: [FilesWorkflowWriteInput] = []

    init(_ upstream: any FilesWorkflowTransport) {
        self.upstream = upstream
    }

    func readResource(_ uri: String) async throws -> FilesWorkflowReadResult {
        try await upstream.readResource(uri)
    }

    func writeResource(_ input: FilesWorkflowWriteInput) async throws -> FilesWorkflowWriteResult {
        inputs.append(input)
        return try await upstream.writeResource(input)
    }

    func ensureParentContainers(of uri: String) async throws {
        try await upstream.ensureParentContainers(of: uri)
    }

    func writes(to uri: String) -> [FilesWorkflowWriteInput] {
        inputs.filter { $0.uri == uri }
    }
}

@MainActor
private final class IntegrationAuthProvider: PodSPARQLAuthProviding {
    let accessTokenValue: String
    private(set) var forceRefreshCalls: [Bool] = []
    private(set) var expiredMessages: [String] = []

    init(accessToken: String) {
        accessTokenValue = accessToken
    }

    func accessToken(forceRefresh: Bool) async throws -> String {
        forceRefreshCalls.append(forceRefresh)
        return accessTokenValue
    }

    func expireSession(message: String) {
        expiredMessages.append(message)
    }
}
