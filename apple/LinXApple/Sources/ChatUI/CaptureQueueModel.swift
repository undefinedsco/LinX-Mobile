import Foundation

@MainActor
final class CaptureQueueModel: ObservableObject {
    @Published private(set) var items: [LinxCaptureQueueItem] = []
    @Published private(set) var isCaptureAvailable = false
    @Published private(set) var isCheckingAvailability = false
    @Published private(set) var canCaptureFiles = false
    @Published private(set) var canCapturePhotos = false
    @Published var errorMessage: String?

    private let webIDProvider: @MainActor () -> String?
    private let apiClient: any LinxCaptureAPIProviding
    private let outbox: CaptureOutboxStore

    private var capabilities: LinxCaptureCapabilities?
    private var activeWebID: String?
    private var lifecycleID = UUID()
    private var isDraining = false

    init(
        authController: AuthSessionController,
        outbox: CaptureOutboxStore = CaptureOutboxStore()
    ) {
        self.webIDProvider = { authController.session?.webID }
        self.apiClient = LinxCaptureAPIClient(authController: authController)
        self.outbox = outbox
    }

    init(
        authController: AuthSessionController,
        apiClient: any LinxCaptureAPIProviding,
        outbox: CaptureOutboxStore
    ) {
        self.webIDProvider = { authController.session?.webID }
        self.apiClient = apiClient
        self.outbox = outbox
    }

    init(
        webIDProvider: @escaping @MainActor () -> String?,
        apiClient: any LinxCaptureAPIProviding,
        outbox: CaptureOutboxStore
    ) {
        self.webIDProvider = webIDProvider
        self.apiClient = apiClient
        self.outbox = outbox
    }

    var isBusy: Bool {
        items.contains { $0.state.isActive }
    }

    func activate() async {
        guard let webID = webIDProvider() else {
            resetForLogout()
            return
        }

        let activationID = UUID()
        lifecycleID = activationID
        activeWebID = webID
        isCheckingAvailability = true
        errorMessage = nil

        do {
            var restoredItems = try await outbox.loadItems(webID: webID)
            for index in restoredItems.indices where restoredItems[index].state.isActive {
                restoredItems[index].state = .queued
                restoredItems[index].updatedAt = Date()
                try await outbox.save(restoredItems[index])
            }
            guard lifecycleID == activationID else { return }
            items = restoredItems
        } catch {
            guard lifecycleID == activationID else { return }
            errorMessage = "Unable to restore pending captures: \(error.localizedDescription)"
        }

        do {
            let discovered = try await apiClient.capabilities()
            guard lifecycleID == activationID else { return }
            guard discovered.maxBatchCount > 0, discovered.maxFileBytes > 0 else {
                throw LinxCaptureError.invalidResponse
            }
            let acceptedSources = Set(discovered.acceptedSources.map { $0.lowercased() })
            capabilities = discovered
            canCaptureFiles = discovered.enabled && acceptedSources.contains("files")
            canCapturePhotos = discovered.enabled && acceptedSources.contains("photos")
            isCaptureAvailable = canCaptureFiles || canCapturePhotos
            isCheckingAvailability = false
            guard isCaptureAvailable else { return }
            await drainReadyItems(lifecycleID: activationID)
        } catch let error as LinxCaptureError where error == .unavailable {
            guard lifecycleID == activationID else { return }
            capabilities = nil
            isCaptureAvailable = false
            canCaptureFiles = false
            canCapturePhotos = false
            isCheckingAvailability = false
        } catch is CancellationError {
            guard lifecycleID == activationID else { return }
            isCheckingAvailability = false
        } catch {
            guard lifecycleID == activationID else { return }
            capabilities = nil
            isCaptureAvailable = false
            canCaptureFiles = false
            canCapturePhotos = false
            isCheckingAvailability = false
            errorMessage = "Capture service is temporarily unavailable: \(error.localizedDescription)"
        }
    }

    func enqueueFiles(_ urls: [URL], context: LinxCaptureContext) async {
        guard isCaptureAvailable, let webID = activeWebID else {
            errorMessage = LinxCaptureError.unavailable.localizedDescription
            return
        }

        let maximumCount = min(
            capabilities?.maxBatchCount ?? LinxCaptureLimits.maxBatchCount,
            LinxCaptureLimits.maxBatchCount
        )
        guard urls.isEmpty == false else { return }
        guard urls.count <= maximumCount else {
            errorMessage = LinxCaptureError.tooManyFiles(maximum: maximumCount).localizedDescription
            return
        }

        let maximumBytes = min(
            capabilities?.maxFileBytes ?? LinxCaptureLimits.maxFileBytes,
            LinxCaptureLimits.maxFileBytes
        )
        let enqueueLifecycleID = lifecycleID
        var stagedItems: [LinxCaptureQueueItem] = []

        for url in urls {
            do {
                let item = try await outbox.stageFile(
                    at: url,
                    webID: webID,
                    context: context,
                    maximumBytes: maximumBytes
                )
                guard lifecycleID == enqueueLifecycleID, activeWebID == webID else { return }
                stagedItems.append(item)
            } catch {
                guard lifecycleID == enqueueLifecycleID else { return }
                errorMessage = error.localizedDescription
            }
        }

        guard lifecycleID == enqueueLifecycleID, stagedItems.isEmpty == false else { return }
        items.append(contentsOf: stagedItems)
        items.sort { $0.createdAt < $1.createdAt }
        await drainReadyItems(lifecycleID: enqueueLifecycleID)
    }

    func retry(_ itemID: UUID) {
        guard let index = items.firstIndex(where: { $0.id == itemID }),
              items[index].state == .failed
        else {
            return
        }

        items[index].state = .queued
        items[index].plan = nil
        items[index].retryable = true
        items[index].nextRetryAt = nil
        items[index].errorMessage = nil
        items[index].updatedAt = Date()
        let item = items[index]
        let currentLifecycleID = lifecycleID

        Task {
            do {
                try await outbox.save(item)
                await drainReadyItems(lifecycleID: currentLifecycleID)
            } catch {
                guard lifecycleID == currentLifecycleID else { return }
                errorMessage = error.localizedDescription
            }
        }
    }

    func remove(_ itemID: UUID) {
        guard let index = items.firstIndex(where: { $0.id == itemID }),
              items[index].state.isActive == false
        else {
            return
        }

        let item = items.remove(at: index)
        Task {
            do {
                try await outbox.remove(item)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func dismissError() {
        errorMessage = nil
    }

    func reportSelectionError(_ error: Error) {
        errorMessage = error.localizedDescription
    }

    func resetForLogout() {
        lifecycleID = UUID()
        activeWebID = nil
        capabilities = nil
        items = []
        isCaptureAvailable = false
        isCheckingAvailability = false
        canCaptureFiles = false
        canCapturePhotos = false
        isDraining = false
        errorMessage = nil
    }

    private func drainReadyItems(lifecycleID expectedLifecycleID: UUID) async {
        guard isDraining == false,
              lifecycleID == expectedLifecycleID,
              isCaptureAvailable
        else {
            return
        }

        isDraining = true
        defer { isDraining = false }

        let readyIDs = items.compactMap { item -> UUID? in
            switch item.state {
            case .queued:
                return item.id
            case .failed where item.retryable && (item.nextRetryAt ?? .distantPast) <= Date():
                return item.id
            default:
                return nil
            }
        }

        for itemID in readyIDs {
            guard lifecycleID == expectedLifecycleID else { return }
            await process(itemID, lifecycleID: expectedLifecycleID)
        }
    }

    private func process(
        _ itemID: UUID,
        lifecycleID expectedLifecycleID: UUID,
        canRecoverExpiredPlan: Bool = true
    ) async {
        guard let initialIndex = items.firstIndex(where: { $0.id == itemID }) else { return }

        do {
            var item = items[initialIndex]
            if item.plan == nil {
                item.state = .planning
                item.updatedAt = Date()
                try await update(item, lifecycleID: expectedLifecycleID)
                item.plan = try await apiClient.createPlan(for: item)
            }

            guard let plan = item.plan else {
                throw LinxCaptureError.invalidResponse
            }
            item.state = .uploading
            item.updatedAt = Date()
            try await update(item, lifecycleID: expectedLifecycleID)

            let payloadURL = try await outbox.payloadURL(for: item)
            let receipt = try await apiClient.commit(plan: plan, item: item, fileURL: payloadURL)
            guard lifecycleID == expectedLifecycleID else { return }

            try await outbox.remove(item)
            item.receipt = receipt
            item.state = .committed
            item.retryable = false
            item.nextRetryAt = nil
            item.errorMessage = nil
            item.updatedAt = Date()
            replaceInMemory(item)
        } catch is CancellationError {
            await restoreQueuedState(itemID, lifecycleID: expectedLifecycleID)
        } catch let error as LinxCaptureError where canRecoverExpiredPlan && error.isUnknownPlan {
            guard lifecycleID == expectedLifecycleID,
                  let index = items.firstIndex(where: { $0.id == itemID })
            else {
                return
            }
            items[index].plan = nil
            items[index].state = .queued
            items[index].updatedAt = Date()
            try? await outbox.save(items[index])
            await process(
                itemID,
                lifecycleID: expectedLifecycleID,
                canRecoverExpiredPlan: false
            )
        } catch {
            await recordFailure(error, itemID: itemID, lifecycleID: expectedLifecycleID)
        }
    }

    private func update(_ item: LinxCaptureQueueItem, lifecycleID expectedLifecycleID: UUID) async throws {
        guard lifecycleID == expectedLifecycleID else { throw CancellationError() }
        try await outbox.save(item)
        guard lifecycleID == expectedLifecycleID else { throw CancellationError() }
        replaceInMemory(item)
    }

    private func restoreQueuedState(_ itemID: UUID, lifecycleID expectedLifecycleID: UUID) async {
        guard lifecycleID == expectedLifecycleID,
              let index = items.firstIndex(where: { $0.id == itemID })
        else {
            return
        }

        items[index].state = .queued
        items[index].updatedAt = Date()
        try? await outbox.save(items[index])
    }

    private func recordFailure(
        _ error: Error,
        itemID: UUID,
        lifecycleID expectedLifecycleID: UUID
    ) async {
        guard lifecycleID == expectedLifecycleID,
              let index = items.firstIndex(where: { $0.id == itemID })
        else {
            return
        }

        var item = items[index]
        item.state = .failed
        item.attemptCount += 1
        item.updatedAt = Date()
        item.errorMessage = error.localizedDescription

        if let captureError = error as? LinxCaptureError {
            if case .server(let status, _, _, _) = captureError, status == 404, item.plan != nil {
                item.plan = nil
                item.retryable = true
            } else {
                item.retryable = captureError.isRetryable
            }
        } else {
            item.retryable = false
        }

        if item.retryable {
            let exponent = min(item.attemptCount, 8)
            let delay = min(pow(2.0, Double(exponent)), 300)
            item.nextRetryAt = Date().addingTimeInterval(delay)
        } else {
            item.nextRetryAt = nil
        }

        replaceInMemory(item)
        try? await outbox.save(item)
        errorMessage = error.localizedDescription
    }

    private func replaceInMemory(_ item: LinxCaptureQueueItem) {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        items[index] = item
    }
}
