import Foundation
import UndefinedsModels

enum FilesPrimaryScope: String, CaseIterable, Identifiable, Sendable {
    case all
    case recent
    case chat

    var id: Self { self }
    var title: String {
        switch self {
        case .all: "All"
        case .recent: "Recent"
        case .chat: "Chat Files"
        }
    }
}

struct FilesChatScope: Equatable, Sendable {
    let workspaceURI: String
    let attachmentURIs: [String]
    let runtimeArtifactURIs: [String]
}

@MainActor
final class FilesScopeService {
    private let repository: any PodFileRepositoryProviding

    init(repository: any PodFileRepositoryProviding) {
        self.repository = repository
    }

    func load(
        primaryScope: FilesPrimaryScope,
        container: URL?,
        workspace: URL?,
        chatScope: FilesChatScope?
    ) async throws -> [PodFileEntry] {
        try Task.checkCancellation()
        if primaryScope == .chat, let chatScope {
            return try await loadChat(chatScope)
        }
        if let container, container != repository.podRootURL {
            return try await repository.list(container: container)
        }
        switch primaryScope {
        case .all:
            return try await loadAll(workspace: workspace)
        case .recent:
            return try await loadRecent()
        case .chat:
            return []
        }
    }

    private func loadAll(workspace: URL?) async throws -> [PodFileEntry] {
        var containers = [repository.podRootURL]
        if let workspace,
           workspace != repository.podRootURL,
           FilesContractURI.isWithinStorage(
                workspace.absoluteString,
                podRootURI: repository.podRootURL.absoluteString
           ) {
            containers.append(workspace)
        }
        let groups = try await mapConcurrentThrowing(containers, limit: 2) { container in
            try await self.repository.list(container: container)
        }
        return deduplicated(groups.flatMap { $0 })
    }

    private func loadRecent() async throws -> [PodFileEntry] {
        var scanned = 0
        var level: [(url: URL, depth: Int)] = [(repository.podRootURL, 0)]
        var resources: [PodFileEntry] = []

        while level.isEmpty == false, scanned < FilesContractV1.recentScanLimit {
            try Task.checkCancellation()
            var next: [(url: URL, depth: Int)] = []
            for offset in stride(from: 0, to: level.count, by: FilesContractV1.recentConcurrencyLimit) {
                let batch = Array(level[offset ..< min(level.count, offset + FilesContractV1.recentConcurrencyLimit)])
                let loaded = try await mapConcurrentThrowing(
                    batch,
                    limit: FilesContractV1.recentConcurrencyLimit
                ) { item in
                    (item.depth, try await self.repository.list(container: item.url))
                }
                for (depth, entries) in loaded {
                    for entry in entries where scanned < FilesContractV1.recentScanLimit {
                        scanned += 1
                        if entry.isContainer {
                            if depth + 1 < FilesContractV1.recentDepthLimit {
                                next.append((entry.url, depth + 1))
                            }
                        } else {
                            resources.append(entry)
                        }
                    }
                }
            }
            level = next
        }

        let enriched = await mapConcurrent(resources, limit: FilesContractV1.recentConcurrencyLimit) { entry in
            var entry = entry
            do {
                entry.metadata = try await self.repository.metadata(for: entry.url)
            } catch {
                entry.metadataWarning = error as? PodFileError ?? .offline
            }
            return entry
        }
        return Array(enriched.sorted {
            let lhs = $0.metadata?.modifiedAt ?? .distantPast
            let rhs = $1.metadata?.modifiedAt ?? .distantPast
            if lhs != rhs { return lhs > rhs }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }.prefix(FilesContractV1.recentDisplayLimit))
    }

    private func loadChat(_ scope: FilesChatScope) async throws -> [PodFileEntry] {
        var result: [PodFileEntry] = []
        if let workspace = URL(string: scope.workspaceURI),
           PodFileURL.isContainer(workspace),
           FilesContractURI.isWithinStorage(
                workspace.absoluteString,
                podRootURI: repository.podRootURL.absoluteString
           ) {
            result += try await repository.list(container: workspace).map { entry in
                var entry = entry
                entry.tags = Array(Set(entry.tags + ["workspace"]))
                return entry
            }
        }

        let attachments = Set(scope.attachmentURIs)
        var seen = Set<String>()
        let explicit = (scope.attachmentURIs + scope.runtimeArtifactURIs).filter { uri in
            FilesContractURI.isWithinStorage(
                uri,
                podRootURI: repository.podRootURL.absoluteString
            ) && seen.insert(uri).inserted
        }
        result += await mapConcurrent(explicit, limit: 4) { uri in
            let url = URL(string: uri)!
            let kind: PodFileEntry.Kind = PodFileURL.isContainer(url) ? .container : .resource
            var metadata: PodFileMetadata?
            if kind == .resource { metadata = try? await self.repository.metadata(for: url) }
            return PodFileEntry(
                url: url,
                kind: kind,
                podRootURL: self.repository.podRootURL,
                tags: [attachments.contains(uri) ? "attachment" : "runtime-artifact"],
                metadata: metadata
            )
        }
        return deduplicated(result)
    }

    private func mapConcurrent<Input: Sendable, Output: Sendable>(
        _ values: [Input],
        limit: Int,
        transform: @escaping @MainActor @Sendable (Input) async -> Output
    ) async -> [Output] {
        guard values.isEmpty == false else { return [] }
        return await withTaskGroup(of: (Int, Output).self) { group in
            let concurrency = min(max(1, limit), values.count)
            var nextIndex = concurrency
            var result: [Int: Output] = [:]

            for index in 0 ..< concurrency {
                group.addTask {
                    (index, await transform(values[index]))
                }
            }

            while let (index, output) = await group.next() {
                result[index] = output
                if Task.isCancelled {
                    group.cancelAll()
                    continue
                }
                if nextIndex < values.count {
                    let index = nextIndex
                    nextIndex += 1
                    group.addTask {
                        (index, await transform(values[index]))
                    }
                }
            }
            return values.indices.compactMap { result[$0] }
        }
    }

    private func mapConcurrentThrowing<Input: Sendable, Output: Sendable>(
        _ values: [Input],
        limit: Int,
        transform: @escaping @MainActor @Sendable (Input) async throws -> Output
    ) async throws -> [Output] {
        guard values.isEmpty == false else { return [] }
        return try await withThrowingTaskGroup(of: (Int, Output).self) { group in
            let concurrency = min(max(1, limit), values.count)
            var nextIndex = concurrency
            var result: [Int: Output] = [:]

            for index in 0 ..< concurrency {
                group.addTask {
                    (index, try await transform(values[index]))
                }
            }

            while let (index, output) = try await group.next() {
                try Task.checkCancellation()
                result[index] = output
                if nextIndex < values.count {
                    let index = nextIndex
                    nextIndex += 1
                    group.addTask {
                        (index, try await transform(values[index]))
                    }
                }
            }
            return values.indices.compactMap { result[$0] }
        }
    }

    private func deduplicated(_ entries: [PodFileEntry]) -> [PodFileEntry] {
        var seen = Set<URL>()
        return entries.filter { seen.insert($0.url).inserted }
    }
}
