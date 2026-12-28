import Foundation

public enum TransportError: Error, Sendable, Equatable, CustomStringConvertible {
    case testModeBlocksExternalHost(String)
    case redirectBlocked(statusCode: Int)
    case invalidResponse
    case connectionClosed(code: Int?, reason: String?)
    case handshakeTimeout
    case handshakeRejected(statusCode: Int, errorCode: String?, message: String?)
    case missingAPIKey
    case networkTimeout
    case networkUnreachable

    public var description: String {
        switch self {
        case .testModeBlocksExternalHost(let host):
            return "Test mode blocks outbound request to \(host)"
        case .redirectBlocked(let statusCode):
            return "Blocked unexpected HTTP redirect (\(statusCode))"
        case .invalidResponse:
            return "Invalid gateway response"
        case .connectionClosed(let code, let reason):
            let codeText = code.map { " (\($0))" } ?? ""
            let reasonText = reason.flatMap { $0.isEmpty ? nil : ": \($0)" } ?? ""
            return "WebSocket closed\(codeText)\(reasonText)"
        case .handshakeTimeout:
            return "Timed out waiting for handshake"
        case .handshakeRejected(let statusCode, let errorCode, let message):
            if errorCode == "ip_not_allowed" {
                return "HTTP \(statusCode) ip_not_allowed: please allow your current IPv6 /64 or IPv4 prefix"
            }
            return "HTTP \(statusCode) \(errorCode ?? ""): \(message ?? "handshake rejected")"
        case .missingAPIKey:
            return "Missing API key"
        case .networkTimeout:
            return "Network request timed out"
        case .networkUnreachable:
            return "Network unreachable"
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
