import Darwin
import Foundation

public enum PathResolution {
    public static func resolveExisting(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    public static func resolveAllowingMissing(_ path: String) -> String {
        let standardized = (path as NSString).standardizingPath
        if let resolved = resolveExisting(standardized) { return resolved }
        let parent = (standardized as NSString).deletingLastPathComponent
        guard parent != standardized else { return standardized }
        return (resolveAllowingMissing(parent) as NSString).appendingPathComponent(
            (standardized as NSString).lastPathComponent)
    }

    public static func isSameOrInside(_ path: String, _ ancestor: String) -> Bool {
        if ancestor == "/" { return path.hasPrefix("/") }
        return path == ancestor || path.hasPrefix(ancestor + "/")
    }
}

public struct ServerPaths: Sendable, Equatable {
    public static let serverName = "container-mcp"

    public let home: String
    public let stateDirectory: String
    public let stateFile: String
    public let logDirectory: String

    public init(home: String) {
        self.home = home
        stateDirectory = home + "/Library/Application Support/" + Self.serverName
        stateFile = stateDirectory + "/state.json"
        logDirectory = home + "/Library/Logs/codes.eneko.mcp"
    }

    public static func forCurrentUser() -> ServerPaths {
        ServerPaths(home: UserHome.path)
    }

    public func protectedPaths(containerApplicationRoot: String?) -> [String] {
        var paths = [
            stateDirectory,
            logDirectory,
            home + "/.claude",
            ((PathResolution.resolveExisting(home + "/.claude/settings.json") ?? home + "/.claude/settings.json") as NSString)
                .deletingLastPathComponent,
            home + "/.ssh",
            home + "/Library",
            "/Library/Keychains",
            "/System/Library/Keychains",
            "/private/var/db/SystemKeychains",
            home + "/.config/container",
            "/usr/local/libexec/container",
            home + "/Library/Application Support/com.apple.container",
        ]
        if let containerApplicationRoot { paths.append(containerApplicationRoot) }
        return paths.map(PathResolution.resolveAllowingMissing)
    }
}
