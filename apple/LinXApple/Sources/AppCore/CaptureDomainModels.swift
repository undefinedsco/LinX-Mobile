import Foundation

enum LinxCaptureLimits {
    static let maxBatchCount = 5
    static let maxFileBytes: Int64 = 25 * 1_024 * 1_024
}

struct LinxCaptureContext: Codable, Equatable, Sendable {
    let chatURI: String?
    let threadURI: String?

    enum CodingKeys: String, CodingKey {
        case chatURI = "chat_uri"
        case threadURI = "thread_uri"
    }
}

enum LinxCaptureQueueState: String, Codable, Equatable, Sendable {
    case queued
    case planning
    case uploading
    case committed
    case failed

    var isActive: Bool {
        self == .planning || self == .uploading
    }
}

struct LinxCaptureCapabilities: Codable, Equatable, Sendable {
    let apiVersion: String
    let enabled: Bool
    let maxBatchCount: Int
    let maxFileBytes: Int64
    let acceptedSources: [String]

    enum CodingKeys: String, CodingKey {
        case apiVersion = "api_version"
        case enabled
        case maxBatchCount = "max_batch_count"
        case maxFileBytes = "max_file_bytes"
        case acceptedSources = "accepted_sources"
    }
}

struct LinxCapturePlanRequest: Codable, Equatable, Sendable {
    let captureID: UUID
    let fileName: String
    let contentType: String
    let byteCount: Int64
    let sha256: String
    let context: LinxCaptureContext

    enum CodingKeys: String, CodingKey {
        case captureID = "capture_id"
        case fileName = "file_name"
        case contentType = "content_type"
        case byteCount = "byte_count"
        case sha256
        case context
    }
}

struct LinxCapturePlan: Codable, Equatable, Sendable {
    let status: String
    let planID: String
    let captureID: UUID
    let expiresAt: Date?

    enum CodingKeys: String, CodingKey {
        case status
        case planID = "plan_id"
        case captureID = "capture_id"
        case expiresAt = "expires_at"
    }
}

struct LinxCaptureReceipt: Codable, Equatable, Sendable {
    let status: String
    let captureID: UUID
    let sourceURI: String
    let candidateURI: String
    let eventURI: String

    enum CodingKeys: String, CodingKey {
        case status
        case captureID = "capture_id"
        case sourceURI = "source_uri"
        case candidateURI = "candidate_uri"
        case eventURI = "event_uri"
    }
}

struct LinxCaptureQueueItem: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let webID: String
    let originalFileName: String
    let contentType: String
    let byteCount: Int64
    let sha256: String
    let payloadFileName: String
    let context: LinxCaptureContext
    let createdAt: Date
    var updatedAt: Date
    var state: LinxCaptureQueueState
    var attemptCount: Int
    var retryable: Bool
    var nextRetryAt: Date?
    var plan: LinxCapturePlan?
    var receipt: LinxCaptureReceipt?
    var errorMessage: String?

    var planRequest: LinxCapturePlanRequest {
        LinxCapturePlanRequest(
            captureID: id,
            fileName: originalFileName,
            contentType: contentType,
            byteCount: byteCount,
            sha256: sha256,
            context: context
        )
    }
}

enum LinxCaptureError: LocalizedError, Equatable, Sendable {
    case unavailable
    case tooManyFiles(maximum: Int)
    case invalidFile(String)
    case fileTooLarge(fileName: String, maximumBytes: Int64)
    case invalidResponse
    case server(status: Int, code: String?, message: String, retryable: Bool)
    case transport(String)

    var errorDescription: String? {
        switch self {
        case .unavailable:
            return "File capture is not available on this LinX runtime."
        case .tooManyFiles(let maximum):
            return "Select no more than \(maximum) files at a time."
        case .invalidFile(let message):
            return message
        case .fileTooLarge(let fileName, let maximumBytes):
            let maximumMiB = maximumBytes / 1_024 / 1_024
            return "\(fileName) exceeds the \(maximumMiB) MiB limit."
        case .invalidResponse:
            return "The capture service returned an invalid response."
        case .server(_, _, let message, _):
            return message
        case .transport(let message):
            return message
        }
    }

    var isRetryable: Bool {
        switch self {
        case .transport:
            return true
        case .server(_, _, _, let retryable):
            return retryable
        default:
            return false
        }
    }

    var isAuthenticationExpired: Bool {
        if case .server(let status, _, _, _) = self {
            return status == 401
        }
        return false
    }

    var isUnknownPlan: Bool {
        if case .server(let status, let code, _, _) = self {
            return status == 404 && (code == nil || code == "capture_plan_not_found" || code == "capture_plan_expired")
        }
        return false
    }
}
