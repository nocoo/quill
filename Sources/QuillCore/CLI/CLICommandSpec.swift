import Foundation

public enum CLIExitCode: Int32, Sendable, Equatable {
    case ok = 0
    case usageError = 1
    case configOrAuthError = 2
    case upstreamOrNetworkError = 3
    case ioOrAudioError = 4
    case permissionMissing = 5
}

public protocol QuillConfigStoreProviding: Sendable {
    func loadConfig() throws -> QuillConfig
    func updateConfig(_ transform: (inout QuillConfig) throws -> Void) throws -> QuillConfig
    func isConfigDirectoryHealthy() -> Bool
}

public struct CLIExecutionResult: Sendable, Equatable {
    public let exitCode: CLIExitCode
    public let stdout: String
    public let stderr: String

    public init(exitCode: CLIExitCode, stdout: String = "", stderr: String = "") {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }
}

public struct ParsedCLIArgs: Sendable, Equatable {
    public let args: [String]
    public let json: Bool
    public let strict: Bool

    public init(args: [String], json: Bool, strict: Bool) {
        self.args = args
        self.json = json
        self.strict = strict
    }
}

public enum CLICommandSpec {
    public static let summaryLines: [String] = [
        "quill --version",
        "quill --skill",
        "quill config show [--json] [--config-dir <path>]",
        "quill config set <key> <value> [--json] [--config-dir <path>]",
        "quill doctor [--strict] [--json] [--config-dir <path>]",
        "quill probe [--json] [--config-dir <path>]",
        "quill logs [--tail <N>] [--json] [--config-dir <path>]"
    ]

    public static func stripGlobalFlags(_ rawArgs: [String]) -> ParsedCLIArgs {
        var args: [String] = []
        var json = false
        var strict = false
        var index = 0
        while index < rawArgs.count {
            let arg = rawArgs[index]
            if arg == "--json" {
                json = true
                index += 1
            } else if arg == "--strict" {
                strict = true
                index += 1
            } else if arg == "--config-dir" {
                index += 2
            } else {
                args.append(arg)
                index += 1
            }
        }
        return ParsedCLIArgs(args: args, json: json, strict: strict)
    }
}
