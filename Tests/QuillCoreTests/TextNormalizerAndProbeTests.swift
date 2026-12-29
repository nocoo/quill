import Foundation
import QuillCore
import Testing

@Suite("TextNormalizerAndProbe")
struct TextNormalizerAndProbeTests {
    @Test("normalizes CJK spacing and strips only solitary outer Chinese quotes")
    func textNormalizer() {
        #expect(TextNormalizer.cleanRealtimeOutput("").isEmpty)
        #expect(TextNormalizer.cleanRealtimeOutput("“你好  世界 ， 这是 Quill ！”") == "你好世界，这是 Quill！")
        #expect(TextNormalizer.cleanRealtimeOutput("“第一句”和“第二句”") == "“第一句”和“第二句”")
        #expect(TextNormalizer.cleanRealtimeOutput("  Hello   Quill  ") == "Hello Quill")
        #expect(TextNormalizer.normalizeCjkSpacing("").isEmpty)
    }

    @Test("CLIRunner probe command formats ok and error SpeechProbeReport responses")
    func cliProbeCommand() {
        let store = InMemoryConfigStore()
        let perms: @Sendable () -> PermissionsSnapshot = {
            PermissionsSnapshot(
                microphone: .authorized,
                accessibilityTrusted: true,
                postEventAccess: true,
                hotkeyBackend: .hidTap
            )
        }
        let okReport = SpeechProbeReport(
            provider: .mai,
            gatewayOrigin: "https://larky.hexly.ai",
            keySource: "file",
            maskedKey: "lky_1234****",
            realtime: ProbeCheckResult(status: "ok", latencyMs: 320),
            exitCodeValue: CLIExitCode.ok.rawValue
        )
        let okRunner = CLIRunner(configStore: store, permissionsProvider: perms) { _ in okReport }
        let jsonRes = okRunner.run(arguments: ["probe", "--json"])
        #expect(jsonRes.exitCode == .ok && jsonRes.stdout.contains("\"skipped\""))
        #expect(okRunner.run(arguments: ["probe"]).stdout.contains("320ms"))

        let blockedReport = SpeechProbeReport(
            provider: .mai,
            gatewayOrigin: "https://larky.hexly.ai",
            keySource: "file",
            maskedKey: "lky_1234****",
            realtime: ProbeCheckResult(status: "error", errorCode: "ip_not_allowed", message: "blocked"),
            failureKind: .accessDeniedIP,
            userGuidance: "当前网络的 IPv4 或 IPv6 前缀不在白名单中",
            exitCodeValue: CLIExitCode.configOrAuthError.rawValue
        )
        let blockedRunner = CLIRunner(configStore: store, permissionsProvider: perms) { _ in blockedReport }
        let blockedJSON = blockedRunner.run(arguments: ["probe", "--json"])
        #expect(blockedJSON.exitCode == .configOrAuthError && blockedJSON.stdout.contains("ip_not_allowed"))
        #expect(blockedRunner.run(arguments: ["probe"]).stdout.contains("rt=error (-)"))

        let failRunner = CLIRunner(configStore: store) {
            PermissionsSnapshot(
                microphone: .denied,
                accessibilityTrusted: false,
                postEventAccess: false,
                hotkeyBackend: .unavailable
            )
        }
        #expect(failRunner.run(arguments: ["probe", "--json"]).exitCode == .configOrAuthError)
    }
}
