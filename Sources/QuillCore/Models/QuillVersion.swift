public enum QuillVersion {
    public static let current = "0.5.0"
    public static let bundleIdentifier = "com.nocoo.quill"
    public static let cliBundleIdentifier = "com.nocoo.quill.cli"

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
