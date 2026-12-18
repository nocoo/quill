import Foundation
import QuillCore
import Testing

final class InMemoryConfigStore: QuillConfigStoreProviding, @unchecked Sendable {
    var config = QuillConfig()
    var healthy = true
    var shouldThrowOnLoad: Error?
    var shouldThrowOnUpdate: Error?

    func loadConfig() throws -> QuillConfig {
        if let err = shouldThrowOnLoad { throw err }
        return config
    }

    func updateConfig(_ transform: (inout QuillConfig) throws -> Void) throws -> QuillConfig {
        if let err = shouldThrowOnUpdate { throw err }
        var next = config
        try transform(&next)
        try next.validate()
        config = next
        return next
    }

    func isConfigDirectoryHealthy() -> Bool { healthy }
}

@Suite("CLIRunner")
struct CLIRunnerTests {
    @Test("handles version, skill, help, demo, config, and doctor commands")
    func happyPathsAndErrors() {
        let store = InMemoryConfigStore()
        let runner = CLIRunner(
            configStore: store,
            permissionsProvider: {
                PermissionsSnapshot(
                    microphone: .authorized,
                    accessibilityTrusted: true,
                    postEventAccess: true,
                    hotkeyBackend: .hidTap,
                    attribution: .cliHostTerminal
                )
            },
            isTestMode: true
        )

        #expect(runner.run(arguments: ["--version"]).stdout == "\(QuillVersion.current)\n")
        #expect(runner.run(arguments: ["--skill"]).stdout.contains("quill demo"))
        #expect(runner.run(arguments: ["--help"]).exitCode == .ok)
        #expect(runner.run(arguments: []).exitCode == .usageError)
        #expect(runner.run(arguments: ["unknown"]).exitCode == .usageError)

        let demoJSON = runner.run(arguments: ["demo", "--json"])
        #expect(demoJSON.exitCode == .ok && demoJSON.stdout.contains("\"networkCalls\":0"))
        #expect(runner.run(arguments: ["demo"]).stdout.contains("networkCalls=0"))

        #expect(runner.run(arguments: ["config", "show"]).exitCode == .ok)
        #expect(runner.run(arguments: ["config", "show", "--json"]).exitCode == .ok)
        let setRes = runner.run(arguments: ["config", "set", "historyLimit", "12", "--json"])
        #expect(setRes.exitCode == .ok && store.config.historyLimit == 12)
        #expect(runner.run(arguments: ["config", "set", "historyLimit", "bad"]).exitCode == .usageError)
        #expect(runner.run(arguments: ["config", "set", "onlyOne"]).exitCode == .usageError)
        #expect(runner.run(arguments: ["config", "nope"]).exitCode == .usageError)
        #expect(runner.run(arguments: ["config"]).exitCode == .usageError)

        let docRes = runner.run(arguments: ["doctor", "--strict", "--json"])
        #expect(docRes.exitCode == .ok && docRes.stdout.contains("host-terminal"))
        #expect(runner.run(arguments: ["doctor"]).stdout.contains("host-terminal"))
    }

    @Test("handles IO failures and doctor --strict exit code 5")
    func errorBranches() {
        let store = InMemoryConfigStore()
        let runner = CLIRunner(
            configStore: store,
            permissionsProvider: {
                PermissionsSnapshot(
                    microphone: .denied,
                    accessibilityTrusted: false,
                    postEventAccess: false,
                    hotkeyBackend: .unavailable,
                    attribution: .cliHostTerminal
                )
            },
            isTestMode: true
        )

        #expect(runner.run(arguments: ["doctor", "--strict", "--json"]).exitCode == .permissionMissing)
        store.shouldThrowOnLoad = ConfigError.lockTimeout
        #expect(runner.run(arguments: ["config", "show", "--json"]).exitCode == .ioOrAudioError)
        store.shouldThrowOnUpdate = ConfigError.lockTimeout
        #expect(runner.run(arguments: ["config", "set", "historyLimit", "10"]).exitCode == .ioOrAudioError)
    }
}
