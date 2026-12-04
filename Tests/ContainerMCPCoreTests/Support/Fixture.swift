import Foundation

@testable import ContainerMCPCore

/// A throwaway home folder with mount roots, protected folders and a symlink that escapes,
/// plus a dispatcher wired to a fake backend.
struct Fixture {
    let base: String
    let home: String
    let paths: ServerPaths
    let readOnlyRoot: String
    let writableRoot: String
    let configuration: Configuration
    let backend: FakeBackend
    let audit: AuditLog
    let ownedImages: OwnedImages
    let dispatcher: ToolDispatcher

    static let ownedLabels = Policy.ownershipLabels

    init(
        containers: [ContainerSummary] = [], images: [ImageSummary] = [], volumes: [VolumeSummary] = [],
        networks: [NetworkSummary]? = nil, protected: [String] = [], configurationState: ConfigurationState? = nil,
        ownedImageReferences: [String] = [], registries: [String] = ["docker.io", "ghcr.io"],
        pullTimeoutSeconds: Int = 60, buildTimeoutSeconds: Int = 60,
        logs: Configuration.LogLimits = .init(maximumLines: 5, maximumBytes: 64),
        exec: Configuration.ExecLimits = .init(maximumTimeoutSeconds: 30, maximumOutputBytes: 4096),
        deadline: Duration = ToolCatalog.callDeadline
    ) async throws {
        let created = NSTemporaryDirectory() + "container-mcp-tests-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: created, withIntermediateDirectories: true)
        base = PathResolution.resolveExisting(created)!
        home = base + "/home"
        let manager = FileManager.default
        for folder in [
            "Code/project/src", "Work/app", ".ssh", "Library/Keychains", "Library/Application Support/container-mcp",
            "Library/Logs/container-mcp", "Outside", "Code/build",
        ] {
            try manager.createDirectory(atPath: home + "/" + folder, withIntermediateDirectories: true)
        }
        try manager.createSymbolicLink(atPath: home + "/Code/escape", withDestinationPath: home + "/.ssh")
        // Claude Code's settings, kept elsewhere and linked in, as a dotfiles setup does.
        try manager.createDirectory(atPath: home + "/Code/dotfiles/claude", withIntermediateDirectories: true)
        try manager.createDirectory(atPath: home + "/.claude", withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: URL(fileURLWithPath: home + "/Code/dotfiles/claude/settings.json"))
        try manager.createSymbolicLink(atPath: home + "/.claude/settings.json", withDestinationPath: home + "/Code/dotfiles/claude/settings.json")
        try manager.createSymbolicLink(atPath: home + "/Code/outside-link", withDestinationPath: home + "/Outside")
        try Data("FROM alpine:3.20\nRUN true\n".utf8).write(to: URL(fileURLWithPath: home + "/Code/build/Dockerfile"))

        paths = ServerPaths(home: home)
        readOnlyRoot = home + "/Code"
        writableRoot = home + "/Work"
        configuration = Configuration(
            mountRoots: [
                .init(path: readOnlyRoot, resolvedPath: readOnlyRoot, writable: false),
                .init(path: writableRoot, resolvedPath: writableRoot, writable: true),
            ],
            hostPorts: .init(minimum: 8000, maximum: 8999),
            registries: registries,
            resources: .init(defaultCPUs: 2, maximumCPUs: 4, defaultMemoryMiB: 1024, maximumMemoryMiB: 4096),
            logs: logs, exec: exec,
            pullTimeoutSeconds: pullTimeoutSeconds, buildTimeoutSeconds: buildTimeoutSeconds,
            protectedContainers: protected)

        var allImages = images
        allImages.append(ImageSummary(reference: "ghcr.io/apple/containerization/vminit:0.54.0", digest: "sha256:init"))
        allImages.append(ImageSummary(reference: "ghcr.io/apple/container-builder-shim/builder:0.13.3", digest: "sha256:builder"))
        backend = FakeBackend(
            containers: containers, images: allImages, volumes: volumes,
            networks: networks ?? [NetworkSummary(name: "default", labels: [:], mode: "nat", builtin: true)])
        audit = AuditLog(path: paths.auditFile)
        ownedImages = OwnedImages(path: nil)
        for reference in ownedImageReferences { await ownedImages.add(reference) }
        dispatcher = ToolDispatcher(
            backend: backend, configurationState: configurationState ?? .loaded(configuration), paths: paths, audit: audit,
            ownedImages: ownedImages, deadline: deadline)
    }

    var policy: Policy { Policy(configuration: configuration, paths: paths) }

    func call(_ tool: ToolName, _ arguments: [String: Value] = [:]) async -> ToolOutput {
        await dispatcher.call(name: tool.rawValue, arguments: arguments)
    }

    func remove() {
        try? FileManager.default.removeItem(atPath: base)
    }

    static func owned(_ id: String, status: String = "running") -> ContainerSummary {
        ContainerSummary(id: id, image: "docker.io/library/alpine:latest", status: status, labels: ownedLabels)
    }

    static func foreign(_ id: String, status: String = "running") -> ContainerSummary {
        ContainerSummary(id: id, image: "docker.io/library/redis:7", status: status, labels: [:])
    }
}

extension ToolOutput {
    var refused: Bool { isError == true && text.hasPrefix("Refused by rule") }

    func refused(by rule: Rule) -> Bool { isError == true && text.hasPrefix("Refused by rule \(rule.rawValue):") }
}

/// Calls a throwing policy function and returns the refusal, or nil if it was allowed.
func refusal<T>(_ body: () throws(Refusal) -> T) -> Refusal? {
    do {
        _ = try body()
        return nil
    } catch {
        return error
    }
}
