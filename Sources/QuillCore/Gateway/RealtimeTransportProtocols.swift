import Foundation

public enum TransportError: Error, Sendable, Equatable, CustomStringConvertible {
    case testModeBlocksExternalHost(String)
    case redirectBlocked(statusCode: Int)
    case invalidResponse
    case connectionClosed(String)
    case handshakeTimeout
    case handshakeRejected(statusCode: Int, errorCode: String?, message: String?)
    case missingAPIKey

    public var description: String {
        switch self {
        case .testModeBlocksExternalHost(let host):
            return "Test mode blocks outbound request to \(host)"
        case .redirectBlocked(let statusCode):
            return "Blocked unexpected HTTP redirect (\(statusCode))"
        case .invalidResponse:
            return "Invalid gateway response"
        case .connectionClosed(let reason):
            return "WebSocket closed: \(reason)"
        case .handshakeTimeout:
            return "Timed out waiting for session.updated"
        case .handshakeRejected(let statusCode, let errorCode, let message):
            if errorCode == "ip_not_allowed" {
                return "Larky HTTP \(statusCode) ip_not_allowed: please allow your current IPv6 /64 or IPv4 prefix"
            }
            return "Larky HTTP \(statusCode) \(errorCode ?? ""): \(message ?? "handshake rejected")"
        case .missingAPIKey:
            return "Missing Larky API key"
        }
    }
}

public protocol RealtimeWebSocketSession: Sendable {
    func sendText(_ text: String) async throws
    func receiveText() async throws -> String
    func close(normal: Bool)
}

public protocol RealtimeWebSocketTransport: Sendable {
    func connect(url: URL, headers: [String: String], timeoutSeconds: TimeInterval) async throws
        -> any RealtimeWebSocketSession
    func diagnoseHTTP(url: URL, headers: [String: String], timeoutSeconds: TimeInterval) async
        -> (statusCode: Int, body: Data)?
}

public protocol BatchHTTPTransport: Sendable {
    func post(url: URL, headers: [String: String], body: Data, timeoutSeconds: TimeInterval) async throws
        -> (statusCode: Int, body: Data)
}
