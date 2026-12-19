import ApplicationServices
import AVFoundation
import Foundation
import QuillCore
import QuillPlatform

let paths = QuillPaths.resolve()
let store = FileLockAndAtomicStore(paths: paths)
let credStore = LarkyCredentialStore(isTestMode: paths.isTestMode)
let network = EphemeralNetworkAdapter(isTestMode: paths.isTestMode)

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
    probeHandler: { config in
        final class Box: @unchecked Sendable { var report: LarkyProbeReport? }
        let box = Box()
        let sem = DispatchSemaphore(value: 0)
        let creds = credStore.resolve(preferredBaseURL: config.larkyBaseURL)
        Task {
            box.report = await LarkyProbeService.probeRealtime(credentials: creds, transport: network)
            sem.signal()
        }
        _ = sem.wait(timeout: .now() + 10.0)
        return box.report ?? LarkyProbeReport(
            gatewayOrigin: creds.baseURL,
            keySource: creds.source.rawValue,
            maskedKey: creds.maskedKey,
            maiRealtime: ProbeCheckResult(status: "error", errorCode: "timeout", message: "Probe timed out"),
            exitCodeValue: CLIExitCode.upstreamOrNetworkError.rawValue
        )
    },
    isTestMode: paths.isTestMode
)
let result = runner.run(arguments: Array(CommandLine.arguments.dropFirst()))
if !result.stdout.isEmpty { FileHandle.standardOutput.write(Data(result.stdout.utf8)) }
if !result.stderr.isEmpty { FileHandle.standardError.write(Data(result.stderr.utf8)) }
exit(result.exitCode.rawValue)
