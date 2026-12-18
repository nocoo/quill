import ApplicationServices
import AVFoundation
import Foundation
import QuillCore
import QuillPlatform

let paths = QuillPaths.resolve()
let store = FileLockAndAtomicStore(paths: paths)
let runner = CLIRunner(
    configStore: store,
    permissionsProvider: {
        let micStatus: MicAuthorization = switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: .authorized
        case .denied: .denied
        case .restricted: .restricted
        default: .notDetermined
        }
        return PermissionsSnapshot(
            microphone: micStatus,
            accessibilityTrusted: AXIsProcessTrusted(),
            postEventAccess: CGPreflightPostEventAccess(),
            hotkeyBackend: AXIsProcessTrusted() ? .sessionTapFallback : .unavailable,
            attribution: .cliHostTerminal
        )
    },
    isTestMode: paths.isTestMode
)
let result = runner.run(arguments: Array(CommandLine.arguments.dropFirst()))
if !result.stdout.isEmpty { FileHandle.standardOutput.write(Data(result.stdout.utf8)) }
if !result.stderr.isEmpty { FileHandle.standardError.write(Data(result.stderr.utf8)) }
exit(result.exitCode.rawValue)
