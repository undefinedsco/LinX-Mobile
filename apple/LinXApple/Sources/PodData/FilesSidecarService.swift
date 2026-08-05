import Foundation
import UndefinedsModels

enum FilesSidecarExistence: Equatable, Sendable {
    case exists(status: Int)
    case missing
    case inaccessible(status: Int)
    case unknown(status: Int?)
}

struct FilesSidecarDocument: Equatable, Sendable {
    let uri: String
    let existence: FilesSidecarExistence
    let content: String?
    let mimeType: String?
    let etag: String?
}

struct FilesAccessSource: Equatable, Sendable {
    enum Provider: String, Sendable {
        case acl
        case acr
        case unknown
    }

    enum Inheritance: String, Sendable {
        case direct
        case inheritedOrCandidate = "inherited-or-candidate"
    }

    let provider: Provider
    let uri: String
    let inheritance: Inheritance
}

struct FilesSidecarSnapshot: Equatable, Sendable {
    let ownerURI: String
    let canonicalSidecars: FilesResourceSidecars
    let actualMeta: FilesSidecarDocument
    let activeAccessSource: FilesAccessSource?
    let acl: FilesSidecarDocument
    let acr: FilesSidecarDocument
    let wacAllow: String?
}

struct FilesAccessRequestDraft: Equatable, Sendable {
    enum Audience: String, CaseIterable, Identifiable, Sendable {
        case `public`
        case authenticated
        case agent

        var id: Self { self }
        var label: String {
            switch self {
            case .public: "Public"
            case .authenticated: "Signed-in users"
            case .agent: "Agent / WebID"
            }
        }
    }

    enum Role: String, CaseIterable, Identifiable, Sendable {
        case viewer
        case contributor
        case editor
        case manager

        var id: Self { self }
        var label: String { rawValue.capitalized }
        var modes: [String] {
            switch self {
            case .viewer: ["read"]
            case .contributor: ["read", "append"]
            case .editor: ["read", "append", "write"]
            case .manager: ["read", "append", "write", "control"]
            }
        }
    }

    var audience: Audience = .agent
    var agentWebID = ""
    var role: Role = .viewer
    var reason = ""
}

@MainActor
final class FilesSidecarService {
    private let repository: any PodFileRepositoryProviding
    private let client: AuthenticatedPodHTTPClient
    private let proposals: FilesProposalService

    init(
        repository: any PodFileRepositoryProviding,
        authController: AuthSessionController,
        proposals: FilesProposalService,
        transport: PodHTTPTransport = .shared
    ) {
        self.repository = repository
        self.proposals = proposals
        client = AuthenticatedPodHTTPClient(
            authProvider: authController,
            podRootURL: repository.podRootURL,
            transport: transport
        )
    }

    init(
        repository: any PodFileRepositoryProviding,
        proposals: FilesProposalService,
        client: AuthenticatedPodHTTPClient
    ) {
        self.repository = repository
        self.proposals = proposals
        self.client = client
    }

    func load(_ entry: PodFileEntry) async throws -> FilesSidecarSnapshot {
        let kind: FileEntryKind = entry.isContainer ? .container : .resource
        let sidecars = try FilesContractURI.resourceSidecars(
            ownerURI: entry.url.absoluteString,
            kind: kind
        )
        let owner = try await readOwnerHeaders(entry.url)
        let links = Self.parseLinks(owner.value(forHTTPHeaderField: "Link"), base: entry.url)
        let linkedMeta = Self.firstScopedLink(
            links: links,
            relations: ["describedby", "metadata"],
            podRootURI: repository.podRootURL.absoluteString
        )
        let linkedAccess = Self.firstScopedLink(
            links: links,
            relations: [
                "acl",
                "http://www.w3.org/ns/auth/acl#accessControl",
                "http://www.w3.org/ns/solid/acp#accessControl",
                "http://www.w3.org/ns/solid/acp#accessControlResource",
            ],
            podRootURI: repository.podRootURL.absoluteString
        )

        async let pathMeta = readDocument(sidecars.metaUri)
        async let acl = readDocument(sidecars.aclUri)
        async let acr = readDocument(sidecars.acrUri)
        let (resolvedPathMeta, resolvedACL, resolvedACR) = try await (pathMeta, acl, acr)

        let actualMeta: FilesSidecarDocument
        if case .exists = resolvedPathMeta.existence {
            actualMeta = resolvedPathMeta
        } else if let linkedMeta, linkedMeta != sidecars.metaUri {
            actualMeta = try await readDocument(linkedMeta)
        } else {
            actualMeta = resolvedPathMeta
        }

        let activeSource = linkedAccess.map { uri in
            let provider = Self.provider(for: uri)
            let direct = uri == sidecars.aclUri || uri == sidecars.acrUri
            return FilesAccessSource(
                provider: provider,
                uri: uri,
                inheritance: direct ? .direct : .inheritedOrCandidate
            )
        }

        return FilesSidecarSnapshot(
            ownerURI: sidecars.ownerUri,
            canonicalSidecars: sidecars,
            actualMeta: actualMeta,
            activeAccessSource: activeSource,
            acl: resolvedACL,
            acr: resolvedACR,
            wacAllow: owner.value(forHTTPHeaderField: "WAC-Allow")
        )
    }

    func stageAccessRequest(
        snapshot: FilesSidecarSnapshot,
        draft: FilesAccessRequestDraft
    ) async throws -> FilesAccessProposal {
        let target = policyTarget(snapshot)
        let audienceReference: String
        switch draft.audience {
        case .public:
            audienceReference = "http://xmlns.com/foaf/0.1/Agent"
        case .authenticated:
            audienceReference = "http://www.w3.org/ns/auth/acl#AuthenticatedAgent"
        case .agent:
            let value = draft.agentWebID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let uri = URL(string: value), uri.scheme == "https" || uri.scheme == "http" else {
                throw FilesWorkflowError("Enter an absolute Agent WebID.", code: .validation)
            }
            audienceReference = value
        }
        let current = try await proposals.list()
        let sequence = (current.map(\.sequence).max() ?? 0) + 1
        let createdAt = ISO8601DateFormatter().string(from: Date())
        let proposal = try FilesWorkflow.createAccessProposal(
            podRootURI: repository.podRootURL.absoluteString,
            label: "\(draft.audience.rawValue)-\(draft.role.rawValue)",
            sequence: sequence,
            createdAt: createdAt,
            baseETag: target.document.etag,
            ownerURI: snapshot.ownerURI,
            activePolicyURI: snapshot.activeAccessSource?.uri,
            targetPolicyURI: target.document.uri,
            provider: target.provider.rawValue,
            audience: draft.audience.rawValue,
            audienceRef: audienceReference,
            role: draft.role.rawValue,
            modes: draft.role.modes,
            reason: draft.reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "Request \(draft.role.label) access"
                : draft.reason.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        guard case .access(let staged) = try await proposals.stage(.access(proposal)) else {
            throw PodFileError.unsupportedOperation
        }
        return staged
    }

    private func policyTarget(
        _ snapshot: FilesSidecarSnapshot
    ) -> (provider: FilesAccessSource.Provider, document: FilesSidecarDocument) {
        if let active = snapshot.activeAccessSource, active.inheritance == .direct {
            if active.provider == .acr { return (.acr, snapshot.acr) }
            if active.provider == .acl { return (.acl, snapshot.acl) }
        }
        if snapshot.activeAccessSource?.provider == .acr,
           snapshot.activeAccessSource?.inheritance == .inheritedOrCandidate {
            return (.acr, snapshot.acr)
        }
        if case .exists = snapshot.acr.existence { return (.acr, snapshot.acr) }
        return (.acl, snapshot.acl)
    }

    private func readOwnerHeaders(_ url: URL) async throws -> AuthenticatedPodHTTPResponse {
        var head = URLRequest(url: url, timeoutInterval: AppConstants.podRequestTimeout)
        head.httpMethod = "HEAD"
        var response = try await client.send(head)
        if response.statusCode == 405 {
            head.httpMethod = "GET"
            head.setValue("bytes=0-0", forHTTPHeaderField: "Range")
            response = try await client.send(head)
        }
        guard 200 ..< 300 ~= response.statusCode else {
            throw Self.fileError(response.statusCode)
        }
        return response
    }

    private func readDocument(_ uri: String) async throws -> FilesSidecarDocument {
        guard let url = URL(string: uri),
              FilesContractURI.isWithinStorage(uri, podRootURI: repository.podRootURL.absoluteString)
        else { throw PodFileError.outsidePod }
        var request = URLRequest(url: url, timeoutInterval: AppConstants.podRequestTimeout)
        request.httpMethod = "GET"
        request.setValue(
            "text/turtle, application/ld+json, application/rdf+xml, text/plain;q=0.8, */*;q=0.1",
            forHTTPHeaderField: "Accept"
        )
        let response = try await client.send(request)
        let existence: FilesSidecarExistence
        switch response.statusCode {
        case 200 ..< 300: existence = .exists(status: response.statusCode)
        case 401, 403: existence = .inaccessible(status: response.statusCode)
        case 404, 410: existence = .missing
        default: existence = .unknown(status: response.statusCode)
        }
        return FilesSidecarDocument(
            uri: uri,
            existence: existence,
            content: 200 ..< 300 ~= response.statusCode
                ? String(data: response.data, encoding: .utf8) : nil,
            mimeType: response.value(forHTTPHeaderField: "Content-Type"),
            etag: response.value(forHTTPHeaderField: "ETag")
        )
    }

    private static func parseLinks(_ header: String?, base: URL) -> [String: [String]] {
        guard let header else { return [:] }
        let pattern = #"<([^>]+)>\s*;\s*rel\s*=\s*\"?([^\";,]+)\"?"#
        guard let expression = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return [:]
        }
        let source = header as NSString
        var result: [String: [String]] = [:]
        for match in expression.matches(in: header, range: NSRange(location: 0, length: source.length)) {
            guard match.numberOfRanges == 3,
                  let uriRange = Range(match.range(at: 1), in: header),
                  let relRange = Range(match.range(at: 2), in: header),
                  let uri = URL(string: String(header[uriRange]), relativeTo: base)?.absoluteURL.absoluteString
            else { continue }
            for relation in header[relRange].split(whereSeparator: { $0.isWhitespace }) {
                result[String(relation), default: []].append(uri)
            }
        }
        return result
    }

    private static func firstScopedLink(
        links: [String: [String]],
        relations: [String],
        podRootURI: String
    ) -> String? {
        relations.lazy
            .flatMap { links[$0] ?? [] }
            .first { FilesContractURI.isWithinStorage($0, podRootURI: podRootURI) }
    }

    private static func provider(for uri: String) -> FilesAccessSource.Provider {
        let path = URL(string: uri)?.path.lowercased() ?? uri.lowercased()
        if path.hasSuffix(".acl") { return .acl }
        if path.hasSuffix(".acr") { return .acr }
        return .unknown
    }

    private static func fileError(_ status: Int) -> PodFileError {
        switch status {
        case 401: .unauthorized
        case 403: .forbidden
        case 404, 410: .missing
        case 409, 412: .conflict
        case 408, 504: .timeout
        default: .http(status: status)
        }
    }
}
