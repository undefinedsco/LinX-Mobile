#if DEBUG
import Foundation
import UndefinedsModels

@MainActor
final class FakeFilesStructuredProposalProvider: FilesStructuredProposalProviding {
    private var proposals: [FilesProposal] = []

    func stage(_ proposal: FilesProposal) async throws -> FilesProposal {
        proposals.append(proposal)
        return proposal
    }

    func list() async throws -> [FilesProposal] {
        proposals
    }
}

@MainActor
final class FakePodFileRepository: PodFileRepositoryProviding {
    enum Scenario: String {
        case populated
        case empty
        case listError
        case conflict
    }

    let podRootURL: URL
    var nextListError: PodFileError?
    var shouldConflictOnNextSave = false

    private struct Node {
        var entry: PodFileEntry
        var data: Data
    }

    private var nodes: [URL: Node] = [:]

    init(
        rootURL: URL = URL(string: "https://pod.example.test/alice/")!,
        scenario: Scenario = .populated
    ) {
        podRootURL = rootURL
        nodes[rootURL] = Node(
            entry: PodFileEntry(url: rootURL, name: "Pod", kind: .container),
            data: Data()
        )

        switch scenario {
        case .populated, .conflict:
            seed()
        case .empty:
            break
        case .listError:
            nextListError = .offline
        }
        shouldConflictOnNextSave = scenario == .conflict
    }

    func list(container: URL) async throws -> [PodFileEntry] {
        if let nextListError {
            self.nextListError = nil
            throw nextListError
        }
        guard nodes[container]?.entry.isContainer == true else { throw PodFileError.missing }
        return nodes.values
            .map(\.entry)
            .filter { $0.url != container && $0.url.deletingLastPathComponent() == container }
            .map { entry in
                PodFileEntry(url: entry.url, name: entry.name, kind: entry.kind)
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func metadata(for url: URL) async throws -> PodFileMetadata {
        guard let node = nodes[url] else { throw PodFileError.missing }
        return node.entry.metadata ?? PodFileMetadata(
            mimeType: node.entry.isContainer ? "text/turtle" : Self.mimeType(for: url),
            byteCount: node.entry.isContainer ? nil : Int64(node.data.count),
            modifiedAt: Date(),
            etag: "\"fake-1\""
        )
    }

    func readText(_ url: URL) async throws -> PodTextDocument {
        guard let node = nodes[url], node.entry.isContainer == false else { throw PodFileError.missing }
        guard let text = String(data: node.data, encoding: .utf8) else { throw PodFileError.invalidTextEncoding }
        let metadata = try await metadata(for: url)
        return PodTextDocument(
            url: url,
            text: text,
            mimeType: metadata.mimeType ?? "text/plain",
            etag: metadata.etag ?? "\"fake-1\"",
            byteCount: Int64(node.data.count)
        )
    }

    func download(_ url: URL) async throws -> URL {
        guard let node = nodes[url], node.entry.isContainer == false else { throw PodFileError.missing }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("LinXAppleFakeFiles", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let localURL = directory.appendingPathComponent(url.lastPathComponent)
        try node.data.write(to: localURL, options: .atomic)
        return localURL
    }

    func createFile(
        named name: String,
        contents: String,
        mimeType: String,
        in container: URL
    ) async throws -> PodFileEntry {
        let validName = try PodFileNameValidator.validated(name)
        let url = container.appendingPathComponent(validName, isDirectory: false)
        guard nodes[url] == nil else { throw PodFileError.conflict }
        let data = Data(contents.utf8)
        let entry = PodFileEntry(
            url: url,
            name: validName,
            kind: .resource,
            metadata: PodFileMetadata(
                mimeType: mimeType,
                byteCount: Int64(data.count),
                modifiedAt: Date(),
                etag: "\"fake-1\""
            )
        )
        nodes[url] = Node(entry: entry, data: data)
        return entry
    }

    func saveText(_ document: PodTextDocument, content: String) async throws -> PodTextDocument {
        if shouldConflictOnNextSave {
            shouldConflictOnNextSave = false
            throw PodFileError.conflict
        }
        guard var node = nodes[document.url] else { throw PodFileError.missing }
        let data = Data(content.utf8)
        let nextETag = "\"fake-\(Int.random(in: 2 ... 999))\""
        node.data = data
        node.entry.metadata = PodFileMetadata(
            mimeType: document.mimeType,
            byteCount: Int64(data.count),
            modifiedAt: Date(),
            etag: nextETag
        )
        nodes[document.url] = node
        return PodTextDocument(
            url: document.url,
            text: content,
            mimeType: document.mimeType,
            etag: nextETag,
            byteCount: Int64(data.count)
        )
    }

    func createFolder(named name: String, in container: URL) async throws -> PodFileEntry {
        let validName = try PodFileNameValidator.validated(name)
        let url = container.appendingPathComponent(validName, isDirectory: true)
        guard nodes[url] == nil else { throw PodFileError.conflict }
        let entry = PodFileEntry(url: url, name: validName, kind: .container)
        nodes[url] = Node(entry: entry, data: Data())
        return entry
    }

    func upload(file localURL: URL, to container: URL) async throws -> PodFileEntry {
        let values = try localURL.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isSymbolicLink != true else { throw PodFileError.invalidName }
        if values.isDirectory == true {
            let folder = try await createFolder(named: localURL.lastPathComponent, in: container)
            let children = try FileManager.default.contentsOfDirectory(
                at: localURL,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            )
            for child in children {
                _ = try await upload(file: child, to: folder.url)
            }
            return folder
        }

        let data = try Data(contentsOf: localURL)
        let url = container.appendingPathComponent(try PodFileNameValidator.validated(localURL.lastPathComponent))
        guard nodes[url] == nil else { throw PodFileError.conflict }
        let entry = PodFileEntry(
            url: url,
            kind: .resource,
            metadata: PodFileMetadata(
                mimeType: Self.mimeType(for: localURL),
                byteCount: Int64(data.count),
                modifiedAt: Date(),
                etag: "\"fake-1\""
            )
        )
        nodes[url] = Node(entry: entry, data: data)
        return entry
    }

    func copy(_ source: URL, to destinationContainer: URL, named: String?) async throws -> PodFileEntry {
        try duplicate(source, to: destinationContainer, named: named, removesSource: false)
    }

    func move(_ source: URL, to destinationContainer: URL, named: String?) async throws -> PodFileEntry {
        try duplicate(source, to: destinationContainer, named: named, removesSource: true)
    }

    func delete(_ source: URL) async throws {
        guard nodes[source] != nil else { throw PodFileError.missing }
        let prefix = Self.containerPrefix(for: source)
        nodes = nodes.filter { url, _ in
            url != source && url.absoluteString.hasPrefix(prefix) == false
        }
    }

    private func duplicate(
        _ source: URL,
        to destinationContainer: URL,
        named: String?,
        removesSource: Bool
    ) throws -> PodFileEntry {
        guard let sourceNode = nodes[source] else { throw PodFileError.missing }
        let name = try PodFileNameValidator.validated(named ?? sourceNode.entry.name)
        let destination = destinationContainer.appendingPathComponent(name, isDirectory: sourceNode.entry.isContainer)
        guard nodes[destination] == nil else { throw PodFileError.conflict }

        let affected = nodes.filter { url, _ in
            url == source || url.absoluteString.hasPrefix(Self.containerPrefix(for: source))
        }
        for (url, node) in affected {
            let relative = String(url.absoluteString.dropFirst(source.absoluteString.count))
            guard let newURL = URL(string: destination.absoluteString + relative) else { continue }
            var copied = node
            copied.entry = PodFileEntry(
                url: newURL,
                name: newURL == destination ? name : node.entry.name,
                kind: node.entry.kind,
                metadata: node.entry.metadata,
                metadataWarning: node.entry.metadataWarning
            )
            nodes[newURL] = copied
        }

        if removesSource {
            for url in affected.keys { nodes.removeValue(forKey: url) }
        }
        return nodes[destination]!.entry
    }

    private func seed() {
        let docs = podRootURL.appendingPathComponent("Documents", isDirectory: true)
        nodes[docs] = Node(
            entry: PodFileEntry(url: docs, name: "Documents", kind: .container),
            data: Data()
        )

        let markdown = podRootURL.appendingPathComponent("Welcome.md")
        let markdownData = Data("# Welcome to LinX Files\n\nThis is a DEBUG-only Pod fixture.\n".utf8)
        nodes[markdown] = Node(
            entry: PodFileEntry(
                url: markdown,
                name: "Welcome.md",
                kind: .resource,
                metadata: PodFileMetadata(
                    mimeType: "text/markdown",
                    byteCount: Int64(markdownData.count),
                    modifiedAt: Date(),
                    etag: "\"fake-1\""
                )
            ),
            data: markdownData
        )

        let rdf = docs.appendingPathComponent("profile.ttl")
        let rdfData = Data("@prefix foaf: <http://xmlns.com/foaf/0.1/> .\n<#me> foaf:name \"Alice\" .\n".utf8)
        nodes[rdf] = Node(
            entry: PodFileEntry(
                url: rdf,
                name: "profile.ttl",
                kind: .resource,
                metadata: PodFileMetadata(
                    mimeType: "text/turtle",
                    byteCount: Int64(rdfData.count),
                    modifiedAt: Date(),
                    etag: "\"fake-1\""
                )
            ),
            data: rdfData
        )
    }

    private static func containerPrefix(for url: URL) -> String {
        url.absoluteString.hasSuffix("/") ? url.absoluteString : url.absoluteString + "/"
    }

    private static func mimeType(for url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "md", "markdown": "text/markdown"
        case "json": "application/json"
        case "ttl": "text/turtle"
        case "pdf": "application/pdf"
        case "png": "image/png"
        case "jpg", "jpeg": "image/jpeg"
        default: "application/octet-stream"
        }
    }
}
#endif
