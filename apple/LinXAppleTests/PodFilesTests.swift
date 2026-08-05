import XCTest
import UndefinedsModels
@testable import LinXApple

final class PodFilePrimitiveTests: XCTestCase {
    func testURLScopeAcceptsOnlySameOriginResourcesBelowRoot() throws {
        let root = try XCTUnwrap(URL(string: "https://pod.example:443/alice/"))

        XCTAssertTrue(PodURLScope.contains(root, root: root))
        XCTAssertTrue(PodURLScope.contains(
            try XCTUnwrap(URL(string: "https://pod.example/alice/Documents/report.txt")),
            root: root
        ))

        XCTAssertFalse(PodURLScope.contains(
            try XCTUnwrap(URL(string: "http://pod.example/alice/report.txt")),
            root: root
        ))
        XCTAssertFalse(PodURLScope.contains(
            try XCTUnwrap(URL(string: "https://pod.example:444/alice/report.txt")),
            root: root
        ))
        XCTAssertFalse(PodURLScope.contains(
            try XCTUnwrap(URL(string: "https://pod.example.evil/alice/report.txt")),
            root: root
        ))
        XCTAssertFalse(PodURLScope.contains(
            try XCTUnwrap(URL(string: "https://pod.example/alice-other/report.txt")),
            root: root
        ))
        XCTAssertFalse(PodURLScope.contains(
            try XCTUnwrap(URL(string: "https://user@pod.example/alice/report.txt")),
            root: root
        ))
    }

    func testURLScopeRejectsPercentEncodedTraversal() throws {
        let root = try XCTUnwrap(URL(string: "https://pod.example/alice/"))
        let candidates = [
            "https://pod.example/alice/%2E%2E/private.txt",
            "https://pod.example/alice/%252E%252E/private.txt",
            "https://pod.example/alice/folder%5C..%5Cprivate.txt",
        ]

        for value in candidates {
            let candidate = try XCTUnwrap(URL(string: value))
            XCTAssertFalse(PodURLScope.contains(candidate, root: root), value)
            XCTAssertThrowsError(try PodURLScope.validate(candidate, within: root)) { error in
                XCTAssertEqual(error as? PodFileError, .outsidePod)
            }
        }
    }

    func testValidatedUnicodeNameRoundTripsThroughResourceURL() throws {
        let container = try XCTUnwrap(URL(string: "https://pod.example/alice/Documents/"))
        let resource = try PodFileURL.appendingValidatedName(
            "旅行 计划.md",
            to: container,
            isDirectory: false
        )

        XCTAssertEqual(PodFileURL.displayName(for: resource), "旅行 计划.md")
        XCTAssertTrue(resource.absoluteString.contains("%E6%97%85%E8%A1%8C%20%E8%AE%A1%E5%88%92.md"))
    }

    func testFileNameValidationRejectsPathAndDecodedTraversalNames() {
        let invalidNames = [
            "",
            "   ",
            ".",
            "..",
            "folder/file.txt",
            #"folder\file.txt"#,
            "%2E%2E",
            "%252E%252E",
            "%2Fetc",
            "%252Fetc",
            "%5Cetc",
            "nul\0byte",
        ]

        for name in invalidNames {
            XCTAssertThrowsError(try PodFileNameValidator.validated(name), name) { error in
                XCTAssertEqual(error as? PodFileError, .invalidName)
            }
        }

        XCTAssertEqual(try PodFileNameValidator.validated("  report.txt  "), "report.txt")
    }

    func testHiddenCompanionDetectionAndCompanionURL() throws {
        let hidden = [
            "https://pod.example/alice/.meta",
            "https://pod.example/alice/report.txt.meta",
            "https://pod.example/alice/.acl",
            "https://pod.example/alice/report.txt.acl",
            "https://pod.example/alice/.acr",
            "https://pod.example/alice/report.txt.acr",
        ]
        for value in hidden {
            XCTAssertTrue(PodFileURL.isHiddenCompanion(try XCTUnwrap(URL(string: value))), value)
        }

        XCTAssertFalse(PodFileURL.isHiddenCompanion(
            try XCTUnwrap(URL(string: "https://pod.example/alice/metadata.txt"))
        ))
        XCTAssertEqual(
            PodFileURL.companionURL(for: try XCTUnwrap(URL(string: "https://pod.example/alice/report.txt"))).absoluteString,
            "https://pod.example/alice/report.txt.meta"
        )
        XCTAssertEqual(
            PodFileURL.companionURL(for: try XCTUnwrap(URL(string: "https://pod.example/alice/Documents/"))).absoluteString,
            "https://pod.example/alice/Documents/.meta"
        )
    }

    func testMIMEAndExtensionClassification() throws {
        let cases: [(String, String?, PodFileContentKind)] = [
            ("notes.txt", nil, .text),
            ("README.md", "application/octet-stream", .markdown),
            ("data.json", "text/plain", .json),
            ("model.ttl", "text/plain", .rdf),
            ("model.jsonld", "application/octet-stream", .rdf),
            ("model.rdf", nil, .rdf),
            ("photo.bin", "image/png; charset=binary", .image),
            ("paper.bin", "application/pdf", .pdf),
            ("unknown.bin", "application/octet-stream", .other),
        ]

        for (name, mimeType, expected) in cases {
            let url = try XCTUnwrap(URL(string: "https://pod.example/alice/\(name)"))
            XCTAssertEqual(
                PodFileContentKind.classify(url: url, mimeType: mimeType, isContainer: false),
                expected,
                name
            )
        }

        XCTAssertEqual(
            PodFileContentKind.classify(
                url: try XCTUnwrap(URL(string: "https://pod.example/alice/data.json/")),
                mimeType: "application/json",
                isContainer: true
            ),
            .folder
        )
    }

    func testSortKeepsFoldersFirstInBothDirections() throws {
        let folderA = PodFileEntry(url: try XCTUnwrap(URL(string: "https://pod.example/alice/A/")))
        let folderZ = PodFileEntry(url: try XCTUnwrap(URL(string: "https://pod.example/alice/Z/")))
        let small = PodFileEntry(
            url: try XCTUnwrap(URL(string: "https://pod.example/alice/small.txt")),
            metadata: PodFileMetadata(byteCount: 1)
        )
        let large = PodFileEntry(
            url: try XCTUnwrap(URL(string: "https://pod.example/alice/large.txt")),
            metadata: PodFileMetadata(byteCount: 100)
        )
        let entries = [small, folderA, large, folderZ]

        let ascending = PodFileSort(field: .size, direction: .ascending).sorted(entries)
        XCTAssertEqual(ascending.map(\.url), [folderA.url, folderZ.url, small.url, large.url])

        let descending = PodFileSort(field: .size, direction: .descending).sorted(entries)
        XCTAssertEqual(descending.prefix(2).map(\.url), [folderA.url, folderZ.url])
        XCTAssertEqual(descending.suffix(2).map(\.url), [large.url, small.url])
    }

    func testSortUsesURLAsStableTieBreaker() throws {
        let first = PodFileEntry(
            url: try XCTUnwrap(URL(string: "https://pod.example/alice/a/report.txt")),
            name: "report.txt",
            metadata: PodFileMetadata(byteCount: 10)
        )
        let second = PodFileEntry(
            url: try XCTUnwrap(URL(string: "https://pod.example/alice/b/report.txt")),
            name: "report.txt",
            metadata: PodFileMetadata(byteCount: 10)
        )

        let sorted = PodFileSort(field: .size, direction: .descending).sorted([second, first])

        XCTAssertEqual(sorted.map(\.url), [first.url, second.url])
    }
}

final class AuthenticatedPodHTTPClientTests: XCTestCase {
    func testProductionRedirectDelegateNeverFollowsRedirects() throws {
        let source = try XCTUnwrap(URL(string: "https://pod.example/alice/report.txt"))
        let destination = try XCTUnwrap(URL(string: "https://pod.example/outside-root"))
        let session = URLSession(configuration: .ephemeral)
        let task = session.dataTask(with: source)
        let response = try XCTUnwrap(HTTPURLResponse(
            url: source,
            statusCode: 302,
            httpVersion: nil,
            headerFields: ["Location": destination.absoluteString]
        ))

        PodHTTPRedirectBlocker().urlSession(
            session,
            task: task,
            willPerformHTTPRedirection: response,
            newRequest: URLRequest(url: destination)
        ) { redirectedRequest in
            XCTAssertNil(redirectedRequest)
        }
        session.invalidateAndCancel()
    }

    @MainActor
    func testClientValidatesPodScopeBeforeRequestingCredential() async throws {
        let auth = FilesTestAuthProvider()
        let requests = FilesRequestLog()
        let client = AuthenticatedPodHTTPClient(
            authProvider: auth,
            podRootURL: try XCTUnwrap(URL(string: "https://pod.example/alice/")),
            transport: PodHTTPTransport { request in
                await requests.record(request)
                return Self.response(for: request, status: 204)
            }
        )

        do {
            _ = try await client.send(URLRequest(
                url: try XCTUnwrap(URL(string: "https://evil.example/collect"))
            ))
            XCTFail("Expected outside-Pod rejection")
        } catch let error as PodFileError {
            XCTAssertEqual(error, .outsidePod)
        }

        var copyRequest = URLRequest(
            url: try XCTUnwrap(URL(string: "https://pod.example/alice/report.txt"))
        )
        copyRequest.httpMethod = "COPY"
        copyRequest.setValue("https://evil.example/collect", forHTTPHeaderField: "Destination")
        do {
            _ = try await client.send(copyRequest)
            XCTFail("Expected outside-Pod Destination rejection")
        } catch let error as PodFileError {
            XCTAssertEqual(error, .outsidePod)
        }

        XCTAssertTrue(auth.forceRefreshCalls.isEmpty)
        let recordedRequests = await requests.requests
        XCTAssertTrue(recordedRequests.isEmpty)
    }

    @MainActor
    func testClientAppliesBearerCredentialAndConfiguredTimeout() async throws {
        let auth = FilesTestAuthProvider()
        let requests = FilesRequestLog()
        let client = AuthenticatedPodHTTPClient(
            authProvider: auth,
            podRootURL: try XCTUnwrap(URL(string: "https://pod.example/alice/")),
            transport: PodHTTPTransport { request in
                await requests.record(request)
                return Self.response(for: request, status: 204)
            },
            requestTimeout: 7
        )

        _ = try await client.send(URLRequest(
            url: try XCTUnwrap(URL(string: "https://pod.example/alice/report.txt"))
        ))

        let recordedRequests = await requests.requests
        let request = try XCTUnwrap(recordedRequests.first)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-token")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-cache")
        XCTAssertEqual(request.cachePolicy, .reloadIgnoringLocalCacheData)
        XCTAssertEqual(request.timeoutInterval, 7)
        XCTAssertEqual(auth.forceRefreshCalls, [false])
    }

    @MainActor
    func testClientAuthorizesOnlyTheSameOriginNotificationService() async throws {
        let auth = FilesTestAuthProvider()
        let requests = FilesRequestLog()
        let root = try XCTUnwrap(URL(string: "https://pod.example/alice/"))
        let client = AuthenticatedPodHTTPClient(
            authProvider: auth,
            podRootURL: root,
            transport: PodHTTPTransport { request in
                await requests.record(request)
                return Self.response(for: request, status: 201)
            }
        )

        let endpoint = try XCTUnwrap(URL(
            string: "https://pod.example/.notifications/WebSocketChannel2023/"
        ))
        _ = try await client.sendNotificationService(URLRequest(url: endpoint))

        let acceptedRequests = await requests.requests
        let accepted = try XCTUnwrap(acceptedRequests.first)
        XCTAssertEqual(accepted.value(forHTTPHeaderField: "Authorization"), "Bearer test-token")
        XCTAssertEqual(auth.forceRefreshCalls, [false])

        for rejected in [
            "https://pod.example/admin/",
            "https://evil.example/.notifications/WebSocketChannel2023/",
        ] {
            do {
                _ = try await client.sendNotificationService(URLRequest(
                    url: try XCTUnwrap(URL(string: rejected))
                ))
                XCTFail("Expected notification endpoint rejection")
            } catch let error as PodFileError {
                XCTAssertEqual(error, .outsidePod)
            }
        }
        XCTAssertEqual(auth.forceRefreshCalls, [false])
        let finalRequests = await requests.requests
        XCTAssertEqual(finalRequests.count, 1)
    }

    @MainActor
    func testClientRefreshesExactlyOnceAfterUnauthorized() async throws {
        let auth = FilesTestAuthProvider()
        let sequence = FilesHTTPStatusSequence([401, 204])
        let client = AuthenticatedPodHTTPClient(
            authProvider: auth,
            podRootURL: try XCTUnwrap(URL(string: "https://pod.example/alice/")),
            transport: PodHTTPTransport { request in
                let status = await sequence.next()
                return Self.response(for: request, status: status)
            }
        )

        let response = try await client.send(URLRequest(
            url: try XCTUnwrap(URL(string: "https://pod.example/alice/report.txt"))
        ))

        XCTAssertEqual(response.statusCode, 204)
        XCTAssertEqual(auth.forceRefreshCalls, [false, true])
        XCTAssertTrue(auth.expiredMessages.isEmpty)
    }

    @MainActor
    func testClientExpiresSessionOnlyAfterSecondUnauthorized() async throws {
        let auth = FilesTestAuthProvider()
        let sequence = FilesHTTPStatusSequence([401, 401])
        let client = AuthenticatedPodHTTPClient(
            authProvider: auth,
            podRootURL: try XCTUnwrap(URL(string: "https://pod.example/alice/")),
            transport: PodHTTPTransport { request in
                let status = await sequence.next()
                return Self.response(for: request, status: status)
            }
        )

        do {
            _ = try await client.send(URLRequest(
                url: try XCTUnwrap(URL(string: "https://pod.example/alice/report.txt"))
            ))
            XCTFail("Expected unauthorized error")
        } catch let error as PodFileError {
            XCTAssertEqual(error, .unauthorized)
        }

        XCTAssertEqual(auth.forceRefreshCalls, [false, true])
        XCTAssertEqual(auth.expiredMessages, [AppConstants.loginExpiredMessage])
    }

    @MainActor
    func testClientReturnsForbiddenWithoutExpiringSession() async throws {
        let auth = FilesTestAuthProvider()
        let client = AuthenticatedPodHTTPClient(
            authProvider: auth,
            podRootURL: try XCTUnwrap(URL(string: "https://pod.example/alice/")),
            transport: PodHTTPTransport { request in
                Self.response(for: request, status: 403)
            }
        )

        let response = try await client.send(URLRequest(
            url: try XCTUnwrap(URL(string: "https://pod.example/alice/private.txt"))
        ))

        XCTAssertEqual(response.statusCode, 403)
        XCTAssertEqual(auth.forceRefreshCalls, [false])
        XCTAssertTrue(auth.expiredMessages.isEmpty)
    }

    @MainActor
    func testClientRejectsNonBearerCredentialWithoutSendingRequest() async throws {
        let auth = FilesTestAuthProvider(credential: PodAccessCredential(scheme: "DPoP", value: "secret"))
        let requests = FilesRequestLog()
        let client = AuthenticatedPodHTTPClient(
            authProvider: auth,
            podRootURL: try XCTUnwrap(URL(string: "https://pod.example/alice/")),
            transport: PodHTTPTransport { request in
                await requests.record(request)
                return Self.response(for: request, status: 204)
            }
        )

        do {
            _ = try await client.send(URLRequest(
                url: try XCTUnwrap(URL(string: "https://pod.example/alice/report.txt"))
            ))
            XCTFail("Expected unsupported provider error")
        } catch let error as PodFileError {
            XCTAssertEqual(error, .unsupportedProvider)
        }

        let recordedRequests = await requests.requests
        XCTAssertTrue(recordedRequests.isEmpty)
    }

    @MainActor
    func testClientMapsTimeoutOfflineAndCancellation() async throws {
        let root = try XCTUnwrap(URL(string: "https://pod.example/alice/"))
        let request = URLRequest(url: try XCTUnwrap(URL(string: "https://pod.example/alice/report.txt")))
        let timeoutClient = AuthenticatedPodHTTPClient(
            authProvider: FilesTestAuthProvider(),
            podRootURL: root,
            transport: PodHTTPTransport { _ in throw URLError(.timedOut) }
        )
        await assertPodFileError(.timeout) {
            _ = try await timeoutClient.send(request)
        }

        let offlineClient = AuthenticatedPodHTTPClient(
            authProvider: FilesTestAuthProvider(),
            podRootURL: root,
            transport: PodHTTPTransport { _ in throw URLError(.notConnectedToInternet) }
        )
        await assertPodFileError(.offline) {
            _ = try await offlineClient.send(request)
        }

        let cancelledClient = AuthenticatedPodHTTPClient(
            authProvider: FilesTestAuthProvider(),
            podRootURL: root,
            transport: PodHTTPTransport { _ in throw CancellationError() }
        )
        await assertPodFileError(.cancelled) {
            _ = try await cancelledClient.send(request)
        }
    }

    @MainActor
    private func assertPodFileError(
        _ expected: PodFileError,
        operation: () async throws -> Void,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        do {
            try await operation()
            XCTFail("Expected \(expected)", file: file, line: line)
        } catch let error as PodFileError {
            XCTAssertEqual(error, expected, file: file, line: line)
        } catch {
            XCTFail("Expected PodFileError, got \(error)", file: file, line: line)
        }
    }

    private nonisolated static func response(
        for request: URLRequest,
        status: Int,
        headers: [String: String]? = nil,
        body: Data = Data()
    ) -> (Data, URLResponse) {
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: status,
            httpVersion: nil,
            headerFields: headers
        )!
        return (body, response)
    }
}

final class FilesExperienceModelTests: XCTestCase {
    @MainActor
    func testBreadcrumbsFollowContainerRoutesAndCanNavigateBack() throws {
        let root = try XCTUnwrap(URL(string: "https://pod.example/alice/"))
        let documents = root.appendingPathComponent("Documents", isDirectory: true)
        let projects = documents.appendingPathComponent("Projects", isDirectory: true)
        let file = projects.appendingPathComponent("notes.txt")
        let repository = FilesModelTestRepository(root: root)
        let model = FilesExperienceModel(repository: repository)

        model.navigationPath = [
            .container(documents),
            .resource(file),
            .container(projects),
        ]

        XCTAssertEqual(model.currentContainerURL, projects)
        XCTAssertEqual(model.breadcrumbContainers, [root, documents, projects])

        model.selectContainer(at: 1)
        XCTAssertEqual(model.navigationPath, [.container(documents)])
        XCTAssertEqual(model.currentContainerURL, documents)

        model.selectContainer(at: 0)
        XCTAssertTrue(model.navigationPath.isEmpty)
        XCTAssertEqual(model.currentContainerURL, root)
    }

    @MainActor
    func testLateResultFromCancelledLoadDoesNotReplaceNewContainer() async throws {
        let root = try XCTUnwrap(URL(string: "https://pod.example/alice/"))
        let child = root.appendingPathComponent("Documents", isDirectory: true)
        let rootEntry = PodFileEntry(url: root.appendingPathComponent("old.txt"))
        let childEntry = PodFileEntry(url: child.appendingPathComponent("new.txt"))
        let repository = FilesModelTestRepository(root: root)
        repository.controlledListContainers = [root, child]
        let model = FilesExperienceModel(repository: repository)

        let oldLoad = Task { @MainActor in
            await model.load(container: root, force: true)
        }
        await waitUntil { repository.pendingListContainers.contains(root) }

        model.enterContainer(child)
        await waitUntil { repository.pendingListContainers.contains(child) }
        repository.completeList(child, with: .success([childEntry]))
        await waitUntil { model.entries.map(\.url) == [childEntry.url] && model.loadState == .loaded }

        repository.completeList(root, with: .success([rootEntry]))
        await oldLoad.value
        await Task.yield()

        XCTAssertEqual(model.currentContainerURL, child)
        XCTAssertEqual(model.entries.map(\.url), [childEntry.url])
    }

    @MainActor
    func testResetForLogoutCancelsLoadAndClearsNavigationState() async throws {
        let root = try XCTUnwrap(URL(string: "https://pod.example/alice/"))
        let repository = FilesModelTestRepository(root: root)
        repository.cancellableListContainers = [root]
        let model = FilesExperienceModel(repository: repository)
        model.navigationPath = [.resource(root.appendingPathComponent("report.txt"))]
        model.searchText = "report"
        model.selectedURLs = [root.appendingPathComponent("report.txt")]

        let load = Task { @MainActor in
            await model.load(container: root, force: true)
        }
        await waitUntil { repository.listCalls.contains(root) }

        model.resetForLogout()
        await waitUntil { repository.cancelledListContainers.contains(root) }
        await load.value

        XCTAssertNil(model.rootURL)
        XCTAssertNil(model.currentContainerURL)
        XCTAssertTrue(model.entries.isEmpty)
        XCTAssertEqual(model.loadState, .idle)
        XCTAssertTrue(model.navigationPath.isEmpty)
        XCTAssertTrue(model.selectedURLs.isEmpty)
        XCTAssertEqual(model.searchText, "")
    }

    @MainActor
    func testMetadataEnrichmentLimitsConcurrencyAndKeepsFailedRows() async throws {
        let root = try XCTUnwrap(URL(string: "https://pod.example/alice/"))
        let entries = try (0 ..< 8).map { index in
            PodFileEntry(url: try XCTUnwrap(URL(string: "https://pod.example/alice/file-\(index).txt")))
        }
        let repository = FilesModelTestRepository(root: root)
        repository.listResults[root] = .success(entries)
        repository.controlledMetadataURLs = Set(entries.map(\.url))
        let model = FilesExperienceModel(repository: repository)

        let bootstrap = Task { @MainActor in
            await model.bootstrapIfNeeded()
        }
        await waitUntil { repository.pendingMetadataURLs.count == 6 }

        XCTAssertEqual(repository.maxConcurrentMetadataRequests, 6)
        XCTAssertEqual(repository.metadataCalls.count, 6)

        let firstBatch = Array(entries.prefix(6))
        repository.completeMetadata(firstBatch[0].url, with: .failure(.forbidden))
        for entry in firstBatch.dropFirst() {
            repository.completeMetadata(
                entry.url,
                with: .success(PodFileMetadata(mimeType: "text/plain", byteCount: 10))
            )
        }
        await waitUntil { repository.metadataCalls.count == 8 }
        XCTAssertLessThanOrEqual(repository.maxConcurrentMetadataRequests, 6)

        for entry in entries.suffix(2) {
            repository.completeMetadata(
                entry.url,
                with: .success(PodFileMetadata(mimeType: "text/plain", byteCount: 20))
            )
        }
        await bootstrap.value

        XCTAssertEqual(model.entries.count, 8)
        XCTAssertEqual(model.entry(for: firstBatch[0].url)?.metadataWarning, .forbidden)
        XCTAssertNil(model.entry(for: firstBatch[0].url)?.metadata)
        XCTAssertEqual(model.entry(for: entries[1].url)?.metadata?.byteCount, 10)
        XCTAssertEqual(model.entry(for: entries[7].url)?.metadata?.byteCount, 20)
        XCTAssertEqual(model.loadState, .loaded)
        XCTAssertFalse(model.isEnrichingMetadata)
    }

    @MainActor
    func testResetForLogoutCancelsAnInFlightMutation() async throws {
        let root = try XCTUnwrap(URL(string: "https://pod.example/alice/"))
        let repository = FilesModelTestRepository(root: root)
        repository.shouldBlockCreateFile = true
        let model = FilesExperienceModel(repository: repository)

        let operation = Task { @MainActor () -> PodFileError? in
            do {
                _ = try await model.createFile(
                    name: "pending.txt",
                    contents: "pending",
                    mimeType: "text/plain",
                    in: root
                )
                return nil
            } catch {
                return error as? PodFileError
            }
        }
        await waitUntil { repository.didStartCreateFile }
        XCTAssertTrue(model.isPerformingOperation)

        model.resetForLogout()
        await waitUntil { repository.didCancelCreateFile }
        let operationError = await operation.value

        XCTAssertEqual(operationError, .cancelled)
        XCTAssertFalse(model.isPerformingOperation)
        XCTAssertNil(model.rootURL)
        XCTAssertNil(model.errorMessage)
    }

    @MainActor
    func testReplacingUploadKeepsOwnershipSoLogoutCancelsTheNewTask() async throws {
        let root = try XCTUnwrap(URL(string: "https://pod.example/alice/"))
        let first = URL(fileURLWithPath: "/tmp/linx-first.txt")
        let second = URL(fileURLWithPath: "/tmp/linx-second.txt")
        let repository = FilesModelTestRepository(root: root)
        repository.cancellableUploadURLs = [first, second]
        let model = FilesExperienceModel(repository: repository)

        let firstUpload = Task { @MainActor in
            await model.upload([first], to: root)
        }
        await waitUntil { repository.pendingUploadURLs.contains(first) }

        let secondUpload = Task { @MainActor in
            await model.upload([second], to: root)
        }
        await waitUntil {
            repository.cancelledUploadURLs.contains(first)
                && repository.pendingUploadURLs.contains(second)
        }

        model.resetForLogout()
        await waitUntil { repository.cancelledUploadURLs.contains(second) }
        await firstUpload.value
        await secondUpload.value

        XCTAssertNil(model.uploadProgress)
        XCTAssertNil(model.rootURL)
        XCTAssertNil(model.errorMessage)
    }

    @MainActor
    func testUnchangedChatContextDoesNotRetryFailedFilesLoad() async throws {
        let root = try XCTUnwrap(URL(string: "https://pod.example/alice/"))
        let repository = FilesModelTestRepository(root: root)
        repository.listResults[root] = .failure(.offline)
        let model = FilesExperienceModel(repository: repository)

        await model.bootstrapIfNeeded()
        XCTAssertEqual(repository.listCalls, [root])
        XCTAssertEqual(model.loadState, .failed(.offline))

        model.updateChatContext(workspaceURI: nil)
        try await Task.sleep(nanoseconds: 20_000_000)
        XCTAssertEqual(repository.listCalls, [root])
        XCTAssertEqual(model.loadState, .failed(.offline))

        repository.listResults[root] = .success([])
        await model.retry()
        XCTAssertEqual(repository.listCalls, [root, root])
        XCTAssertEqual(model.loadState, .loaded)
    }

    @MainActor
    private func waitUntil(
        _ predicate: @MainActor () -> Bool,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        for _ in 0 ..< 300 {
            if predicate() { return }
            await Task.yield()
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTFail("Timed out waiting for condition", file: file, line: line)
    }
}

final class FilesStructuredWorkflowTests: XCTestCase {
    @MainActor
    func testOrderedBatchPinsOnlyFirstETagAndStagesWorkflowResourcesInOrder() async throws {
        let fixture = try makeStructuredFixture()
        let transport = FilesWorkflowRecordingTransport()
        let proposals = FilesProposalService(
            repository: fixture.repository,
            actorWebID: "https://pod.example/alice/profile/card#me",
            workflowTransport: transport
        )
        let service = FilesStructuredResourceService(
            repository: fixture.repository,
            proposals: proposals
        )

        let staged = try await service.stageCellChanges(
            snapshot: fixture.snapshot,
            drafts: fixture.drafts
        )

        XCTAssertEqual(staged.map(\.sequence), [1, 2])
        XCTAssertEqual(staged[0].baseEtag, #""source-v1""#)
        XCTAssertNil(staged[1].baseEtag)
        let writes = await transport.allWrites()
        XCTAssertEqual(writes.count, 6)
        XCTAssertEqual(writes[0].uri, staged[0].proposalResourceUri)
        XCTAssertTrue(writes[1].uri.contains("/.data/approvals/"))
        XCTAssertTrue(writes[2].uri.contains("/.data/inbox/files/"))
        XCTAssertEqual(writes[3].uri, staged[1].proposalResourceUri)
        XCTAssertTrue(writes.allSatisfy(\.ifNoneMatch))
    }

    @MainActor
    func testOrderedBatchReportsPartialFailureWithoutRollingBackEarlierWorkflow() async throws {
        let fixture = try makeStructuredFixture()
        let transport = FilesWorkflowRecordingTransport(failingWriteNumber: 4)
        let proposals = FilesProposalService(
            repository: fixture.repository,
            actorWebID: "https://pod.example/alice/profile/card#me",
            workflowTransport: transport
        )
        let service = FilesStructuredResourceService(
            repository: fixture.repository,
            proposals: proposals
        )

        do {
            _ = try await service.stageCellChanges(snapshot: fixture.snapshot, drafts: fixture.drafts)
            XCTFail("Expected the second proposal workflow to fail")
        } catch let error as FilesWorkflowError {
            XCTAssertEqual(error.status, 500)
        }

        let writes = await transport.allWrites()
        let successful = await transport.successfulResourceURIs()
        XCTAssertEqual(writes.count, 4)
        XCTAssertEqual(successful.count, 3)
        XCTAssertTrue(successful.contains(where: { $0.contains("/.data/proposals/cell/") }))
        XCTAssertTrue(successful.contains(where: { $0.contains("/.data/approvals/") }))
        XCTAssertTrue(successful.contains(where: { $0.contains("/.data/inbox/files/") }))
        XCTAssertFalse(successful.contains(writes[3].uri))
    }

    @MainActor
    func testWhiteboardUndoRedoRestoresTheCompleteDeviceLocalLayout() {
        let controller = WhiteboardLayoutController()
        let manager = UndoManager()
        manager.groupsByEvent = false
        let before = StructuredViewStateV1.WhiteboardState(
            camera: .init(x: 0, y: 0, zoom: 1),
            nodes: [
                .init(subjectUri: "urn:subject:a", x: 10, y: 20, width: 210, height: 120, zIndex: 0, groupId: nil),
                .init(subjectUri: "urn:subject:b", x: 260, y: 20, width: 210, height: 120, zIndex: 1, groupId: nil),
            ],
            groups: [],
            relations: []
        )
        let after = StructuredViewStateV1.WhiteboardState(
            camera: .init(x: 42, y: -18, zoom: 1.5),
            hiddenSubjectUris: ["urn:subject:hidden"],
            nodes: [
                .init(subjectUri: "urn:subject:a", x: 80, y: 90, width: 320, height: 180, zIndex: 4, groupId: "group-1"),
                .init(subjectUri: "urn:subject:b", x: 430, y: 90, width: 210, height: 120, zIndex: 5, groupId: "group-1"),
            ],
            groups: [.init(id: "group-1", title: "People", color: "#697A8F")],
            relations: [
                .init(
                    id: "relation-1",
                    fromSubjectUri: "urn:subject:a",
                    toSubjectUri: "urn:subject:b",
                    label: "knows",
                    predicate: "https://schema.org/knows"
                ),
            ]
        )

        controller.synchronize(before)
        manager.beginUndoGrouping()
        controller.replace(after, undoFrom: before, undoManager: manager, actionName: "Edit board")
        manager.endUndoGrouping()
        XCTAssertEqual(controller.layout, after)

        controller.undo(using: manager)
        XCTAssertEqual(controller.layout, before)

        controller.redo(using: manager)
        XCTAssertEqual(controller.layout, after)
    }

    @MainActor
    private func makeStructuredFixture() throws -> (
        repository: FilesModelTestRepository,
        snapshot: FilesStructuredSnapshot,
        drafts: [FilesStructuredCellDraft]
    ) {
        let root = try XCTUnwrap(URL(string: "https://pod.example/alice/"))
        let documentURL = root.appendingPathComponent("private/people.ttl")
        let source = """
        @prefix schema: <https://schema.org/> .
        <#alice> schema:name "Alice" ; schema:status "Todo" .
        """
        let repository = FilesModelTestRepository(root: root)
        let entry = PodFileEntry(
            url: documentURL,
            metadata: PodFileMetadata(mimeType: "text/turtle", etag: #""source-v1""#)
        )
        let document = PodTextDocument(
            url: documentURL,
            text: source,
            mimeType: "text/turtle",
            etag: #""source-v1""#,
            byteCount: Int64(source.utf8.count)
        )
        let projection = FilesStructuredResource.project(
            documentURI: documentURL.absoluteString,
            source: source,
            mimeType: "text/turtle"
        )
        let subject = try XCTUnwrap(projection.rows.first?.subject)
        let name = try XCTUnwrap(projection.rows.first?.cells.first(where: {
            $0.predicate == "https://schema.org/name"
        }))
        let status = try XCTUnwrap(projection.rows.first?.cells.first(where: {
            $0.predicate == "https://schema.org/status"
        }))
        let snapshot = FilesStructuredSnapshot(
            entry: entry,
            document: document,
            canonicalProjection: projection,
            projection: projection,
            pendingProposals: []
        )
        return (
            repository,
            snapshot,
            [
                FilesStructuredCellDraft(
                    subject: subject,
                    predicate: name.predicate,
                    previousValues: name.values,
                    nextValues: ["Alicia"],
                    reason: "Correct name"
                ),
                FilesStructuredCellDraft(
                    subject: subject,
                    predicate: status.predicate,
                    previousValues: status.values,
                    nextValues: ["Doing"],
                    reason: "Move card"
                ),
            ]
        )
    }
}

final class FilesAdvancedServicesTests: XCTestCase {
    @MainActor
    func testScopesMergeOnlyDirectRootsAndBoundRecentResults() async throws {
        let root = try XCTUnwrap(URL(string: "https://pod.example/alice/"))
        let workspace = root.appendingPathComponent("workspaces/current", isDirectory: true)
        let shared = PodFileEntry(url: root.appendingPathComponent("shared.ttl"))
        let rootFolder = PodFileEntry(url: root.appendingPathComponent("Documents", isDirectory: true))
        let workspaceEntry = PodFileEntry(url: workspace.appendingPathComponent("board.ttl"))
        let repository = FilesModelTestRepository(root: root)
        repository.listResults[root] = .success([rootFolder, shared])
        repository.listResults[workspace] = .success([shared, workspaceEntry])
        let service = FilesScopeService(repository: repository)

        let all = try await service.load(
            primaryScope: .all,
            container: nil,
            workspace: workspace,
            chatScope: nil
        )

        XCTAssertEqual(repository.listCalls, [root, workspace])
        XCTAssertEqual(all.map(\.url), [rootFolder.url, shared.url, workspaceEntry.url])

        let recentRepository = FilesModelTestRepository(root: root)
        let resources = (0 ..< 205).map { index in
            PodFileEntry(url: root.appendingPathComponent("file-\(String(format: "%03d", index)).txt"))
        }
        recentRepository.listResults[root] = .success(resources)
        for (index, entry) in resources.enumerated() {
            recentRepository.metadataResults[entry.url] = .success(PodFileMetadata(
                modifiedAt: Date(timeIntervalSince1970: TimeInterval(index))
            ))
        }

        let recent = try await FilesScopeService(repository: recentRepository).load(
            primaryScope: .recent,
            container: nil,
            workspace: nil,
            chatScope: nil
        )

        XCTAssertEqual(recentRepository.metadataCalls.count, FilesContractV1.recentScanLimit)
        XCTAssertEqual(recent.count, FilesContractV1.recentDisplayLimit)
        XCTAssertEqual(recent.first?.name, "file-199.txt")
        XCTAssertEqual(recent.last?.name, "file-180.txt")
    }

    @MainActor
    func testChatScopeUsesOnlyExplicitInPodArtifactsAndWorkspaceChildren() async throws {
        let root = try XCTUnwrap(URL(string: "https://pod.example/alice/"))
        let workspace = root.appendingPathComponent("workspaces/current", isDirectory: true)
        let workspaceEntry = PodFileEntry(url: workspace.appendingPathComponent("notes.md"))
        let attachment = root.appendingPathComponent("chat/photo.png")
        let artifact = root.appendingPathComponent("runtime/result.json")
        let repository = FilesModelTestRepository(root: root)
        repository.listResults[workspace] = .success([workspaceEntry])
        repository.metadataResults[attachment] = .success(PodFileMetadata(mimeType: "image/png"))
        repository.metadataResults[artifact] = .success(PodFileMetadata(mimeType: "application/json"))

        let result = try await FilesScopeService(repository: repository).load(
            primaryScope: .chat,
            container: nil,
            workspace: nil,
            chatScope: FilesChatScope(
                workspaceURI: workspace.absoluteString,
                attachmentURIs: [attachment.absoluteString, "https://evil.example/stolen.txt"],
                runtimeArtifactURIs: [artifact.absoluteString, attachment.absoluteString]
            )
        )

        XCTAssertEqual(result.map(\.url), [workspaceEntry.url, attachment, artifact])
        XCTAssertTrue(result.first(where: { $0.url == workspaceEntry.url })?.tags.contains("workspace") == true)
        XCTAssertTrue(result.first(where: { $0.url == attachment })?.tags.contains("attachment") == true)
        XCTAssertTrue(result.first(where: { $0.url == artifact })?.tags.contains("runtime-artifact") == true)
        XCTAssertEqual(Set(repository.metadataCalls), Set([attachment, artifact]))
    }

    @MainActor
    func testDeviceLocalStateRestoresLegacySceneWithoutTreeNodeIdentity() throws {
        let suiteName = "FilesAdvancedServicesTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let webID = "https://id.example/alice#me"
        let rootURI = "https://pod.example/alice/"
        let resourceURI = "\(rootURI)Documents/report.md"
        let legacy = try JSONSerialization.data(withJSONObject: [
            "fileId": resourceURI,
            "treeNodeId": "obsolete-web-node",
        ])
        defaults.set(legacy, forKey: FilesSceneStorage.key(webID: webID))

        let scene = FilesSceneStore(defaults: defaults).load(
            webID: webID,
            fallbackContainerURI: rootURI
        )

        XCTAssertEqual(scene?.resourceUri, resourceURI)
        XCTAssertEqual(scene?.containerUri, "\(rootURI)Documents/")

        let documentURI = "\(rootURI)private/people.ttl"
        var state = StructuredViewStateV1.defaultValue(documentURI: documentURI)
        state.viewMode = .whiteboard
        state.whiteboard.camera = .init(x: 42, y: -5, zoom: 1.5)
        let store = FilesStructuredViewStateStore(defaults: defaults)
        store.save(state, webID: webID)

        XCTAssertEqual(store.load(webID: webID, documentURI: documentURI), state)
        XCTAssertNil(defaults.object(forKey: "\(documentURI).meta"))
    }

    @MainActor
    func testFavoriteUsesRelationshipResourceAndETagDelete() async throws {
        let root = try XCTUnwrap(URL(string: "https://pod.example/alice/"))
        let target = PodFileEntry(url: root.appendingPathComponent("Documents/report.md"))
        let requests = FilesRequestLog()
        let statuses = FilesHTTPStatusSequence([200, 200, 201, 200, 204])
        let client = AuthenticatedPodHTTPClient(
            authProvider: FilesTestAuthProvider(),
            podRootURL: root,
            transport: PodHTTPTransport { request in
                await requests.record(request)
                let status = await statuses.next()
                let headers = request.httpMethod == "HEAD" && request.url?.path.contains("favorites/files-") == true
                    ? ["ETag": #""favorite-v1""#] : [:]
                return Self.response(request, status: status, headers: headers)
            }
        )
        let service = FilesFavoriteService(
            repository: FilesModelTestRepository(root: root),
            client: client
        )

        let favorite = try await service.add(
            target,
            container: root.appendingPathComponent("Documents", isDirectory: true)
        )
        try await service.remove(targetURI: target.url.absoluteString)

        XCTAssertEqual(favorite.targetUri, target.url.absoluteString)
        XCTAssertEqual(favorite.scene.resourceUri, target.url.absoluteString)
        XCTAssertEqual(favorite.scene.containerUri, "https://pod.example/alice/Documents/")
        let recorded = await requests.requests
        XCTAssertEqual(recorded.map(\.httpMethod), ["HEAD", "HEAD", "PUT", "HEAD", "DELETE"])
        XCTAssertEqual(recorded[2].value(forHTTPHeaderField: "If-None-Match"), "*")
        XCTAssertEqual(recorded[4].value(forHTTPHeaderField: "If-Match"), #""favorite-v1""#)
        XCTAssertNotNil(FilesWorkflow.parseFavorite(
            String(decoding: recorded[2].httpBody ?? Data(), as: UTF8.self),
            resourceURI: recorded[2].url!.absoluteString
        ))

        let resourceURI = try FilesWorkflow.favoriteResourceURI(
            podRootURI: root.absoluteString,
            targetURI: target.url.absoluteString
        )
        let persisted = FilesFavoriteTarget(
            id: "\(resourceURI)#favorite",
            targetUri: target.url.absoluteString,
            title: target.name,
            scene: FilesSceneTarget(
                resourceUri: target.url.absoluteString,
                containerUri: "https://pod.example/alice/Documents/"
            ),
            createdAt: "2026-08-05T00:00:00.000Z"
        )
        let racedRepository = FilesModelTestRepository(root: root)
        racedRepository.textResults[URL(string: resourceURI)!] = .success(PodTextDocument(
            url: URL(string: resourceURI)!,
            text: try FilesWorkflow.renderFavorite(persisted),
            mimeType: "text/turtle",
            etag: #""favorite-v1""#,
            byteCount: 1
        ))
        let racedStatuses = FilesHTTPStatusSequence([200, 200, 412])
        let racedService = FilesFavoriteService(
            repository: racedRepository,
            client: AuthenticatedPodHTTPClient(
                authProvider: FilesTestAuthProvider(),
                podRootURL: root,
                transport: PodHTTPTransport { request in
                    Self.response(request, status: await racedStatuses.next())
                }
            )
        )

        let restored = try await racedService.add(
            target,
            container: root.appendingPathComponent("Documents", isDirectory: true)
        )
        XCTAssertEqual(restored, persisted)
    }

    @MainActor
    func testSidecarUsesActualLinkedMetadataAndStagesACPForReview() async throws {
        let root = try XCTUnwrap(URL(string: "https://pod.example/alice/"))
        let owner = root.appendingPathComponent("private/people.ttl")
        let requests = FilesRequestLog()
        let transport = PodHTTPTransport { request in
            await requests.record(request)
            let url = request.url!.absoluteString
            if request.httpMethod == "HEAD", url == owner.absoluteString {
                return Self.response(request, status: 200, headers: [
                    "Link": "<./linked-meta.ttl>; rel=\"describedby\", <../policies/people.acr>; rel=\"http://www.w3.org/ns/solid/acp#accessControl\"",
                    "WAC-Allow": "user=\"read\"",
                ])
            }
            if url.hasSuffix("/private/linked-meta.ttl") {
                return Self.response(
                    request,
                    status: 200,
                    headers: ["Content-Type": "text/turtle", "ETag": #""meta-v1""#],
                    body: "<#entry> <https://schema.org/name> \"People\" ."
                )
            }
            if url.hasSuffix("people.ttl.acr") {
                return Self.response(
                    request,
                    status: 200,
                    headers: ["Content-Type": "text/turtle", "ETag": #""acr-v1""#],
                    body: "<#acr> a <https://www.w3.org/ns/solid/acp#AccessControlResource> ."
                )
            }
            return Self.response(request, status: 404)
        }
        let repository = FilesModelTestRepository(root: root)
        let workflow = FilesWorkflowRecordingTransport()
        let proposals = FilesProposalService(
            repository: repository,
            actorWebID: "https://id.example/alice#me",
            workflowTransport: workflow
        )
        let service = FilesSidecarService(
            repository: repository,
            proposals: proposals,
            client: AuthenticatedPodHTTPClient(
                authProvider: FilesTestAuthProvider(),
                podRootURL: root,
                transport: transport
            )
        )

        let snapshot = try await service.load(PodFileEntry(url: owner))
        let staged = try await service.stageAccessRequest(
            snapshot: snapshot,
            draft: FilesAccessRequestDraft(
                audience: .agent,
                agentWebID: "https://id.example/bob#me",
                role: .editor,
                reason: "Collaborate"
            )
        )

        XCTAssertEqual(snapshot.actualMeta.uri, "https://pod.example/alice/private/linked-meta.ttl")
        XCTAssertEqual(snapshot.activeAccessSource?.provider, .acr)
        XCTAssertEqual(snapshot.activeAccessSource?.inheritance, .inheritedOrCandidate)
        XCTAssertEqual(snapshot.wacAllow, "user=\"read\"")
        XCTAssertEqual(staged.provider, "acr")
        XCTAssertEqual(staged.targetPolicyUri, snapshot.acr.uri)
        let successfulResources = await workflow.successfulResourceURIs()
        XCTAssertTrue(successfulResources.contains(staged.proposalResourceUri))
    }

    @MainActor
    func testSourceImportHasNoCredentialsAndDeletesTemporaryDownload() async throws {
        let root = try XCTUnwrap(URL(string: "https://pod.example/alice/"))
        let sourceURL = try XCTUnwrap(URL(string: "https://public.example/article"))
        let temporaryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("linx-source-test-\(UUID().uuidString).html")
        defer { try? FileManager.default.removeItem(at: temporaryURL) }
        let html = "<html><head><title>Imported page</title><script>secret()</script></head><body><main>\(String(repeating: "A", count: 20_000))</main></body></html>"
        try Data(html.utf8).write(to: temporaryURL, options: .atomic)
        let sourceRequests = FilesRequestLog()
        let sourceTransport = FilesUnauthenticatedSourceTransport { request in
            await sourceRequests.record(request)
            return (
                temporaryURL,
                HTTPURLResponse(
                    url: sourceURL,
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: ["Content-Type": "text/html; charset=utf-8"]
                )!
            )
        }
        let repository = FilesModelTestRepository(root: root)
        let workflow = FilesWorkflowRecordingTransport(sourceCardRace: true)
        let proposals = FilesProposalService(
            repository: repository,
            actorWebID: "https://id.example/alice#me",
            workflowTransport: workflow
        )
        let service = FilesSourceImportService(
            repository: repository,
            proposals: proposals,
            workflowTransport: workflow,
            sourceTransport: sourceTransport
        )

        let result = try await service.importSource(
            sourceURI: sourceURL.absoluteString,
            title: "Imported page",
            sourceKind: .url,
            into: root.appendingPathComponent("private/sources", isDirectory: true)
        )

        let recordedSourceRequests = await sourceRequests.requests
        let request = try XCTUnwrap(recordedSourceRequests.first)
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
        XCTAssertEqual(result.plan.sourceProposal.proposedContent?.count, FilesSourceIngest.maxImportedCharacters)
        XCTAssertFalse(result.plan.sourceProposal.proposedContent?.contains("<script>") ?? true)
        XCTAssertFalse(result.plan.writesCanonicalContent)
        XCTAssertFalse(FileManager.default.fileExists(atPath: temporaryURL.path))
    }

    @MainActor
    func testApprovalInvalidationOnlyNotifiesActiveLeases() async {
        let root = URL(string: "https://pod.example/alice/")!
        let service = FilesApprovalSubscriptionService(
            podRootURL: root,
            authController: AuthSessionController()
        )
        let notified = expectation(description: "active lease invalidated")
        let lease = service.acquire { notified.fulfill() }

        service.invalidateNow()
        await fulfillment(of: [notified], timeout: 1)
        service.release(lease)

        let released = expectation(description: "released lease stays quiet")
        released.isInverted = true
        let secondLease = service.acquire { released.fulfill() }
        service.release(secondLease)
        service.invalidateNow()
        await fulfillment(of: [released], timeout: 0.1)
    }

    private nonisolated static func response(
        _ request: URLRequest,
        status: Int,
        headers: [String: String] = [:],
        body: String = ""
    ) -> (Data, URLResponse) {
        (
            Data(body.utf8),
            HTTPURLResponse(
                url: request.url!,
                statusCode: status,
                httpVersion: nil,
                headerFields: headers
            )!
        )
    }
}

final class PodFileRepositoryTests: XCTestCase {
    @MainActor
    func testListUsesContainerSPARQLEndpointAndFiltersHiddenAndExternalResources() async throws {
        let root = try XCTUnwrap(URL(string: "https://pod.example/alice/"))
        let body = """
        {
          "results": {
            "bindings": [
              { "resource": { "type": "uri", "value": "https://pod.example/alice/report.txt" } },
              { "resource": { "type": "uri", "value": "https://pod.example/alice/Documents/" } },
              { "resource": { "type": "uri", "value": "https://pod.example/alice/report.txt.meta" } },
              { "resource": { "type": "uri", "value": "https://pod.example/alice/report.txt" } },
              { "resource": { "type": "uri", "value": "https://evil.example/stolen.txt" } }
            ]
          }
        }
        """
        let script = FilesScriptedHTTP([
            .init(status: 200, body: Data(body.utf8)),
        ])
        let repository = makeRepository(root: root, script: script)

        let entries = try await repository.list(container: root)

        XCTAssertEqual(entries.map(\.url.absoluteString), [
            "https://pod.example/alice/Documents/",
            "https://pod.example/alice/report.txt",
        ])
        let requests = await script.requests
        let request = try XCTUnwrap(requests.first)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.absoluteString, "https://pod.example/alice/-/sparql")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/sparql-query")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/sparql-results+json")
        let query = try XCTUnwrap(request.httpBody.flatMap { String(data: $0, encoding: .utf8) })
        XCTAssertTrue(query.contains("<https://pod.example/alice/> <http://www.w3.org/ns/ldp#contains> ?resource"))
    }

    @MainActor
    func testListMapsMissingSPARQLProviderToUnsupportedProvider() async throws {
        let root = try XCTUnwrap(URL(string: "https://pod.example/alice/"))
        let script = FilesScriptedHTTP([.init(status: 404)])
        let repository = makeRepository(root: root, script: script)

        await assertPodFileError(.unsupportedProvider) {
            _ = try await repository.list(container: root)
        }
    }

    @MainActor
    func testRepositoryMapsForbiddenWithoutExpiringAuthSession() async throws {
        let root = try XCTUnwrap(URL(string: "https://pod.example/alice/"))
        let script = FilesScriptedHTTP([.init(status: 403)])
        let auth = FilesTestAuthProvider()
        let repository = PodFileRepository(
            podRootURL: root,
            authProvider: auth,
            transport: PodHTTPTransport { request in
                try await script.respond(to: request)
            }
        )

        await assertPodFileError(.forbidden) {
            _ = try await repository.metadata(for: root.appendingPathComponent("private.txt"))
        }

        XCTAssertEqual(auth.forceRefreshCalls, [false])
        XCTAssertTrue(auth.expiredMessages.isEmpty)
    }

    @MainActor
    func testCreateAndSaveTextUseConditionalHeadersAndETags() async throws {
        let root = try XCTUnwrap(URL(string: "https://pod.example/alice/"))
        let script = FilesScriptedHTTP([
            .init(status: 201, headers: ["ETag": #""v1""#]),
            .init(status: 204, headers: ["ETag": #""v2""#]),
        ])
        let repository = makeRepository(root: root, script: script)

        let created = try await repository.createFile(
            named: "data.json",
            contents: #"{"value":1}"#,
            mimeType: "application/json",
            in: root
        )
        let original = PodTextDocument(
            url: created.url,
            text: #"{"value":1}"#,
            mimeType: "application/json",
            etag: #""v1""#,
            byteCount: 11
        )
        let saved = try await repository.saveText(original, content: #"{"value":2}"#)

        XCTAssertEqual(saved.etag, #""v2""#)
        let requests = await script.requests
        XCTAssertEqual(requests.map(\.httpMethod), ["PUT", "PUT"])
        XCTAssertEqual(requests[0].value(forHTTPHeaderField: "If-None-Match"), "*")
        XCTAssertEqual(requests[0].value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertEqual(requests[1].value(forHTTPHeaderField: "If-Match"), #""v1""#)
        XCTAssertNil(requests[1].value(forHTTPHeaderField: "If-None-Match"))
    }

    @MainActor
    func testSaveMapsPreconditionFailureToConflict() async throws {
        let root = try XCTUnwrap(URL(string: "https://pod.example/alice/"))
        let script = FilesScriptedHTTP([.init(status: 412)])
        let repository = makeRepository(root: root, script: script)
        let document = PodTextDocument(
            url: root.appendingPathComponent("notes.txt"),
            text: "before",
            mimeType: "text/plain",
            etag: #""v1""#,
            byteCount: 6
        )

        await assertPodFileError(.conflict) {
            _ = try await repository.saveText(document, content: "after")
        }
    }

    @MainActor
    func testSaveRefreshesETagWithHeadWhenPutOmitsValidator() async throws {
        let root = try XCTUnwrap(URL(string: "https://pod.example/alice/"))
        let resource = root.appendingPathComponent("notes.txt")
        let script = FilesScriptedHTTP([
            .init(status: 204),
            .init(status: 200, headers: ["ETag": #""v2""#]),
        ])
        let repository = makeRepository(root: root, script: script)
        let document = PodTextDocument(
            url: resource,
            text: "before",
            mimeType: "text/plain",
            etag: #""v1""#,
            byteCount: 6
        )

        let saved = try await repository.saveText(document, content: "after")

        XCTAssertEqual(saved.etag, #""v2""#)
        let requests = await script.requests
        XCTAssertEqual(requests.map(\.httpMethod), ["PUT", "HEAD"])
        XCTAssertEqual(requests[0].value(forHTTPHeaderField: "If-Match"), #""v1""#)
    }

    @MainActor
    func testRDFDocumentIsReadOnlyAndNeverSent() async throws {
        let root = try XCTUnwrap(URL(string: "https://pod.example/alice/"))
        let script = FilesScriptedHTTP([])
        let repository = makeRepository(root: root, script: script)
        let document = PodTextDocument(
            url: root.appendingPathComponent("model.ttl"),
            text: "<> a <urn:Type> .",
            mimeType: "text/turtle",
            etag: #""v1""#,
            byteCount: 16
        )

        await assertPodFileError(.unsupportedOperation) {
            _ = try await repository.saveText(document, content: "<> a <urn:Changed> .")
        }
        let requests = await script.requests
        XCTAssertTrue(requests.isEmpty)
    }

    @MainActor
    func testInvalidJSONIsRejectedBeforeNetworkRequest() async throws {
        let root = try XCTUnwrap(URL(string: "https://pod.example/alice/"))
        let script = FilesScriptedHTTP([])
        let repository = makeRepository(root: root, script: script)

        await assertPodFileError(.invalidJSON) {
            _ = try await repository.createFile(
                named: "invalid.json",
                contents: "{not-json}",
                mimeType: "application/json",
                in: root
            )
        }
        let requests = await script.requests
        XCTAssertTrue(requests.isEmpty)
    }

    @MainActor
    func testCreateFolderFallsBackFromMKCOLToLDPPost() async throws {
        let root = try XCTUnwrap(URL(string: "https://pod.example/alice/"))
        let script = FilesScriptedHTTP([
            .init(status: 405),
            .init(status: 201, headers: ["Location": "Archive/"]),
        ])
        let repository = makeRepository(root: root, script: script)

        let folder = try await repository.createFolder(named: "Archive", in: root)

        XCTAssertEqual(folder.url.absoluteString, "https://pod.example/alice/Archive/")
        let requests = await script.requests
        XCTAssertEqual(requests.map(\.httpMethod), ["MKCOL", "POST"])
        XCTAssertEqual(requests[0].value(forHTTPHeaderField: "If-None-Match"), "*")
        XCTAssertEqual(requests[1].url, root)
        XCTAssertEqual(requests[1].value(forHTTPHeaderField: "Slug"), "Archive")
        XCTAssertEqual(
            requests[1].value(forHTTPHeaderField: "Link"),
            #"<http://www.w3.org/ns/ldp#BasicContainer>; rel="type""#
        )
    }

    @MainActor
    func testCopyFallsBackToGetAndConditionalPutForRegularFile() async throws {
        let root = try XCTUnwrap(URL(string: "https://pod.example/alice/"))
        let source = root.appendingPathComponent("report.txt")
        let destinationContainer = root.appendingPathComponent("Archive", isDirectory: true)
        let script = FilesScriptedHTTP([
            .init(status: 405),
            .init(status: 200, headers: ["Content-Type": "text/plain", "ETag": #""source""#], body: Data("hello".utf8)),
            .init(status: 201, headers: ["ETag": #""destination""#]),
            .init(status: 404),
        ])
        let repository = makeRepository(root: root, script: script)

        let copied = try await repository.copy(source, to: destinationContainer, named: nil)

        XCTAssertEqual(copied.url.absoluteString, "https://pod.example/alice/Archive/report.txt")
        let requests = await script.requests
        XCTAssertEqual(requests.map(\.httpMethod), ["COPY", "GET", "PUT", "GET"])
        XCTAssertEqual(requests[0].value(forHTTPHeaderField: "Destination"), copied.url.absoluteString)
        XCTAssertEqual(requests[0].value(forHTTPHeaderField: "Overwrite"), "F")
        XCTAssertEqual(requests[2].value(forHTTPHeaderField: "If-None-Match"), "*")
        let uploads = await script.uploads
        XCTAssertEqual(uploads.first?.data, Data("hello".utf8))
    }

    @MainActor
    func testMoveFallbackRollsBackDestinationWhenSourceDeleteFails() async throws {
        let root = try XCTUnwrap(URL(string: "https://pod.example/alice/"))
        let source = root.appendingPathComponent("report.txt")
        let destinationContainer = root.appendingPathComponent("Archive", isDirectory: true)
        let script = FilesScriptedHTTP([
            .init(status: 501),
            .init(status: 200, headers: ["Content-Type": "text/plain", "ETag": #""source""#], body: Data("hello".utf8)),
            .init(status: 201, headers: ["ETag": #""destination""#]),
            .init(status: 500),
            .init(status: 204),
        ])
        let repository = makeRepository(root: root, script: script)

        await assertPodFileError(.http(status: 500)) {
            _ = try await repository.move(source, to: destinationContainer, named: nil)
        }

        let requests = await script.requests
        XCTAssertEqual(requests.map(\.httpMethod), ["MOVE", "GET", "PUT", "DELETE", "DELETE"])
        XCTAssertEqual(requests[3].url, source)
        XCTAssertEqual(requests[3].value(forHTTPHeaderField: "If-Match"), #""source""#)
        XCTAssertEqual(requests[4].url?.absoluteString, "https://pod.example/alice/Archive/report.txt")
        XCTAssertEqual(requests[4].value(forHTTPHeaderField: "If-Match"), #""destination""#)
    }

    @MainActor
    func testCopyRewritesMetaCompanionAfterMainResource() async throws {
        let root = try XCTUnwrap(URL(string: "https://pod.example/alice/"))
        let source = root.appendingPathComponent("report.txt")
        let destinationContainer = root.appendingPathComponent("Archive", isDirectory: true)
        let metadata = Data("""
        @prefix rdfs: <http://www.w3.org/2000/01/rdf-schema#> .
        <https://pod.example/alice/report.txt> rdfs:label "Report" .
        """.utf8)
        let script = FilesScriptedHTTP([
            .init(status: 201),
            .init(status: 200, headers: ["Content-Type": "text/turtle"], body: metadata),
            .init(status: 204),
        ])
        let repository = makeRepository(root: root, script: script)

        _ = try await repository.copy(source, to: destinationContainer, named: "renamed.txt")

        let requests = await script.requests
        XCTAssertEqual(requests.map(\.httpMethod), ["COPY", "GET", "PATCH"])
        XCTAssertEqual(requests[0].url, source)
        XCTAssertEqual(requests[1].url?.absoluteString, "https://pod.example/alice/report.txt.meta")
        XCTAssertEqual(requests[2].url?.absoluteString, "https://pod.example/alice/Archive/renamed.txt.meta")
        let patch = String(decoding: try XCTUnwrap(requests[2].httpBody), as: UTF8.self)
        XCTAssertTrue(patch.contains("<https://pod.example/alice/Archive/renamed.txt>"))
        XCTAssertFalse(patch.contains("<https://pod.example/alice/report.txt>"))
    }

    @MainActor
    func testDeleteRemovesExistingMetaCompanion() async throws {
        let root = try XCTUnwrap(URL(string: "https://pod.example/alice/"))
        let source = root.appendingPathComponent("report.txt")
        let script = FilesScriptedHTTP([
            .init(status: 200),
            .init(status: 200, headers: ["Content-Type": "text/turtle", "ETag": #""meta""#], body: Data("metadata".utf8)),
            .init(status: 204),
            .init(status: 200, headers: ["ETag": #""main""#]),
            .init(status: 204),
        ])
        let repository = makeRepository(root: root, script: script)

        try await repository.delete(source)

        let requests = await script.requests
        XCTAssertEqual(requests.map(\.httpMethod), ["HEAD", "GET", "DELETE", "HEAD", "DELETE"])
        XCTAssertEqual(requests[2].url?.absoluteString, "https://pod.example/alice/report.txt.meta")
        XCTAssertEqual(requests[4].url, source)
        XCTAssertEqual(requests[4].value(forHTTPHeaderField: "If-Match"), #""main""#)
    }

    @MainActor
    func testDeleteRestoresMetaWhenMainResourceDeleteFails() async throws {
        let root = try XCTUnwrap(URL(string: "https://pod.example/alice/"))
        let source = root.appendingPathComponent("report.txt")
        let metadata = Data("<> a <urn:Metadata> .".utf8)
        let script = FilesScriptedHTTP([
            .init(status: 200),
            .init(status: 200, headers: ["Content-Type": "text/turtle", "ETag": #""meta""#], body: metadata),
            .init(status: 204),
            .init(status: 200, headers: ["ETag": #""main""#]),
            .init(status: 403),
            .init(status: 201),
        ])
        let repository = makeRepository(root: root, script: script)

        await assertPodFileError(.forbidden) {
            try await repository.delete(source)
        }

        let requests = await script.requests
        XCTAssertEqual(requests.map(\.httpMethod), ["HEAD", "GET", "DELETE", "HEAD", "DELETE", "PUT"])
        XCTAssertEqual(requests[5].url?.absoluteString, "https://pod.example/alice/report.txt.meta")
        XCTAssertEqual(requests[5].value(forHTTPHeaderField: "If-None-Match"), "*")
        XCTAssertEqual(requests[5].httpBody, metadata)
    }

    @MainActor
    func testCopyLetsProviderMaintainReadOnlyMetaAuxiliary() async throws {
        let root = try XCTUnwrap(URL(string: "https://pod.example/alice/"))
        let source = root.appendingPathComponent("report.txt")
        let metadata = Data("""
        @prefix rdfs: <http://www.w3.org/2000/01/rdf-schema#> .
        <https://pod.example/alice/report.txt> rdfs:label "Report" .
        """.utf8)
        let script = FilesScriptedHTTP([
            .init(status: 201),
            .init(status: 200, headers: ["Content-Type": "text/turtle"], body: metadata),
            .init(
                status: 409,
                body: Data(#"{"name":"ConflictHttpError","message":"Not allowed to delete metadata resources directly."}"#.utf8)
            ),
        ])
        let repository = makeRepository(root: root, script: script)

        let copied = try await repository.copy(source, to: root, named: "copy.txt")

        XCTAssertEqual(copied.url.absoluteString, "https://pod.example/alice/copy.txt")
        let requests = await script.requests
        XCTAssertEqual(requests.map(\.httpMethod), ["COPY", "GET", "PATCH"])
        XCTAssertEqual(requests[2].url?.absoluteString, "https://pod.example/alice/copy.txt.meta")
    }

    @MainActor
    func testDeleteLetsProviderMaintainReadOnlyMetaAuxiliary() async throws {
        let root = try XCTUnwrap(URL(string: "https://pod.example/alice/"))
        let source = root.appendingPathComponent("report.txt")
        let script = FilesScriptedHTTP([
            .init(status: 200),
            .init(status: 200, headers: ["Content-Type": "text/turtle", "ETag": #""meta""#], body: Data("metadata".utf8)),
            .init(
                status: 409,
                body: Data(#"{"name":"ConflictHttpError","message":"Not allowed to delete metadata resources directly."}"#.utf8)
            ),
            .init(status: 200, headers: ["ETag": #""main""#]),
            .init(status: 205),
        ])
        let repository = makeRepository(root: root, script: script)

        try await repository.delete(source)

        let requests = await script.requests
        XCTAssertEqual(requests.map(\.httpMethod), ["HEAD", "GET", "DELETE", "HEAD", "DELETE"])
        XCTAssertEqual(requests.last?.url, source)
        XCTAssertEqual(requests.last?.value(forHTTPHeaderField: "If-Match"), #""main""#)
    }

    @MainActor
    func testDeleteStopsWhenWritableMetaChangedAfterSnapshot() async throws {
        let root = try XCTUnwrap(URL(string: "https://pod.example/alice/"))
        let source = root.appendingPathComponent("report.txt")
        let script = FilesScriptedHTTP([
            .init(status: 200),
            .init(
                status: 200,
                headers: ["Content-Type": "text/turtle", "ETag": #""meta-v1""#],
                body: Data("metadata".utf8)
            ),
            .init(status: 412),
        ])
        let repository = makeRepository(root: root, script: script)

        await assertPodFileError(.conflict) {
            try await repository.delete(source)
        }

        let requests = await script.requests
        XCTAssertEqual(requests.map(\.httpMethod), ["HEAD", "GET", "DELETE"])
        XCTAssertEqual(requests.last?.url?.absoluteString, "https://pod.example/alice/report.txt.meta")
        XCTAssertEqual(requests.last?.value(forHTTPHeaderField: "If-Match"), #""meta-v1""#)
        XCTAssertFalse(requests.contains { $0.url == source })
    }

    @MainActor
    func testDeleteDoesNotTreatUnknownMetaConflictAsProviderManaged() async throws {
        let root = try XCTUnwrap(URL(string: "https://pod.example/alice/"))
        let source = root.appendingPathComponent("report.txt")
        let script = FilesScriptedHTTP([
            .init(status: 200),
            .init(
                status: 200,
                headers: ["Content-Type": "text/turtle", "ETag": #""meta-v1""#],
                body: Data("metadata".utf8)
            ),
            .init(status: 409, body: Data(#"{"message":"another conflict"}"#.utf8)),
        ])
        let repository = makeRepository(root: root, script: script)

        await assertPodFileError(.conflict) {
            try await repository.delete(source)
        }

        let requests = await script.requests
        XCTAssertEqual(requests.map(\.httpMethod), ["HEAD", "GET", "DELETE"])
        XCTAssertFalse(requests.contains { $0.url == source })
    }

    @MainActor
    func testContainerTransferDoesNotUseUnsafeRecursiveFallback() async throws {
        let root = try XCTUnwrap(URL(string: "https://pod.example/alice/"))
        let source = root.appendingPathComponent("Folder", isDirectory: true)
        let script = FilesScriptedHTTP([.init(status: 405)])
        let repository = makeRepository(root: root, script: script)

        await assertPodFileError(.unsupportedOperation) {
            _ = try await repository.copy(source, to: root, named: "Folder copy")
        }

        let requests = await script.requests
        XCTAssertEqual(requests.map(\.httpMethod), ["COPY"])
    }

    @MainActor
    func testTextReadAndBinaryDownloadPreserveBytesWithoutPublishedData() async throws {
        let root = try XCTUnwrap(URL(string: "https://pod.example/alice/"))
        let textURL = root.appendingPathComponent("notes.txt")
        let binaryURL = root.appendingPathComponent("payload.bin")
        let binary = Data([0, 1, 2, 255])
        let script = FilesScriptedHTTP([
            .init(status: 200, headers: [
                "Content-Type": "text/plain; charset=utf-8",
                "Content-Length": "5",
                "ETag": #""text-v1""#,
            ]),
            .init(status: 200, headers: [
                "Content-Type": "text/plain; charset=utf-8",
                "ETag": #""text-v1""#,
            ], body: Data("hello".utf8)),
            .init(status: 200, headers: ["Content-Type": "application/octet-stream"], body: binary),
        ])
        let repository = makeRepository(root: root, script: script)

        let document = try await repository.readText(textURL)
        let downloaded = try await repository.download(binaryURL)
        defer { try? FileManager.default.removeItem(at: downloaded) }

        XCTAssertEqual(document.text, "hello")
        XCTAssertEqual(document.etag, #""text-v1""#)
        XCTAssertEqual(document.byteCount, 5)
        XCTAssertEqual(try Data(contentsOf: downloaded), binary)
        let requests = await script.requests
        XCTAssertEqual(requests.map(\.httpMethod), ["HEAD", "GET", "GET"])
    }

    @MainActor
    func testFolderUploadCreatesHierarchyAndUsesFileBackedRequests() async throws {
        let localRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("linx-files-tests-\(UUID().uuidString)", isDirectory: true)
        let nested = localRoot.appendingPathComponent("nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try Data("root".utf8).write(to: localRoot.appendingPathComponent("root.txt"))
        try Data([0, 1, 2]).write(to: nested.appendingPathComponent("inside.bin"))
        defer { try? FileManager.default.removeItem(at: localRoot) }

        let root = try XCTUnwrap(URL(string: "https://pod.example/alice/"))
        let script = FilesScriptedHTTP([
            .init(status: 201),
            .init(status: 201),
            .init(status: 201),
            .init(status: 201),
        ])
        let repository = makeRepository(root: root, script: script)

        let uploadedRoot = try await repository.upload(file: localRoot, to: root)

        let remoteRoot = "https://pod.example/alice/\(localRoot.lastPathComponent)/"
        XCTAssertEqual(uploadedRoot.url.absoluteString, remoteRoot)
        let requests = await script.requests
        XCTAssertEqual(requests.map(\.httpMethod), ["MKCOL", "MKCOL", "PUT", "PUT"])
        XCTAssertEqual(requests[0].url?.absoluteString, remoteRoot)
        XCTAssertEqual(requests[1].url?.absoluteString, remoteRoot + "nested/")
        XCTAssertEqual(Set(requests.suffix(2).compactMap { $0.url?.absoluteString }), [
            remoteRoot + "nested/inside.bin",
            remoteRoot + "root.txt",
        ])
        XCTAssertTrue(requests.suffix(2).allSatisfy { $0.httpBody == nil })

        let uploads = await script.uploads
        XCTAssertEqual(uploads.count, 2)
        XCTAssertEqual(Set(uploads.map(\.data)), [Data("root".utf8), Data([0, 1, 2])])
    }

    @MainActor
    func testBatchUploadReportsPartialSuccessWithoutRollingBackCompletedItems() async throws {
        let localRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("linx-upload-progress-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: localRoot, withIntermediateDirectories: true)
        let first = localRoot.appendingPathComponent("first.txt")
        let second = localRoot.appendingPathComponent("second.txt")
        try Data("first".utf8).write(to: first)
        try Data("second".utf8).write(to: second)
        defer { try? FileManager.default.removeItem(at: localRoot) }

        let root = try XCTUnwrap(URL(string: "https://pod.example/alice/"))
        let script = FilesScriptedHTTP([
            .init(status: 201),
            .init(status: 412),
        ])
        let repository = makeRepository(root: root, script: script)

        let progress = await repository.upload(items: [first, second], to: root)

        XCTAssertEqual(progress.totalCount, 2)
        XCTAssertEqual(progress.completedCount, 2)
        XCTAssertEqual(progress.succeededCount, 1)
        XCTAssertEqual(progress.failedCount, 1)
        XCTAssertEqual(progress.failures.first?.source, second)
        XCTAssertEqual(progress.failures.first?.error, .conflict)
        let requests = await script.requests
        XCTAssertEqual(requests.map(\.httpMethod), ["PUT", "PUT"])
        XCTAssertFalse(requests.contains(where: { $0.httpMethod == "DELETE" }))
    }

    @MainActor
    func testFolderUploadContinuesAfterAChildFailureAndKeepsSuccesses() async throws {
        let localRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("linx-folder-partial-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: localRoot, withIntermediateDirectories: true)
        try Data("a".utf8).write(to: localRoot.appendingPathComponent("a.txt"))
        try Data("b".utf8).write(to: localRoot.appendingPathComponent("b.txt"))
        try Data("c".utf8).write(to: localRoot.appendingPathComponent("c.txt"))
        defer { try? FileManager.default.removeItem(at: localRoot) }

        let root = try XCTUnwrap(URL(string: "https://pod.example/alice/"))
        let script = FilesScriptedHTTP([
            .init(status: 201),
            .init(status: 201),
            .init(status: 412),
            .init(status: 201),
        ])
        let repository = makeRepository(root: root, script: script)

        let progress = await repository.upload(items: [localRoot], to: root)

        let requests = await script.requests
        let uploads = await script.uploads
        XCTAssertEqual(progress.totalCount, 4)
        XCTAssertEqual(progress.completedCount, 4)
        XCTAssertEqual(progress.succeededCount, 3)
        XCTAssertEqual(progress.failedCount, 1)
        XCTAssertEqual(progress.failures.first?.source.lastPathComponent, "b.txt")
        XCTAssertEqual(progress.failures.first?.error, .conflict)
        XCTAssertEqual(requests.map(\.httpMethod), ["MKCOL", "PUT", "PUT", "PUT"])
        XCTAssertEqual(uploads.count, 3)
        XCTAssertFalse(requests.contains(where: { $0.httpMethod == "DELETE" }))
    }

    @MainActor
    private func makeRepository(root: URL, script: FilesScriptedHTTP) -> PodFileRepository {
        let transport = PodHTTPTransport(
            data: { request in
                try await script.respond(to: request)
            },
            uploadFile: { request, fileURL in
                try await script.respondToUpload(request: request, fileURL: fileURL)
            }
        )
        return PodFileRepository(
            podRootURL: root,
            authProvider: FilesTestAuthProvider(),
            transport: transport
        )
    }

    @MainActor
    private func assertPodFileError(
        _ expected: PodFileError,
        operation: () async throws -> Void,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        do {
            try await operation()
            XCTFail("Expected \(expected)", file: file, line: line)
        } catch let error as PodFileError {
            XCTAssertEqual(error, expected, file: file, line: line)
        } catch {
            XCTFail("Expected PodFileError, got \(error)", file: file, line: line)
        }
    }
}

private actor FilesRequestLog {
    private(set) var requests: [URLRequest] = []

    func record(_ request: URLRequest) {
        requests.append(request)
    }
}

private struct FilesHTTPStub: Sendable {
    let status: Int
    let headers: [String: String]
    let body: Data

    init(status: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.status = status
        self.headers = headers
        self.body = body
    }
}

private struct FilesRecordedUpload: Sendable {
    let request: URLRequest
    let fileURL: URL
    let data: Data
}

private actor FilesScriptedHTTP {
    private var stubs: [FilesHTTPStub]
    private(set) var requests: [URLRequest] = []
    private(set) var uploads: [FilesRecordedUpload] = []

    init(_ stubs: [FilesHTTPStub]) {
        self.stubs = stubs
    }

    func respond(to request: URLRequest) throws -> (Data, URLResponse) {
        requests.append(request)
        return try response(for: request)
    }

    func respondToUpload(request: URLRequest, fileURL: URL) throws -> (Data, URLResponse) {
        requests.append(request)
        uploads.append(FilesRecordedUpload(
            request: request,
            fileURL: fileURL,
            data: try Data(contentsOf: fileURL)
        ))
        return try response(for: request)
    }

    private func response(for request: URLRequest) throws -> (Data, URLResponse) {
        guard stubs.isEmpty == false else {
            throw URLError(.badServerResponse)
        }
        let stub = stubs.removeFirst()
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: stub.status,
            httpVersion: nil,
            headerFields: stub.headers
        )!
        return (stub.body, response)
    }
}

private actor FilesWorkflowRecordingTransport: FilesWorkflowTransport {
    private let failingWriteNumber: Int?
    private let sourceCardRace: Bool
    private var writes: [FilesWorkflowWriteInput] = []
    private var resources: [String: FilesWorkflowWriteInput] = [:]

    init(failingWriteNumber: Int? = nil, sourceCardRace: Bool = false) {
        self.failingWriteNumber = failingWriteNumber
        self.sourceCardRace = sourceCardRace
    }

    func readResource(_ uri: String) async throws -> FilesWorkflowReadResult {
        guard let value = resources[uri] else {
            return FilesWorkflowReadResult(status: 404, content: "", contentType: nil, etag: nil)
        }
        return FilesWorkflowReadResult(
            status: 200,
            content: value.content,
            contentType: value.contentType,
            etag: #""workflow-v1""#
        )
    }

    func writeResource(_ input: FilesWorkflowWriteInput) async throws -> FilesWorkflowWriteResult {
        writes.append(input)
        if writes.count == failingWriteNumber {
            return FilesWorkflowWriteResult(status: 500, content: "injected failure", etag: nil)
        }
        if sourceCardRace, input.uri.hasSuffix(".card.ttl") {
            resources[input.uri] = FilesWorkflowWriteInput(
                uri: input.uri,
                method: input.method,
                content: "# normalized by Pod\n\(input.content)",
                contentType: input.contentType,
                ifMatch: input.ifMatch,
                ifNoneMatch: input.ifNoneMatch
            )
            return FilesWorkflowWriteResult(status: 412, content: "", etag: #""workflow-v1""#)
        }
        resources[input.uri] = input
        return FilesWorkflowWriteResult(status: 201, content: "", etag: #""workflow-v1""#)
    }

    func ensureParentContainers(of uri: String) async throws {}

    func allWrites() -> [FilesWorkflowWriteInput] { writes }
    func successfulResourceURIs() -> Set<String> { Set(resources.keys) }
}

@MainActor
private final class FilesModelTestRepository: PodFileRepositoryProviding {
    let podRootURL: URL
    var listResults: [URL: Result<[PodFileEntry], PodFileError>] = [:]
    var controlledListContainers: Set<URL> = []
    var cancellableListContainers: Set<URL> = []
    private(set) var listCalls: [URL] = []
    private(set) var pendingListContainers: Set<URL> = []
    private(set) var cancelledListContainers: Set<URL> = []

    var controlledMetadataURLs: Set<URL> = []
    var metadataResults: [URL: Result<PodFileMetadata, PodFileError>] = [:]
    private(set) var metadataCalls: [URL] = []
    private(set) var pendingMetadataURLs: Set<URL> = []
    private(set) var maxConcurrentMetadataRequests = 0
    var textResults: [URL: Result<PodTextDocument, PodFileError>] = [:]

    private var listContinuations: [URL: CheckedContinuation<[PodFileEntry], Error>] = [:]
    private var metadataContinuations: [URL: CheckedContinuation<PodFileMetadata, Error>] = [:]
    var shouldBlockCreateFile = false
    private(set) var didStartCreateFile = false
    private(set) var didCancelCreateFile = false
    var cancellableUploadURLs: Set<URL> = []
    private(set) var pendingUploadURLs: Set<URL> = []
    private(set) var cancelledUploadURLs: Set<URL> = []

    init(root: URL) {
        podRootURL = root
    }

    func list(container: URL) async throws -> [PodFileEntry] {
        listCalls.append(container)
        if cancellableListContainers.contains(container) {
            do {
                try await Task.sleep(nanoseconds: 60_000_000_000)
                return []
            } catch {
                cancelledListContainers.insert(container)
                throw error
            }
        }
        if controlledListContainers.contains(container) {
            pendingListContainers.insert(container)
            return try await withCheckedThrowingContinuation { continuation in
                listContinuations[container] = continuation
            }
        }
        return try (listResults[container] ?? .success([])).get()
    }

    func completeList(_ container: URL, with result: Result<[PodFileEntry], PodFileError>) {
        pendingListContainers.remove(container)
        listContinuations.removeValue(forKey: container)?.resume(with: result.mapError { $0 as Error })
    }

    func metadata(for url: URL) async throws -> PodFileMetadata {
        metadataCalls.append(url)
        if controlledMetadataURLs.contains(url) {
            pendingMetadataURLs.insert(url)
            maxConcurrentMetadataRequests = max(maxConcurrentMetadataRequests, pendingMetadataURLs.count)
            return try await withCheckedThrowingContinuation { continuation in
                metadataContinuations[url] = continuation
            }
        }
        return try (metadataResults[url] ?? .success(PodFileMetadata())).get()
    }

    func completeMetadata(_ url: URL, with result: Result<PodFileMetadata, PodFileError>) {
        pendingMetadataURLs.remove(url)
        metadataContinuations.removeValue(forKey: url)?.resume(with: result.mapError { $0 as Error })
    }

    func readText(_ url: URL) async throws -> PodTextDocument {
        try (textResults[url] ?? .failure(.unsupportedOperation)).get()
    }

    func download(_ url: URL) async throws -> URL {
        throw PodFileError.unsupportedOperation
    }

    func createFile(
        named: String,
        contents: String,
        mimeType: String,
        in container: URL
    ) async throws -> PodFileEntry {
        if shouldBlockCreateFile {
            didStartCreateFile = true
            do {
                try await Task.sleep(nanoseconds: 60_000_000_000)
            } catch {
                didCancelCreateFile = true
                throw error
            }
        }
        throw PodFileError.unsupportedOperation
    }

    func saveText(_ document: PodTextDocument, content: String) async throws -> PodTextDocument {
        throw PodFileError.unsupportedOperation
    }

    func createFolder(named: String, in container: URL) async throws -> PodFileEntry {
        throw PodFileError.unsupportedOperation
    }

    func upload(file localURL: URL, to container: URL) async throws -> PodFileEntry {
        if cancellableUploadURLs.contains(localURL) {
            pendingUploadURLs.insert(localURL)
            defer { pendingUploadURLs.remove(localURL) }
            do {
                try await Task.sleep(nanoseconds: 60_000_000_000)
            } catch {
                cancelledUploadURLs.insert(localURL)
                throw error
            }
        }
        throw PodFileError.unsupportedOperation
    }

    func copy(_ source: URL, to destinationContainer: URL, named: String?) async throws -> PodFileEntry {
        throw PodFileError.unsupportedOperation
    }

    func move(_ source: URL, to destinationContainer: URL, named: String?) async throws -> PodFileEntry {
        throw PodFileError.unsupportedOperation
    }

    func delete(_ source: URL) async throws {
        throw PodFileError.unsupportedOperation
    }
}

private actor FilesHTTPStatusSequence {
    private var statuses: [Int]

    init(_ statuses: [Int]) {
        self.statuses = statuses
    }

    func next() -> Int {
        statuses.isEmpty ? 204 : statuses.removeFirst()
    }
}

@MainActor
private final class FilesTestAuthProvider: PodSPARQLAuthProviding {
    private let credential: PodAccessCredential
    private(set) var forceRefreshCalls: [Bool] = []
    private(set) var expiredMessages: [String] = []

    init(credential: PodAccessCredential = PodAccessCredential(value: "test-token")) {
        self.credential = credential
    }

    func accessToken(forceRefresh: Bool) async throws -> String {
        forceRefreshCalls.append(forceRefresh)
        return credential.value
    }

    func podAccessCredential(forceRefresh: Bool) async throws -> PodAccessCredential {
        forceRefreshCalls.append(forceRefresh)
        return credential
    }

    func expireSession(message: String) {
        expiredMessages.append(message)
    }
}
