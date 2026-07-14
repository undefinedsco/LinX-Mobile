import CryptoKit
import Foundation
import UniformTypeIdentifiers

actor CaptureOutboxStore {
    private enum Storage {
        static let directoryName = "CaptureOutbox"
        static let payloadFileName = "payload"
        static let metadataFileName = "metadata.json"
    }

    private let rootDirectory: URL
    private let fileManager: FileManager

    init(rootDirectory: URL? = nil, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        if let rootDirectory {
            self.rootDirectory = rootDirectory
        } else {
            let applicationSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            self.rootDirectory = applicationSupport
                .appendingPathComponent("LinXApple", isDirectory: true)
                .appendingPathComponent(Storage.directoryName, isDirectory: true)
        }
    }

    func stageFile(
        at sourceURL: URL,
        webID: String,
        context: LinxCaptureContext,
        maximumBytes: Int64 = LinxCaptureLimits.maxFileBytes
    ) throws -> LinxCaptureQueueItem {
        guard sourceURL.isFileURL else {
            throw LinxCaptureError.invalidFile("Only local files can be captured.")
        }

        let hasSecurityScope = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if hasSecurityScope {
                sourceURL.stopAccessingSecurityScopedResource()
            }
        }

        let resourceValues = try sourceURL.resourceValues(forKeys: [.isRegularFileKey, .nameKey])
        guard resourceValues.isRegularFile == true else {
            throw LinxCaptureError.invalidFile("Folders and special files cannot be captured.")
        }

        let originalFileName = Self.sanitizedFileName(
            resourceValues.name ?? sourceURL.lastPathComponent
        )
        let byteCount = try Self.fileSize(at: sourceURL, fileManager: fileManager)
        guard byteCount > 0 else {
            throw LinxCaptureError.invalidFile("\(originalFileName) is empty.")
        }
        guard byteCount <= maximumBytes else {
            throw LinxCaptureError.fileTooLarge(fileName: originalFileName, maximumBytes: maximumBytes)
        }

        let captureID = UUID()
        let itemDirectory = directory(for: captureID, webID: webID)
        let payloadURL = itemDirectory.appendingPathComponent(Storage.payloadFileName, isDirectory: false)

        do {
            try createProtectedDirectory(itemDirectory)
            try fileManager.copyItem(at: sourceURL, to: payloadURL)
            try applyFileProtection(to: payloadURL)

            let copiedByteCount = try Self.fileSize(at: payloadURL, fileManager: fileManager)
            guard copiedByteCount == byteCount else {
                throw LinxCaptureError.invalidFile("\(originalFileName) could not be copied completely.")
            }

            let now = Date()
            let item = LinxCaptureQueueItem(
                id: captureID,
                webID: webID,
                originalFileName: originalFileName,
                contentType: Self.contentType(for: originalFileName),
                byteCount: copiedByteCount,
                sha256: try Self.sha256(at: payloadURL),
                payloadFileName: Storage.payloadFileName,
                context: context,
                createdAt: now,
                updatedAt: now,
                state: .queued,
                attemptCount: 0,
                retryable: true,
                nextRetryAt: nil,
                plan: nil,
                receipt: nil,
                errorMessage: nil
            )
            try writeMetadata(item)
            return item
        } catch {
            try? fileManager.removeItem(at: itemDirectory)
            throw error
        }
    }

    func loadItems(webID: String) throws -> [LinxCaptureQueueItem] {
        let directory = directory(forWebID: webID)
        guard fileManager.fileExists(atPath: directory.path) else { return [] }

        let itemDirectories = try fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )

        let decoder = Self.makeDecoder()
        return try itemDirectories.compactMap { itemDirectory in
            let values = try itemDirectory.resourceValues(forKeys: [.isDirectoryKey])
            guard values.isDirectory == true else { return nil }
            let metadataURL = itemDirectory.appendingPathComponent(Storage.metadataFileName, isDirectory: false)
            let data = try Data(contentsOf: metadataURL)
            let item = try decoder.decode(LinxCaptureQueueItem.self, from: data)
            guard item.webID == webID,
                  item.payloadFileName == Storage.payloadFileName,
                  itemDirectory.lastPathComponent == item.id.uuidString
            else {
                throw LinxCaptureError.invalidFile("The capture outbox metadata is invalid.")
            }
            return item
        }
        .sorted { $0.createdAt < $1.createdAt }
    }

    func save(_ item: LinxCaptureQueueItem) throws {
        guard item.payloadFileName == Storage.payloadFileName else {
            throw LinxCaptureError.invalidFile("The capture outbox metadata is invalid.")
        }
        try writeMetadata(item)
    }

    func payloadURL(for item: LinxCaptureQueueItem) throws -> URL {
        guard item.payloadFileName == Storage.payloadFileName else {
            throw LinxCaptureError.invalidFile("The capture outbox metadata is invalid.")
        }
        let url = directory(for: item.id, webID: item.webID)
            .appendingPathComponent(Storage.payloadFileName, isDirectory: false)
        guard fileManager.fileExists(atPath: url.path) else {
            throw LinxCaptureError.invalidFile("The queued copy of \(item.originalFileName) is missing.")
        }
        return url
    }

    func remove(_ item: LinxCaptureQueueItem) throws {
        let itemDirectory = directory(for: item.id, webID: item.webID)
        guard fileManager.fileExists(atPath: itemDirectory.path) else { return }
        try fileManager.removeItem(at: itemDirectory)
    }

    private func writeMetadata(_ item: LinxCaptureQueueItem) throws {
        let itemDirectory = directory(for: item.id, webID: item.webID)
        try createProtectedDirectory(itemDirectory)
        let metadataURL = itemDirectory.appendingPathComponent(Storage.metadataFileName, isDirectory: false)
        let data = try Self.makeEncoder().encode(item)
        try data.write(to: metadataURL, options: .atomic)
        try applyFileProtection(to: metadataURL)
    }

    private func directory(for captureID: UUID, webID: String) -> URL {
        directory(forWebID: webID)
            .appendingPathComponent(captureID.uuidString, isDirectory: true)
    }

    private func directory(forWebID webID: String) -> URL {
        rootDirectory.appendingPathComponent(Self.webIDDirectoryName(webID), isDirectory: true)
    }

    private func createProtectedDirectory(_ url: URL) throws {
        try fileManager.createDirectory(
            at: url,
            withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        )
        try applyFileProtection(to: url)
    }

    private func applyFileProtection(to url: URL) throws {
        try fileManager.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: url.path
        )
    }

    nonisolated private static func sanitizedFileName(_ input: String) -> String {
        let invalidCharacters = CharacterSet.controlCharacters
            .union(CharacterSet(charactersIn: "/\\:"))
        let scalars = input.unicodeScalars.map { scalar in
            invalidCharacters.contains(scalar) ? "_" : String(scalar)
        }
        let normalized = scalars.joined().trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = normalized.isEmpty ? "untitled" : normalized
        return String(fallback.prefix(180))
    }

    nonisolated private static func contentType(for fileName: String) -> String {
        let pathExtension = URL(fileURLWithPath: fileName).pathExtension
        guard pathExtension.isEmpty == false,
              let type = UTType(filenameExtension: pathExtension),
              let mimeType = type.preferredMIMEType
        else {
            return "application/octet-stream"
        }
        return mimeType
    }

    nonisolated private static func fileSize(at url: URL, fileManager: FileManager) throws -> Int64 {
        let attributes = try fileManager.attributesOfItem(atPath: url.path)
        guard let size = attributes[.size] as? NSNumber else {
            throw LinxCaptureError.invalidFile("The selected file size is unavailable.")
        }
        return size.int64Value
    }

    nonisolated private static func sha256(at url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1_024 * 1_024), chunk.isEmpty == false {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    nonisolated private static func webIDDirectoryName(_ webID: String) -> String {
        SHA256.hash(data: Data(webID.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }

    nonisolated private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    nonisolated private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return decoder
    }
}
