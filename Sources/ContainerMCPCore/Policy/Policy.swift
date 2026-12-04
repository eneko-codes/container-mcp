import Foundation

/// The single place where tool input becomes something the backend may act on. Every
/// function is pure: it looks only at its arguments, the configuration and the file system
/// paths it resolves, and either returns an approved specification or throws a `Refusal`.
public struct Policy: Sendable {
    public static let ownershipLabelKey = "container-mcp.managed-by"
    public static let ownershipLabelValue = "container-mcp"
    public static var ownershipLabels: [String: String] { [ownershipLabelKey: ownershipLabelValue] }
    /// Published ports always bind here; no tool input can choose another address.
    public static let loopbackAddress = "127.0.0.1"
    /// The container service refuses more than this many port descriptors.
    static let maximumPorts = 64
    /// Every number a port field takes.
    static let portRange = 1...65_535
    /// The most arguments a command takes, and the longest one, in bytes.
    static let maximumArguments = 256
    static let longestArgument = 16_384
    /// An environment or build-argument key, and the start of an entry the schemas accept.
    static let environmentKeyPattern = "[A-Za-z_][A-Za-z0-9_]*"
    static let environmentEntryPattern = "^\(environmentKeyPattern)="

    public let configuration: Configuration
    public let paths: ServerPaths

    public init(configuration: Configuration, paths: ServerPaths) {
        self.configuration = configuration
        self.paths = paths
    }

    public static func isOwned(_ labels: [String: String]) -> Bool {
        labels[ownershipLabelKey] == ownershipLabelValue
    }

    // MARK: Mounts

    /// Resolves `hostPath` and checks it against the mount allowlist.
    /// Returns the resolved path and whether the mount is read-only.
    public func approveHostPath(
        _ hostPath: String, wantsWritable: Bool, containerApplicationRoot: String?, purpose: String = "mount"
    ) throws(Refusal) -> (resolved: String, readOnly: Bool) {
        guard hostPath.hasPrefix("/") else {
            throw Refusal(.inputInvalid, "\(purpose) path \(ToolStandard.echo(hostPath)) is not absolute", allowed: "absolute host paths")
        }
        guard let resolved = PathResolution.resolveExisting(hostPath) else {
            throw Refusal(.inputInvalid, "\(purpose) path \(ToolStandard.echo(hostPath)) does not exist", allowed: "existing folders")
        }
        let protected = paths.protectedPaths(containerApplicationRoot: containerApplicationRoot)
        let roots = Refusal.list(configuration.mountRoots.map(\.path))
        if resolved == "/" || resolved == PathResolution.resolveAllowingMissing(paths.home) {
            throw Refusal(
                .mountProtected, "\(ToolStandard.echo(hostPath)) resolves to \(ToolStandard.echo(resolved)), which may never be used",
                allowed: "folders inside the mount roots (\(roots)) that are not protected")
        }
        for protectedPath in protected {
            if PathResolution.isSameOrInside(resolved, protectedPath) || PathResolution.isSameOrInside(protectedPath, resolved) {
                throw Refusal(
                    .mountProtected, "\(ToolStandard.echo(hostPath)) resolves to \(ToolStandard.echo(resolved)), which is or contains the protected path \(ToolStandard.echo(protectedPath))",
                    allowed: "folders inside the mount roots (\(roots)) that do not overlap protected paths")
            }
        }
        let matchingRoots = configuration.mountRoots.filter { PathResolution.isSameOrInside(resolved, $0.resolvedPath) }
        guard !matchingRoots.isEmpty else {
            throw Refusal(
                .mountOutsideRoots, "\(ToolStandard.echo(hostPath)) resolves to \(ToolStandard.echo(resolved)), outside every mount root",
                allowed: roots.isEmpty ? "nothing: the configuration lists no mount roots" : "paths inside \(roots)")
        }
        if wantsWritable {
            guard matchingRoots.contains(where: \.writable) else {
                let writableRoots = configuration.mountRoots.filter(\.writable).map(\.path)
                throw Refusal(
                    .mountWritableNotAllowed, "\(ToolStandard.echo(resolved)) is only inside read-only mount roots",
                    allowed: writableRoots.isEmpty
                        ? "read-only mounts: no mount root is marked writable"
                        : "writable mounts inside \(Refusal.list(writableRoots)), or a read-only mount here")
            }
            return (resolved, false)
        }
        return (resolved, true)
    }

    // MARK: Environment and simple fields

    /// Accepts only `KEY=value`. The key-only form would make the container service copy
    /// the value from the server's own environment, which must never reach a container.
    public static func approveEnvironment(_ entries: [String], field: String = "env") throws(Refusal) -> [String] {
        for (index, entry) in entries.enumerated() {
            guard let equals = entry.firstIndex(of: "=") else {
                throw Refusal(
                    .environmentKeyOnly, "\(field)[\(index)] has no \"=\", so its value would come from the host",
                    allowed: "explicit KEY=value entries")
            }
            let key = entry[..<equals]
            guard key.range(of: "^\(environmentKeyPattern)$", options: .regularExpression) != nil else {
                throw Refusal(
                    .environmentInvalid, "\(field)[\(index)] has an invalid key",
                    allowed: "keys made of letters, digits and underscores, not starting with a digit")
            }
            guard !entry.contains("\0") else {
                throw Refusal(.environmentInvalid, "\(field)[\(index)] contains a NUL byte", allowed: "text values")
            }
        }
        return entries
    }

    static func approveContainerPath(_ path: String, field: String) throws(Refusal) {
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        guard path.hasPrefix("/"), path != "/", !components.contains(".."), !path.contains("\0") else {
            throw Refusal(.inputInvalid, "\(field) \(ToolStandard.echo(path)) is not an absolute container path", allowed: "absolute paths such as /data, not / and without ..")
        }
    }

    static func approveUser(_ user: String?) throws(Refusal) {
        guard let user else { return }
        guard user.range(of: #"^[A-Za-z0-9_.-]+(:[A-Za-z0-9_.-]+)?$"#, options: .regularExpression) != nil else {
            throw Refusal(.inputInvalid, "user \(ToolStandard.echo(user)) is not valid", allowed: "name, uid, name:group or uid:gid")
        }
    }

    static func approveArguments(_ arguments: [String], field: String, allowEmpty: Bool) throws(Refusal) {
        if !allowEmpty && arguments.isEmpty {
            throw Refusal(.inputInvalid, "\(field) is empty", allowed: "an array with the executable first")
        }
        guard arguments.count <= maximumArguments, arguments.allSatisfy({ $0.utf8.count <= longestArgument && !$0.contains("\0") }) else {
            throw Refusal(
                .inputInvalid, "\(field) is too long or contains a NUL byte",
                allowed: "up to \(maximumArguments) arguments of up to \(longestArgument) bytes each")
        }
        if let first = arguments.first, first.isEmpty {
            throw Refusal(.inputInvalid, "\(field)[0] is empty", allowed: "an executable name or path")
        }
    }

    // MARK: Images

    /// Checks that pulling `reference` would only contact a listed registry.
    public func approveRegistry(for reference: String, defaultDomain: String) throws(Refusal) {
        guard ImageReference.isWellFormed(reference) else {
            throw Refusal(.inputInvalid, "image reference \(ToolStandard.echo(reference)) is not well formed", allowed: "references such as alpine:3.20 or ghcr.io/owner/name:tag")
        }
        let domain = ImageReference.domain(of: reference, defaultDomain: defaultDomain)
        guard ImageReference.isAllowed(domain: domain, registries: configuration.registries) else {
            throw Refusal(
                .imageRegistry, "\(ToolStandard.echo(reference)) would be fetched from \(ToolStandard.echo(domain)), which is not listed",
                allowed: configuration.registries.isEmpty ? "no registries: the configuration lists none" : "images from \(Refusal.list(configuration.registries))")
        }
    }

    /// An image that is already stored locally can be used without contacting any registry;
    /// one that is not would be pulled, so the registry rule applies.
    func approveImageUse(normalizedReference: String, localImages: Set<String>, defaultDomain: String) throws(Refusal) {
        if localImages.contains(normalizedReference) { return }
        try approveRegistry(for: normalizedReference, defaultDomain: defaultDomain)
    }

    // MARK: Resources

    /// The configured defaults for what the call left out. What it gave has already been
    /// moved into the configured range where the arguments were read.
    func resources(cpus: Int?, memoryMiB: Int?) -> (cpus: Int, memoryMiB: Int) {
        let limits = configuration.resources
        let cpus = cpus ?? limits.defaultCPUs
        return (cpus, memoryMiB ?? limits.defaultMemoryMiB)
    }

    // MARK: container_run

    public struct RunContext: Sendable {
        public var normalizedImage: String
        public var localImages: Set<String>
        public var defaultRegistryDomain: String
        public var infrastructure: InfrastructureImages
        public var existingContainerIDs: Set<String>
        public var volumes: [VolumeSummary]
        public var networks: [NetworkSummary]
        public var containerApplicationRoot: String?

        public init(
            normalizedImage: String, localImages: Set<String>, defaultRegistryDomain: String,
            infrastructure: InfrastructureImages, existingContainerIDs: Set<String>, volumes: [VolumeSummary],
            networks: [NetworkSummary], containerApplicationRoot: String?
        ) {
            self.normalizedImage = normalizedImage
            self.localImages = localImages
            self.defaultRegistryDomain = defaultRegistryDomain
            self.infrastructure = infrastructure
            self.existingContainerIDs = existingContainerIDs
            self.volumes = volumes
            self.networks = networks
            self.containerApplicationRoot = containerApplicationRoot
        }
    }

    public func approveRun(_ input: RunInput, context: RunContext) throws(Refusal) -> RunSpecification {
        guard ContainerName.isValid(input.name) else {
            throw Refusal(.inputInvalid, "container name \(ToolStandard.echo(input.name)) is not valid", allowed: "2 to \(ContainerName.longestContainerName) characters: letters, digits, _ . - , starting with a letter or digit")
        }
        guard !context.existingContainerIDs.contains(input.name) else {
            throw Refusal(.inputInvalid, "a container named \(ToolStandard.echo(input.name)) already exists", allowed: "a name no container uses")
        }
        try approveImageUse(normalizedReference: context.normalizedImage, localImages: context.localImages, defaultDomain: context.defaultRegistryDomain)
        try approveImageUse(normalizedReference: context.infrastructure.initImage, localImages: context.localImages, defaultDomain: context.defaultRegistryDomain)

        try Self.approveArguments(input.command, field: "command", allowEmpty: true)
        if let entrypoint = input.entrypoint {
            try Self.approveArguments([entrypoint], field: "entrypoint", allowEmpty: false)
        }
        let environment = try Self.approveEnvironment(input.environment)
        if let workingDirectory = input.workingDirectory {
            try Self.approveContainerPath(workingDirectory, field: "workdir")
        }
        try Self.approveUser(input.user)
        let resources = resources(cpus: input.cpus, memoryMiB: input.memoryMiB)

        guard input.ports.count <= Self.maximumPorts else {
            throw Refusal(.inputInvalid, "\(input.ports.count) ports requested", allowed: "at most \(Self.maximumPorts) ports")
        }
        var seenPorts: Set<String> = []
        var ports: [RunSpecification.Port] = []
        let range = configuration.hostPorts
        for (index, port) in input.ports.enumerated() {
            guard (range.minimum...range.maximum).contains(port.hostPort) else {
                throw Refusal(.portOutOfRange, "ports[\(index)].host_port \(port.hostPort) is outside the allowed range", allowed: "host ports \(range.minimum) to \(range.maximum), bound to \(Self.loopbackAddress)")
            }
            guard Self.portRange.contains(port.containerPort) else {
                throw Refusal(
                    .inputInvalid, "ports[\(index)].container_port \(port.containerPort) is not a port",
                    allowed: "\(Self.portRange.lowerBound) to \(Self.portRange.upperBound)")
            }
            guard ["tcp", "udp"].contains(port.protocolName) else {
                throw Refusal(.inputInvalid, "ports[\(index)].protocol \(ToolStandard.echo(port.protocolName)) is not supported", allowed: "tcp or udp")
            }
            guard seenPorts.insert("\(port.hostPort)/\(port.protocolName)").inserted else {
                throw Refusal(.portDuplicate, "host port \(port.hostPort)/\(ToolStandard.echo(port.protocolName)) is listed twice", allowed: "each host port once per protocol")
            }
            ports.append(.init(hostAddress: Self.loopbackAddress, hostPort: port.hostPort, containerPort: port.containerPort, protocolName: port.protocolName))
        }

        var destinations: Set<String> = []
        var bindMounts: [RunSpecification.BindMount] = []
        for (index, mount) in input.mounts.enumerated() {
            try Self.approveContainerPath(mount.containerPath, field: "mounts[\(index)].container_path")
            let approved = try approveHostPath(mount.hostPath, wantsWritable: mount.writable, containerApplicationRoot: context.containerApplicationRoot)
            guard destinations.insert(mount.containerPath).inserted else {
                throw Refusal(.inputInvalid, "container path \(ToolStandard.echo(mount.containerPath)) is used twice", allowed: "one mount per container path")
            }
            bindMounts.append(.init(source: approved.resolved, destination: mount.containerPath, readOnly: approved.readOnly))
        }

        var volumeMounts: [RunSpecification.VolumeMount] = []
        for (index, volume) in input.volumes.enumerated() {
            try Self.approveContainerPath(volume.containerPath, field: "volumes[\(index)].container_path")
            guard let existing = context.volumes.first(where: { $0.name == volume.volume }) else {
                throw Refusal(.inputInvalid, "volume \(ToolStandard.echo(volume.volume)) does not exist", allowed: "volumes created with container_create_volume")
            }
            guard Self.isOwned(existing.labels) else {
                throw Refusal(.mountVolumeNotOwned, "volume \(ToolStandard.echo(volume.volume)) was not created by this server", allowed: "volumes created with container_create_volume")
            }
            guard destinations.insert(volume.containerPath).inserted else {
                throw Refusal(.inputInvalid, "container path \(ToolStandard.echo(volume.containerPath)) is used twice", allowed: "one mount per container path")
            }
            volumeMounts.append(.init(volume: volume.volume, destination: volume.containerPath, readOnly: volume.readOnly))
        }

        if let network = input.network {
            guard let existing = context.networks.first(where: { $0.name == network }) else {
                throw Refusal(.inputInvalid, "network \(ToolStandard.echo(network)) does not exist", allowed: "the default network or one created with container_create_network")
            }
            guard existing.builtin || Self.isOwned(existing.labels) else {
                throw Refusal(.networkNotAllowed, "network \(ToolStandard.echo(network)) was not created by this server", allowed: "the default network or one created with container_create_network")
            }
        }

        return RunSpecification(
            name: input.name, image: context.normalizedImage, command: input.command, entrypoint: input.entrypoint,
            environment: environment, workingDirectory: input.workingDirectory, user: input.user,
            cpus: resources.cpus, memoryMiB: resources.memoryMiB, ports: ports, bindMounts: bindMounts,
            volumeMounts: volumeMounts, network: input.network, readOnlyRootFilesystem: input.readOnlyRootFilesystem,
            useInit: input.useInit, start: input.start, labels: Self.ownershipLabels)
    }

    // MARK: Container lifecycle

    public enum LifecycleAction: String, Sendable {
        case read, start, stop, exec, delete
    }

    /// Labels the container tool puts on its own containers, such as the shared builder.
    static let infrastructureLabelKeys = ["com.apple.container.resource.role", "com.apple.container.plugin"]

    public static func isInfrastructure(_ labels: [String: String]) -> Bool {
        infrastructureLabelKeys.contains { labels[$0] != nil }
    }

    /// Every container may be managed except two kinds: those the user listed as protected,
    /// which are not even read, and the container tool's own containers, which may be read
    /// but never changed.
    public static func approveContainerAccess(
        _ action: LifecycleAction, on container: ContainerSummary, protectedContainers: ProtectedContainers
    ) throws(Refusal) {
        if protectedContainers.contains(container.id) {
            switch protectedContainers {
            case .named:
                throw Refusal(
                    .ownershipProtected, "\(ToolStandard.echo(container.id)) is listed as protected in the extension settings",
                    allowed: "containers that are not listed as protected")
            case .all:
                throw Refusal(
                    .ownershipProtected, "the extension's settings cannot be read, so every container counts as protected",
                    allowed: "no container until the user fixes the extension settings")
            }
        }
        if action != .read && isInfrastructure(container.labels) {
            throw Refusal(
                .ownershipInfrastructure, "\(ToolStandard.echo(container.id)) belongs to the container tool itself",
                allowed: "containers that are not the container tool's own")
        }
    }

    public func approveLifecycle(_ action: LifecycleAction, on container: ContainerSummary) throws(Refusal) {
        try Self.approveContainerAccess(action, on: container, protectedContainers: .named(configuration.protectedContainers))
    }

    public func approveExec(_ input: ExecInput, on container: ContainerSummary) throws(Refusal) -> ExecSpecification {
        try approveLifecycle(.exec, on: container)
        guard container.isRunning else {
            throw Refusal(.stateNotRunning, "\(ToolStandard.echo(container.id)) is \(container.status)", allowed: "exec into running containers")
        }
        try Self.approveArguments(input.command, field: "command", allowEmpty: false)
        let environment = try Self.approveEnvironment(input.environment)
        if let workingDirectory = input.workingDirectory {
            try Self.approveContainerPath(workingDirectory, field: "workdir")
        }
        try Self.approveUser(input.user)
        let limits = configuration.effectiveExecLimits
        // A timeout the call gave has already been moved into 1 to the maximum.
        let timeout = input.timeoutSeconds ?? limits.maximumTimeoutSeconds
        return ExecSpecification(
            command: input.command, environment: environment, workingDirectory: input.workingDirectory, user: input.user,
            timeoutSeconds: timeout, maximumOutputBytes: limits.maximumOutputBytes)
    }

    public func approveContainerDelete(_ container: ContainerSummary) throws(Refusal) {
        try approveLifecycle(.delete, on: container)
        guard container.status == "stopped" else {
            throw Refusal(.stateRunning, "\(ToolStandard.echo(container.id)) is \(container.status)", allowed: "deleting stopped containers; stop it first")
        }
    }

    // MARK: Images, volumes and networks

    public func approveImageDelete(normalizedReference: String, ownedImages: Set<String>, infrastructure: InfrastructureImages) throws(Refusal) {
        guard normalizedReference != infrastructure.initImage, normalizedReference != infrastructure.builderImage else {
            throw Refusal(.ownershipImageNotOwned, "\(ToolStandard.echo(normalizedReference)) is an image the container service itself needs", allowed: "images this server pulled or built")
        }
        guard ownedImages.contains(normalizedReference) else {
            throw Refusal(.ownershipImageNotOwned, "\(ToolStandard.echo(normalizedReference)) was not pulled or built by this server", allowed: "images this server pulled or built")
        }
    }

    public func approveVolumeCreate(name: String, sizeMiB: Int?, existing: [VolumeSummary]) throws(Refusal) -> UInt64? {
        guard ContainerName.isValidVolume(name) else {
            throw Refusal(.inputInvalid, "volume name \(ToolStandard.echo(name)) is not valid", allowed: "letters, digits, _ . - , starting with a letter or digit")
        }
        guard !existing.contains(where: { $0.name == name }) else {
            throw Refusal(.inputInvalid, "a volume named \(ToolStandard.echo(name)) already exists", allowed: "a name no volume uses")
        }
        // A size the call gave has already been moved into its range.
        guard let sizeMiB else { return nil }
        return UInt64(sizeMiB) * 1_048_576
    }

    public func approveVolumeDelete(_ volume: VolumeSummary) throws(Refusal) {
        guard Self.isOwned(volume.labels) else {
            throw Refusal(.ownershipUnlabelled, "volume \(ToolStandard.echo(volume.name)) was not created by this server", allowed: "deleting volumes this server created")
        }
    }

    public func approveNetworkCreate(name: String, subnet: String?, existing: [NetworkSummary]) throws(Refusal) {
        guard ContainerName.isValidNetwork(name) else {
            throw Refusal(.inputInvalid, "network name \(ToolStandard.echo(name)) is not valid", allowed: "lowercase letters, digits, . _ - , up to \(ContainerName.longestNetworkName) characters")
        }
        guard !existing.contains(where: { $0.name == name }) else {
            throw Refusal(.inputInvalid, "a network named \(ToolStandard.echo(name)) already exists", allowed: "a name no network uses")
        }
        if let subnet, !Self.isIPv4CIDR(subnet) {
            throw Refusal(.inputInvalid, "subnet \(ToolStandard.echo(subnet)) is not an IPv4 CIDR", allowed: "CIDR such as 192.168.100.0/24")
        }
    }

    /// Four octets of 0 to 255 and a prefix length of 0 to 32, such as 192.168.100.0/24.
    static func isIPv4CIDR(_ text: String) -> Bool {
        func number(_ digits: Substring, atMost largest: Int) -> Bool {
            guard (1...3).contains(digits.count), digits.allSatisfy({ ("0"..."9").contains($0) }), let value = Int(digits) else { return false }
            return value <= largest
        }
        let parts = text.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, number(parts[1], atMost: 32) else { return false }
        let octets = parts[0].split(separator: ".", omittingEmptySubsequences: false)
        return octets.count == 4 && octets.allSatisfy { number($0, atMost: 255) }
    }

    public func approveNetworkDelete(_ network: NetworkSummary) throws(Refusal) {
        guard !network.builtin else {
            throw Refusal(.ownershipUnlabelled, "network \(ToolStandard.echo(network.name)) is the service's built-in network", allowed: "deleting networks this server created")
        }
        guard Self.isOwned(network.labels) else {
            throw Refusal(.ownershipUnlabelled, "network \(ToolStandard.echo(network.name)) was not created by this server", allowed: "deleting networks this server created")
        }
    }

    // MARK: container_build_image

    public struct BuildContext: Sendable {
        public var normalizedTag: String
        public var localImages: Set<String>
        public var ownedImages: Set<String>
        public var defaultRegistryDomain: String
        public var infrastructure: InfrastructureImages
        public var containerApplicationRoot: String?
        public init(
            normalizedTag: String, localImages: Set<String>, ownedImages: Set<String>, defaultRegistryDomain: String,
            infrastructure: InfrastructureImages, containerApplicationRoot: String?
        ) {
            self.normalizedTag = normalizedTag
            self.localImages = localImages
            self.ownedImages = ownedImages
            self.defaultRegistryDomain = defaultRegistryDomain
            self.infrastructure = infrastructure
            self.containerApplicationRoot = containerApplicationRoot
        }
    }

    /// BuildKit refuses Dockerfiles from 16 KiB up in container 1.7.1 (apple/container#735).
    static let maximumDockerfileBytes = 16 * 1024
    /// The ignore file travels to BuildKit as one metadata value, so it is kept as small.
    static let maximumIgnoreFileBytes = 16 * 1024
    /// A build argument that makes BuildKit fetch a frontend image of the caller's choosing.
    static let frontendArgument = "BUILDKIT_SYNTAX"

    /// At most `limit` bytes of a file the build sends, so that a huge file is never loaded
    /// whole. A result of `limit` bytes means the file is at least that long.
    static func readCapped(_ path: String, named name: String, limit: Int) throws(Refusal) -> Data {
        do {
            let handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
            defer { try? handle.close() }
            return try handle.read(upToCount: limit) ?? Data()
        } catch {
            throw Refusal(.buildContext, "\(ToolStandard.echo(name)) cannot be read", allowed: "a readable file")
        }
    }

    public func approveBuild(_ input: BuildInput, context: BuildContext) throws(Refusal) -> BuildSpecification {
        let contextDirectory: String
        do {
            contextDirectory = try approveHostPath(input.contextPath, wantsWritable: false, containerApplicationRoot: context.containerApplicationRoot, purpose: "build context").resolved
        } catch {
            throw Refusal(.buildContext, error.reason, allowed: error.allowed)
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: contextDirectory, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw Refusal(.buildContext, "\(ToolStandard.echo(input.contextPath)) is not a folder", allowed: "a folder inside the mount roots")
        }

        let relative = input.dockerfile ?? "Dockerfile"
        guard !relative.hasPrefix("/") else {
            throw Refusal(.buildContext, "dockerfile \(ToolStandard.echo(relative)) is absolute", allowed: "a path relative to the build context")
        }
        guard let dockerfile = PathResolution.resolveExisting(contextDirectory + "/" + relative) else {
            throw Refusal(.buildContext, "dockerfile \(ToolStandard.echo(relative)) does not exist in the context", allowed: "a Dockerfile inside the build context")
        }
        guard PathResolution.isSameOrInside(dockerfile, contextDirectory), dockerfile != contextDirectory else {
            throw Refusal(.buildContext, "dockerfile \(ToolStandard.echo(relative)) resolves outside the build context", allowed: "a Dockerfile inside the build context")
        }
        let contents = try Self.readCapped(dockerfile, named: relative, limit: Self.maximumDockerfileBytes)
        guard contents.count < Self.maximumDockerfileBytes else {
            throw Refusal(
                .inputInvalid, "the Dockerfile is \(Self.maximumDockerfileBytes) bytes or more",
                allowed: "Dockerfiles under \(Self.maximumDockerfileBytes / 1024) KiB (a limit of container 1.7.1)")
        }
        // Like the container tool, the ignore patterns come from the Dockerfile's name plus
        // `.dockerignore`. That file must lie inside the context like the Dockerfile.
        let ignoreName = relative + ".dockerignore"
        var ignorePatterns: Data?
        if let ignoreFile = PathResolution.resolveExisting(contextDirectory + "/" + ignoreName) {
            guard PathResolution.isSameOrInside(ignoreFile, contextDirectory), ignoreFile != contextDirectory else {
                throw Refusal(.buildContext, "\(ToolStandard.echo(ignoreName)) resolves outside the build context", allowed: "an ignore file inside the build context")
            }
            let patterns = try Self.readCapped(ignoreFile, named: ignoreName, limit: Self.maximumIgnoreFileBytes)
            guard patterns.count < Self.maximumIgnoreFileBytes else {
                throw Refusal(
                    .inputInvalid, "\(ToolStandard.echo(ignoreName)) is \(Self.maximumIgnoreFileBytes) bytes or more",
                    allowed: "ignore files under \(Self.maximumIgnoreFileBytes / 1024) KiB")
            }
            ignorePatterns = patterns
        }
        guard let text = String(data: contents, encoding: .utf8) else {
            throw Refusal(.inputInvalid, "the Dockerfile is not UTF-8 text", allowed: "UTF-8 Dockerfiles")
        }

        let scan: DockerfileScanner.Result
        do {
            scan = try DockerfileScanner.scan(text)
        } catch {
            guard case .variableReference(let reference) = error else { preconditionFailure("unhandled scan problem") }
            throw Refusal(.imageRegistry, "the Dockerfile refers to the image \(ToolStandard.echo(reference)) through a variable, so its registry cannot be checked", allowed: "literal image references from \(Refusal.list(configuration.registries))")
        }
        for image in scan.externalImages {
            try approveRegistry(for: image, defaultDomain: context.defaultRegistryDomain)
        }
        try approveImageUse(normalizedReference: context.infrastructure.builderImage, localImages: context.localImages, defaultDomain: context.defaultRegistryDomain)
        try approveImageUse(normalizedReference: context.infrastructure.initImage, localImages: context.localImages, defaultDomain: context.defaultRegistryDomain)

        guard ImageReference.isWellFormed(input.tag) else {
            throw Refusal(.inputInvalid, "tag \(ToolStandard.echo(input.tag)) is not a valid image reference", allowed: "references such as demo:1")
        }
        if context.localImages.contains(context.normalizedTag) && !context.ownedImages.contains(context.normalizedTag) {
            throw Refusal(.ownershipImageTagTaken, "\(ToolStandard.echo(context.normalizedTag)) already names an image this server did not create", allowed: "a new tag, or a tag of an image this server built or pulled")
        }
        let buildArguments = try Self.approveEnvironment(input.buildArguments, field: "build_args")
        // Its value names an image that BuildKit fetches outside the registry rule; the refusal
        // names the key only, never the value.
        if buildArguments.contains(where: { $0.hasPrefix(Self.frontendArgument + "=") }) {
            throw Refusal(
                .imageRegistry, "build_args sets \(Self.frontendArgument), which chooses a frontend image the registry rule cannot check",
                allowed: "a # syntax= line in the Dockerfile naming an image from \(Refusal.list(configuration.registries))")
        }
        if let target = input.target, target.range(of: #"^[A-Za-z0-9][A-Za-z0-9_.-]*$"#, options: .regularExpression) == nil {
            throw Refusal(.inputInvalid, "target \(ToolStandard.echo(target)) is not a stage name", allowed: "a stage name from the Dockerfile")
        }
        return BuildSpecification(
            contextDirectory: contextDirectory, dockerfile: dockerfile, dockerfileContents: contents, ignorePatterns: ignorePatterns,
            tag: context.normalizedTag,
            buildArguments: buildArguments, target: input.target, noCache: input.noCache, labels: Self.ownershipLabels)
    }
}
