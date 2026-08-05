import Foundation
import UndefinedsModels

/// Leases one physical approval notification channel while Files is visible.
/// Events only invalidate local caches; they never transport or mutate file data.
@MainActor
final class FilesApprovalSubscriptionService {
    typealias Listener = @MainActor @Sendable () async -> Void

    private let podRootURL: URL
    private let client: AuthenticatedPodHTTPClient
    private let webSocketSession: URLSession
    private var listeners: [UUID: Listener] = [:]
    private var generation = 0
    private var reconnectAttempt = 0
    private var requestTask: Task<Void, Never>?
    private var receiveTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var invalidationTask: Task<Void, Never>?
    private var socket: URLSessionWebSocketTask?

    init(
        podRootURL: URL,
        authController: AuthSessionController,
        transport: PodHTTPTransport = .shared
    ) {
        self.podRootURL = podRootURL
        client = AuthenticatedPodHTTPClient(
            authProvider: authController,
            podRootURL: podRootURL,
            transport: transport
        )
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.httpShouldSetCookies = false
        webSocketSession = URLSession(
            configuration: configuration,
            delegate: PodHTTPRedirectBlocker(),
            delegateQueue: nil
        )
    }

    deinit {
        requestTask?.cancel()
        receiveTask?.cancel()
        reconnectTask?.cancel()
        invalidationTask?.cancel()
        socket?.cancel(with: .goingAway, reason: nil)
        webSocketSession.invalidateAndCancel()
    }

    @discardableResult
    func acquire(_ listener: @escaping Listener) -> UUID {
        let id = UUID()
        listeners[id] = listener
        if listeners.count == 1 { start() }
        return id
    }

    func release(_ id: UUID) {
        listeners[id] = nil
        if listeners.isEmpty { stop() }
    }

    func invalidateNow() {
        publishInvalidation()
    }

    private func start() {
        generation += 1
        reconnectAttempt = 0
        connect(generation: generation)
    }

    private func stop() {
        generation += 1
        requestTask?.cancel()
        requestTask = nil
        receiveTask?.cancel()
        receiveTask = nil
        reconnectTask?.cancel()
        reconnectTask = nil
        invalidationTask?.cancel()
        invalidationTask = nil
        socket?.cancel(with: .normalClosure, reason: Data("Files hidden".utf8))
        socket = nil
    }

    private func connect(generation: Int) {
        guard isCurrent(generation) else { return }
        requestTask?.cancel()
        requestTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let descriptor = try FilesApprovalSubscription.descriptor(
                    podRootURI: podRootURL.absoluteString
                )
                guard let endpoint = URL(string: descriptor.subscriptionEndpointUri),
                      Self.sameOrigin(endpoint, podRootURL),
                      endpoint.path.hasPrefix("/.notifications/")
                else { throw PodFileError.outsidePod }
                var request = URLRequest(
                    url: endpoint,
                    timeoutInterval: AppConstants.podRequestTimeout
                )
                request.httpMethod = "POST"
                request.httpBody = try FilesApprovalSubscription.requestBody(
                    topicURI: descriptor.topicUri
                )
                request.setValue("application/ld+json", forHTTPHeaderField: "Content-Type")
                request.setValue("application/ld+json", forHTTPHeaderField: "Accept")
                request.setValue(
                    "files-approval-\(UUID().uuidString)",
                    forHTTPHeaderField: "X-Request-ID"
                )
                let response = try await client.sendNotificationService(request)
                guard 200 ..< 300 ~= response.statusCode,
                      let receiveFrom = FilesApprovalSubscription.receiveFrom(
                        responseData: response.data
                      ),
                      let socketURL = URL(string: receiveFrom),
                      isCurrent(generation)
                else { throw PodFileError.unsupportedProvider }

                let task = webSocketSession.webSocketTask(with: socketURL)
                socket = task
                reconnectAttempt = 0
                task.resume()
                receive(task, generation: generation)
            } catch is CancellationError {
                return
            } catch {
                guard isCurrent(generation) else { return }
                scheduleReconnect(generation: generation)
            }
        }
    }

    private func receive(_ task: URLSessionWebSocketTask, generation: Int) {
        receiveTask?.cancel()
        receiveTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                while isCurrent(generation), Task.isCancelled == false {
                    _ = try await task.receive()
                    guard isCurrent(generation) else { return }
                    scheduleInvalidation()
                }
            } catch is CancellationError {
                return
            } catch {
                guard isCurrent(generation) else { return }
                if socket === task { socket = nil }
                scheduleReconnect(generation: generation)
            }
        }
    }

    private func scheduleReconnect(generation: Int) {
        guard reconnectTask == nil, isCurrent(generation) else { return }
        let delay = min(30.0, pow(2.0, Double(min(reconnectAttempt, 5))))
        reconnectAttempt += 1
        reconnectTask = Task { @MainActor [weak self] in
            do {
                try await Task<Never, Never>.sleep(for: .seconds(delay))
            } catch { return }
            guard let self, isCurrent(generation) else { return }
            reconnectTask = nil
            connect(generation: generation)
        }
    }

    private func scheduleInvalidation() {
        guard invalidationTask == nil else { return }
        invalidationTask = Task { @MainActor [weak self] in
            do {
                try await Task<Never, Never>.sleep(for: .milliseconds(100))
            } catch { return }
            guard let self else { return }
            invalidationTask = nil
            publishInvalidation()
        }
    }

    private func publishInvalidation() {
        let snapshot = Array(listeners.values)
        for listener in snapshot {
            Task { @MainActor in await listener() }
        }
    }

    private func isCurrent(_ value: Int) -> Bool {
        value == generation && listeners.isEmpty == false
    }

    private nonisolated static func sameOrigin(_ lhs: URL, _ rhs: URL) -> Bool {
        lhs.scheme?.caseInsensitiveCompare(rhs.scheme ?? "") == .orderedSame
            && lhs.host?.caseInsensitiveCompare(rhs.host ?? "") == .orderedSame
            && normalizedPort(lhs) == normalizedPort(rhs)
    }

    private nonisolated static func normalizedPort(_ url: URL) -> Int? {
        if let port = url.port { return port }
        switch url.scheme?.lowercased() {
        case "https", "wss": return 443
        case "http", "ws": return 80
        default: return nil
        }
    }
}
