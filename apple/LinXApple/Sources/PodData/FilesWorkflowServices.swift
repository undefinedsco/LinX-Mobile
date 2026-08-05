import Foundation
import UndefinedsModels

struct FilesStructuredSnapshot: Equatable, Sendable {
    let entry: PodFileEntry
    let document: PodTextDocument
    let canonicalProjection: FilesStructuredProjection
    let projection: FilesStructuredProjection
    let pendingProposals: [FilesStructuredCellProposal]
}

struct FilesStructuredCellDraft: Equatable, Sendable {
    let subject: FilesRdfTerm
    let predicate: String
    let previousValues: [FilesRdfTerm]
    let nextValues: [String]
    let reason: String
}

@MainActor
protocol FilesStructuredProposalProviding: AnyObject, Sendable {
    func stage(_ proposal: FilesProposal) async throws -> FilesProposal
    func list() async throws -> [FilesProposal]
}

@MainActor
final class FilesProposalService: FilesStructuredProposalProviding {
    private static let categories = ["cell", "vocab", "source", "access", "ai"]

    private let repository: any PodFileRepositoryProviding
    private let actorWebID: String
    private let workflowTransport: any FilesWorkflowTransport

    init(
        repository: any PodFileRepositoryProviding,
        authController: AuthSessionController,
        actorWebID: String,
        transport: PodHTTPTransport = .shared
    ) {
        self.repository = repository
        self.actorWebID = actorWebID
        workflowTransport = AppleFilesWorkflowTransport(
            client: AuthenticatedPodHTTPClient(
                authProvider: authController,
                podRootURL: repository.podRootURL,
                transport: transport
            ),
            podRootURL: repository.podRootURL
        )
    }

    init(
        repository: any PodFileRepositoryProviding,
        actorWebID: String,
        workflowTransport: any FilesWorkflowTransport
    ) {
        self.repository = repository
        self.actorWebID = actorWebID
        self.workflowTransport = workflowTransport
    }

    func stage(_ proposal: FilesProposal) async throws -> FilesProposal {
        try await FilesWorkflow.stageWorkflow(
            proposal,
            podRootURI: repository.podRootURL.absoluteString,
            transport: workflowTransport
        )
    }

    func list() async throws -> [FilesProposal] {
        let proposalRoot = try FilesContractURI.dataResourceURI(
            podRootURI: repository.podRootURL.absoluteString,
            relativePath: "proposals/"
        )
        var result: [FilesProposal] = []
        for category in Self.categories {
            try Task.checkCancellation()
            guard let container = URL(string: "\(category)/", relativeTo: URL(string: proposalRoot))?.absoluteURL else {
                continue
            }
            let entries: [PodFileEntry]
            do {
                entries = try await repository.list(container: container)
            } catch let error as PodFileError where error == .missing || error == .unsupportedProvider {
                continue
            }
            for entry in entries where entry.isContainer == false {
                try Task.checkCancellation()
                guard let document = try? await repository.readText(entry.url),
                      let proposal = FilesWorkflow.parseProposal(
                        document.text,
                        resourceURI: entry.url.absoluteString
                      )
                else { continue }
                let approvalURI = try FilesWorkflow.approvalResourceURI(
                    podRootURI: repository.podRootURL.absoluteString,
                    proposalID: proposal.id
                )
                if let approval = try? await workflowTransport.readResource(approvalURI),
                   200 ..< 300 ~= approval.status,
                   let status = FilesWorkflow.approvalStatus(
                    in: approval.content,
                    resourceURI: approvalURI
                   ),
                   status != .pending {
                    continue
                }
                result.append(proposal)
            }
        }
        return result.sorted {
            if $0.sequence != $1.sequence { return $0.sequence < $1.sequence }
            return $0.proposalResourceUri < $1.proposalResourceUri
        }
    }

    func approve(_ proposal: FilesProposal) async throws -> FilesProposalApplicationResult {
        try await FilesWorkflow.approve(
            proposal,
            podRootURI: repository.podRootURL.absoluteString,
            actorWebID: actorWebID,
            transport: workflowTransport
        )
    }

    func reject(_ proposal: FilesProposal) async throws {
        try await FilesWorkflow.reject(
            proposal,
            podRootURI: repository.podRootURL.absoluteString,
            actorWebID: actorWebID,
            transport: workflowTransport
        )
    }
}

@MainActor
final class FilesStructuredResourceService {
    private let repository: any PodFileRepositoryProviding
    private let proposals: any FilesStructuredProposalProviding

    init(repository: any PodFileRepositoryProviding, proposals: any FilesStructuredProposalProviding) {
        self.repository = repository
        self.proposals = proposals
    }

    func load(_ entry: PodFileEntry, classScope: String? = nil) async throws -> FilesStructuredSnapshot {
        async let document = repository.readText(entry.url)
        async let allProposals = proposals.list()
        let (resolvedDocument, resolvedProposals) = try await (document, allProposals)
        let pending = resolvedProposals.compactMap { proposal -> FilesStructuredCellProposal? in
            guard case .structured(let value) = proposal, value.documentUri == entry.url.absoluteString else {
                return nil
            }
            return value
        }
        let canonical = FilesStructuredResource.project(
            documentURI: entry.url.absoluteString,
            source: resolvedDocument.text,
            mimeType: resolvedDocument.mimeType,
            classScope: classScope
        )
        return FilesStructuredSnapshot(
            entry: entry,
            document: resolvedDocument,
            canonicalProjection: canonical,
            projection: FilesStructuredResource.overlay(canonical, proposals: pending),
            pendingProposals: pending
        )
    }

    func stageCellChange(
        snapshot: FilesStructuredSnapshot,
        draft: FilesStructuredCellDraft
    ) async throws -> FilesStructuredCellProposal {
        guard let staged = try await stageCellChanges(snapshot: snapshot, drafts: [draft]).first else {
            throw PodFileError.unsupportedOperation
        }
        return staged
    }

    /// Stages an ordered, non-atomic group. Only the first proposal pins the
    /// staging ETag; every approval still performs write-time If-Match CAS.
    func stageCellChanges(
        snapshot: FilesStructuredSnapshot,
        drafts: [FilesStructuredCellDraft]
    ) async throws -> [FilesStructuredCellProposal] {
        let firstSequence = (snapshot.pendingProposals.map(\.sequence).max() ?? 0) + 1
        let createdAt = ISO8601DateFormatter().string(from: Date())
        var result: [FilesStructuredCellProposal] = []
        for (index, draft) in drafts.enumerated() {
            let value = try FilesWorkflow.createStructuredProposal(
                podRootURI: repository.podRootURL.absoluteString,
                label: "\(shortName(draft.subject.lexicalValue))-\(shortName(draft.predicate))",
                sequence: firstSequence + index,
                createdAt: createdAt,
                baseETag: index == 0 && snapshot.document.etag.isEmpty == false
                    ? snapshot.document.etag
                    : nil,
                documentURI: snapshot.document.url.absoluteString,
                subject: draft.subject.lexicalValue,
                predicate: draft.predicate,
                previousValues: draft.previousValues.map(\.lexicalValue),
                nextValues: draft.nextValues,
                reason: draft.reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? "Edit structured cell"
                    : draft.reason.trimmingCharacters(in: .whitespacesAndNewlines)
            )
            guard case .structured(let staged) = try await proposals.stage(.structured(value)) else {
                throw PodFileError.unsupportedOperation
            }
            result.append(staged)
        }
        return result
    }

    private func shortName(_ value: String) -> String {
        value.split(separator: "#").last?
            .split(separator: "/").last.map(String.init) ?? "value"
    }
}

final class AppleFilesWorkflowTransport: FilesWorkflowTransport, @unchecked Sendable {
    private let client: AuthenticatedPodHTTPClient
    private let podRootURL: URL

    @MainActor
    init(client: AuthenticatedPodHTTPClient, podRootURL: URL) {
        self.client = client
        self.podRootURL = podRootURL
    }

    func readResource(_ uri: String) async throws -> FilesWorkflowReadResult {
        guard let url = URL(string: uri) else {
            throw FilesWorkflowError("Invalid Files Resource URI.", code: .validation)
        }
        try PodURLScope.validate(url, within: podRootURL)
        var request = URLRequest(url: url, timeoutInterval: AppConstants.podRequestTimeout)
        request.httpMethod = "GET"
        request.setValue(
            "text/*, application/json, application/ld+json, application/rdf+xml, */*;q=0.1",
            forHTTPHeaderField: "Accept"
        )
        let response = try await client.send(request)
        return FilesWorkflowReadResult(
            status: response.statusCode,
            content: String(decoding: response.data, as: UTF8.self),
            contentType: response.value(forHTTPHeaderField: "Content-Type"),
            etag: response.value(forHTTPHeaderField: "ETag")
        )
    }

    func writeResource(_ input: FilesWorkflowWriteInput) async throws -> FilesWorkflowWriteResult {
        guard let url = URL(string: input.uri) else {
            throw FilesWorkflowError("Invalid Files Resource URI.", code: .validation)
        }
        try PodURLScope.validate(url, within: podRootURL)
        var request = URLRequest(url: url, timeoutInterval: AppConstants.podRequestTimeout)
        request.httpMethod = input.method.rawValue
        request.setValue(input.contentType, forHTTPHeaderField: "Content-Type")
        if let ifMatch = input.ifMatch { request.setValue(ifMatch, forHTTPHeaderField: "If-Match") }
        if input.ifNoneMatch { request.setValue("*", forHTTPHeaderField: "If-None-Match") }
        request.httpBody = Data(input.content.utf8)
        let response = try await client.send(request)
        return FilesWorkflowWriteResult(
            status: response.statusCode,
            content: String(decoding: response.data, as: UTF8.self),
            etag: response.value(forHTTPHeaderField: "ETag")
        )
    }

    func ensureParentContainers(of uri: String) async throws {
        guard let resourceURL = URL(string: uri) else {
            throw FilesWorkflowError("Invalid Files Resource URI.", code: .validation)
        }
        try PodURLScope.validate(resourceURL, within: podRootURL)
        let rootSegments = podRootURL.path.split(separator: "/")
        let resourceSegments = resourceURL.path.split(separator: "/")
        guard resourceSegments.starts(with: rootSegments) else { throw PodFileError.outsidePod }
        let parentSegments = resourceSegments.dropFirst(rootSegments.count).dropLast()
        var current = podRootURL
        for segment in parentSegments {
            current.appendPathComponent(String(segment), isDirectory: true)
            var head = URLRequest(url: current, timeoutInterval: AppConstants.podRequestTimeout)
            head.httpMethod = "HEAD"
            let existing = try await client.send(head)
            if 200 ..< 300 ~= existing.statusCode { continue }
            guard existing.statusCode == 404 || existing.statusCode == 410 else {
                throw Self.fileError(forStatus: existing.statusCode)
            }
            var create = URLRequest(url: current, timeoutInterval: AppConstants.podRequestTimeout)
            create.httpMethod = "MKCOL"
            create.setValue("*", forHTTPHeaderField: "If-None-Match")
            var created = try await client.send(create)
            if [405, 501].contains(created.statusCode) {
                create.httpMethod = "PUT"
                create.setValue("text/turtle", forHTTPHeaderField: "Content-Type")
                create.setValue("<http://www.w3.org/ns/ldp#BasicContainer>; rel=\"type\"", forHTTPHeaderField: "Link")
                create.httpBody = Data("<> a <http://www.w3.org/ns/ldp#BasicContainer> .".utf8)
                created = try await client.send(create)
            }
            guard 200 ..< 300 ~= created.statusCode || created.statusCode == 412 else {
                throw Self.fileError(forStatus: created.statusCode)
            }
        }
    }

    private static func fileError(forStatus status: Int) -> PodFileError {
        switch status {
        case 401: .unauthorized
        case 403: .forbidden
        case 404: .missing
        case 408, 504: .timeout
        case 409, 412: .conflict
        default: .http(status: status)
        }
    }
}
