public enum QuillVersion {
    public static let current = "0.6.1"
    public static let bundleIdentifier = "ai.hexly.quill"
    public static let cliBundleIdentifier = "ai.hexly.quill.cli"

    public static func isLocalDevBundlePath(_ bundlePath: String, homeDirectory: String) -> Bool {
        let userApps = homeDirectory.hasSuffix("/")
            ? "\(homeDirectory)Applications/"
            : "\(homeDirectory)/Applications/"
        let installed = bundlePath.hasPrefix("/Applications/") || bundlePath.hasPrefix(userApps)
        return !installed || !bundlePath.hasSuffix(".app")
    }

    public static func displayLabel(bundlePath: String, homeDirectory: String) -> String {
        isLocalDevBundlePath(bundlePath, homeDirectory: homeDirectory) ? "DEV" : "v\(current)"
    }
}
