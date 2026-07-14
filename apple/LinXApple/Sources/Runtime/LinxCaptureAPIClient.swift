import Foundation

struct LinxCaptureHTTPTransport: Sendable {
    let data: @Sendable (URLRequest) async throws -> (Data, URLResponse)
    let uploadFile: @Sendable (URLRequest, URL) async throws -> (Data, URLResponse)

    static let shared = LinxCaptureHTTPTransport(
        data: { request in
            try await URLSession.shared.data(for: request)
        },
        uploadFile: { request, fileURL in
            try await URLSession.shared.upload(for: request, fromFile: fileURL)
        }
    )
}

@MainActor
protocol LinxCaptureAPIProviding: Sendable {
    func capabilities() async throws -> LinxCaptureCapabilities
    func createPlan(for item: LinxCaptureQueueItem) async throws -> LinxCapturePlan
    func commit(plan: LinxCapturePlan, item: LinxCaptureQueueItem, fileURL: URL) async throws -> LinxCaptureReceipt
}

@MainActor
struct LinxCaptureAPIClient: LinxCaptureAPIProviding {
    let authProvider: LinxRuntimeAuthProviding
    let transport: LinxCaptureHTTPTransport
    let runtimeBaseURL: URL
    let runtimeVersion: String

    init(
        authController: AuthSessionController,
        transport: LinxCaptureHTTPTransport = .shared,
        runtimeBaseURL: URL = AppConstants.runtimeBaseURL,
        runtimeVersion: String = AppConstants.runtimeVersion
    ) {
        self.authProvider = authController
        self.transport = transport
        self.runtimeBaseURL = runtimeBaseURL
        self.runtimeVersion = runtimeVersion
    }

    init(
        authProvider: LinxRuntimeAuthProviding,
        transport: LinxCaptureHTTPTransport = .shared,
        runtimeBaseURL: URL = AppConstants.runtimeBaseURL,
        runtimeVersion: String = AppConstants.runtimeVersion
    ) {
        self.authProvider = authProvider
        self.transport = transport
        self.runtimeBaseURL = runtimeBaseURL
        self.runtimeVersion = runtimeVersion
    }

    func capabilities() async throws -> LinxCaptureCapabilities {
        try await withRefreshedAuthentication { token in
            let request = Self.makeCapabilitiesRequest(
                runtimeBaseURL: runtimeBaseURL,
                runtimeVersion: runtimeVersion,
                apiKey: token
            )
            let (data, response) = try await sendData(request)
            do {
                return try Self.decode(LinxCaptureCapabilities.self, data: data, response: response)
            } catch let error as LinxCaptureError {
                if case .server(let status, _, _, _) = error, status == 404 {
                    throw LinxCaptureError.unavailable
                }
                throw error
            }
        }
    }

    func createPlan(for item: LinxCaptureQueueItem) async throws -> LinxCapturePlan {
        try await withRefreshedAuthentication { token in
            let request = try Self.makePlanRequest(
                runtimeBaseURL: runtimeBaseURL,
                runtimeVersion: runtimeVersion,
                apiKey: token,
                body: item.planRequest
            )
            let (data, response) = try await sendData(request)
            let plan = try Self.decode(LinxCapturePlan.self, data: data, response: response)
            guard plan.captureID == item.id, plan.planID.isEmpty == false else {
                throw LinxCaptureError.invalidResponse
            }
            return plan
        }
    }

    func commit(
        plan: LinxCapturePlan,
        item: LinxCaptureQueueItem,
        fileURL: URL
    ) async throws -> LinxCaptureReceipt {
        try await withRefreshedAuthentication { token in
            let request = try Self.makeContentRequest(
                runtimeBaseURL: runtimeBaseURL,
                runtimeVersion: runtimeVersion,
                apiKey: token,
                plan: plan,
                item: item
            )
            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await transport.uploadFile(request, fileURL)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw LinxCaptureError.transport(error.localizedDescription)
            }

            let receipt = try Self.decode(LinxCaptureReceipt.self, data: data, response: response)
            guard receipt.captureID == item.id,
                  Self.isValidResourceURI(receipt.sourceURI),
                  Self.isValidResourceURI(receipt.candidateURI),
                  Self.isValidResourceURI(receipt.eventURI)
            else {
                throw LinxCaptureError.invalidResponse
            }
            return receipt
        }
    }

    nonisolated static func makeCapabilitiesRequest(
        runtimeBaseURL: URL,
        runtimeVersion: String,
        apiKey: String
    ) -> URLRequest {
        let url = LinxSharedContract.Runtime.endpoint(
            runtimeBaseURL: runtimeBaseURL,
            version: runtimeVersion,
            path: "captures/capabilities"
        )
        var request = URLRequest(url: url, timeoutInterval: AppConstants.runtimeRequestTimeout)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        return request
    }

    nonisolated static func makePlanRequest(
        runtimeBaseURL: URL,
        runtimeVersion: String,
        apiKey: String,
        body: LinxCapturePlanRequest
    ) throws -> URLRequest {
        let url = LinxSharedContract.Runtime.endpoint(
            runtimeBaseURL: runtimeBaseURL,
            version: runtimeVersion,
            path: "captures/plans"
        )
        var request = URLRequest(url: url, timeoutInterval: AppConstants.runtimeRequestTimeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue(body.captureID.uuidString, forHTTPHeaderField: "Idempotency-Key")
        request.httpBody = try Self.makeEncoder().encode(body)
        return request
    }

    nonisolated static func makeContentRequest(
        runtimeBaseURL: URL,
        runtimeVersion: String,
        apiKey: String,
        plan: LinxCapturePlan,
        item: LinxCaptureQueueItem
    ) throws -> URLRequest {
        let allowedPlanCharacters = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        guard plan.planID.isEmpty == false,
              plan.planID.rangeOfCharacter(from: allowedPlanCharacters.inverted) == nil,
              plan.captureID == item.id
        else {
            throw LinxCaptureError.invalidResponse
        }

        let url = LinxSharedContract.Runtime.endpoint(
            runtimeBaseURL: runtimeBaseURL,
            version: runtimeVersion,
            path: "captures/plans/\(plan.planID)/content"
        )
        var request = URLRequest(url: url, timeoutInterval: AppConstants.runtimeRequestTimeout)
        request.httpMethod = "PUT"
        request.setValue(item.contentType, forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("\(item.id.uuidString):content", forHTTPHeaderField: "Idempotency-Key")
        request.setValue(item.sha256, forHTTPHeaderField: "X-Content-SHA256")
        request.setValue(String(item.byteCount), forHTTPHeaderField: "Content-Length")
        return request
    }

    nonisolated static func decode<Value: Decodable>(
        _ type: Value.Type,
        data: Data,
        response: URLResponse
    ) throws -> Value {
        guard let httpResponse = response as? HTTPURLResponse else {
            throw LinxCaptureError.invalidResponse
        }

        guard 200 ..< 300 ~= httpResponse.statusCode else {
            throw makeServerError(status: httpResponse.statusCode, data: data)
        }

        do {
            return try makeDecoder().decode(type, from: data)
        } catch {
            throw LinxCaptureError.invalidResponse
        }
    }

    private func sendData(_ request: URLRequest) async throws -> (Data, URLResponse) {
        do {
            return try await transport.data(request)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw LinxCaptureError.transport(error.localizedDescription)
        }
    }

    private func withRefreshedAuthentication<Value>(
        operation: (String) async throws -> Value
    ) async throws -> Value {
        do {
            let token = try await authProvider.accessToken(forceRefresh: false)
            return try await operation(token)
        } catch let error as LinxCaptureError where error.isAuthenticationExpired {
            let token = try await authProvider.accessToken(forceRefresh: true)
            do {
                return try await operation(token)
            } catch let refreshedError as LinxCaptureError where refreshedError.isAuthenticationExpired {
                authProvider.expireSession(message: AppConstants.loginExpiredMessage)
                throw LinxAppError.authFailed(AppConstants.loginExpiredMessage)
            }
        }
    }

    nonisolated private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    nonisolated private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let value = try container.decode(String.self)
            guard let date = LinxDate.parse(value) else {
                throw DecodingError.dataCorruptedError(
                    in: container,
                    debugDescription: "Invalid ISO 8601 date"
                )
            }
            return date
        }
        return decoder
    }

    nonisolated private static func makeServerError(status: Int, data: Data) -> LinxCaptureError {
        if status == 404, data.isEmpty {
            return .unavailable
        }

        let envelope = try? JSONDecoder().decode(CaptureErrorEnvelope.self, from: data)
        let fallback = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackMessage = fallback.flatMap { $0.isEmpty ? nil : $0 }
        let message = envelope?.error.message
            ?? fallbackMessage
            ?? HTTPURLResponse.localizedString(forStatusCode: status)
        let retryableStatuses = [408, 425, 429]
        let retryable = envelope?.error.retryable
            ?? (retryableStatuses.contains(status) || status >= 500)

        if status == 404, envelope?.error.code == "capture_unavailable" {
            return .unavailable
        }

        return .server(
            status: status,
            code: envelope?.error.code,
            message: message,
            retryable: retryable
        )
    }

    nonisolated private static func isValidResourceURI(_ value: String) -> Bool {
        guard let url = URL(string: value), let scheme = url.scheme?.lowercased() else { return false }
        return (scheme == "https" || scheme == "http") && url.host?.isEmpty == false
    }
}

private struct CaptureErrorEnvelope: Decodable {
    struct Body: Decodable {
        let code: String?
        let message: String
        let retryable: Bool?
    }

    let error: Body
}
