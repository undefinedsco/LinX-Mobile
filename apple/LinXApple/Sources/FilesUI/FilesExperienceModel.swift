import Foundation
import UndefinedsModels

enum FilesRoute: Hashable {
    case container(URL)
    case resource(URL)
    case pendingChanges
}

struct FilesTreeNode: Identifiable, Equatable, Sendable {
    let id: URL
    let title: String
    let systemImage: String
    let isWorkspace: Bool

    init(url: URL, title: String, systemImage: String, isWorkspace: Bool = false) {
        id = url
        self.title = title
        self.systemImage = systemImage
        self.isWorkspace = isWorkspace
    }
}

enum FilesLayoutMode: String, CaseIterable, Identifiable, Sendable {
    case list
    case grid

    var id: Self { self }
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
    case addWeb(container: URL)
    case pendingChanges
    case sidecars(source: URL)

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
        case .addWeb(let container):
            return "add-web:\(container.absoluteString)"
        case .pendingChanges:
            return "pending-changes"
        case .sidecars(let source):
            return "sidecars:\(source.absoluteString)"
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
    @Published private(set) var favorites: [FilesFavoriteTarget] = []
    @Published private(set) var pendingProposalCount = 0
    @Published private(set) var approvalInvalidationVersion = 0
    @Published private(set) var treeChildren: [URL: [PodFileEntry]] = [:]
    @Published private(set) var treeLoading = Set<URL>()
    @Published private(set) var treeErrors: [URL: PodFileError] = [:]
    @Published var primaryScope: FilesPrimaryScope = .all {
        didSet {
            guard isResetting == false, primaryScope != oldValue else { return }
            navigationPath = []
            selectedEntryURL = nil
            entries = []
            scheduleCurrentContainerLoad()
        }
    }
    @Published var layoutMode: FilesLayoutMode = .list
    @Published var navigationPath: [FilesRoute] = [] {
        didSet {
            guard isResetting == false, currentContainerURL != oldContainerURL(for: oldValue) else { return }
            persistScene()
            selectedEntryURL = nil
            selectedURLs.removeAll()
            entries = []
            loadState = repository == nil ? .idle : .loading
            scheduleCurrentContainerLoad()
        }
    }
    @Published var selectedEntryURL: URL? {
        didSet { persistScene() }
    }
    @Published var selectedURLs: Set<URL> = []
    @Published var searchText = ""
    @Published var mimeFilter = ""
    @Published var tagFilter = ""
    @Published var treeSearchText = ""
    @Published var sort = PodFileSort.defaultValue
    @Published var presentedSheet: FilesSheetDestination?
    @Published var pendingDelete: FilesDeleteRequest?
    @Published var errorMessage: String?
    @Published var statusMessage: String?

    private var repository: (any PodFileRepositoryProviding)?
    private let repositoryFactory: RepositoryFactory?
    private let authController: AuthSessionController?
    private var scopeService: FilesScopeService?
    private var favoriteService: FilesFavoriteService?
    private(set) var proposalService: FilesProposalService?
    private(set) var structuredService: FilesStructuredResourceService?
    private(set) var sidecarService: FilesSidecarService?
    private(set) var sourceImportService: FilesSourceImportService?
    private var approvalSubscriptionService: FilesApprovalSubscriptionService?
    private var approvalSubscriptionLeaseID: UUID?
    private var filesVisible = false
    let structuredViewStateStore: FilesStructuredViewStateStore
    private let sceneStore: FilesSceneStore
    private var workspaceURL: URL?
    private var chatScope: FilesChatScope?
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
        self.authController = authController
        structuredViewStateStore = FilesStructuredViewStateStore()
        sceneStore = FilesSceneStore()
        repositoryFactory = {
            try PodFileRepository(authController: authController)
        }
    }

    init(repository: any PodFileRepositoryProviding) {
        authController = nil
        structuredViewStateStore = FilesStructuredViewStateStore()
        sceneStore = FilesSceneStore()
        self.repository = repository
        repositoryFactory = nil
        rootURL = repository.podRootURL
        scopeService = FilesScopeService(repository: repository)
#if DEBUG
        if repository is FakePodFileRepository {
            structuredService = FilesStructuredResourceService(
                repository: repository,
                proposals: FakeFilesStructuredProposalProvider()
            )
        }
#endif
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
        let mime = mimeFilter.trimmingCharacters(in: .whitespacesAndNewlines)
        let tag = tagFilter.trimmingCharacters(in: .whitespacesAndNewlines)
        let sorted = sort.sorted(filtered.filter { entry in
            (mime.isEmpty || matchesMimeFilter(entry, filter: mime))
                && (tag.isEmpty || entry.tags.contains(where: { $0.localizedCaseInsensitiveContains(tag) }))
        })
        let favorites = favoriteTargetURIs
        return sorted.filter { favorites.contains($0.url.absoluteString) }
            + sorted.filter { favorites.contains($0.url.absoluteString) == false }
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

    var favoriteTargetURIs: Set<String> {
        Set(favorites.map(\.targetUri))
    }

    var favoriteEntries: [PodFileEntry] {
        favorites.compactMap { favorite in
            guard let url = URL(string: favorite.targetUri), let rootURL else { return nil }
            return PodFileEntry(
                url: url,
                name: favorite.title,
                kind: PodFileURL.isContainer(url) ? .container : .resource,
                podRootURL: rootURL,
                tags: ["favorite"]
            )
        }
    }

    var availableTags: [String] {
        Array(Set(entries.flatMap(\.tags))).sorted()
    }

    var treeRootNodes: [FilesTreeNode] {
        guard let rootURL else { return [] }
        var result = [FilesTreeNode(
            url: rootURL,
            title: "Pod",
            systemImage: "externaldrive.connected.to.line.below"
        )]
        let canonical: [(String, String, String)] = [
            ("agents/", "Agents", "person.2.fill"),
            ("workspaces/", "Workspaces", "square.grid.2x2.fill"),
            ("repositories/", "Repositories", "shippingbox.fill"),
        ]
        for (path, title, symbol) in canonical {
            if let url = URL(string: path, relativeTo: rootURL)?.absoluteURL {
                result.append(FilesTreeNode(url: url, title: title, systemImage: symbol))
            }
        }
        if let workspaceURL, result.contains(where: { $0.id == workspaceURL }) == false {
            result.append(FilesTreeNode(
                url: workspaceURL,
                title: "Current Workspace",
                systemImage: "rectangle.stack.fill",
                isWorkspace: true
            ))
        }
        return result
    }

    var currentWebID: String? { authController?.session?.webID }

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
            configureServices(repository: repository)
            restoreSceneIfAvailable()
            async let favoritesLoad: Void = loadFavorites()
            async let proposalsLoad: Void = refreshPendingProposalCount()
            await load(container: currentContainerURL ?? repository.podRootURL, force: true)
            _ = await (favoritesLoad, proposalsLoad)
        } catch {
            let fileError = Self.podError(from: error)
            loadState = .failed(fileError)
            errorMessage = fileError.localizedDescription
        }
    }

    func retry() async {
        guard let currentContainerURL else {
            didBootstrap = false
            await bootstrapIfNeeded()
            return
        }
        await load(container: currentContainerURL, force: true)
    }

    func refresh() async {
        guard let currentContainerURL else { return }
        await load(container: currentContainerURL, force: true)
    }

    func setFilesVisible(_ visible: Bool) {
        filesVisible = visible
        updateApprovalSubscriptionLease()
    }

    func invalidateApprovalCaches() {
        approvalSubscriptionService?.invalidateNow()
        if approvalSubscriptionLeaseID == nil {
            Task { @MainActor [weak self] in
                await self?.handleApprovalInvalidation()
            }
        }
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
        if let approvalSubscriptionLeaseID {
            approvalSubscriptionService?.release(approvalSubscriptionLeaseID)
        }
        approvalSubscriptionLeaseID = nil
        approvalSubscriptionService = nil
        filesVisible = false
        loadTask = nil
        scheduledLoadTask = nil
        uploadTask = nil
        metadataTasks = []
        operationCancellations = [:]
        repository = nil
        scopeService = nil
        favoriteService = nil
        proposalService = nil
        structuredService = nil
        sidecarService = nil
        sourceImportService = nil
        rootURL = nil
        entries = []
        loadState = .idle
        isEnrichingMetadata = false
        isPerformingOperation = false
        uploadProgress = nil
        favorites = []
        pendingProposalCount = 0
        approvalInvalidationVersion = 0
        primaryScope = .all
        layoutMode = .list
        navigationPath = []
        selectedEntryURL = nil
        selectedURLs = []
        searchText = ""
        mimeFilter = ""
        tagFilter = ""
        treeSearchText = ""
        treeChildren = [:]
        treeLoading = []
        treeErrors = [:]
        sort = .defaultValue
        presentedSheet = nil
        pendingDelete = nil
        errorMessage = nil
        statusMessage = nil
        didBootstrap = false
        workspaceURL = nil
        chatScope = nil
        isResetting = false
    }

    func enterContainer(_ url: URL) {
        guard url != currentContainerURL else { return }
        navigationPath.append(.container(url))
    }

    func selectTreeContainer(_ url: URL) {
        guard let rootURL,
              FilesContractURI.isWithinStorage(url.absoluteString, podRootURI: rootURL.absoluteString)
        else { return }
        primaryScope = .all
        navigationPath = url == rootURL ? [] : [.container(url)]
    }

    func loadTreeChildren(_ container: URL, force: Bool = false) async {
        guard force || treeChildren[container] == nil,
              treeLoading.contains(container) == false,
              let repository
        else { return }
        treeLoading.insert(container)
        treeErrors[container] = nil
        defer { treeLoading.remove(container) }
        do {
            let children = try await repository.list(container: container)
                .filter(\.isContainer)
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            treeChildren[container] = children
        } catch is CancellationError {
            return
        } catch {
            treeChildren[container] = []
            treeErrors[container] = Self.podError(from: error)
        }
    }

    func openFavorite(_ favorite: FilesFavoriteTarget, pushesResource: Bool = true) {
        guard let rootURL,
              FilesContractURI.isWithinStorage(favorite.scene.containerUri, podRootURI: rootURL.absoluteString),
              let container = URL(string: favorite.scene.containerUri)
        else { return }
        primaryScope = .all
        navigationPath = container == rootURL ? [] : [.container(container)]
        guard let resourceURI = favorite.scene.resourceUri,
              FilesContractURI.isWithinStorage(resourceURI, podRootURI: rootURL.absoluteString),
              let resource = URL(string: resourceURI)
        else { return }
        selectedEntryURL = resource
        if pushesResource { navigationPath.append(.resource(resource)) }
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

    func updateChatContext(workspaceURI: String?, attachmentURIs: [String] = [], runtimeArtifactURIs: [String] = []) {
        guard let rootURL else { return }
        let workspace = workspaceURI.flatMap(URL.init(string:)).flatMap { candidate in
            FilesContractURI.isWithinStorage(candidate.absoluteString, podRootURI: rootURL.absoluteString)
                && PodFileURL.isContainer(candidate) ? candidate : nil
        }
        let nextChatScope = workspace.map {
            FilesChatScope(
                workspaceURI: $0.absoluteString,
                attachmentURIs: attachmentURIs,
                runtimeArtifactURIs: runtimeArtifactURIs
            )
        }
        guard workspaceURL != workspace || chatScope != nextChatScope else { return }
        workspaceURL = workspace
        chatScope = nextChatScope
        if primaryScope == .all || primaryScope == .chat {
            navigationPath = []
            scheduleCurrentContainerLoad()
        }
    }

    func toggleFavorite(_ entry: PodFileEntry) async {
        guard let favoriteService, let container = currentContainerURL else { return }
        do {
            if favoriteTargetURIs.contains(entry.url.absoluteString) {
                try await favoriteService.remove(targetURI: entry.url.absoluteString)
            } else {
                _ = try await favoriteService.add(entry, container: container)
            }
            await loadFavorites()
        } catch {
            present(error)
        }
    }

    func loadFavorites() async {
        guard let favoriteService else { return }
        do {
            favorites = try await favoriteService.list()
        } catch is CancellationError {
            return
        } catch {
            present(error)
        }
    }

    func refreshPendingProposalCount() async {
        guard let proposalService else { return }
        do {
            pendingProposalCount = try await proposalService.list().count
        } catch is CancellationError {
            return
        } catch {
            present(error)
        }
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

    @discardableResult
    func importSource(
        sourceURI: String,
        title: String,
        sourceKind: FilesSourceIngestKind,
        into container: URL
    ) async throws -> FilesSourceImportResult {
        guard let sourceImportService else { throw PodFileError.unsupportedOperation }
        let result = try await performOperation {
            try await sourceImportService.importSource(
                sourceURI: sourceURI,
                title: title,
                sourceKind: sourceKind,
                into: container
            )
        }
        await reloadIfVisible(container)
        await refreshPendingProposalCount()
        statusMessage = "Source card created. Review its pending body change before approval."
        return result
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
                let stubs: [PodFileEntry]
                if let scopeService = self.scopeService {
                    stubs = try await scopeService.load(
                        primaryScope: self.primaryScope,
                        container: container,
                        workspace: self.workspaceURL,
                        chatScope: self.chatScope
                    )
                } else {
                    stubs = try await repository.list(container: container)
                }
                try Task.checkCancellation()
                guard self.isCurrentLoad(generation, container: container) else { return }

                self.entries = stubs
                self.loadState = .loaded
                let needsMetadata = self.primaryScope != .recent && stubs.contains { $0.metadata == nil }
                self.isEnrichingMetadata = needsMetadata
                if needsMetadata {
                    await self.enrichMetadata(stubs, repository: repository, generation: generation, container: container)
                }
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

    private func matchesMimeFilter(_ entry: PodFileEntry, filter: String) -> Bool {
        let value = filter.lowercased()
        let mime = entry.metadata?.mimeType?.lowercased() ?? ""
        switch value {
        case "structured":
            return entry.semanticKind == .structuredData
                || entry.semanticKind == .vocabTerms
                || entry.semanticKind == .vocabShapes
                || entry.semanticKind == .vocabNamespaces
        case "text":
            return mime.hasPrefix("text/") || mime.contains("json") || entry.contentKind.isEditableText
        case "media":
            return mime.hasPrefix("image/") || mime.hasPrefix("audio/")
                || mime.hasPrefix("video/") || mime == "application/pdf"
                || entry.contentKind == .image || entry.contentKind == .pdf
        default:
            return mime.localizedCaseInsensitiveContains(filter)
        }
    }

    private func isCurrentLoad(_ generation: Int, container: URL) -> Bool {
        generation == loadGeneration && currentContainerURL == container && Task.isCancelled == false
    }

    private func activeRepository() throws -> any PodFileRepositoryProviding {
        guard let repository else { throw PodFileError.unauthorized }
        return repository
    }

    private func configureServices(repository: any PodFileRepositoryProviding) {
        scopeService = FilesScopeService(repository: repository)
        guard let authController, let snapshot = authController.session else { return }
        favoriteService = FilesFavoriteService(repository: repository, authController: authController)
        let proposalService = FilesProposalService(
            repository: repository,
            authController: authController,
            actorWebID: snapshot.webID
        )
        self.proposalService = proposalService
        structuredService = FilesStructuredResourceService(
            repository: repository,
            proposals: proposalService
        )
        sidecarService = FilesSidecarService(
            repository: repository,
            authController: authController,
            proposals: proposalService
        )
        sourceImportService = FilesSourceImportService(
            repository: repository,
            authController: authController,
            proposals: proposalService
        )
        approvalSubscriptionService = FilesApprovalSubscriptionService(
            podRootURL: repository.podRootURL,
            authController: authController
        )
        updateApprovalSubscriptionLease()
    }

    private func updateApprovalSubscriptionLease() {
        if filesVisible,
           approvalSubscriptionLeaseID == nil,
           let approvalSubscriptionService {
            approvalSubscriptionLeaseID = approvalSubscriptionService.acquire { [weak self] in
                await self?.handleApprovalInvalidation()
            }
        } else if filesVisible == false,
                  let approvalSubscriptionLeaseID {
            approvalSubscriptionService?.release(approvalSubscriptionLeaseID)
            self.approvalSubscriptionLeaseID = nil
        }
    }

    private func handleApprovalInvalidation() async {
        approvalInvalidationVersion &+= 1
        await refreshPendingProposalCount()
        await refresh()
    }

    private func restoreSceneIfAvailable() {
        guard let rootURL, let webID = authController?.session?.webID,
              let target = sceneStore.load(
                webID: webID,
                fallbackContainerURI: rootURL.absoluteString
              ),
              FilesContractURI.isWithinStorage(
                target.containerUri,
                podRootURI: rootURL.absoluteString
              ),
              let container = URL(string: target.containerUri)
        else { return }
        isResetting = true
        navigationPath = container == rootURL ? [] : [.container(container)]
        selectedEntryURL = target.resourceUri.flatMap(URL.init(string:))
        isResetting = false
    }

    private func persistScene() {
        guard isResetting == false,
              let rootURL,
              let webID = authController?.session?.webID,
              let container = currentContainerURL
        else { return }
        let selected = selectedEntryURL.flatMap { url in
            FilesContractURI.isWithinStorage(url.absoluteString, podRootURI: rootURL.absoluteString)
                ? url.absoluteString : nil
        }
        sceneStore.save(
            FilesSceneTarget(
                resourceUri: selected,
                containerUri: container.absoluteString,
                workspaceUri: workspaceURL?.absoluteString
            ),
            webID: webID
        )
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
