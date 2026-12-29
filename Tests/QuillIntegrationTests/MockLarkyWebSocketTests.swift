import CryptoKit
import Darwin
import Foundation
import QuillCore
import QuillPlatform
import QuillSpeechMAI
import Testing

private enum MockWebSocketServer {
    static func start() -> (fd: Int32, port: UInt16)? {
        let serverFD = socket(AF_INET, SOCK_STREAM, 0)
        guard serverFD >= 0 else { return nil }
        var reuse: Int32 = 1
        setsockopt(serverFD, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(serverFD, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0, listen(serverFD, 2) == 0 else {
            close(serverFD)
            return nil
        }
        var actual = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &actual) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(serverFD, $0, &len) }
        }
        let port = UInt16(bigEndian: actual.sin_port)
        DispatchQueue(label: "ai.hexly.quill.mockws").async {
            serveOneClient(serverFD: serverFD)
        }
        return (serverFD, port)
    }

    private static func serveOneClient(serverFD: Int32) {
        let fd = accept(serverFD, nil, nil)
        guard fd >= 0 else { return }
        defer { close(fd) }
        var reqBuf = [UInt8](repeating: 0, count: 4_096)
        let received = recv(fd, &reqBuf, reqBuf.count, 0)
        guard received > 0, let req = String(bytes: reqBuf[0..<received], encoding: .utf8) else { return }
        guard let wsKey = headerValue("Sec-WebSocket-Key", in: req) else { return }
        let accept = computeAccept(wsKey)
        let handshake = "HTTP/1.1 101 Switching Protocols\r\n"
            + "Upgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: \(accept)\r\n\r\n"
        handshake.withCString { _ = send(fd, $0, strlen($0), 0) }

        while let frame = readMaskedTextFrame(fd: fd) {
            if frame.contains("session.update") {
                sendTextFrame(fd: fd, text: "{\"type\":\"session.updated\"}")
            } else if frame.contains("input_audio_buffer.commit") {
                let committed = "{\"type\":\"input_audio_buffer.committed\","
                    + "\"event_id\":\"s1\",\"item_id\":\"i1\"}"
                let delta = "{\"type\":\"conversation.item.input_audio_transcription.delta\","
                    + "\"item_id\":\"i1\",\"delta\":\"你好\"}"
                let done = "{\"type\":\"conversation.item.input_audio_transcription.completed\","
                    + "\"item_id\":\"i1\",\"transcript\":\"你好 Larky！\"}"
                sendTextFrame(fd: fd, text: committed)
                sendTextFrame(fd: fd, text: delta)
                sendTextFrame(fd: fd, text: done)
                break
            }
        }
    }

    private static func headerValue(_ name: String, in raw: String) -> String? {
        for line in raw.split(separator: "\r\n") {
            let parts = line.split(separator: ":", maxSplits: 1)
            if parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces).lowercased() == name.lowercased() {
                return parts[1].trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }

    private static func computeAccept(_ key: String) -> String {
        let digest = Insecure.SHA1.hash(data: Data((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8))
        return Data(digest).base64EncodedString()
    }

    private static func readExact(fd: Int32, count: Int) -> [UInt8]? {
        var out = [UInt8](repeating: 0, count: count)
        var offset = 0
        while offset < count {
            let got = out.withUnsafeMutableBytes { buf in
                recv(fd, buf.baseAddress?.advanced(by: offset), count - offset, 0)
            }
            if got <= 0 { return nil }
            offset += got
        }
        return out
    }

    private static func readMaskedTextFrame(fd: Int32) -> String? {
        guard let head = readExact(fd: fd, count: 2) else { return nil }
        let opcode = head[0] & 0x0F
        if opcode == 0x08 { return nil }
        var length = Int(head[1] & 0x7F)
        if length == 126 {
            guard let ext = readExact(fd: fd, count: 2) else { return nil }
            length = (Int(ext[0]) << 8) | Int(ext[1])
        } else if length == 127 {
            guard let ext = readExact(fd: fd, count: 8) else { return nil }
            length = ext.reduce(0) { ($0 << 8) | Int($1) }
        }
        guard let mask = readExact(fd: fd, count: 4),
              var payload = readExact(fd: fd, count: length) else { return nil }
        for idx in 0..<payload.count {
            payload[idx] ^= mask[idx % 4]
        }
        return String(bytes: payload, encoding: .utf8)
    }

    private static func sendTextFrame(fd: Int32, text: String) {
        let bytes = Array(text.utf8)
        var frame: [UInt8] = [0x81]
        if bytes.count < 126 {
            frame.append(UInt8(bytes.count))
        } else {
            frame.append(126)
            frame.append(UInt8((bytes.count >> 8) & 0xFF))
            frame.append(UInt8(bytes.count & 0xFF))
        }
        frame.append(contentsOf: bytes)
        frame.withUnsafeBytes { buf in
            _ = send(fd, buf.baseAddress, buf.count, 0)
        }
    }
}

@Suite("MockLarkyWebSocketIntegration")
struct MockLarkyWebSocketTests {
    @Test("streams real ephemeral WebSocket frames over loopback and returns final transcript")
    func endToEndLoopbackWebSocket() async throws {
        guard let server = MockWebSocketServer.start() else {
            Issue.record("Failed to bind mock WS server")
            return
        }
        defer { close(server.fd) }

        let adapter = EphemeralNetworkAdapter(isTestMode: true)
        let client = MAIRealtimeStreamClient(
            context: SpeechRealtimeClientContext(
                request: SpeechRealtimeRequest(
                    baseURL: "http://127.0.0.1:\(server.port)/mai",
                    apiKey: "lky_loopback_test",
                    drainMaxMs: 2_000
                ),
                transport: adapter
            )
        )
        try await client.start()
        await client.appendPCM(Data(repeating: 7, count: 1_280))
        let result = await client.finish()
        #expect(result == .usable(text: "你好 Larky！", completeness: .complete))
    }
}
