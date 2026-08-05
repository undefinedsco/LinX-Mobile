import Foundation
import PDFKit
import UndefinedsModels

struct FilesSourceImportResult: Equatable, Sendable {
    let plan: FilesSourceIngestPlan
    let card: PodFileEntry
}

enum FilesSourceImportError: LocalizedError, Equatable, Sendable {
    case invalidURL
    case network(Int)
    case emptySource
    case invalidText
    case conflict

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            "Enter a valid HTTP or HTTPS source URL without embedded credentials."
        case .network(let status):
            "The source could not be read (HTTP \(status))."
        case .emptySource:
            "The source did not contain readable content."
        case .invalidText:
            "The source text is not valid UTF-8."
        case .conflict:
            "A different source card already exists with this title."
        }
    }
}

struct FilesUnauthenticatedSourceTransport: @unchecked Sendable {
    typealias Download = @Sendable (URLRequest) async throws -> (URL, HTTPURLResponse)

    let download: Download

    static let shared: Self = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.httpShouldSetCookies = false
        let session = URLSession(configuration: configuration)
        return Self { request in
            let (temporaryURL, response) = try await session.download(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw FilesSourceImportError.network(0)
            }
            let staged = FileManager.default.temporaryDirectory
                .appendingPathComponent("linx-source-\(UUID().uuidString)", isDirectory: false)
            try FileManager.default.moveItem(at: temporaryURL, to: staged)
            try? FileManager.default.setAttributes(
                [.protectionKey: FileProtectionType.completeUnlessOpen],
                ofItemAtPath: staged.path
            )
            return (staged, http)
        }
    }()
}

@MainActor
final class FilesSourceImportService {
    private static let maximumTextInputBytes = 2 * 1_024 * 1_024

    private let repository: any PodFileRepositoryProviding
    private let proposals: FilesProposalService
    private let workflowTransport: any FilesWorkflowTransport
    private let sourceTransport: FilesUnauthenticatedSourceTransport
    private let fileManager: FileManager

    init(
        repository: any PodFileRepositoryProviding,
        authController: AuthSessionController,
        proposals: FilesProposalService,
        sourceTransport: FilesUnauthenticatedSourceTransport = .shared,
        podTransport: PodHTTPTransport = .shared,
        fileManager: FileManager = .default
    ) {
        self.repository = repository
        self.proposals = proposals
        self.sourceTransport = sourceTransport
        self.fileManager = fileManager
        workflowTransport = AppleFilesWorkflowTransport(
            client: AuthenticatedPodHTTPClient(
                authProvider: authController,
                podRootURL: repository.podRootURL,
                transport: podTransport
            ),
            podRootURL: repository.podRootURL
        )
    }

    init(
        repository: any PodFileRepositoryProviding,
        proposals: FilesProposalService,
        workflowTransport: any FilesWorkflowTransport,
        sourceTransport: FilesUnauthenticatedSourceTransport,
        fileManager: FileManager = .default
    ) {
        self.repository = repository
        self.proposals = proposals
        self.workflowTransport = workflowTransport
        self.sourceTransport = sourceTransport
        self.fileManager = fileManager
    }

    func importSource(
        sourceURI: String,
        title: String,
        sourceKind requestedKind: FilesSourceIngestKind,
        into container: URL
    ) async throws -> FilesSourceImportResult {
        let sourceURL = try validatedExternalURL(sourceURI)
        let snapshot = try await downloadSnapshot(
            sourceURL: sourceURL,
            title: title,
            requestedKind: requestedKind
        )
        let existing = try await proposals.list()
        let sequence = (existing.map(\.sequence).max() ?? -1) + 1
        let now = ISO8601DateFormatter().string(from: Date())
        let plan = try FilesSourceIngest.createPlan(
            podRootURI: repository.podRootURL.absoluteString,
            containerURI: container.absoluteString,
            sourceURI: sourceURL.absoluteString,
            sourceKind: requestedKind,
            title: title,
            snapshot: snapshot,
            sequence: sequence,
            snapshotAt: now
        )

        // Match Web ordering: Ingest record → immutable proposal workflow →
        // source-linked descriptor. The canonical Markdown body is not written.
        try await ensureManifest(plan.sourceIngestManifest)
        _ = try await proposals.stage(.source(plan.sourceProposal))
        try await createCard(plan)

        guard let cardURL = URL(string: plan.targetResourceUri) else {
            throw FilesSourceImportError.invalidURL
        }
        return FilesSourceImportResult(
            plan: plan,
            card: PodFileEntry(
                url: cardURL,
                kind: .resource,
                podRootURL: repository.podRootURL,
                metadata: PodFileMetadata(
                    mimeType: "text/turtle",
                    byteCount: Int64(FilesSourceIngest.renderCard(plan).utf8.count)
                )
            )
        )
    }

    private func downloadSnapshot(
        sourceURL: URL,
        title: String,
        requestedKind: FilesSourceIngestKind
    ) async throws -> FilesSourceIngestSnapshot {
        var request = URLRequest(url: sourceURL, timeoutInterval: AppConstants.podRequestTimeout)
        request.httpMethod = "GET"
        request.setValue("text/html, text/*;q=0.9, application/pdf;q=0.8, application/octet-stream;q=0.1", forHTTPHeaderField: "Accept")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        let (temporaryURL, response) = try await sourceTransport.download(request)
        defer { try? fileManager.removeItem(at: temporaryURL) }
        guard 200 ..< 300 ~= response.statusCode else {
            throw FilesSourceImportError.network(response.statusCode)
        }
        if let finalURL = response.url { _ = try validatedExternalURL(finalURL.absoluteString) }

        let values = try temporaryURL.resourceValues(forKeys: [.fileSizeKey])
        let byteCount = max(0, values.fileSize ?? 0)
        guard byteCount > 0 else { throw FilesSourceImportError.emptySource }
        let contentType = normalizedContentType(
            response.value(forHTTPHeaderField: "Content-Type")
                ?? defaultMime(for: requestedKind)
        )
        let sourceHash = try FilesSourceIngest.stableHash(contentsOf: temporaryURL)

        if requestedKind == .pdf, let extracted = extractPDFText(temporaryURL), extracted.isEmpty == false {
            return FilesSourceIngest.textSnapshot(
                title: title,
                sourceURI: sourceURL.absoluteString,
                text: extracted,
                mimeType: contentType,
                sourceHash: sourceHash
            )
        }
        if requestedKind == .url || isReadableText(contentType) {
            guard byteCount <= Self.maximumTextInputBytes else {
                throw PodFileError.tooLarge(maximumBytes: Int64(Self.maximumTextInputBytes))
            }
            let data = try Data(contentsOf: temporaryURL, options: .mappedIfSafe)
            guard let text = String(data: data, encoding: .utf8) else {
                throw FilesSourceImportError.invalidText
            }
            guard text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else {
                throw FilesSourceImportError.emptySource
            }
            return FilesSourceIngest.textSnapshot(
                title: title,
                sourceURI: sourceURL.absoluteString,
                text: text,
                mimeType: contentType
            )
        }
        return FilesSourceIngest.binaryPlaceholderSnapshot(
            title: title,
            sourceURI: sourceURL.absoluteString,
            sourceKind: requestedKind,
            mimeType: contentType,
            byteCount: byteCount,
            sourceHash: sourceHash,
            adapterFailure: requestedKind == .pdf
                ? "PDF text extraction returned no text; OCR is not included."
                : "No native Office extraction adapter is installed."
        )
    }

    private func ensureManifest(_ manifest: FilesSourceIngestManifest) async throws {
        let content = FilesSourceIngest.renderManifest(manifest)
        let current = try await workflowTransport.readResource(manifest.manifestUri)
        if 200 ..< 300 ~= current.status {
            if let existing = FilesSourceIngest.parseManifest(current.content, manifestURI: manifest.manifestUri),
               existing.sourceUri == manifest.sourceUri,
               existing.sourceHash == manifest.sourceHash,
               existing.ingestVersion == manifest.ingestVersion,
               existing.status == .partial || existing.status == .complete {
                return
            }
            guard let etag = current.etag, etag.isEmpty == false else {
                throw FilesSourceImportError.conflict
            }
            let replaced = try await workflowTransport.writeResource(FilesWorkflowWriteInput(
                uri: manifest.manifestUri,
                method: .put,
                content: content,
                contentType: "text/turtle",
                ifMatch: etag
            ))
            guard 200 ..< 300 ~= replaced.status else {
                throw Self.podError(replaced.status)
            }
            return
        }
        guard current.status == 404 || current.status == 410 else {
            throw Self.podError(current.status)
        }
        try await workflowTransport.ensureParentContainers(of: manifest.manifestUri)
        let created = try await workflowTransport.writeResource(FilesWorkflowWriteInput(
            uri: manifest.manifestUri,
            method: .put,
            content: content,
            contentType: "text/turtle",
            ifNoneMatch: true
        ))
        if 200 ..< 300 ~= created.status { return }
        if created.status == 412 {
            let raced = try await workflowTransport.readResource(manifest.manifestUri)
            if let existing = FilesSourceIngest.parseManifest(raced.content, manifestURI: manifest.manifestUri),
               existing.sourceHash == manifest.sourceHash,
               existing.ingestVersion == manifest.ingestVersion {
                return
            }
        }
        throw Self.podError(created.status)
    }

    private func createCard(_ plan: FilesSourceIngestPlan) async throws {
        let content = FilesSourceIngest.renderCard(plan)
        try await workflowTransport.ensureParentContainers(of: plan.targetResourceUri)
        let response = try await workflowTransport.writeResource(FilesWorkflowWriteInput(
            uri: plan.targetResourceUri,
            method: .put,
            content: content,
            contentType: "text/turtle",
            ifNoneMatch: true
        ))
        if 200 ..< 300 ~= response.status { return }
        if response.status == 412 {
            let existing = try await workflowTransport.readResource(plan.targetResourceUri)
            if 200 ..< 300 ~= existing.status,
               FilesSourceIngest.parseCard(existing.content) == FilesSourceIngest.parseCard(content) {
                return
            }
            throw FilesSourceImportError.conflict
        }
        throw Self.podError(response.status)
    }

    private func extractPDFText(_ url: URL) -> String? {
        guard let document = PDFDocument(url: url) else { return nil }
        var result = ""
        for index in 0 ..< document.pageCount {
            try? Task.checkCancellation()
            guard result.count < FilesSourceIngest.maxImportedCharacters else { break }
            guard let text = document.page(at: index)?.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                  text.isEmpty == false
            else { continue }
            if result.isEmpty == false { result += "\n\n" }
            result += text
        }
        return String(result.prefix(FilesSourceIngest.maxImportedCharacters))
    }

    private func validatedExternalURL(_ value: String) throws -> URL {
        guard
            let components = URLComponents(string: value.trimmingCharacters(in: .whitespacesAndNewlines)),
            let scheme = components.scheme?.lowercased(),
            scheme == "https" || scheme == "http",
            components.host?.isEmpty == false,
            components.user == nil,
            components.password == nil,
            let url = components.url
        else { throw FilesSourceImportError.invalidURL }
        return url
    }

    private func normalizedContentType(_ value: String) -> String {
        value.split(separator: ";").first?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            ?? "application/octet-stream"
    }

    private func isReadableText(_ value: String) -> Bool {
        value.hasPrefix("text/") || [
            "application/json", "application/ld+json", "application/xml",
            "application/xhtml+xml", "application/rdf+xml",
        ].contains(value)
    }

    private func defaultMime(for kind: FilesSourceIngestKind) -> String {
        switch kind {
        case .url: "text/html"
        case .pdf: "application/pdf"
        case .doc: "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
        case .ppt: "application/vnd.openxmlformats-officedocument.presentationml.presentation"
        }
    }

    private static func podError(_ status: Int) -> PodFileError {
        switch status {
        case 401: .unauthorized
        case 403: .forbidden
        case 404, 410: .missing
        case 408, 504: .timeout
        case 409, 412: .conflict
        default: .http(status: status)
        }
    }
}
