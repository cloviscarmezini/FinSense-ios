// Sources/FinSense/Services/BackendAPIClient.swift
import Foundation
import UIKit
import zlib

public final class BackendAPIClient {
    public static let shared = BackendAPIClient()

    private let session: URLSession
    private let stateLock = NSLock()
    private var lastSuccessfulContactAt: Date = .distantPast
    private var lastWarmUpAttemptAt: Date = .distantPast
    public var bearerToken: String? = nil
    public var tokenRenewer: (() async -> String?)? = nil

    public init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.default
            config.timeoutIntervalForRequest = 60.0
            config.timeoutIntervalForResource = 180.0
            config.waitsForConnectivity = false
            config.httpMaximumConnectionsPerHost = 4
            self.session = URLSession(configuration: config)
        }
    }

    private func markSuccessfulContact() {
        stateLock.lock()
        lastSuccessfulContactAt = Date()
        stateLock.unlock()
    }

    private func shouldWarmUp(baseURL: String) -> Bool {
        if baseURL.contains("localhost") || baseURL.contains("127.0.0.1") {
            return false
        }
        let now = Date()
        stateLock.lock()
        let sinceContact = now.timeIntervalSince(lastSuccessfulContactAt)
        let sinceWarmUp = now.timeIntervalSince(lastWarmUpAttemptAt)
        let should = sinceContact > 240.0 && sinceWarmUp > 240.0
        if should {
            lastWarmUpAttemptAt = now
        }
        stateLock.unlock()
        return should
    }

    /// Lightweight one-shot cold-start wake-up ping for serverless backends before large uploads.
    public func warmUpIfNeeded(baseURL: String) async {
        guard shouldWarmUp(baseURL: baseURL),
              let url = URL(string: "\(baseURL)/health") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 6.0
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let (_, httpRes) = try? await executeDataWithRetry(for: req, maxRetries: 0),
           (200...299).contains(httpRes.statusCode) {
            markSuccessfulContact()
        }
    }

    public static var persistentDeviceId: String {
        let key = "finsense_persistent_device_id"
        if let existing = UserDefaults.standard.string(forKey: key), !existing.isEmpty {
            return existing
        }
        let newId = UUID().uuidString
        UserDefaults.standard.set(newId, forKey: key)
        return newId
    }

    public static func applyDeviceHeaders(to req: inout URLRequest) {
        req.setValue(persistentDeviceId, forHTTPHeaderField: "X-Device-Id")
        req.setValue("iOS", forHTTPHeaderField: "X-Platform")
        req.setValue("1.0.0", forHTTPHeaderField: "X-App-Version")
        let osVersion = UIDevice.current.systemVersion
        let model = UIDevice.current.model
        req.setValue("FinSense-iOS/1.0.0 (\(model); iOS \(osVersion))", forHTTPHeaderField: "User-Agent")
    }

    public func setBearerToken(_ token: String?) {
        self.bearerToken = token
    }

    public static func makeFlexibleDateDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            if let dateStr = try? container.decode(String.self) {
                let isoFormatter = ISO8601DateFormatter()
                isoFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                if let d = isoFormatter.date(from: dateStr) { return d }
                isoFormatter.formatOptions = [.withInternetDateTime]
                if let d = isoFormatter.date(from: dateStr) { return d }

                let df = DateFormatter()
                df.locale = Locale(identifier: "en_US_POSIX")
                for fmt in [
                    "yyyy-MM-dd'T'HH:mm:ss.SSSSSSZZZZZ",
                    "yyyy-MM-dd'T'HH:mm:ss.SSSSSSZ",
                    "yyyy-MM-dd'T'HH:mm:ssZZZZZ",
                    "yyyy-MM-dd'T'HH:mm:ssZ",
                    "yyyy-MM-dd HH:mm:ss",
                    "yyyy-MM-dd"
                ] {
                    df.dateFormat = fmt
                    if let d = df.date(from: dateStr) { return d }
                }
            }
            if let num = try? container.decode(Double.self) {
                return Date(timeIntervalSince1970: num > 1e11 ? num / 1000.0 : num)
            }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid date format")
        }
        return decoder
    }

    public func refreshTokens(
        baseURL: String,
        refreshToken: String
    ) async throws -> AuthResponseDTO {
        guard let url = URL(string: "\(baseURL)/auth/refresh") else {
            throw URLError(.badURL)
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        Self.applyDeviceHeaders(to: &req)
        req.timeoutInterval = 30.0

        let bodyPayload = RefreshTokenRequestDTO(
            refreshToken: refreshToken,
            deviceId: Self.persistentDeviceId,
            platform: "iOS",
            appVersion: "1.0.0",
            deviceName: UIDevice.current.name
        )
        let encoder = JSONEncoder()
        req.httpBody = try encoder.encode(bodyPayload)

        let (data, httpRes) = try await executeDataWithRetry(for: req, maxRetries: 2)
        guard (200...299).contains(httpRes.statusCode) else {
            throw URLError(.userAuthenticationRequired)
        }

        markSuccessfulContact()
        let decoder = Self.makeFlexibleDateDecoder()
        return try decoder.decode(AuthResponseDTO.self, from: data)
    }

    public func pushPull(
        baseURL: String,
        requestPayload: SyncPushPullRequest,
        token: String? = nil
    ) async throws -> SyncPushPullResponse {
        guard let url = URL(string: "\(baseURL)/sync/push-pull") else {
            throw URLError(.badURL)
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("gzip, deflate", forHTTPHeaderField: "Accept-Encoding")
        Self.applyDeviceHeaders(to: &req)

        if let authToken = token ?? bearerToken {
            req.setValue("Bearer \(authToken)", forHTTPHeaderField: "Authorization")
        }
        req.timeoutInterval = 60.0

        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.dateEncodingStrategy = .iso8601
        let rawBody = try encoder.encode(requestPayload)
        if rawBody.count > 16_384 {
            await warmUpIfNeeded(baseURL: baseURL)
        }
        if rawBody.count > 2048, let compressed = Self.gzipCompress(rawBody), compressed.count < rawBody.count {
            req.httpBody = compressed
            req.setValue("gzip", forHTTPHeaderField: "Content-Encoding")
        } else {
            req.httpBody = rawBody
        }

        let (data, httpRes) = try await executeDataWithRetry(for: req, maxRetries: 3)

        if (httpRes.statusCode == 401 || httpRes.statusCode == 403), let renewer = tokenRenewer {
            if let newToken = await renewer() {
                var retryReq = req
                retryReq.setValue("Bearer \(newToken)", forHTTPHeaderField: "Authorization")
                let (retryData, retryHttp) = try await executeDataWithRetry(for: retryReq, maxRetries: 2)
                if retryHttp.statusCode == 200 {
                    markSuccessfulContact()
                    let decoder = Self.makeFlexibleDateDecoder()
                    return try decoder.decode(SyncPushPullResponse.self, from: retryData)
                }
            }
        }

        guard httpRes.statusCode == 200 else {
            throw URLError(httpRes.statusCode == 401 || httpRes.statusCode == 403 ? .userAuthenticationRequired : .badServerResponse)
        }

        markSuccessfulContact()
        let decoder = Self.makeFlexibleDateDecoder()
        return try decoder.decode(SyncPushPullResponse.self, from: data)
    }

    // MARK: - Lightweight Cloud Status Check
    public func fetchSyncStatus(
        baseURL: String,
        clientId: String,
        sinceRevision: Int64,
        ifNoneMatch: String? = nil,
        token: String? = nil
    ) async throws -> CloudSyncStatusCheckResult {
        var components = URLComponents(string: "\(baseURL)/sync/status")
        components?.queryItems = [
            URLQueryItem(name: "since_revision", value: String(max(0, sinceRevision))),
            URLQueryItem(name: "client_id", value: clientId)
        ]
        guard let url = components?.url else {
            throw URLError(.badURL)
        }

        func perform(_ authToken: String?) async throws -> (Data, HTTPURLResponse) {
            var req = URLRequest(url: url)
            req.httpMethod = "GET"
            req.timeoutInterval = 18.0
            req.cachePolicy = .reloadIgnoringLocalCacheData
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            req.setValue("gzip, deflate", forHTTPHeaderField: "Accept-Encoding")
            Self.applyDeviceHeaders(to: &req)
            if let ifNoneMatch, !ifNoneMatch.isEmpty {
                req.setValue(ifNoneMatch, forHTTPHeaderField: "If-None-Match")
            }
            if let resolvedToken = authToken ?? bearerToken {
                req.setValue("Bearer \(resolvedToken)", forHTTPHeaderField: "Authorization")
            }
            return try await executeDataWithRetry(for: req, maxRetries: 1)
        }

        var (data, httpRes) = try await perform(token)
        if (httpRes.statusCode == 401 || httpRes.statusCode == 403), let renewer = tokenRenewer {
            if let newToken = await renewer() {
                (data, httpRes) = try await perform(newToken)
            }
        }

        let responseETag = httpRes.value(forHTTPHeaderField: "ETag") ?? ifNoneMatch
        if httpRes.statusCode == 304 {
            markSuccessfulContact()
            return CloudSyncStatusCheckResult(status: nil, etag: responseETag, notModified: true)
        }
        guard (200...299).contains(httpRes.statusCode) else {
            throw URLError(httpRes.statusCode == 401 || httpRes.statusCode == 403 ? .userAuthenticationRequired : .badServerResponse)
        }

        markSuccessfulContact()
        let decoder = Self.makeFlexibleDateDecoder()
        let dto = try decoder.decode(CloudSyncStatusResponseDTO.self, from: data)
        return CloudSyncStatusCheckResult(status: dto, etag: responseETag, notModified: false)
    }

    public func get<T: Decodable>(endpoint: String, token: String? = nil) async throws -> T {
        guard let url = URL(string: endpoint) else {
            throw URLError(.badURL)
        }

        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        Self.applyDeviceHeaders(to: &req)

        if let authToken = token ?? bearerToken {
            req.setValue("Bearer \(authToken)", forHTTPHeaderField: "Authorization")
        }
        req.timeoutInterval = 15.0

        let (data, response) = try await session.data(for: req)
        guard let httpRes = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }

        if (httpRes.statusCode == 401 || httpRes.statusCode == 403) && !endpoint.contains("/auth/"), let renewer = tokenRenewer {
            if let newToken = await renewer() {
                var retryReq = req
                retryReq.setValue("Bearer \(newToken)", forHTTPHeaderField: "Authorization")
                let (retryData, retryResponse) = try await session.data(for: retryReq)
                if let retryHttp = retryResponse as? HTTPURLResponse, retryHttp.statusCode == 200 {
                    let decoder = Self.makeFlexibleDateDecoder()
                    return try decoder.decode(T.self, from: retryData)
                }
            }
        }

        guard httpRes.statusCode == 200 else {
            throw URLError(httpRes.statusCode == 401 || httpRes.statusCode == 403 ? .userAuthenticationRequired : .badServerResponse)
        }

        let decoder = Self.makeFlexibleDateDecoder()
        return try decoder.decode(T.self, from: data)
    }

    public func post<Req: Encodable, Res: Decodable>(
        endpoint: String,
        body: Req,
        token: String? = nil
    ) async throws -> Res {
        guard let url = URL(string: endpoint) else {
            throw URLError(.badURL)
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        Self.applyDeviceHeaders(to: &req)

        if let authToken = token ?? bearerToken {
            req.setValue("Bearer \(authToken)", forHTTPHeaderField: "Authorization")
        }
        req.timeoutInterval = 45.0

        let encoder = JSONEncoder()
        req.httpBody = try encoder.encode(body)

        let (data, httpRes) = try await executeDataWithRetry(for: req, maxRetries: 2)

        if (httpRes.statusCode == 401 || httpRes.statusCode == 403) && !endpoint.contains("/auth/"), let renewer = tokenRenewer {
            if let newToken = await renewer() {
                var retryReq = req
                retryReq.setValue("Bearer \(newToken)", forHTTPHeaderField: "Authorization")
                let (retryData, retryHttp) = try await executeDataWithRetry(for: retryReq, maxRetries: 1)
                if (200...299).contains(retryHttp.statusCode) {
                    markSuccessfulContact()
                    let decoder = Self.makeFlexibleDateDecoder()
                    return try decoder.decode(Res.self, from: retryData)
                }
            }
        }

        guard (200...299).contains(httpRes.statusCode) else {
            if let errorObj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let message = errorObj["message"] as? String {
                throw NSError(domain: "BackendAPI", code: httpRes.statusCode, userInfo: [NSLocalizedDescriptionKey: message])
            }
            throw URLError(httpRes.statusCode == 401 || httpRes.statusCode == 403 ? .userAuthenticationRequired : .badServerResponse)
        }

        markSuccessfulContact()
        let decoder = Self.makeFlexibleDateDecoder()
        return try decoder.decode(Res.self, from: data)
    }

    public func resetCloudData(
        baseURL: String,
        targets: [String]? = nil,
        token: String? = nil
    ) async throws {
        guard let url = URL(string: "\(baseURL)/sync/reset") else {
            throw URLError(.badURL)
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        Self.applyDeviceHeaders(to: &req)

        if let authToken = token ?? bearerToken {
            req.setValue("Bearer \(authToken)", forHTTPHeaderField: "Authorization")
        }
        if let targets = targets, !targets.isEmpty {
            req.httpBody = try JSONSerialization.data(withJSONObject: ["targets": targets])
        }

        req.timeoutInterval = 45.0
        let (data, httpRes) = try await executeDataWithRetry(for: req, maxRetries: 2)
        guard (200...299).contains(httpRes.statusCode) else {
            if let errorObj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let message = errorObj["message"] as? String {
                throw NSError(domain: "BackendAPI", code: httpRes.statusCode, userInfo: [NSLocalizedDescriptionKey: message])
            }
            throw URLError(httpRes.statusCode == 401 || httpRes.statusCode == 403 ? .userAuthenticationRequired : .badServerResponse)
        }
        markSuccessfulContact()
    }

    private func executeDataWithRetry(for request: URLRequest, maxRetries: Int) async throws -> (Data, HTTPURLResponse) {
        let isRunningTests = NSClassFromString("XCTestCase") != nil
        let effectiveRetries = isRunningTests ? min(maxRetries, 1) : maxRetries
        var lastError: Error = URLError(.unknown)

        for attempt in 0...effectiveRetries {
            if attempt > 0 {
                let baseDelay: Double = isRunningTests ? 0.05 : pow(2.0, Double(attempt - 1)) * 1.0
                let jitter: Double = isRunningTests ? 0.0 : Double.random(in: 0.0...0.4)
                try await Task.sleep(nanoseconds: UInt64((baseDelay + jitter) * 1_000_000_000))
            }

            do {
                let (data, response) = try await session.data(for: request)
                guard let httpRes = response as? HTTPURLResponse else {
                    throw URLError(.badServerResponse)
                }
                if Self.isTransientHTTPStatus(httpRes.statusCode), attempt < effectiveRetries {
                    lastError = URLError(.badServerResponse)
                    continue
                }
                return (data, httpRes)
            } catch let urlErr as URLError where Self.isTransientURLError(urlErr.code) && attempt < effectiveRetries {
                lastError = urlErr
                continue
            } catch {
                throw error
            }
        }
        throw lastError
    }

    private static func isTransientHTTPStatus(_ code: Int) -> Bool {
        code == 408 || code == 429 || code == 500 || code == 502 || code == 503 || code == 504
    }

    private static func isTransientURLError(_ code: URLError.Code) -> Bool {
        switch code {
        case .timedOut, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .notConnectedToInternet:
            return true
        default:
            return false
        }
    }

    public static func gzipCompress(_ data: Data) -> Data? {
        guard !data.isEmpty else { return nil }
        var stream = z_stream()
        let initStatus = deflateInit2_(&stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, MAX_WBITS + 16, 8, Z_DEFAULT_STRATEGY, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard initStatus == Z_OK else { return nil }
        defer { deflateEnd(&stream) }

        var output = Data(capacity: data.count / 2)
        let chunkSize = 16384
        var buffer = [UInt8](repeating: 0, count: chunkSize)

        return data.withUnsafeBytes { rawPtr -> Data? in
            guard let baseAddr = rawPtr.bindMemory(to: Bytef.self).baseAddress else { return nil }
            stream.next_in = UnsafeMutablePointer<Bytef>(mutating: baseAddr)
            stream.avail_in = uInt(data.count)

            repeat {
                let status: Int32 = buffer.withUnsafeMutableBufferPointer { bufPtr in
                    stream.next_out = bufPtr.baseAddress
                    stream.avail_out = uInt(chunkSize)
                    return deflate(&stream, Z_FINISH)
                }
                if status == Z_STREAM_ERROR { return nil }
                let have = chunkSize - Int(stream.avail_out)
                if have > 0 {
                    output.append(buffer, count: have)
                }
            } while stream.avail_out == 0

            return output
        }
    }
}
