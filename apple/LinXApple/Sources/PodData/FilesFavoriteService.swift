import Foundation
import UndefinedsModels

@MainActor
final class FilesFavoriteService {
    private let repository: any PodFileRepositoryProviding
    private let client: AuthenticatedPodHTTPClient

    init(
        repository: any PodFileRepositoryProviding,
        authController: AuthSessionController,
        transport: PodHTTPTransport = .shared
    ) {
        self.repository = repository
        client = AuthenticatedPodHTTPClient(
            authProvider: authController,
            podRootURL: repository.podRootURL,
            transport: transport
        )
    }

    init(
        repository: any PodFileRepositoryProviding,
        client: AuthenticatedPodHTTPClient
    ) {
        self.repository = repository
        self.client = client
    }

    func list() async throws -> [FilesFavoriteTarget] {
        let containerURI = try FilesContractURI.dataResourceURI(
            podRootURI: repository.podRootURL.absoluteString,
            relativePath: "favorites/"
        )
        guard let container = URL(string: containerURI) else { return [] }
        let entries: [PodFileEntry]
        do {
            entries = try await repository.list(container: container)
        } catch let error as PodFileError where error == .missing || error == .unsupportedProvider {
            return []
        }
        var result: [FilesFavoriteTarget] = []
        for entry in entries where entry.isContainer == false && entry.name.hasPrefix("files-") {
            try Task.checkCancellation()
            guard let document = try? await repository.readText(entry.url),
                  let favorite = FilesWorkflow.parseFavorite(
                    document.text,
                    resourceURI: entry.url.absoluteString
                  )
            else { continue }
            result.append(favorite)
        }
        return result.sorted { $0.createdAt > $1.createdAt }
    }

    func add(_ entry: PodFileEntry, container: URL) async throws -> FilesFavoriteTarget {
        let resourceURI = try FilesWorkflow.favoriteResourceURI(
            podRootURI: repository.podRootURL.absoluteString,
            targetURI: entry.url.absoluteString
        )
        try await ensureParentContainers(of: resourceURI)
        let favorite = FilesFavoriteTarget(
            id: "\(resourceURI)#favorite",
            targetUri: entry.url.absoluteString,
            title: entry.name,
            scene: FilesSceneTarget(
                resourceUri: entry.isContainer ? nil : entry.url.absoluteString,
                containerUri: entry.isContainer ? entry.url.absoluteString : container.absoluteString
            ),
            createdAt: ISO8601DateFormatter().string(from: Date())
        )
        var request = URLRequest(url: URL(string: resourceURI)!, timeoutInterval: AppConstants.podRequestTimeout)
        request.httpMethod = "PUT"
        request.setValue("text/turtle", forHTTPHeaderField: "Content-Type")
        request.setValue("*", forHTTPHeaderField: "If-None-Match")
        request.httpBody = Data(try FilesWorkflow.renderFavorite(favorite).utf8)
        let response = try await client.send(request)
        if response.statusCode == 412 {
            let document = try await repository.readText(URL(string: resourceURI)!)
            guard let existing = FilesWorkflow.parseFavorite(
                document.text,
                resourceURI: resourceURI
            ), existing.targetUri == entry.url.absoluteString else {
                throw PodFileError.conflict
            }
            return existing
        }
        guard 200 ..< 300 ~= response.statusCode else {
            throw Self.error(status: response.statusCode)
        }
        return favorite
    }

    func remove(targetURI: String) async throws {
        let resourceURI = try FilesWorkflow.favoriteResourceURI(
            podRootURI: repository.podRootURL.absoluteString,
            targetURI: targetURI
        )
        guard let url = URL(string: resourceURI) else { return }
        var head = URLRequest(url: url, timeoutInterval: AppConstants.podRequestTimeout)
        head.httpMethod = "HEAD"
        let metadata = try await client.send(head)
        if metadata.statusCode == 404 || metadata.statusCode == 410 { return }
        guard 200 ..< 300 ~= metadata.statusCode else { throw Self.error(status: metadata.statusCode) }
        var delete = URLRequest(url: url, timeoutInterval: AppConstants.podRequestTimeout)
        delete.httpMethod = "DELETE"
        if let etag = metadata.value(forHTTPHeaderField: "ETag") {
            delete.setValue(etag, forHTTPHeaderField: "If-Match")
        }
        let response = try await client.send(delete)
        guard 200 ..< 300 ~= response.statusCode || response.statusCode == 404 else {
            throw Self.error(status: response.statusCode)
        }
    }

    private func ensureParentContainers(of resourceURI: String) async throws {
        let workflow = AppleFilesWorkflowTransport(client: client, podRootURL: repository.podRootURL)
        try await workflow.ensureParentContainers(of: resourceURI)
    }

    private static func error(status: Int) -> PodFileError {
        switch status {
        case 401: .unauthorized
        case 403: .forbidden
        case 404, 410: .missing
        case 409, 412: .conflict
        default: .http(status: status)
        }
    }
}
