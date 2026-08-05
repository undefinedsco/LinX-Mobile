import Foundation
import UndefinedsModels

@MainActor
protocol PodFileRepositoryProviding: AnyObject, Sendable {
    var podRootURL: URL { get }

    func list(container: URL) async throws -> [PodFileEntry]
    func metadata(for url: URL) async throws -> PodFileMetadata
    func readText(_ url: URL) async throws -> PodTextDocument
    func download(_ url: URL) async throws -> URL
    func createFile(named name: String, contents: String, mimeType: String, in container: URL) async throws -> PodFileEntry
    func saveText(_ document: PodTextDocument, content: String) async throws -> PodTextDocument
    func createFolder(named name: String, in container: URL) async throws -> PodFileEntry
    func upload(file localURL: URL, to container: URL) async throws -> PodFileEntry
    func upload(items: [URL], to container: URL) async -> FilesUploadProgress
    func copy(_ source: URL, to destinationContainer: URL, named name: String?) async throws -> PodFileEntry
    func move(_ source: URL, to destinationContainer: URL, named name: String?) async throws -> PodFileEntry
    func delete(_ source: URL) async throws
}

extension PodFileRepositoryProviding {
    func upload(items: [URL], to container: URL) async -> FilesUploadProgress {
        var progress = FilesUploadProgress.empty
        for item in items {
            guard Task.isCancelled == false else { return progress }
            do {
                _ = try await upload(file: item, to: container)
                progress = progress.merging(.success(source: item))
            } catch is CancellationError {
                return progress
            } catch let error as PodFileError where error == .cancelled {
                return progress
            } catch {
                let fileError = error as? PodFileError ?? .offline
                progress = progress.merging(.failure(source: item, error: fileError))
            }
        }
        return progress
    }
}

@MainActor
final class PodFileRepository: PodFileRepositoryProviding {
    static let maximumEditableTextBytes: Int64 = 5 * 1_024 * 1_024

    let podRootURL: URL

    private let client: AuthenticatedPodHTTPClient
    private let requestTimeout: TimeInterval
    private let fileManager: FileManager

    convenience init(
        authController: AuthSessionController,
        transport: PodHTTPTransport = .shared,
        requestTimeout: TimeInterval = AppConstants.podRequestTimeout
    ) throws {
        guard let rootURL = authController.session?.selectedPodRootURL else {
            throw PodFileError.unauthorized
        }
        self.init(
            podRootURL: rootURL,
            authProvider: authController,
            transport: transport,
            requestTimeout: requestTimeout
        )
    }

    init(
        podRootURL: URL,
        authProvider: PodSPARQLAuthProviding,
        transport: PodHTTPTransport = .shared,
        requestTimeout: TimeInterval = AppConstants.podRequestTimeout,
        fileManager: FileManager = .default
    ) {
        self.podRootURL = Self.asContainerURL(podRootURL)
        self.requestTimeout = requestTimeout
        self.fileManager = fileManager
        self.client = AuthenticatedPodHTTPClient(
            authProvider: authProvider,
            podRootURL: Self.asContainerURL(podRootURL),
            transport: transport,
            requestTimeout: requestTimeout
        )
    }

    init(
        podRootURL: URL,
        client: AuthenticatedPodHTTPClient,
        requestTimeout: TimeInterval = AppConstants.podRequestTimeout,
        fileManager: FileManager = .default
    ) {
        self.podRootURL = Self.asContainerURL(podRootURL)
        self.client = client
        self.requestTimeout = requestTimeout
        self.fileManager = fileManager
    }

    /// Returns URI stubs immediately. The experience model publishes these rows and
    /// then calls metadata(for:) in batches of at most six.
    func list(container: URL) async throws -> [PodFileEntry] {
        let container = Self.asContainerURL(container)
        try validateContainer(container)
        let endpoint = container.appendingPathComponent("-/sparql", isDirectory: false)
        try PodURLScope.validate(endpoint, within: podRootURL)

        let query = try PodSPARQLBuilder.containedResourcesQuery(containerURL: container)

        var request = URLRequest(url: endpoint, timeoutInterval: requestTimeout)
        request.httpMethod = "POST"
        request.setValue("application/sparql-query", forHTTPHeaderField: "Content-Type")
        request.setValue("application/sparql-results+json", forHTTPHeaderField: "Accept")
        request.httpBody = Data(query.utf8)

        let response = try await client.send(request)
        if [404, 405, 501].contains(response.statusCode) {
            throw PodFileError.unsupportedProvider
        }
        try Self.requireSuccess(response)

        let payload: SPARQLQueryResponse
        do {
            payload = try JSONDecoder().decode(SPARQLQueryResponse.self, from: response.data)
        } catch {
            throw PodFileError.unsupportedProvider
        }

        var seen = Set<URL>()
        var entries: [PodFileEntry] = []
        for binding in payload.results.bindings {
            guard let value = binding["resource"]?.value,
                  let resourceURL = URL(string: value),
                  PodURLScope.contains(resourceURL, root: podRootURL),
                  PodFileURL.isHiddenCompanion(resourceURL) == false,
                  seen.insert(resourceURL).inserted
            else {
                continue
            }
            entries.append(PodFileEntry(url: resourceURL, podRootURL: podRootURL))
        }
        return PodFileSort.defaultValue.sorted(entries)
    }

    func metadata(for url: URL) async throws -> PodFileMetadata {
        try PodURLScope.validate(url, within: podRootURL)
        var request = URLRequest(url: url, timeoutInterval: requestTimeout)
        request.httpMethod = "HEAD"
        let response = try await client.send(request)
        try Self.requireSuccess(response)
        return Self.metadata(from: response)
    }

    func readText(_ url: URL) async throws -> PodTextDocument {
        try PodURLScope.validate(url, within: podRootURL)
        guard PodFileURL.isContainer(url) == false else {
            throw PodFileError.unsupportedOperation
        }

        let headMetadata = try await metadata(for: url)
        if let byteCount = headMetadata.byteCount, byteCount > Self.maximumEditableTextBytes {
            throw PodFileError.tooLarge(maximumBytes: Self.maximumEditableTextBytes)
        }

        var request = URLRequest(url: url, timeoutInterval: requestTimeout)
        request.httpMethod = "GET"
        request.setValue("text/*, application/json, application/ld+json, application/rdf+xml;q=0.9, */*;q=0.1", forHTTPHeaderField: "Accept")
        let response = try await client.send(request)
        try Self.requireSuccess(response)
        guard response.data.count <= Self.maximumEditableTextBytes else {
            throw PodFileError.tooLarge(maximumBytes: Self.maximumEditableTextBytes)
        }
        guard let text = String(data: response.data, encoding: .utf8) else {
            throw PodFileError.invalidTextEncoding
        }

        let metadata = Self.metadata(from: response, fallingBackTo: headMetadata)
        return PodTextDocument(
            url: url,
            text: text,
            mimeType: metadata.mimeType ?? Self.mimeType(for: url),
            etag: metadata.etag ?? "",
            byteCount: Int64(response.data.count)
        )
    }

    func download(_ url: URL) async throws -> URL {
        try PodURLScope.validate(url, within: podRootURL)
        guard PodFileURL.isContainer(url) == false else {
            throw PodFileError.unsupportedOperation
        }

        var request = URLRequest(url: url, timeoutInterval: requestTimeout)
        request.httpMethod = "GET"
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        let response = try await client.download(request)
        guard 200 ..< 300 ~= response.statusCode else {
            try? fileManager.removeItem(at: response.fileURL)
            throw Self.error(forStatus: response.statusCode)
        }

        let filesDirectory = fileManager.temporaryDirectory
            .appendingPathComponent("LinXFiles", isDirectory: true)
        let directory = filesDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            let displayName = PodFileURL.displayName(for: url)
            let filename = (try? PodFileNameValidator.validated(displayName)) ?? UUID().uuidString
            let destination = directory.appendingPathComponent(filename, isDirectory: false)
            try fileManager.moveItem(at: response.fileURL, to: destination)
            try? fileManager.setAttributes(
                [.protectionKey: FileProtectionType.completeUnlessOpen],
                ofItemAtPath: destination.path
            )
            return destination
        } catch {
            try? fileManager.removeItem(at: response.fileURL)
            try? fileManager.removeItem(at: directory)
            throw PodFileError.offline
        }
    }

    func createFile(
        named name: String,
        contents: String,
        mimeType: String,
        in container: URL
    ) async throws -> PodFileEntry {
        try validateContainer(container)
        let destination = try PodFileURL.appendingValidatedName(name, to: container, isDirectory: false)
        try PodURLScope.validate(destination, within: podRootURL)
        let bytes = Data(contents.utf8)
        guard bytes.count <= Self.maximumEditableTextBytes else {
            throw PodFileError.tooLarge(maximumBytes: Self.maximumEditableTextBytes)
        }
        if PodFileContentKind.classify(url: destination, mimeType: mimeType, isContainer: false) == .json {
            try Self.validateJSON(bytes)
        }

        var request = URLRequest(url: destination, timeoutInterval: requestTimeout)
        request.httpMethod = "PUT"
        request.setValue(mimeType, forHTTPHeaderField: "Content-Type")
        request.setValue("*", forHTTPHeaderField: "If-None-Match")
        request.httpBody = bytes
        let response = try await client.send(request)
        try Self.requireSuccess(response)
        return PodFileEntry(
            url: destination,
            kind: .resource,
            podRootURL: podRootURL,
            metadata: Self.metadata(from: response, byteCount: Int64(bytes.count), mimeType: mimeType)
        )
    }

    func saveText(_ document: PodTextDocument, content: String) async throws -> PodTextDocument {
        try PodURLScope.validate(document.url, within: podRootURL)
        guard document.isReadOnlyRDF == false else {
            throw PodFileError.unsupportedOperation
        }
        guard document.etag.isEmpty == false else {
            throw PodFileError.conflict
        }

        let bytes = Data(content.utf8)
        guard bytes.count <= Self.maximumEditableTextBytes else {
            throw PodFileError.tooLarge(maximumBytes: Self.maximumEditableTextBytes)
        }
        if PodFileContentKind.classify(url: document.url, mimeType: document.mimeType, isContainer: false) == .json {
            try Self.validateJSON(bytes)
        }

        var request = URLRequest(url: document.url, timeoutInterval: requestTimeout)
        request.httpMethod = "PUT"
        request.setValue(document.mimeType, forHTTPHeaderField: "Content-Type")
        request.setValue(document.etag, forHTTPHeaderField: "If-Match")
        request.httpBody = bytes
        let response = try await client.send(request)
        try Self.requireSuccess(response)
        let refreshedETag: String
        if let responseETag = response.value(forHTTPHeaderField: "ETag"), responseETag.isEmpty == false {
            refreshedETag = responseETag
        } else {
            // Never carry the pre-save validator forward. If the provider omits
            // ETag on PUT, refresh it with HEAD; an unavailable validator leaves
            // the document non-saveable until it is reloaded instead of causing a
            // misleading conflict against our own successful write.
            refreshedETag = (try? await metadata(for: document.url).etag) ?? ""
        }
        return PodTextDocument(
            url: document.url,
            text: content,
            mimeType: document.mimeType,
            etag: refreshedETag,
            byteCount: Int64(bytes.count)
        )
    }

    func createFolder(named name: String, in container: URL) async throws -> PodFileEntry {
        try validateContainer(container)
        let validatedName = try PodFileNameValidator.validated(name)
        let destination = try PodFileURL.appendingValidatedName(validatedName, to: container, isDirectory: true)
        try PodURLScope.validate(destination, within: podRootURL)

        var request = URLRequest(url: destination, timeoutInterval: requestTimeout)
        request.httpMethod = "MKCOL"
        request.setValue("*", forHTTPHeaderField: "If-None-Match")
        var response = try await client.send(request)

        if [405, 501].contains(response.statusCode) {
            var fallback = URLRequest(url: Self.asContainerURL(container), timeoutInterval: requestTimeout)
            fallback.httpMethod = "POST"
            fallback.setValue("<http://www.w3.org/ns/ldp#BasicContainer>; rel=\"type\"", forHTTPHeaderField: "Link")
            fallback.setValue(validatedName, forHTTPHeaderField: "Slug")
            fallback.setValue("text/turtle", forHTTPHeaderField: "Content-Type")
            fallback.httpBody = Data()
            response = try await client.send(fallback)
        }

        try Self.requireSuccess(response)
        let resolvedURL = try resolvedCreatedURL(response: response, expected: destination)
        return PodFileEntry(url: Self.asContainerURL(resolvedURL), kind: .container, podRootURL: podRootURL)
    }

    func upload(file localURL: URL, to container: URL) async throws -> PodFileEntry {
        let outcome = try await uploadOutcome(file: localURL, to: container)
        if let failure = outcome.progress.failures.first {
            throw failure.error
        }
        return outcome.entry
    }

    func upload(items: [URL], to container: URL) async -> FilesUploadProgress {
        var progress = FilesUploadProgress.empty
        for item in items {
            guard Task.isCancelled == false else { return progress }
            do {
                let outcome = try await uploadOutcome(file: item, to: container)
                progress = progress.merging(outcome.progress)
            } catch is CancellationError {
                return progress
            } catch let error as PodFileError where error == .cancelled {
                return progress
            } catch {
                progress = progress.merging(
                    .failure(source: item, error: Self.fileError(error))
                )
            }
        }
        return progress
    }

    private func uploadOutcome(file localURL: URL, to container: URL) async throws -> UploadOutcome {
        try validateContainer(container)
        let didAccess = localURL.startAccessingSecurityScopedResource()
        defer {
            if didAccess { localURL.stopAccessingSecurityScopedResource() }
        }

        let values: URLResourceValues
        do {
            values = try localURL.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .nameKey])
        } catch {
            throw PodFileError.missing
        }
        guard values.isSymbolicLink != true else {
            throw PodFileError.unsupportedOperation
        }

        if values.isDirectory == true {
            return try await uploadFolder(localURL, to: container)
        }
        let entry = try await uploadSingleFile(localURL, to: container)
        return UploadOutcome(entry: entry, progress: .success(source: localURL))
    }

    func copy(_ source: URL, to destinationContainer: URL, named name: String? = nil) async throws -> PodFileEntry {
        try await transfer(
            source,
            to: destinationContainer,
            named: name,
            method: "COPY",
            preserveCompanion: true
        )
    }

    func move(_ source: URL, to destinationContainer: URL, named name: String? = nil) async throws -> PodFileEntry {
        try await transfer(
            source,
            to: destinationContainer,
            named: name,
            method: "MOVE",
            preserveCompanion: true
        )
    }

    func delete(_ source: URL) async throws {
        try await delete(source, preserveCompanion: true, ignoreMissing: false)
    }

    private func uploadSingleFile(_ localURL: URL, to container: URL) async throws -> PodFileEntry {
        let values: URLResourceValues
        do {
            values = try localURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .nameKey, .fileSizeKey])
        } catch {
            throw PodFileError.missing
        }
        guard values.isRegularFile == true, values.isSymbolicLink != true else {
            throw PodFileError.unsupportedOperation
        }

        let name = try PodFileNameValidator.validated(values.name ?? localURL.lastPathComponent)
        let destination = try PodFileURL.appendingValidatedName(name, to: container, isDirectory: false)
        try PodURLScope.validate(destination, within: podRootURL)

        var request = URLRequest(url: destination, timeoutInterval: requestTimeout)
        request.httpMethod = "PUT"
        request.setValue(Self.mimeType(for: localURL), forHTTPHeaderField: "Content-Type")
        request.setValue("*", forHTTPHeaderField: "If-None-Match")
        let response = try await client.send(request, bodyFileURL: localURL)
        try Self.requireSuccess(response)
        return PodFileEntry(
            url: destination,
            kind: .resource,
            podRootURL: podRootURL,
            metadata: Self.metadata(
                from: response,
                byteCount: values.fileSize.map(Int64.init),
                mimeType: Self.mimeType(for: localURL)
            )
        )
    }

    private func uploadFolder(_ localRoot: URL, to remoteParent: URL) async throws -> UploadOutcome {
        let localRoot = localRoot.standardizedFileURL
        let rootName = try PodFileNameValidator.validated(localRoot.lastPathComponent)

        let keys: [URLResourceKey] = [
            .isDirectoryKey,
            .isRegularFileKey,
            .isSymbolicLinkKey,
            .nameKey,
        ]
        var traversalError: Error?
        guard let enumerator = fileManager.enumerator(
            at: localRoot,
            includingPropertiesForKeys: keys,
            options: [.skipsPackageDescendants],
            errorHandler: { _, error in
                traversalError = error
                return false
            }
        ) else {
            throw PodFileError.missing
        }

        let descendants = enumerator.compactMap { $0 as? URL }
            .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        if traversalError != nil {
            throw PodFileError.missing
        }
        let rootPrefix = localRoot.path.hasSuffix("/") ? localRoot.path : localRoot.path + "/"
        var uploadPlan: [(url: URL, values: URLResourceValues, components: [String])] = []

        for descendant in descendants {
            try Task.checkCancellation()
            let normalized = descendant.standardizedFileURL
            guard normalized.path.hasPrefix(rootPrefix) else {
                throw PodFileError.outsidePod
            }
            let values = try normalized.resourceValues(forKeys: Set(keys))
            guard values.isSymbolicLink != true else {
                throw PodFileError.unsupportedOperation
            }

            let relativePath = String(normalized.path.dropFirst(rootPrefix.count))
            let components = relativePath.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
            guard components.isEmpty == false else { continue }
            for component in components {
                _ = try PodFileNameValidator.validated(component)
            }
            guard values.isDirectory == true || values.isRegularFile == true else {
                throw PodFileError.unsupportedOperation
            }
            uploadPlan.append((normalized, values, components))
        }
        uploadPlan.sort { lhs, rhs in
            let lhsIsDirectory = lhs.values.isDirectory == true
            let rhsIsDirectory = rhs.values.isDirectory == true
            if lhsIsDirectory != rhsIsDirectory {
                return lhsIsDirectory
            }
            if lhsIsDirectory, lhs.components.count != rhs.components.count {
                return lhs.components.count < rhs.components.count
            }
            return lhs.url.path.localizedStandardCompare(rhs.url.path) == .orderedAscending
        }

        // Validate the complete local hierarchy before the first remote write, so
        // a symlink or escaped path rejects the folder rather than producing a
        // partially trusted tree.
        let remoteRoot = try await createFolder(named: rootName, in: remoteParent)
        var progress = FilesUploadProgress(
            totalCount: uploadPlan.count + 1,
            completedCount: 1,
            succeededCount: 1,
            failures: []
        )

        for item in uploadPlan {
            try Task.checkCancellation()
            let normalized = item.url
            let values = item.values
            let components = item.components
            guard let leaf = components.last else { continue }

            let parentComponents = components.dropLast()
            var remoteContainer = remoteRoot.url
            for component in parentComponents {
                remoteContainer.appendPathComponent(component, isDirectory: true)
            }

            do {
                if values.isDirectory == true {
                    _ = try await createFolder(named: leaf, in: remoteContainer)
                } else {
                    _ = try await uploadSingleFile(normalized, to: remoteContainer)
                }
                progress.succeededCount += 1
            } catch is CancellationError {
                throw PodFileError.cancelled
            } catch let error as PodFileError where error == .cancelled {
                throw error
            } catch {
                // Folder uploads are intentionally non-transactional. Continue so
                // independent descendants can still succeed, then report failure
                // while leaving all successful resources in place.
                progress.failures.append(
                    .init(source: normalized, error: Self.fileError(error))
                )
            }
            progress.completedCount += 1
        }
        return UploadOutcome(entry: remoteRoot, progress: progress)
    }

    private func transfer(
        _ source: URL,
        to destinationContainer: URL,
        named name: String?,
        method: String,
        preserveCompanion: Bool
    ) async throws -> PodFileEntry {
        try PodURLScope.validate(source, within: podRootURL)
        try validateContainer(destinationContainer)
        let isContainer = PodFileURL.isContainer(source)
        let destinationName = try PodFileNameValidator.validated(name ?? PodFileURL.displayName(for: source))
        let destination = try PodFileURL.appendingValidatedName(
            destinationName,
            to: destinationContainer,
            isDirectory: isContainer
        )
        try PodURLScope.validate(destination, within: podRootURL)
        guard source != destination else { throw PodFileError.conflict }

        do {
            try await transferExact(source, destination: destination, method: method, isContainer: isContainer)
        } catch {
            throw error
        }

        if preserveCompanion {
            do {
                let copiedCompanion = try await copyMetaSidecar(
                    sourceOwner: source,
                    destinationOwner: destination
                )
                if method == "MOVE", copiedCompanion {
                    try await delete(
                        PodFileURL.companionURL(for: source),
                        preserveCompanion: false,
                        ignoreMissing: true,
                        surfaceProviderManagedConflict: true
                    )
                }
            } catch {
                await rollbackTransfer(
                    method: method,
                    source: source,
                    destination: destination,
                    isContainer: isContainer
                )
                throw error
            }
        }
        return PodFileEntry(
            url: destination,
            kind: isContainer ? .container : .resource,
            podRootURL: podRootURL
        )
    }

    private func transferExact(
        _ source: URL,
        destination: URL,
        method: String,
        isContainer: Bool
    ) async throws {
        var request = URLRequest(url: source, timeoutInterval: requestTimeout)
        request.httpMethod = method
        request.setValue(destination.absoluteString, forHTTPHeaderField: "Destination")
        request.setValue("F", forHTTPHeaderField: "Overwrite")
        let response = try await client.send(request)
        if 200 ..< 300 ~= response.statusCode { return }

        guard [405, 501].contains(response.statusCode) else {
            throw Self.error(forStatus: response.statusCode)
        }
        guard isContainer == false else {
            throw PodFileError.unsupportedOperation
        }

        var read = URLRequest(url: source, timeoutInterval: requestTimeout)
        read.httpMethod = "GET"
        let readResponse = try await client.download(read)
        defer { try? fileManager.removeItem(at: readResponse.fileURL) }
        guard 200 ..< 300 ~= readResponse.statusCode else {
            throw Self.error(forStatus: readResponse.statusCode)
        }

        var create = URLRequest(url: destination, timeoutInterval: requestTimeout)
        create.httpMethod = "PUT"
        create.setValue(readResponse.value(forHTTPHeaderField: "Content-Type") ?? Self.mimeType(for: source), forHTTPHeaderField: "Content-Type")
        create.setValue("*", forHTTPHeaderField: "If-None-Match")
        let createResponse = try await client.send(create, bodyFileURL: readResponse.fileURL)
        try Self.requireSuccess(createResponse)

        guard method == "MOVE" else { return }
        do {
            try await delete(
                source,
                preserveCompanion: false,
                ignoreMissing: false,
                validator: readResponse.value(forHTTPHeaderField: "ETag")
            )
        } catch {
            try? await delete(
                destination,
                preserveCompanion: false,
                ignoreMissing: true,
                validator: createResponse.value(forHTTPHeaderField: "ETag")
            )
            throw error
        }
    }

    private func copyMetaSidecar(sourceOwner: URL, destinationOwner: URL) async throws -> Bool {
        let sourceMeta = PodFileURL.companionURL(for: sourceOwner)
        let destinationMeta = PodFileURL.companionURL(for: destinationOwner)
        var read = URLRequest(url: sourceMeta, timeoutInterval: requestTimeout)
        read.httpMethod = "GET"
        read.setValue(
            "text/turtle, text/plain;q=0.9, application/ld+json;q=0.8, */*;q=0.1",
            forHTTPHeaderField: "Accept"
        )
        let source = try await client.send(read)
        if source.statusCode == 404 || source.statusCode == 410 { return false }
        try Self.requireSuccess(source)
        guard let content = String(data: source.data, encoding: .utf8) else {
            throw PodFileError.invalidTextEncoding
        }
        guard let patch = FilesMetaTransfer.copyPatch(
            sourceMetaURI: sourceMeta.absoluteString,
            sourceOwnerURI: sourceOwner.absoluteString,
            destinationMetaURI: destinationMeta.absoluteString,
            destinationOwnerURI: destinationOwner.absoluteString,
            content: content
        ) else { return false }

        var write = URLRequest(url: destinationMeta, timeoutInterval: requestTimeout)
        write.httpMethod = "PATCH"
        write.setValue("application/sparql-update", forHTTPHeaderField: "Content-Type")
        write.httpBody = Data(patch.utf8)
        let response = try await client.send(write)
        if [405, 409, 501].contains(response.statusCode),
           Self.isProviderManagedMetadataDeleteConflict(response.data) {
            return false
        }
        try Self.requireSuccess(response)
        return true
    }

    private func rollbackTransfer(
        method: String,
        source: URL,
        destination: URL,
        isContainer: Bool
    ) async {
        try? await delete(
            PodFileURL.companionURL(for: destination),
            preserveCompanion: false,
            ignoreMissing: true,
            surfaceProviderManagedConflict: true
        )
        if method == "MOVE" {
            try? await transferExact(
                destination,
                destination: source,
                method: "MOVE",
                isContainer: isContainer
            )
        } else {
            try? await delete(destination, preserveCompanion: false, ignoreMissing: true)
        }
    }

    private func delete(
        _ source: URL,
        preserveCompanion: Bool,
        ignoreMissing: Bool,
        validator: String? = nil,
        surfaceProviderManagedConflict: Bool = false
    ) async throws {
        try PodURLScope.validate(source, within: podRootURL)

        if preserveCompanion {
            let companion = PodFileURL.companionURL(for: source)
            if try await exists(companion) {
                var read = URLRequest(url: companion, timeoutInterval: requestTimeout)
                read.httpMethod = "GET"
                let snapshot = try await client.send(read)
                try Self.requireSuccess(snapshot)

                do {
                    try await delete(
                        companion,
                        preserveCompanion: false,
                        ignoreMissing: false,
                        validator: snapshot.value(forHTTPHeaderField: "ETag"),
                        surfaceProviderManagedConflict: true
                    )
                } catch {
                    guard Self.isProviderManagedCompanionError(error, allowConflict: true) else {
                        throw error
                    }
                    // A provider-managed auxiliary is removed by deleting its main
                    // resource; it cannot and should not be restored independently.
                    try await delete(
                        source,
                        preserveCompanion: false,
                        ignoreMissing: ignoreMissing,
                        validator: validator
                    )
                    return
                }
                do {
                    try await delete(
                        source,
                        preserveCompanion: false,
                        ignoreMissing: ignoreMissing,
                        validator: validator
                    )
                } catch {
                    var restore = URLRequest(url: companion, timeoutInterval: requestTimeout)
                    restore.httpMethod = "PUT"
                    restore.setValue(
                        snapshot.value(forHTTPHeaderField: "Content-Type") ?? Self.mimeType(for: companion),
                        forHTTPHeaderField: "Content-Type"
                    )
                    restore.setValue("*", forHTTPHeaderField: "If-None-Match")
                    restore.httpBody = snapshot.data
                    if let restored = try? await client.send(restore) {
                        try? Self.requireSuccess(restored)
                    }
                    throw error
                }
                return
            }
        }

        let resolvedValidator: String?
        if let validator, validator.isEmpty == false {
            resolvedValidator = validator
        } else {
            var head = URLRequest(url: source, timeoutInterval: requestTimeout)
            head.httpMethod = "HEAD"
            let headResponse = try await client.send(head)
            if headResponse.statusCode == 404, ignoreMissing { return }
            try Self.requireSuccess(headResponse)
            resolvedValidator = headResponse.value(forHTTPHeaderField: "ETag")
        }

        var request = URLRequest(url: source, timeoutInterval: requestTimeout)
        request.httpMethod = "DELETE"
        if let resolvedValidator, resolvedValidator.isEmpty == false {
            request.setValue(resolvedValidator, forHTTPHeaderField: "If-Match")
        }
        let response = try await client.send(request)
        if response.statusCode == 404, ignoreMissing { return }
        if response.statusCode == 409, surfaceProviderManagedConflict {
            guard Self.isProviderManagedMetadataDeleteConflict(response.data) else {
                throw PodFileError.conflict
            }
            throw PodFileError.http(status: 409)
        }
        try Self.requireSuccess(response)
    }

    private func exists(_ url: URL) async throws -> Bool {
        try PodURLScope.validate(url, within: podRootURL)
        var request = URLRequest(url: url, timeoutInterval: requestTimeout)
        request.httpMethod = "HEAD"
        let response = try await client.send(request)
        if response.statusCode == 404 { return false }
        try Self.requireSuccess(response)
        return true
    }

    private func validateContainer(_ container: URL) throws {
        guard PodFileURL.isContainer(container) else {
            throw PodFileError.invalidName
        }
        try PodURLScope.validate(container, within: podRootURL)
    }

    private func resolvedCreatedURL(
        response: AuthenticatedPodHTTPResponse,
        expected: URL
    ) throws -> URL {
        guard let location = response.value(forHTTPHeaderField: "Location"),
              let resolved = URL(string: location, relativeTo: response.url ?? expected)?.absoluteURL
        else {
            return expected
        }
        try PodURLScope.validate(resolved, within: podRootURL)
        return resolved
    }

    private nonisolated static func validateJSON(_ data: Data) throws {
        do {
            _ = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        } catch {
            throw PodFileError.invalidJSON
        }
    }

    private nonisolated static func requireSuccess(_ response: AuthenticatedPodHTTPResponse) throws {
        guard 200 ..< 300 ~= response.statusCode else {
            throw error(forStatus: response.statusCode)
        }
    }

    private nonisolated static func error(forStatus status: Int) -> PodFileError {
        switch status {
        case 401:
            return .unauthorized
        case 403:
            return .forbidden
        case 404:
            return .missing
        case 408, 504:
            return .timeout
        case 409, 412:
            return .conflict
        default:
            return .http(status: status)
        }
    }

    private nonisolated static func fileError(_ error: Error) -> PodFileError {
        if let fileError = error as? PodFileError { return fileError }
        if error is CancellationError { return .cancelled }
        return .offline
    }

    private nonisolated static func isProviderManagedCompanionError(
        _ error: Error,
        allowConflict: Bool
    ) -> Bool {
        guard let fileError = error as? PodFileError else { return false }
        switch fileError {
        case .unsupportedOperation:
            return true
        case .http(status: let status):
            return status == 405 || status == 501 || (allowConflict && status == 409)
        default:
            return false
        }
    }

    private nonisolated static func isProviderManagedMetadataDeleteConflict(_ data: Data) -> Bool {
        guard let detail = String(data: data, encoding: .utf8)?.lowercased() else {
            return false
        }
        return detail.contains("not allowed to delete metadata resources directly")
    }

    private nonisolated static func metadata(
        from response: AuthenticatedPodHTTPResponse,
        fallingBackTo fallback: PodFileMetadata? = nil,
        byteCount: Int64? = nil,
        mimeType: String? = nil
    ) -> PodFileMetadata {
        let rawLength = response.value(forHTTPHeaderField: "Content-Length")
        return PodFileMetadata(
            mimeType: Self.normalizedMIME(
                response.value(forHTTPHeaderField: "Content-Type")
            ) ?? mimeType ?? fallback?.mimeType,
            byteCount: rawLength.flatMap(Int64.init) ?? byteCount ?? fallback?.byteCount,
            modifiedAt: response.value(forHTTPHeaderField: "Last-Modified")
                .flatMap(Self.parseHTTPDate) ?? fallback?.modifiedAt,
            etag: response.value(forHTTPHeaderField: "ETag") ?? fallback?.etag
        )
    }

    private nonisolated static func parseHTTPDate(_ value: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE',' dd MMM yyyy HH':'mm':'ss z"
        return formatter.date(from: value)
    }

    private nonisolated static func normalizedMIME(_ value: String?) -> String? {
        value?
            .split(separator: ";", maxSplits: 1)
            .first
            .map(String.init)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
    }

    private nonisolated static func mimeType(for url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "txt", "log": return "text/plain"
        case "md", "markdown": return "text/markdown"
        case "csv": return "text/csv"
        case "html", "htm": return "text/html"
        case "css": return "text/css"
        case "js": return "text/javascript"
        case "json": return "application/json"
        case "jsonld": return "application/ld+json"
        case "ttl": return "text/turtle"
        case "rdf": return "application/rdf+xml"
        case "xml": return "application/xml"
        case "pdf": return "application/pdf"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "svg": return "image/svg+xml"
        case "heic": return "image/heic"
        case "yaml", "yml": return "application/yaml"
        default: return "application/octet-stream"
        }
    }

    private nonisolated static func asContainerURL(_ url: URL) -> URL {
        if PodFileURL.isContainer(url) { return url }
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url.appendingPathComponent("", isDirectory: true)
        }
        components.percentEncodedPath += "/"
        return components.url ?? url.appendingPathComponent("", isDirectory: true)
    }
}

private struct UploadOutcome {
    let entry: PodFileEntry
    let progress: FilesUploadProgress
}
