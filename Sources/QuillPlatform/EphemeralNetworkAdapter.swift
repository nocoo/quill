import Foundation
import QuillCore

private final class NoRedirectSessionDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

private final class URLSessionWebSocketWrapper: RealtimeWebSocketSession, @unchecked Sendable {
    private let task: URLSessionWebSocketTask

    init(task: URLSessionWebSocketTask) {
        self.task = task
    }

    func sendText(_ text: String) async throws {
        do {
            try await task.send(.string(text))
        } catch {
            throw mapSocketError(error)
        }
    }

    func receiveText() async throws -> String {
        while true {
            let message: URLSessionWebSocketTask.Message
            do {
                message = try await task.receive()
            } catch {
                throw mapSocketError(error)
            }
            switch message {
            case .string(let text):
                return text
            case .data(let data):
                if let text = String(bytes: data, encoding: .utf8) {
                    return text
                }
            @unknown default:
                throw TransportError.connectionClosed(code: nil, reason: "Unknown WebSocket message type")
            }
        }
    }

    func close(normal: Bool) {
        if normal {
            task.cancel(with: .normalClosure, reason: nil)
        } else {
            task.cancel(with: .goingAway, reason: nil)
        }
    }

    private func mapSocketError(_ error: Error) -> TransportError {
        let closeCode = task.closeCode
        if closeCode != .invalid {
            let reason = task.closeReason.flatMap { String(bytes: $0, encoding: .utf8) }
            return .connectionClosed(code: closeCode.rawValue, reason: reason)
        }
        return EphemeralNetworkAdapter.mapTransportError(error)
    }
}

public final class EphemeralNetworkAdapter: RealtimeWebSocketTransport, BatchHTTPTransport, @unchecked Sendable {
    private let isTestMode: Bool
    private let delegate = NoRedirectSessionDelegate()
    private let session: URLSession

    public static func makeEphemeralConfiguration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        return config
    }

    public static func makeRequest(url: URL, headers: [String: String], timeoutSeconds: TimeInterval) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: timeoutSeconds)
        request.setValue("Quill/\(QuillVersion.current) (macOS)", forHTTPHeaderField: "User-Agent")
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        return request
    }

    public static func mapTransportError(_ error: Error) -> TransportError {
        if let transportErr = error as? TransportError {
            return transportErr
        }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .timedOut:
                return .networkTimeout
            case .notConnectedToInternet, .networkConnectionLost, .cannotFindHost,
                 .cannotConnectToHost, .dnsLookupFailed, .secureConnectionFailed,
                 .serverCertificateUntrusted, .serverCertificateHasUnknownRoot:
                return .networkUnreachable
            default:
                return .connectionClosed(code: nil, reason: urlError.localizedDescription)
            }
        }
        return .connectionClosed(code: nil, reason: error.localizedDescription)
    }

    public init(isTestMode: Bool) {
        self.isTestMode = isTestMode
        self.session = URLSession(
            configuration: Self.makeEphemeralConfiguration(),
            delegate: delegate,
            delegateQueue: nil
        )
    }

    deinit {
        session.invalidateAndCancel()
    }

    public func connect(
        url: URL,
        headers: [String: String],
        timeoutSeconds: TimeInterval
    ) async throws -> any RealtimeWebSocketSession {
        try ensureAllowedInCurrentMode(url: url)
        let request = Self.makeRequest(url: url, headers: headers, timeoutSeconds: timeoutSeconds)
        let task = session.webSocketTask(with: request)
        task.resume()
        return URLSessionWebSocketWrapper(task: task)
    }

    public func diagnoseHTTP(
        url: URL,
        headers: [String: String],
        timeoutSeconds: TimeInterval
    ) async -> (statusCode: Int, body: Data)? {
        guard (try? ensureAllowedInCurrentMode(url: url)) != nil else {
            return nil
        }
        var request = Self.makeRequest(url: url, headers: headers, timeoutSeconds: timeoutSeconds)
        request.httpMethod = "GET"
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse else {
            return nil
        }
        return (http.statusCode, data)
    }

    public func post(
        url: URL,
        headers: [String: String],
        body: Data,
        timeoutSeconds: TimeInterval
    ) async throws -> (statusCode: Int, body: Data) {
        try ensureAllowedInCurrentMode(url: url)
        var request = Self.makeRequest(url: url, headers: headers, timeoutSeconds: timeoutSeconds)
        request.httpMethod = "POST"
        request.httpBody = body
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw TransportError.invalidResponse
            }
            return (http.statusCode, data)
        } catch {
            throw Self.mapTransportError(error)
        }
    }

    private func ensureAllowedInCurrentMode(url: URL) throws {
        guard isTestMode else { return }
        let host = url.host?.lowercased() ?? ""
        guard EndpointSafetyValidator.isLoopbackHost(host) else {
            throw TransportError.testModeBlocksExternalHost(host)
        }
    }
}
