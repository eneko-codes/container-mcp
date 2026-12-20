public enum ToolName: String, CaseIterable, Sendable {
    case systemStatus = "container_status"
    case containersList = "container_list"
    case containerInspect = "container_inspect"
    case containerLogs = "container_get_logs"
    case containerStats = "container_get_stats"
    case imagesList = "container_list_images"
    case imageInspect = "container_inspect_image"
    case volumesList = "container_list_volumes"
    case networksList = "container_list_networks"
    case diskUsage = "container_get_disk_usage"
    case containerRun = "container_run"
    case containerStart = "container_start"
    case containerStop = "container_stop"
    case containerExec = "container_run_command"
    case imagePull = "container_pull_image"
    case imageBuild = "container_build_image"
    case volumeCreate = "container_create_volume"
    case networkCreate = "container_create_network"
    case systemStart = "container_start_system"
    case containerDelete = "container_delete"
    case imageDelete = "container_delete_image"
    case volumeDelete = "container_delete_volume"
    case networkDelete = "container_delete_network"

    public var isReadOnly: Bool {
        ToolCatalog.readOnlyTools.contains(rawValue)
    }

    var listTool: String {
        switch self {
        case .containerRun, .containerStart, .containerStop, .containerExec, .containerDelete, .containersList,
            .containerInspect, .containerLogs, .containerStats:
            return ToolName.containersList.rawValue
        case .imagePull, .imageBuild, .imageDelete, .imagesList, .imageInspect:
            return ToolName.imagesList.rawValue
        case .volumeCreate, .volumeDelete, .volumesList:
            return ToolName.volumesList.rawValue
        case .networkCreate, .networkDelete, .networksList:
            return ToolName.networksList.rawValue
        case .systemStart, .systemStatus, .diskUsage:
            return ToolName.systemStatus.rawValue
        }
    }
}

public enum ToolCatalog {
    public static let serviceMessageWidth = 1_000

    public static let callDeadline = Duration.seconds(190)
    public static let longestOperationSeconds = 170
    public static let defaultStopTimeoutSeconds = 5
    public static let stopTimeoutRange = 0...longestOperationSeconds

    public static let smallestMemoryMiB = 200
    public static let volumeSizeRange = 1...1_048_576

    public static let offsetRange = 0...10_000_000
    public static let containerLimitRange = 1...20
    public static let defaultContainerLimit = 5
    public static let imageLimitRange = 1...100
    public static let defaultImageLimit = 30
    public static let volumeLimitRange = 1...100
    public static let defaultVolumeLimit = 30
    public static let networkLimitRange = 1...100
    public static let defaultNetworkLimit = 30

    public static let widestRow = 4_000
    public static let omittableRowMembers: Set<String> = ["labels", "mounts", "ports", "addresses", "networks"]

    public static let logLineWidth = 2_000
    public static let defaultLogLimit = 100

    static let reads = Tool.Annotations(
        readOnlyHint: true, destructiveHint: false, idempotentHint: true, openWorldHint: false)

    static let readOnlyTools = Set(tools.filter { $0.annotations.readOnlyHint == true }.map(\.name))

    static func changes(destructive: Bool, idempotent: Bool, openWorld: Bool = false) -> Tool.Annotations {
        Tool.Annotations(
            readOnlyHint: false, destructiveHint: destructive, idempotentHint: idempotent, openWorldHint: openWorld)
    }

    static let offset = Schema.integer(
        "Number of rows to skip.",
        minimum: ToolCatalog.offsetRange.lowerBound, maximum: ToolCatalog.offsetRange.upperBound, default: 0)

    static func limit(_ things: String, range: ClosedRange<Int>, default fallback: Int) -> Value {
        Schema.integer(
            "Number of \(things) to list.",
            minimum: range.lowerBound, maximum: range.upperBound, default: fallback)
    }

    static let platformPattern = #"^[a-z0-9]+/[a-z0-9_]+(/[a-z0-9]+)?$"#

    static let inspectedMembers = Schema.array(
        Schema.string("A top-level member of the description.", maxLength: Schema.longestName),
        "Top-level members of the description to return.",
        maxItems: 64)

    static func wholeRow(_ thing: String) -> [String: Value] {
        [
            "name": Schema.string("Name of one \(thing) to read whole.", maxLength: ContainerName.longestVolumeName),
            "character_offset": Schema.integer("Characters to skip.", minimum: offsetRange.lowerBound, maximum: offsetRange.upperBound, default: 0),
            "max_characters": Schema.integer("Characters to read.", minimum: 1, maximum: ToolStandard.longestResult / 2, default: ToolStandard.usualPage),
        ]
    }

    static let confirm = Schema.boolean(
        "Acknowledges that the person agreed to this exact change.")

    static func expectedName(_ what: String) -> Value {
        Schema.string(
            "The name \(what) has now.",
            maxLength: ImageReference.longestReference)
    }

    public static let tools: [Tool] = [
        Tool(
            name: ToolName.systemStatus.rawValue, title: "Container system status",
            description: "Checks whether the container service runs and how this server is configured.",
            inputSchema: Schema.object([:]), annotations: reads, effect: .read, on: "container service"),
        Tool(
            name: ToolName.containersList.rawValue, title: "List containers",
            description: "Lists the containers of the container service.",
            inputSchema: Schema.object([
                "all": Schema.boolean("Include stopped containers.", default: true),
                "limit": limit("containers", range: ToolCatalog.containerLimitRange, default: ToolCatalog.defaultContainerLimit),
                "offset": offset,
            ]),
            annotations: reads, effect: .read, on: "container"),
        Tool(
            name: ToolName.containerInspect.rawValue, title: "Inspect a container",
            description: "Reads the full description of one container.",
            inputSchema: Schema.object(["id": Schema.containerID, "fields": inspectedMembers], required: ["id"]),
            annotations: reads, effect: .read, on: "container"),
        Tool(
            name: ToolName.containerLogs.rawValue, title: "Container logs",
            description: "Reads the end of one container's output log or boot log.",
            inputSchema: Schema.object(
                [
                    "id": Schema.containerID,
                    "limit": Schema.integer(
                        "Number of lines to read.",
                        minimum: 1, maximum: ToolStandard.longestResult),
                    "offset": Schema.integer(
                        "Lines to skip, counting back from the end of the log.",
                        minimum: ToolCatalog.offsetRange.lowerBound, maximum: ToolCatalog.offsetRange.upperBound, default: 0),
                    "boot": Schema.boolean("Read the VM boot log instead of the container's output.", default: false),
                ], required: ["id"]),
            annotations: reads, effect: .read, on: "container"),
        Tool(
            name: ToolName.containerStats.rawValue, title: "Container statistics",
            description: "Reads one snapshot of the resource use of a running container.",
            inputSchema: Schema.object(["id": Schema.containerID], required: ["id"]),
            annotations: reads, effect: .read, on: "container"),
        Tool(
            name: ToolName.imagesList.rawValue, title: "List images",
            description: "Lists the local images.",
            inputSchema: Schema.object([
                "limit": limit("images", range: ToolCatalog.imageLimitRange, default: ToolCatalog.defaultImageLimit),
                "offset": offset,
            ]), annotations: reads, effect: .read, on: "image"),
        Tool(
            name: ToolName.imageInspect.rawValue, title: "Inspect an image",
            description: "Reads the full description of one local image.",
            inputSchema: Schema.object(
                ["reference": Schema.string("Image reference.", maxLength: ImageReference.longestReference), "fields": inspectedMembers],
                required: ["reference"]),
            annotations: reads, effect: .read, on: "image"),
        Tool(
            name: ToolName.volumesList.rawValue, title: "List volumes",
            description: "Lists the named volumes, or reads one volume whole.",
            inputSchema: Schema.object([
                "limit": limit("volumes", range: ToolCatalog.volumeLimitRange, default: ToolCatalog.defaultVolumeLimit),
                "offset": offset,
            ].merging(wholeRow("volume")) { first, _ in first }), annotations: reads, effect: .read, on: "volume"),
        Tool(
            name: ToolName.networksList.rawValue, title: "List networks",
            description: "Lists the container networks, or reads one network whole.",
            inputSchema: Schema.object([
                "limit": limit("networks", range: ToolCatalog.networkLimitRange, default: ToolCatalog.defaultNetworkLimit),
                "offset": offset,
            ].merging(wholeRow("network")) { first, _ in first }), annotations: reads, effect: .read, on: "network"),
        Tool(
            name: ToolName.diskUsage.rawValue, title: "Disk usage",
            description: "Reads the disk space that images, containers and volumes use.",
            inputSchema: Schema.object([:]), annotations: reads, effect: .read, on: "container service"),

        Tool(
            name: ToolName.containerRun.rawValue, title: "Run a container",
            description: "Creates a Linux container from an image and starts it, pulling the image first when it is not stored locally.",
            inputSchema: Schema.object(
                [
                    "image": Schema.string("Image reference.", maxLength: ImageReference.longestReference),
                    "expected_name": expectedName("the image to run"),
                    "confirm": confirm,
                    "name": Schema.string("Name of the new container, which is also its ID.", pattern: ContainerName.containerPattern, maxLength: ContainerName.longestContainerName),
                    "start": Schema.boolean("Start the container after creating it.", default: true),
                    "command": Schema.arguments,
                    "entrypoint": Schema.string("Replaces the image's entrypoint executable.", maxLength: Schema.longestPath),
                    "env": Schema.environment,
                    "workdir": Schema.string("Absolute working directory inside the container.", maxLength: Schema.longestPath),
                    "user": Schema.string("name, uid, name:group or uid:gid.", maxLength: Schema.longestName),
                    "cpus": Schema.integer("Number of CPUs.", minimum: 1),
                    "memory_mib": Schema.integer("Memory in MiB.", minimum: ToolCatalog.smallestMemoryMiB),
                    "ports": Schema.array(
                        Schema.object(
                            [
                                "host_port": Schema.integer("Port on \(Policy.loopbackAddress).", minimum: Policy.portRange.lowerBound, maximum: Policy.portRange.upperBound),
                                "container_port": Schema.integer("Port inside the container.", minimum: Policy.portRange.lowerBound, maximum: Policy.portRange.upperBound),
                                "protocol": Schema.enumeration("Transport protocol.", ["tcp", "udp"], default: "tcp"),
                            ], required: ["host_port", "container_port"]),
                        "Ports to publish on \(Policy.loopbackAddress).", maxItems: Policy.maximumPorts),
                    "mounts": Schema.array(
                        Schema.object(
                            [
                                "host_path": Schema.string("Absolute host folder to share.", maxLength: Schema.longestPath),
                                "container_path": Schema.string("Absolute path inside the container.", maxLength: Schema.longestPath),
                                "writable": Schema.boolean("Mount read-write.", default: false),
                            ], required: ["host_path", "container_path"]),
                        "Host folders to share.", maxItems: 32),
                    "volumes": Schema.array(
                        Schema.object(
                            [
                                "volume": Schema.string("Name of a volume created by this server.", maxLength: ContainerName.longestVolumeName),
                                "container_path": Schema.string("Absolute path inside the container.", maxLength: Schema.longestPath),
                                "read_only": Schema.boolean("Mount the volume read-only.", default: false),
                            ], required: ["volume", "container_path"]),
                        "Named volumes to mount.", maxItems: 32),
                    "network": Schema.string("Name of the network to attach the container to.", maxLength: ContainerName.longestNetworkName),
                    "read_only_rootfs": Schema.boolean("Mount the container's root filesystem read-only.", default: false),
                    "init": Schema.boolean("Run a minimal init that reaps processes and forwards signals.", default: false),
                ], required: ["image", "expected_name", "confirm", "name"]),
            annotations: changes(destructive: true, idempotent: false, openWorld: true), effect: .run, on: "container"),
        Tool(
            name: ToolName.containerStart.rawValue, title: "Start a container",
            description: "Starts one stopped container.",
            inputSchema: Schema.object(
                ["id": Schema.containerID, "expected_name": expectedName("the container"), "confirm": confirm],
                required: ["id", "expected_name", "confirm"]),
            annotations: changes(destructive: true, idempotent: true, openWorld: true), effect: .run, on: "container"),
        Tool(
            name: ToolName.containerStop.rawValue, title: "Stop a container",
            description: "Stops one running container.",
            inputSchema: Schema.object(
                [
                    "id": Schema.containerID,
                    "expected_name": expectedName("the container"),
                    "confirm": confirm,
                    "timeout_seconds": Schema.integer(
                        "Seconds before the container is killed.",
                        minimum: ToolCatalog.stopTimeoutRange.lowerBound, maximum: ToolCatalog.stopTimeoutRange.upperBound,
                        default: ToolCatalog.defaultStopTimeoutSeconds),
                ],
                required: ["id", "expected_name", "confirm"]),
            annotations: changes(destructive: true, idempotent: true), effect: .update, on: "container"),
        Tool(
            name: ToolName.containerExec.rawValue, title: "Run a command in a container",
            description: "Runs a command, given as an argument array, in one running container.",
            inputSchema: Schema.object(
                [
                    "id": Schema.containerID,
                    "expected_name": expectedName("the container"),
                    "confirm": confirm,
                    "command": Schema.arguments,
                    "env": Schema.environment,
                    "workdir": Schema.string("Absolute working directory inside the container.", maxLength: Schema.longestPath),
                    "user": Schema.string("name, uid, name:group or uid:gid.", maxLength: Schema.longestName),
                    "timeout_seconds": Schema.integer("Seconds before the command is killed.", minimum: 1),
                ], required: ["id", "expected_name", "confirm", "command"]),
            annotations: changes(destructive: true, idempotent: false, openWorld: true), effect: .run, on: "container"),
        Tool(
            name: ToolName.imagePull.rawValue, title: "Pull an image",
            description: "Downloads one image from its registry into the local image store.",
            inputSchema: Schema.object(
                [
                    "reference": Schema.string("Image reference.", maxLength: ImageReference.longestReference),
                    "platform": Schema.string("Platform as os/arch[/variant].", pattern: ToolCatalog.platformPattern, maxLength: 64),
                ], required: ["reference"]),
            annotations: changes(destructive: false, idempotent: true, openWorld: true), effect: .create, on: "image",
            unconfirmedBecause: "It only adds an image to the local store, from a registry the person listed in the extension settings"),
        Tool(
            name: ToolName.imageBuild.rawValue, title: "Build an image",
            description: "Builds one image from a context folder and tags it.",
            inputSchema: Schema.object(
                [
                    "expected_name": expectedName("the image being built"),
                    "confirm": confirm,
                    "context_path": Schema.string("Absolute folder to send to the builder.", maxLength: Schema.longestPath),
                    "tag": Schema.string("Name for the built image.", maxLength: ImageReference.longestReference),
                    "dockerfile": Schema.string("Path of the Dockerfile relative to the context.", maxLength: Schema.longestPath),
                    "build_args": Schema.array(Schema.string("KEY=value.", pattern: Policy.environmentEntryPattern, maxLength: Policy.longestArgument), "Build arguments.", maxItems: 128),
                    "target": Schema.string("Stage to build.", maxLength: Schema.longestName),
                    "no_cache": Schema.boolean("Build without the layer cache.", default: false),
                ], required: ["expected_name", "confirm", "context_path", "tag"]),
            annotations: changes(destructive: true, idempotent: false, openWorld: true), effect: .run, on: "image"),
        Tool(
            name: ToolName.volumeCreate.rawValue, title: "Create a volume",
            description: "Creates one named volume.",
            inputSchema: Schema.object(
                [
                    "name": Schema.string("Volume name.", pattern: ContainerName.volumePattern, maxLength: ContainerName.longestVolumeName),
                    "size_mib": Schema.integer("Size limit in MiB.", minimum: ToolCatalog.volumeSizeRange.lowerBound, maximum: ToolCatalog.volumeSizeRange.upperBound),
                ], required: ["name"]),
            annotations: changes(destructive: false, idempotent: false), effect: .create, on: "volume"),
        Tool(
            name: ToolName.networkCreate.rawValue, title: "Create a network",
            description: "Creates one container network.",
            inputSchema: Schema.object(
                [
                    "name": Schema.string("Network name.", pattern: ContainerName.networkPattern, maxLength: ContainerName.longestNetworkName),
                    "internal": Schema.boolean("Host-only network with no outside access.", default: false),
                    "subnet": Schema.string("IPv4 subnet in CIDR form.", maxLength: 18),
                ], required: ["name"]),
            annotations: changes(destructive: false, idempotent: false), effect: .create, on: "network"),
        Tool(
            name: ToolName.systemStart.rawValue, title: "Start the container service",
            description: "Starts the container service when it is not running.",
            inputSchema: Schema.object(["confirm": confirm], required: ["confirm"]),
            annotations: changes(destructive: false, idempotent: true, openWorld: true), effect: .update, on: "container service"),

        Tool(
            name: ToolName.containerDelete.rawValue, title: "Delete a container",
            description: "Deletes one stopped container and its root filesystem.",
            inputSchema: Schema.object(
                ["id": Schema.containerID, "expected_name": expectedName("the container"), "confirm": confirm],
                required: ["id", "expected_name", "confirm"]),
            annotations: changes(destructive: true, idempotent: false), effect: .delete, on: "container"),
        Tool(
            name: ToolName.imageDelete.rawValue, title: "Delete an image",
            description: "Deletes one image reference.",
            inputSchema: Schema.object(
                [
                    "reference": Schema.string("Image reference.", maxLength: ImageReference.longestReference),
                    "expected_name": expectedName("the image"), "confirm": confirm,
                ], required: ["reference", "expected_name", "confirm"]),
            annotations: changes(destructive: true, idempotent: false), effect: .delete, on: "image"),
        Tool(
            name: ToolName.volumeDelete.rawValue, title: "Delete a volume",
            description: "Deletes one volume and all its data.",
            inputSchema: Schema.object(
                [
                    "name": Schema.string("Volume name.", maxLength: ContainerName.longestVolumeName),
                    "expected_name": expectedName("the volume"), "confirm": confirm,
                ], required: ["name", "expected_name", "confirm"]),
            annotations: changes(destructive: true, idempotent: false), effect: .delete, on: "volume"),
        Tool(
            name: ToolName.networkDelete.rawValue, title: "Delete a network",
            description: "Deletes one network.",
            inputSchema: Schema.object(
                [
                    "name": Schema.string("Network name.", maxLength: ContainerName.longestNetworkName),
                    "expected_name": expectedName("the network"), "confirm": confirm,
                ], required: ["name", "expected_name", "confirm"]),
            annotations: changes(destructive: true, idempotent: false), effect: .delete, on: "network"),
    ]

    static func argumentNames(of tool: ToolName) -> Set<String> {
        Set(tools.first { $0.name == tool.rawValue }?.inputSchema.objectValue?["properties"]?.objectValue?.keys.map { $0 } ?? [])
    }

    static func requiredArguments(of tool: ToolName) -> [String] {
        (tools.first { $0.name == tool.rawValue }?.inputSchema.objectValue?["required"]?.arrayValue ?? []).compactMap(\.stringValue)
    }
}

extension ToolName {
    var consequence: String {
        switch self {
        case .containerRun:
            return "It runs the image's code in its own virtual machine, and a writable mount lets that code change files of this Mac."
        case .containerStart:
            return "It runs the container's stored image code again, with the mounts, ports and networks stored in it."
        case .containerStop:
            return "The container's processes and tmpfs contents are lost; files in mounts and volumes stay."
        case .containerExec:
            return "The command has the container's network and writable mounts, so it can reach the internet and change files of this Mac that the container may write."
        case .imageBuild:
            return "The Dockerfile's RUN steps run with network access in the container tool's shared builder, which is started, or deleted and recreated when its settings differ. Everything in the context folder is sent to the builder except what <Dockerfile>.dockerignore, next to the Dockerfile, lists; a plain .dockerignore is not read."
        case .systemStart:
            return "It registers the container service's launch agent with launchd."
        case .containerDelete, .imageDelete, .volumeDelete, .networkDelete:
            return "It cannot be undone."
        case .systemStatus, .containersList, .containerInspect, .containerLogs, .containerStats, .imagesList, .imageInspect,
            .volumesList, .networksList, .diskUsage, .imagePull, .volumeCreate, .networkCreate:
            return "It changes or runs something."
        }
    }

    var argumentNames: Set<String> { ToolCatalog.argumentNames(of: self) }
}
