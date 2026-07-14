import Foundation
import XCTest
@testable import LinXApple

final class CaptureTests: XCTestCase {
    private let webID = "https://alice.example/profile/card#me"

    func testPlanRequestUsesCaptureIdempotencyAndSnakeCaseBody() throws {
        let item = makeQueueItem()
        let request = try LinxCaptureAPIClient.makePlanRequest(
            runtimeBaseURL: URL(string: "https://api.example/v1/")!,
            runtimeVersion: "v1",
            apiKey: "access-token",
            body: item.planRequest
        )

        XCTAssertEqual(request.url?.absoluteString, "https://api.example/v1/captures/plans")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer access-token")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Idempotency-Key"), item.id.uuidString)

        let bodyData = try XCTUnwrap(request.httpBody)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        XCTAssertEqual(json["capture_id"] as? String, item.id.uuidString)
        XCTAssertEqual(json["file_name"] as? String, "reading.pdf")
        XCTAssertEqual(json["content_type"] as? String, "application/pdf")
        XCTAssertEqual(json["byte_count"] as? Int, 5)
        XCTAssertEqual(json["sha256"] as? String, item.sha256)
        let context = try XCTUnwrap(json["context"] as? [String: Any])
        XCTAssertEqual(context["chat_uri"] as? String, "https://pod.example/chat#this")
        XCTAssertEqual(context["thread_uri"] as? String, "https://pod.example/chat#thread")
    }

    func testContentRequestUsesRawUploadContract() throws {
        let item = makeQueueItem()
        let plan = makePlan(captureID: item.id)

        let request = try LinxCaptureAPIClient.makeContentRequest(
            runtimeBaseURL: URL(string: "https://api.example")!,
            runtimeVersion: "v1",
            apiKey: "token",
            plan: plan,
            item: item
        )

        XCTAssertEqual(request.url?.absoluteString, "https://api.example/v1/captures/plans/plan-1/content")
        XCTAssertEqual(request.httpMethod, "PUT")
        XCTAssertNil(request.httpBody)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/pdf")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Length"), "5")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Content-SHA256"), item.sha256)
        XCTAssertEqual(request.value(forHTTPHeaderField: "Idempotency-Key"), "\(item.id.uuidString):content")
    }

    @MainActor
    func testCapabilitiesRefreshesAuthenticationOnceAfter401() async throws {
        let authProvider = CaptureTestAuthProvider()
        let responses = CaptureHTTPResponseQueue(statuses: [401, 200])
        let transport = LinxCaptureHTTPTransport(
            data: { request in try await responses.response(for: request) },
            uploadFile: { _, _ in throw URLError(.unsupportedURL) }
        )
        let client = LinxCaptureAPIClient(
            authProvider: authProvider,
            transport: transport,
            runtimeBaseURL: URL(string: "https://api.example")!
        )

        let capabilities = try await client.capabilities()

        XCTAssertTrue(capabilities.enabled)
        XCTAssertEqual(authProvider.forceRefreshCalls, [false, true])
        XCTAssertFalse(authProvider.didExpireSession)
    }

    @MainActor
    func testCapabilitiesTreatsEmpty404AsUnavailable() async throws {
        let authProvider = CaptureTestAuthProvider()
        let transport = LinxCaptureHTTPTransport(
            data: { request in
                let response = HTTPURLResponse(
                    url: request.url!,
                    statusCode: 404,
                    httpVersion: nil,
                    headerFields: nil
                )!
                return (Data(), response)
            },
            uploadFile: { _, _ in throw URLError(.unsupportedURL) }
        )
        let client = LinxCaptureAPIClient(
            authProvider: authProvider,
            transport: transport,
            runtimeBaseURL: URL(string: "https://api.example")!
        )

        do {
            _ = try await client.capabilities()
            XCTFail("Expected unavailable error")
        } catch let error as LinxCaptureError {
            XCTAssertEqual(error, .unavailable)
        }
    }

    func testOutboxStagesHashesAndRestoresFile() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source.txt")
        try Data("hello".utf8).write(to: source)
        let store = CaptureOutboxStore(rootDirectory: root.appendingPathComponent("outbox"))

        let item = try await store.stageFile(
            at: source,
            webID: webID,
            context: LinxCaptureContext(chatURI: nil, threadURI: nil)
        )

        XCTAssertEqual(item.originalFileName, "source.txt")
        XCTAssertEqual(item.contentType, "text/plain")
        XCTAssertEqual(item.byteCount, 5)
        XCTAssertEqual(item.sha256, "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824")
        let restored = try await store.loadItems(webID: webID)
        let restoredItem = try XCTUnwrap(restored.first)
        XCTAssertEqual(restoredItem.id, item.id)
        XCTAssertEqual(restoredItem.webID, item.webID)
        XCTAssertEqual(restoredItem.sha256, item.sha256)
        XCTAssertEqual(restoredItem.state, item.state)
        XCTAssertEqual(restoredItem.createdAt.timeIntervalSince1970, item.createdAt.timeIntervalSince1970, accuracy: 0.001)
        let payloadURL = try await store.payloadURL(for: item)
        XCTAssertEqual(try Data(contentsOf: payloadURL), Data("hello".utf8))
#if !targetEnvironment(simulator)
        let attributes = try FileManager.default.attributesOfItem(atPath: payloadURL.path)
        XCTAssertEqual(
            attributes[.protectionKey] as? FileProtectionType,
            FileProtectionType.completeUntilFirstUserAuthentication
        )
#endif
    }

    func testOutboxRejectsFileOverConfiguredLimit() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("large.txt")
        try Data("hello".utf8).write(to: source)
        let store = CaptureOutboxStore(rootDirectory: root.appendingPathComponent("outbox"))

        do {
            _ = try await store.stageFile(
                at: source,
                webID: webID,
                context: LinxCaptureContext(chatURI: nil, threadURI: nil),
                maximumBytes: 4
            )
            XCTFail("Expected size rejection")
        } catch let error as LinxCaptureError {
            XCTAssertEqual(error, .fileTooLarge(fileName: "large.txt", maximumBytes: 4))
        }
    }

    func testOutboxItemsAreIsolatedByWebID() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("private.txt")
        try Data("private".utf8).write(to: source)
        let store = CaptureOutboxStore(rootDirectory: root.appendingPathComponent("outbox"))
        let secondWebID = "https://bob.example/profile/card#me"

        _ = try await store.stageFile(
            at: source,
            webID: webID,
            context: LinxCaptureContext(chatURI: nil, threadURI: nil)
        )

        let aliceItems = try await store.loadItems(webID: webID)
        let bobItems = try await store.loadItems(webID: secondWebID)
        XCTAssertEqual(aliceItems.count, 1)
        XCTAssertTrue(bobItems.isEmpty)
    }

    @MainActor
    func testQueueCommitsAndRemovesProtectedPayload() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("reading.txt")
        try Data("hello".utf8).write(to: source)
        let store = CaptureOutboxStore(rootDirectory: root.appendingPathComponent("outbox"))
        let api = CaptureTestAPIClient()
        let model = CaptureQueueModel(
            webIDProvider: { self.webID },
            apiClient: api,
            outbox: store
        )

        await model.activate()
        await model.enqueueFiles(
            [source],
            context: LinxCaptureContext(chatURI: "https://pod.example/chat#this", threadURI: nil)
        )

        XCTAssertEqual(model.items.count, 1)
        XCTAssertEqual(model.items.first?.state, .committed)
        XCTAssertNotNil(model.items.first?.receipt)
        XCTAssertEqual(api.planCallCount, 1)
        XCTAssertEqual(api.commitCallCount, 1)
        let pendingItems = try await store.loadItems(webID: webID)
        XCTAssertTrue(pendingItems.isEmpty)
    }

    @MainActor
    func testQueueRetriesTransportFailureWithNewPlan() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("retry.txt")
        try Data("hello".utf8).write(to: source)
        let store = CaptureOutboxStore(rootDirectory: root.appendingPathComponent("outbox"))
        let api = CaptureTestAPIClient()
        api.remainingCommitFailures = 1
        let model = CaptureQueueModel(
            webIDProvider: { self.webID },
            apiClient: api,
            outbox: store
        )

        await model.activate()
        await model.enqueueFiles(
            [source],
            context: LinxCaptureContext(chatURI: nil, threadURI: nil)
        )
        let itemID = try XCTUnwrap(model.items.first?.id)
        XCTAssertEqual(model.items.first?.state, .failed)
        XCTAssertEqual(model.items.first?.retryable, true)

        model.retry(itemID)
        await waitUntil { model.items.first?.state == .committed }

        XCTAssertEqual(api.planCallCount, 2)
        XCTAssertEqual(api.commitCallCount, 2)
        let pendingItems = try await store.loadItems(webID: webID)
        XCTAssertTrue(pendingItems.isEmpty)
    }

    private func makeQueueItem() -> LinxCaptureQueueItem {
        LinxCaptureQueueItem(
            id: UUID(uuidString: "4BC1B257-FAB8-4B7E-874D-246F2502F4FE")!,
            webID: webID,
            originalFileName: "reading.pdf",
            contentType: "application/pdf",
            byteCount: 5,
            sha256: "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824",
            payloadFileName: "payload",
            context: LinxCaptureContext(
                chatURI: "https://pod.example/chat#this",
                threadURI: "https://pod.example/chat#thread"
            ),
            createdAt: Date(timeIntervalSince1970: 0),
            updatedAt: Date(timeIntervalSince1970: 0),
            state: .queued,
            attemptCount: 0,
            retryable: true,
            nextRetryAt: nil,
            plan: nil,
            receipt: nil,
            errorMessage: nil
        )
    }

    private func makePlan(captureID: UUID) -> LinxCapturePlan {
        LinxCapturePlan(
            status: "planned",
            planID: "plan-1",
            captureID: captureID,
            expiresAt: nil
        )
    }

    private func makeTemporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("LinXCaptureTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @MainActor
    private func waitUntil(
        _ predicate: @MainActor () -> Bool,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        for _ in 0 ..< 100 {
            if predicate() { return }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("Timed out waiting for capture state", file: file, line: line)
    }
}

@MainActor
private final class CaptureTestAuthProvider: LinxRuntimeAuthProviding {
    private(set) var forceRefreshCalls: [Bool] = []
    private(set) var didExpireSession = false

    func accessToken(forceRefresh: Bool) async throws -> String {
        forceRefreshCalls.append(forceRefresh)
        return forceRefresh ? "refreshed-token" : "initial-token"
    }

    func expireSession(message: String) {
        didExpireSession = true
    }
}

private actor CaptureHTTPResponseQueue {
    private var statuses: [Int]

    init(statuses: [Int]) {
        self.statuses = statuses
    }

    func response(for request: URLRequest) throws -> (Data, URLResponse) {
        let status = statuses.isEmpty ? 500 : statuses.removeFirst()
        let body: Data
        if status == 200 {
            body = Data(
                #"{"api_version":"2026-07-14","enabled":true,"max_batch_count":5,"max_file_bytes":26214400,"accepted_sources":["files","photos"]}"#.utf8
            )
        } else {
            body = Data(#"{"error":{"code":"unauthorized","message":"Unauthorized","retryable":false}}"#.utf8)
        }
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: status,
            httpVersion: nil,
            headerFields: nil
        )!
        return (body, response)
    }
}

@MainActor
private final class CaptureTestAPIClient: LinxCaptureAPIProviding {
    var remainingCommitFailures = 0
    private(set) var planCallCount = 0
    private(set) var commitCallCount = 0

    func capabilities() async throws -> LinxCaptureCapabilities {
        LinxCaptureCapabilities(
            apiVersion: "2026-07-14",
            enabled: true,
            maxBatchCount: 5,
            maxFileBytes: LinxCaptureLimits.maxFileBytes,
            acceptedSources: ["files", "photos"]
        )
    }

    func createPlan(for item: LinxCaptureQueueItem) async throws -> LinxCapturePlan {
        planCallCount += 1
        return LinxCapturePlan(
            status: "planned",
            planID: "plan-\(planCallCount)",
            captureID: item.id,
            expiresAt: nil
        )
    }

    func commit(
        plan: LinxCapturePlan,
        item: LinxCaptureQueueItem,
        fileURL: URL
    ) async throws -> LinxCaptureReceipt {
        commitCallCount += 1
        if remainingCommitFailures > 0 {
            remainingCommitFailures -= 1
            throw LinxCaptureError.transport("Offline")
        }
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            throw LinxCaptureError.invalidFile("Missing payload")
        }
        return LinxCaptureReceipt(
            status: "committed",
            captureID: item.id,
            sourceURI: "https://pod.example/files/\(item.id.uuidString)/\(item.originalFileName)",
            candidateURI: "https://pod.example/.data/capture/candidates.ttl#\(item.id.uuidString)",
            eventURI: "https://pod.example/.data/capture/events.ttl#\(item.id.uuidString)"
        )
    }
}
