import Foundation

enum FilesRoute: Hashable {
    case container(URL)
    case resource(URL)
}

enum FilesSheetDestination: Identifiable, Hashable {
    case createFile(container: URL)
    case createFolder(container: URL)
    case rename(source: URL, currentName: String)
    case copy(sources: [URL])
    case move(sources: [URL])
    case editor(source: URL)
    case preview(source: URL)
    case upload(container: URL)

    var id: String {
        switch self {
        case .createFile(let container):
            return "create-file:\(container.absoluteString)"
        case .createFolder(let container):
            return "create-folder:\(container.absoluteString)"
        case let .rename(source, _):
            return "rename:\(source.absoluteString)"
        case .copy(let sources):
            return "copy:\(sources.map(\.absoluteString).joined(separator: "|"))"
        case .move(let sources):
            return "move:\(sources.map(\.absoluteString).joined(separator: "|"))"
        case .editor(let source):
            return "editor:\(source.absoluteString)"
        case .preview(let source):
            return "preview:\(source.absoluteString)"
        case .upload(let container):
            return "upload:\(container.absoluteString)"
        }
    }
}

struct FilesDeleteRequest: Identifiable, Equatable {
    let sources: [URL]
    let names: [String]

    var id: String { sources.map(\.absoluteString).joined(separator: "|") }

    var confirmationMessage: String {
        if names.count == 1, let name = names.first {
            return "Delete “\(name)”? This cannot be undone."
        }
        return "Delete \(names.count) items? This cannot be undone."
    }
}

@MainActor
final class FilesExperienceModel: ObservableObject {
    typealias RepositoryFactory = @MainActor () throws -> any PodFileRepositoryProviding

    @Published private(set) var rootURL: URL?
    @Published private(set) var entries: [PodFileEntry] = []
    @Published private(set) var loadState: PodFileLoadState = .idle
    @Published private(set) var isEnrichingMetadata = false
    @Published private(set) var isPerformingOperation = false
    @Published private(set) var uploadProgress: FilesUploadProgress?
    @Published var navigationPath: [FilesRoute] = [] {
        didSet {
            guard isResetting == false, currentContainerURL != oldContainerURL(for: oldValue) else { return }
            selectedEntryURL = nil
            selectedURLs.removeAll()
            entries = []
            loadState = repository == nil ? .idle : .loading
            scheduleCurrentContainerLoad()
        }
    }
    @Published var selectedEntryURL: URL?
    @Published var selectedURLs: Set<URL> = []
    @Published var searchText = ""
    @Published var sort = PodFileSort.defaultValue
    @Published var presentedSheet: FilesSheetDestination?
    @Published var pendingDelete: FilesDeleteRequest?
    @Published var errorMessage: String?
    @Published var statusMessage: String?

    private var repository: (any PodFileRepositoryProviding)?
    private let repositoryFactory: RepositoryFactory?
    private var loadTask: Task<Void, Never>?
    private var scheduledLoadTask: Task<Void, Never>?
    private var uploadTask: Task<Void, Never>?
    private var metadataTasks: [Task<MetadataLoadResult, Never>] = []
    private var operationCancellations: [UUID: @Sendable () -> Void] = [:]
    private var loadGeneration = 0
    private var operationGeneration = 0
    private var uploadGeneration = 0
    private var didBootstrap = false
    private var isResetting = false

    init(authController: AuthSessionController) {
        repositoryFactory = {
            try PodFileRepository(authController: authController)
        }
    }

    init(repository: any PodFileRepositoryProviding) {
        self.repository = repository
        repositoryFactory = nil
        rootURL = repository.podRootURL
    }

    deinit {
        loadTask?.cancel()
        scheduledLoadTask?.cancel()
        uploadTask?.cancel()
        metadataTasks.forEach { $0.cancel() }
        operationCancellations.values.forEach { $0() }
    }

    var currentContainerURL: URL? {
        navigationPath.reversed().compactMap { route -> URL? in
            if case .container(let url) = route { return url }
            return nil
        }.first ?? rootURL
    }

    var visibleEntries: [PodFileEntry] {
        let filtered: [PodFileEntry]
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty {
            filtered = entries
        } else {
            filtered = entries.filter { $0.name.localizedCaseInsensitiveContains(query) }
        }
        return sort.sorted(filtered)
    }

    var selectedEntry: PodFileEntry? {
        guard let selectedEntryURL else { return nil }
        return entries.first(where: { $0.url == selectedEntryURL })
    }

    var breadcrumbContainers: [URL] {
        guard let rootURL else { return [] }
        return [rootURL] + navigationPath.compactMap { route in
            if case .container(let url) = route { return url }
            return nil
        }
    }

    var canEditSelection: Bool {
        selectedURLs.isEmpty == false
    }

    func bootstrapIfNeeded() async {
        guard didBootstrap == false else { return }
        didBootstrap = true

        do {
            if repository == nil {
                repository = try repositoryFactory?()
            }
            guard let repository else {
                throw PodFileError.unauthorized
            }
            rootURL = repository.podRootURL
            await load(container: repository.podRootURL, force: true)
        } catch {
            didBootstrap = false
            let fileError = Self.podError(from: error)
            loadState = .failed(fileError)
            errorMessage = fileError.localizedDescription
        }
    }

    func retry() async {
        guard let currentContainerURL else {
            await bootstrapIfNeeded()
            return
        }
        await load(container: currentContainerURL, force: true)
    }

    func refresh() async {
        guard let currentContainerURL else { return }
        await load(container: currentContainerURL, force: true)
    }

    func resetForLogout() {
        isResetting = true
        loadGeneration += 1
        operationGeneration += 1
        uploadGeneration += 1
        loadTask?.cancel()
        scheduledLoadTask?.cancel()
        uploadTask?.cancel()
        metadataTasks.forEach { $0.cancel() }
        operationCancellations.values.forEach { $0() }
        loadTask = nil
        scheduledLoadTask = nil
        uploadTask = nil
        metadataTasks = []
        operationCancellations = [:]
        repository = nil
        rootURL = nil
        entries = []
        loadState = .idle
        isEnrichingMetadata = false
        isPerformingOperation = false
        uploadProgress = nil
        navigationPath = []
        selectedEntryURL = nil
        selectedURLs = []
        searchText = ""
        sort = .defaultValue
        presentedSheet = nil
        pendingDelete = nil
        errorMessage = nil
        statusMessage = nil
        didBootstrap = false
        isResetting = false
    }

    func enterContainer(_ url: URL) {
        guard url != currentContainerURL else { return }
        navigationPath.append(.container(url))
    }

    func open(_ entry: PodFileEntry, pushesResource: Bool = true) {
        if entry.isContainer {
            enterContainer(entry.url)
        } else {
            selectedEntryURL = entry.url
            if pushesResource {
                navigationPath.append(.resource(entry.url))
            }
        }
    }

    func selectContainer(at breadcrumbIndex: Int) {
        guard breadcrumbIndex >= 0, breadcrumbIndex < breadcrumbContainers.count else { return }
        if breadcrumbIndex == 0 {
            navigationPath = []
        } else {
            let containers = breadcrumbContainers.dropFirst().prefix(breadcrumbIndex)
            navigationPath = containers.map(FilesRoute.container)
        }
    }

    func entry(for url: URL) -> PodFileEntry? {
        entries.first(where: { $0.url == url })
    }

    func toggleSelection(_ entry: PodFileEntry) {
        if selectedURLs.contains(entry.url) {
            selectedURLs.remove(entry.url)
        } else {
            selectedURLs.insert(entry.url)
        }
    }

    func clearSelection() {
        selectedURLs.removeAll()
    }

    func presentDelete(_ sources: [URL]) {
        let uniqueSources = Array(Set(sources)).sorted { $0.absoluteString < $1.absoluteString }
        guard uniqueSources.isEmpty == false else { return }
        let names = uniqueSources.map { source in
            entry(for: source)?.name ?? PodFileURL.displayName(for: source)
        }
        pendingDelete = FilesDeleteRequest(sources: uniqueSources, names: names)
    }

    func dismissMessages() {
        errorMessage = nil
        statusMessage = nil
    }

    func readText(_ source: URL) async throws -> PodTextDocument {
        let repository = try activeRepository()
        return try await repository.readText(source)
    }

    func download(_ source: URL) async throws -> URL {
        let repository = try activeRepository()
        return try await repository.download(source)
    }

    func listFolders(in container: URL) async throws -> [PodFileEntry] {
        let repository = try activeRepository()
        return try await repository.list(container: container)
            .filter(\.isContainer)
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    @discardableResult
    func createFile(name: String, contents: String, mimeType: String, in container: URL) async throws -> PodFileEntry {
        let repository = try activeRepository()
        let entry = try await performOperation {
            try await repository.createFile(named: name, contents: contents, mimeType: mimeType, in: container)
        }
        await reloadIfVisible(container)
        return entry
    }

    @discardableResult
    func createFolder(name: String, in container: URL) async throws -> PodFileEntry {
        let repository = try activeRepository()
        let entry = try await performOperation {
            try await repository.createFolder(named: name, in: container)
        }
        await reloadIfVisible(container)
        return entry
    }

    @discardableResult
    func rename(_ source: URL, to name: String) async throws -> PodFileEntry {
        let repository = try activeRepository()
        let parent = source.deletingLastPathComponent()
        let entry = try await performOperation {
            try await repository.move(source, to: parent, named: name)
        }
        if selectedEntryURL == source { selectedEntryURL = entry.url }
        navigationPath = navigationPath.map { route in
            if case .resource(let url) = route, url == source {
                return .resource(entry.url)
            }
            return route
        }
        await reloadIfVisible(parent)
        return entry
    }

    @discardableResult
    func saveText(_ document: PodTextDocument, content: String) async throws -> PodTextDocument {
        let repository = try activeRepository()
        let saved = try await performOperation {
            try await repository.saveText(document, content: content)
        }
        await reloadIfVisible(document.url.deletingLastPathComponent())
        return saved
    }

    func copy(_ sources: [URL], to destination: URL) async throws {
        let repository = try activeRepository()
        try await performOperation {
            for source in sources {
                try Task.checkCancellation()
                _ = try await repository.copy(source, to: destination, named: nil)
            }
        }
        await reloadIfVisible(destination)
    }

    func move(_ sources: [URL], to destination: URL) async throws {
        let repository = try activeRepository()
        let movedURLs = try await performOperation {
            var movedURLs: [URL: URL] = [:]
            for source in sources {
                try Task.checkCancellation()
                let moved = try await repository.move(source, to: destination, named: nil)
                movedURLs[source] = moved.url
            }
            return movedURLs
        }
        for (source, movedURL) in movedURLs {
            if selectedEntryURL == source { selectedEntryURL = movedURL }
            navigationPath = navigationPath.map { route in
                if case .resource(let url) = route, url == source {
                    return .resource(movedURL)
                }
                return route
            }
        }
        selectedURLs.subtract(sources)
        await reloadIfVisible(destination)
        if let current = currentContainerURL, current != destination {
            await load(container: current, force: true)
        }
    }

    func deleteConfirmed(_ request: FilesDeleteRequest) async {
        pendingDelete = nil
        do {
            let repository = try activeRepository()
            try await performOperation {
                for source in request.sources {
                    try Task.checkCancellation()
                    try await repository.delete(source)
                }
            }
            selectedURLs.subtract(request.sources)
            if let selectedEntryURL, request.sources.contains(selectedEntryURL) {
                self.selectedEntryURL = nil
            }
            if case .resource(let visibleSource) = navigationPath.last,
               request.sources.contains(visibleSource) {
                navigationPath.removeLast()
            }
            if let current = currentContainerURL {
                await load(container: current, force: true)
            }
            statusMessage = request.sources.count == 1 ? "Item deleted." : "\(request.sources.count) items deleted."
        } catch {
            present(error)
        }
    }

    func upload(_ sources: [URL], to container: URL) async {
        guard sources.isEmpty == false else { return }
        uploadTask?.cancel()
        uploadGeneration += 1
        let generation = uploadGeneration
        defer {
            if uploadGeneration == generation {
                uploadTask = nil
            }
        }

        uploadProgress = FilesUploadProgress(
            totalCount: sources.count,
            completedCount: 0,
            succeededCount: 0,
            failures: []
        )

        do {
            let repository = try activeRepository()
            let task = Task { @MainActor in
                let progress = await repository.upload(items: sources, to: container)
                guard Task.isCancelled == false,
                      self.uploadGeneration == generation
                else { return }
                self.uploadProgress = progress
            }
            uploadTask = task
            await task.value
            guard task.isCancelled == false,
                  uploadGeneration == generation
            else { return }
            await reloadIfVisible(container)

            guard uploadGeneration == generation else { return }

            if let progress = uploadProgress {
                if progress.failedCount == 0 {
                    statusMessage = progress.succeededCount == 1
                        ? "Upload complete."
                        : "Uploaded \(progress.succeededCount) items."
                } else {
                    errorMessage = "Uploaded \(progress.succeededCount) of \(progress.totalCount) items. \(progress.failedCount) failed."
                }
            }
        } catch {
            if uploadGeneration == generation {
                present(error)
            }
        }
    }

    func load(container: URL, force: Bool = false) async {
        guard force || (loadState != .loading && container == currentContainerURL) else { return }
        guard let repository else { return }

        loadGeneration += 1
        let generation = loadGeneration
        loadTask?.cancel()
        metadataTasks.forEach { $0.cancel() }
        metadataTasks = []
        isEnrichingMetadata = false
        loadState = .loading
        errorMessage = nil

        let task = Task { @MainActor in
            do {
                let stubs = try await repository.list(container: container)
                try Task.checkCancellation()
                guard self.isCurrentLoad(generation, container: container) else { return }

                self.entries = stubs
                self.loadState = .loaded
                self.isEnrichingMetadata = stubs.isEmpty == false
                await self.enrichMetadata(stubs, repository: repository, generation: generation, container: container)
                guard self.isCurrentLoad(generation, container: container) else { return }
                self.isEnrichingMetadata = false
            } catch is CancellationError {
                return
            } catch {
                guard self.isCurrentLoad(generation, container: container) else { return }
                let fileError = Self.podError(from: error)
                self.entries = []
                self.isEnrichingMetadata = false
                self.loadState = .failed(fileError)
                self.errorMessage = fileError.localizedDescription
            }
        }
        loadTask = task
        await task.value
        if generation == loadGeneration { loadTask = nil }
    }

    private func enrichMetadata(
        _ stubs: [PodFileEntry],
        repository: any PodFileRepositoryProviding,
        generation: Int,
        container: URL
    ) async {
        for batchStart in stride(from: 0, to: stubs.count, by: 6) {
            guard Task.isCancelled == false, isCurrentLoad(generation, container: container) else { return }
            let batchEnd = min(batchStart + 6, stubs.count)
            let batch = Array(stubs[batchStart ..< batchEnd])

            let tasks = batch.map { entry in
                Task { @MainActor in
                    do {
                        return MetadataLoadResult(
                            url: entry.url,
                            result: .success(try await repository.metadata(for: entry.url))
                        )
                    } catch {
                        return MetadataLoadResult(
                            url: entry.url,
                            result: .failure(Self.podError(from: error))
                        )
                    }
                }
            }
            metadataTasks = tasks

            for task in tasks {
                let result = await task.value
                guard isCurrentLoad(generation, container: container),
                      let index = entries.firstIndex(where: { $0.url == result.url })
                else { continue }

                switch result.result {
                case .success(let metadata):
                    entries[index].metadata = metadata
                    entries[index].metadataWarning = nil
                case .failure(let error):
                    entries[index].metadataWarning = error
                }
            }
            tasks.forEach { $0.cancel() }
            if isCurrentLoad(generation, container: container) {
                metadataTasks = []
            }
        }
    }

    private func scheduleCurrentContainerLoad() {
        scheduledLoadTask?.cancel()
        guard let container = currentContainerURL else { return }
        scheduledLoadTask = Task { @MainActor in
            await Task.yield()
            guard Task.isCancelled == false else { return }
            await self.load(container: container, force: true)
        }
    }

    private func oldContainerURL(for path: [FilesRoute]) -> URL? {
        path.reversed().compactMap { route -> URL? in
            if case .container(let url) = route { return url }
            return nil
        }.first ?? rootURL
    }

    private func isCurrentLoad(_ generation: Int, container: URL) -> Bool {
        generation == loadGeneration && currentContainerURL == container && Task.isCancelled == false
    }

    private func activeRepository() throws -> any PodFileRepositoryProviding {
        guard let repository else { throw PodFileError.unauthorized }
        return repository
    }

    private func performOperation<T: Sendable>(
        _ operation: @escaping @MainActor @Sendable () async throws -> T
    ) async throws -> T {
        let generation = operationGeneration
        let operationID = UUID()
        let task = Task { @MainActor in
            try await operation()
        }
        operationCancellations[operationID] = { task.cancel() }
        isPerformingOperation = operationCancellations.isEmpty == false
        errorMessage = nil
        defer {
            operationCancellations[operationID] = nil
            isPerformingOperation = operationCancellations.isEmpty == false
        }

        do {
            let value = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
            try Task.checkCancellation()
            guard generation == operationGeneration else {
                throw PodFileError.cancelled
            }
            return value
        } catch {
            let fileError = Self.podError(from: error)
            if generation == operationGeneration, fileError != .cancelled {
                errorMessage = fileError.localizedDescription
            }
            throw fileError
        }
    }

    private func reloadIfVisible(_ container: URL) async {
        guard currentContainerURL == container else { return }
        await load(container: container, force: true)
    }

    private func present(_ error: Error) {
        let fileError = Self.podError(from: error)
        guard fileError != .cancelled else { return }
        errorMessage = fileError.localizedDescription
    }

    nonisolated private static func podError(from error: Error) -> PodFileError {
        if let error = error as? PodFileError { return error }
        if error is CancellationError { return .cancelled }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .timedOut: return .timeout
            case .cancelled: return .cancelled
            case .notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost:
                return .offline
            default: return .offline
            }
        }
        return .http(status: 0)
    }
}

private struct MetadataLoadResult: Sendable {
    let url: URL
    let result: Result<PodFileMetadata, PodFileError>
}
