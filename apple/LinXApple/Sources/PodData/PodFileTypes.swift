import Foundation
import UndefinedsModels

enum PodFileError: LocalizedError, Equatable, Sendable {
    case unauthorized
    case forbidden
    case missing
    case conflict
    case unsupportedProvider
    case timeout
    case offline
    case cancelled
    case invalidName
    case outsidePod
    case tooLarge(maximumBytes: Int64)
    case invalidTextEncoding
    case invalidJSON
    case unsupportedOperation
    case http(status: Int)

    var errorDescription: String? {
        switch self {
        case .unauthorized:
            return "Your Pod session has expired. Please sign in again."
        case .forbidden:
            return "You do not have permission to access this resource."
        case .missing:
            return "The resource no longer exists."
        case .conflict:
            return "The resource changed on the server. Reload it before saving again."
        case .unsupportedProvider:
            return "This Pod provider or authorization scheme is not supported."
        case .timeout:
            return "The Pod request timed out."
        case .offline:
            return "The Pod could not be reached. Check your connection and try again."
        case .cancelled:
            return "The operation was cancelled."
        case .invalidName:
            return "Enter a valid file or folder name."
        case .outsidePod:
            return "The requested URL is outside this Pod."
        case .tooLarge(let maximumBytes):
            return "This text resource is larger than \(ByteCountFormatter.string(fromByteCount: maximumBytes, countStyle: .file))."
        case .invalidTextEncoding:
            return "The resource is not valid UTF-8 text."
        case .invalidJSON:
            return "The document is not valid JSON."
        case .unsupportedOperation:
            return "This operation is not supported for this resource."
        case .http(let status):
            return "The Pod request failed (HTTP \(status))."
        }
    }
}

struct PodAccessCredential: Equatable, Sendable {
    let scheme: String
    let value: String

    init(scheme: String = "Bearer", value: String) {
        self.scheme = scheme
        self.value = value
    }
}

struct PodFileMetadata: Equatable, Sendable {
    var mimeType: String?
    var byteCount: Int64?
    var modifiedAt: Date?
    var etag: String?

    init(
        mimeType: String? = nil,
        byteCount: Int64? = nil,
        modifiedAt: Date? = nil,
        etag: String? = nil
    ) {
        self.mimeType = mimeType
        self.byteCount = byteCount
        self.modifiedAt = modifiedAt
        self.etag = etag
    }
}

struct PodFileEntry: Identifiable, Equatable, Sendable {
    enum Kind: String, Equatable, Sendable {
        case container
        case resource
    }

    let url: URL
    let name: String
    let kind: Kind
    let podRootURL: URL?
    var tags: [String]
    var metadata: PodFileMetadata?
    var metadataWarning: PodFileError?

    var id: URL { url }
    var isContainer: Bool { kind == .container }
    var contentKind: PodFileContentKind {
        PodFileContentKind.classify(url: url, mimeType: metadata?.mimeType, isContainer: isContainer)
    }
    var semanticKind: FileEntrySemanticKind {
        guard let podRootURL else {
            return isContainer ? .container : contentKind == .rdf ? .structuredData : .file
        }
        return FilesContractURI.classifySemanticKind(
            uri: url.absoluteString,
            kind: isContainer ? .container : .resource,
            podRootURI: podRootURL.absoluteString,
            mimeType: metadata?.mimeType
        )
    }
    var openMode: FilesOpenMode {
        FilesContractURI.openMode(
            kind: isContainer ? .container : .resource,
            semanticKind: semanticKind,
            mimeType: metadata?.mimeType
        )
    }

    init(
        url: URL,
        name: String? = nil,
        kind: Kind? = nil,
        podRootURL: URL? = nil,
        tags: [String] = [],
        metadata: PodFileMetadata? = nil,
        metadataWarning: PodFileError? = nil
    ) {
        self.url = url
        self.name = name ?? PodFileURL.displayName(for: url)
        self.kind = kind ?? (PodFileURL.isContainer(url) ? .container : .resource)
        self.podRootURL = podRootURL
        self.tags = tags
        self.metadata = metadata
        self.metadataWarning = metadataWarning
    }
}

struct PodTextDocument: Equatable, Sendable {
    let url: URL
    let text: String
    let mimeType: String
    let etag: String
    let byteCount: Int64

    var isReadOnlyRDF: Bool {
        PodFileContentKind.classify(url: url, mimeType: mimeType, isContainer: false) == .rdf
    }
}

enum PodFileLoadState: Equatable, Sendable {
    case idle
    case loading
    case loaded
    case failed(PodFileError)
}

struct PodFileSort: Equatable, Sendable {
    enum Field: String, CaseIterable, Identifiable, Sendable {
        case name
        case type
        case size
        case modified

        var id: Self { self }
    }

    enum Direction: String, Sendable {
        case ascending
        case descending
    }

    var field: Field
    var direction: Direction

    static let defaultValue = PodFileSort(field: .name, direction: .ascending)

    func sorted(_ entries: [PodFileEntry]) -> [PodFileEntry] {
        entries.sorted { lhs, rhs in
            if lhs.isContainer != rhs.isContainer {
                return lhs.isContainer
            }

            let comparison: ComparisonResult
            switch field {
            case .name:
                comparison = lhs.name.localizedStandardCompare(rhs.name)
            case .type:
                let lhsType = lhs.contentKind.sortName
                let rhsType = rhs.contentKind.sortName
                comparison = lhsType == rhsType
                    ? lhs.name.localizedStandardCompare(rhs.name)
                    : lhsType.localizedStandardCompare(rhsType)
            case .size:
                if (lhs.metadata?.byteCount == nil) != (rhs.metadata?.byteCount == nil) {
                    return lhs.metadata?.byteCount != nil
                }
                comparison = Self.compare(lhs.metadata?.byteCount, rhs.metadata?.byteCount)
            case .modified:
                if (lhs.metadata?.modifiedAt == nil) != (rhs.metadata?.modifiedAt == nil) {
                    return lhs.metadata?.modifiedAt != nil
                }
                comparison = Self.compare(lhs.metadata?.modifiedAt, rhs.metadata?.modifiedAt)
            }

            if comparison == .orderedSame {
                return lhs.url.absoluteString < rhs.url.absoluteString
            }
            return direction == .ascending
                ? comparison == .orderedAscending
                : comparison == .orderedDescending
        }
    }

    private static func compare<T: Comparable>(_ lhs: T?, _ rhs: T?) -> ComparisonResult {
        switch (lhs, rhs) {
        case (.none, .none):
            return .orderedSame
        case (.none, .some):
            return .orderedDescending
        case (.some, .none):
            return .orderedAscending
        case let (.some(lhs), .some(rhs)):
            if lhs == rhs { return .orderedSame }
            return lhs < rhs ? .orderedAscending : .orderedDescending
        }
    }
}

struct FilesUploadProgress: Equatable, Sendable {
    struct Failure: Equatable, Sendable {
        let source: URL
        let error: PodFileError
    }

    let totalCount: Int
    var completedCount: Int
    var succeededCount: Int
    var failures: [Failure]

    var failedCount: Int { failures.count }
    var fractionCompleted: Double {
        guard totalCount > 0 else { return 1 }
        return Double(completedCount) / Double(totalCount)
    }

    static let empty = FilesUploadProgress(
        totalCount: 0,
        completedCount: 0,
        succeededCount: 0,
        failures: []
    )

    static func success(source _: URL) -> FilesUploadProgress {
        FilesUploadProgress(
            totalCount: 1,
            completedCount: 1,
            succeededCount: 1,
            failures: []
        )
    }

    static func failure(source: URL, error: PodFileError) -> FilesUploadProgress {
        FilesUploadProgress(
            totalCount: 1,
            completedCount: 1,
            succeededCount: 0,
            failures: [.init(source: source, error: error)]
        )
    }

    func merging(_ other: FilesUploadProgress) -> FilesUploadProgress {
        FilesUploadProgress(
            totalCount: totalCount + other.totalCount,
            completedCount: completedCount + other.completedCount,
            succeededCount: succeededCount + other.succeededCount,
            failures: failures + other.failures
        )
    }
}

enum PodFileContentKind: String, Equatable, Sendable {
    case folder
    case text
    case markdown
    case json
    case rdf
    case image
    case pdf
    case other

    var isEditableText: Bool {
        switch self {
        case .text, .markdown, .json:
            return true
        case .folder, .rdf, .image, .pdf, .other:
            return false
        }
    }

    fileprivate var sortName: String { rawValue }

    static func classify(url: URL, mimeType: String?, isContainer: Bool) -> PodFileContentKind {
        if isContainer { return .folder }

        let ext = url.pathExtension.lowercased()
        if ["ttl", "jsonld", "rdf"].contains(ext) { return .rdf }
        if ext == "md" || ext == "markdown" { return .markdown }
        if ext == "json" { return .json }
        if ext == "pdf" { return .pdf }

        let normalizedMIME = mimeType?
            .split(separator: ";", maxSplits: 1)
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        if normalizedMIME?.hasPrefix("image/") == true { return .image }
        if normalizedMIME == "application/pdf" { return .pdf }
        if normalizedMIME == "application/ld+json" || normalizedMIME == "application/rdf+xml" || normalizedMIME == "text/turtle" {
            return .rdf
        }
        if normalizedMIME == "application/json" { return .json }
        if normalizedMIME == "text/markdown" { return .markdown }
        if normalizedMIME?.hasPrefix("text/") == true { return .text }

        if ["txt", "csv", "log", "xml", "yaml", "yml", "html", "css", "js", "ts", "swift"].contains(ext) {
            return .text
        }
        if ["png", "jpg", "jpeg", "gif", "webp", "heic", "tif", "tiff", "svg"].contains(ext) {
            return .image
        }
        return .other
    }
}

enum PodFileNameValidator {
    static func validated(_ proposedName: String) throws -> String {
        let name = proposedName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValid(name) else { throw PodFileError.invalidName }
        return name
    }

    static func isValid(_ proposedName: String) -> Bool {
        guard !proposedName.isEmpty else { return false }

        var decoded = proposedName
        for _ in 0 ..< 4 {
            guard let next = decoded.removingPercentEncoding, next != decoded else { break }
            decoded = next
        }

        guard !decoded.isEmpty,
              decoded != ".",
              decoded != "..",
              !decoded.contains("/"),
              !decoded.contains("\\"),
              !decoded.unicodeScalars.contains(where: { $0.value == 0 })
        else {
            return false
        }
        return true
    }
}

enum PodURLScope {
    static func validate(_ candidate: URL, within root: URL) throws {
        guard contains(candidate, root: root) else { throw PodFileError.outsidePod }
    }

    static func contains(_ candidate: URL, root: URL) -> Bool {
        guard let candidateParts = URLComponents(url: candidate, resolvingAgainstBaseURL: false),
              let rootParts = URLComponents(url: root, resolvingAgainstBaseURL: false),
              candidateParts.scheme?.lowercased() == rootParts.scheme?.lowercased(),
              ["http", "https"].contains(candidateParts.scheme?.lowercased() ?? ""),
              candidateParts.host?.lowercased() == rootParts.host?.lowercased(),
              effectivePort(candidateParts) == effectivePort(rootParts),
              candidateParts.user == nil,
              candidateParts.password == nil,
              rootParts.user == nil,
              rootParts.password == nil,
              let candidatePath = decodedSafePath(candidateParts.percentEncodedPath),
              let rootPath = decodedSafePath(rootParts.percentEncodedPath)
        else {
            return false
        }

        let normalizedRoot = rootPath == "/" ? "/" : rootPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if normalizedRoot == "/" { return candidatePath.hasPrefix("/") }

        let rooted = "/" + normalizedRoot
        return candidatePath == rooted || candidatePath.hasPrefix(rooted + "/")
    }

    private static func effectivePort(_ components: URLComponents) -> Int? {
        if let port = components.port { return port }
        switch components.scheme?.lowercased() {
        case "https": return 443
        case "http": return 80
        default: return nil
        }
    }

    private static func decodedSafePath(_ encodedPath: String) -> String? {
        var decoded = encodedPath
        for _ in 0 ..< 4 {
            guard let next = decoded.removingPercentEncoding, next != decoded else { break }
            decoded = next
        }

        let components = decoded.split(separator: "/", omittingEmptySubsequences: true)
        guard !components.contains(where: { $0 == "." || $0 == ".." || $0.contains("\\") }) else {
            return nil
        }
        return "/" + components.joined(separator: "/") + (decoded.hasSuffix("/") && !components.isEmpty ? "/" : "")
    }
}

enum PodFileURL {
    static func isContainer(_ url: URL) -> Bool {
        url.absoluteString.split(separator: "?", maxSplits: 1).first?.hasSuffix("/") == true
    }

    static func displayName(for url: URL) -> String {
        let trimmedPath = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !trimmedPath.isEmpty else { return url.host ?? "/" }
        return URL(fileURLWithPath: trimmedPath).lastPathComponent.removingPercentEncoding
            ?? URL(fileURLWithPath: trimmedPath).lastPathComponent
    }

    static func isHiddenCompanion(_ url: URL) -> Bool {
        let name = displayName(for: url).lowercased()
        return name == ".meta" || name.hasSuffix(".meta")
            || name == ".acl" || name.hasSuffix(".acl")
            || name == ".acr" || name.hasSuffix(".acr")
    }

    static func appendingValidatedName(_ name: String, to container: URL, isDirectory: Bool) throws -> URL {
        let validated = try PodFileNameValidator.validated(name)
        return container.appendingPathComponent(validated, isDirectory: isDirectory)
    }

    static func companionURL(for resource: URL) -> URL {
        if isContainer(resource) {
            return resource.appendingPathComponent(".meta", isDirectory: false)
        }

        guard var components = URLComponents(url: resource, resolvingAgainstBaseURL: false) else {
            return URL(string: resource.absoluteString + ".meta")!
        }
        components.percentEncodedPath += ".meta"
        return components.url ?? URL(string: resource.absoluteString + ".meta")!
    }
}
