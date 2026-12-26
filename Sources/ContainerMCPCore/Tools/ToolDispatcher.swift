import Foundation

public actor ToolDispatcher {
    private let backend: any ContainerBackend
    private let configurationState: ConfigurationState
    private let paths: ServerPaths
    private let ownedImages: OwnedImages

    static let readOnlyLogLimits = Configuration.LogLimits(maximumLines: 200, maximumBytes: 65_536).effective

    private let deadline: Duration

    public init(
        backend: any ContainerBackend, configurationState: ConfigurationState, paths: ServerPaths,
        ownedImages: OwnedImages, deadline: Duration = ToolCatalog.callDeadline
    ) {
        self.backend = backend
        self.configurationState = configurationState
        self.paths = paths
        self.ownedImages = ownedImages
        self.deadline = deadline
    }

    struct BackendFailure: Error {
        let message: String
    }

    struct Output {
        var text: String
        var objects: [TouchedObject]
        var count: Int?

        init(text: String, objects: [TouchedObject], count: Int? = nil) {
            self.text = text
            self.objects = objects
            self.count = count
        }
    }

    public func call(name: String, arguments: [String: Value]?, progress: ProgressSink = .none) async -> ToolOutput {
        guard let tool = ToolName(rawValue: name) else {
            return ToolOutput(
                failure: "ToolDispatcher.unknownTool", text: "'\(ToolStandard.echo(name))' is not a tool of this server.")
        }
        let named = Self.namedObjects(tool, arguments)
        let trail = FinderAlias.Trail()
        let output =
            await FinderAlias.$trail.withValue(trail) {
                await ToolStandard.$noticesAddedLater.withValue({ trail.notices }) {
                    await Deadline.run(within: deadline) {
                        await self.complete(tool, arguments: arguments, progress: progress, named: named)
                    }
                }
            }
            ?? ToolOutput(
                failure: "ToolDispatcher.timedOut",
                text: Self.timeoutMessage(tool, seconds: Int(deadline.components.seconds)), objects: named)
        return Self.saying(trail.notices, output)
    }

    static func saying(_ notices: [String], _ output: ToolOutput) -> ToolOutput {
        guard !notices.isEmpty, case .text(let text)? = output.content.first else { return output }
        var said = output
        said.content[0] = .text(ToolStandard.withNotices(notices, text))
        return said
    }

    private func complete(
        _ tool: ToolName, arguments: [String: Value]?, progress: ProgressSink, named: [TouchedObject]
    ) async -> ToolOutput {
        do {
            let output = try await run(tool, arguments: arguments, progress: progress)
            return ToolOutput(text: output.text, objects: output.objects, count: output.count)
        } catch let refusal as Refusal {
            return ToolOutput(failure: "Refusal.\(refusal.rule.rawValue)", text: refusal.description, objects: named)
        } catch let failure as BackendFailure {
            return ToolOutput(
                failure: "BackendFailure",
                text: "The container service reported an error: \(Self.clipped(failure.message))", objects: named)
        } catch {
            return ToolOutput(
                failure: Self.kind(of: error),
                text: "The container service reported an error: \(Self.clipped(String(describing: error)))", objects: named)
        }
    }

    static func kind(of error: Error) -> String {
        if Mirror(reflecting: error).displayStyle == .enum {
            return "\(type(of: error)).\(String(describing: error).prefix { $0 != "(" })"
        }
        let bridged = error as NSError
        return "\(bridged.domain)#\(bridged.code)"
    }

    static func clipped(_ message: String) -> String {
        message.count > ToolCatalog.serviceMessageWidth ? String(message.prefix(ToolCatalog.serviceMessageWidth)) + "…" : message
    }

    static func timeoutMessage(_ tool: ToolName, seconds: Int) -> String {
        let head = "The call did not finish within \(seconds) seconds and was abandoned."
        if tool.isReadOnly {
            return "\(head) This tool only reads, so nothing was changed. Try again; container_status says whether the container service answers."
        }
        return "\(head) The change may still have been made: look with \(tool.listTool) before trying again."
    }

    static func namedObjects(_ tool: ToolName, _ raw: [String: Value]?) -> [TouchedObject] {
        func text(_ key: String) -> String? {
            raw?[key]?.stringValue.map { String($0.prefix(ContainerName.longestContainerName)) }
        }
        switch tool {
        case .containerRun:
            return [text("name"), text("image")].compactMap { $0 }.map { TouchedObject(name: $0, identifier: $0) }
        case .containerInspect, .containerLogs, .containerStats, .containerStart, .containerStop, .containerExec, .containerDelete:
            return text("id").map { [TouchedObject(name: $0, identifier: $0)] } ?? []
        case .imageInspect, .imageDelete, .imagePull:
            return text("reference").map { [TouchedObject(name: $0)] } ?? []
        case .imageBuild:
            return text("tag").map { [TouchedObject(name: $0)] } ?? []
        case .volumeCreate, .volumeDelete, .networkCreate, .networkDelete:
            return text("name").map { [TouchedObject(name: $0, identifier: $0)] } ?? []
        case .systemStatus, .systemStart, .diskUsage, .containersList, .imagesList, .volumesList, .networksList:
            return []
        }
    }

    static func object(_ container: ContainerSummary) -> TouchedObject {
        TouchedObject(name: container.id, identifier: container.id)
    }

    static func object(_ image: ImageSummary) -> TouchedObject {
        TouchedObject(name: image.reference, identifier: image.digest)
    }

    static func verifyName(expected: String, present: String, kind: String) throws(Refusal) {
        func plain(_ text: String) -> String { text.trimmingCharacters(in: .whitespaces).lowercased() }
        guard plain(expected) == plain(present) else {
            throw Refusal(
                .nameMismatch,
                "the \(kind) is named \(ToolStandard.echo(present)), not \(ToolStandard.echo(expected)); nothing was changed",
                allowed: "expected_name \(ToolStandard.echo(present)), or the identifier of the \(kind) the caller meant")
        }
    }

    static func receipt(_ sentence: String, notices: [String], _ details: Any) -> String {
        ToolStandard.withNotices(notices + [sentence], render(details))
    }

    private func requireConfiguration() throws(Refusal) -> Policy {
        switch configurationState {
        case .loaded(let configuration):
            return Policy(configuration: configuration, paths: paths)
        case .missing:
            throw Refusal(.configurationMissing, "the server was started without policy settings, so only read tools work", allowed: "read tools; write tools when the server runs as the Apple container extension")
        case .writeToolsDisabled:
            throw Refusal(.configurationWriteToolsOff, "write tools are switched off in the extension's settings", allowed: "read tools; write tools once the user turns on \"Allow write tools\" in the extension settings")
        case .invalid(let problem, _):
            throw Refusal(.configurationInvalid, "the extension's settings are invalid (\(Self.clipped(problem))), so only read tools work", allowed: "read tools; write tools once the user fixes the extension settings")
        }
    }

    private func requireMatchingService() async throws -> SystemStatus {
        let status = try await backend.systemStatus()
        guard status.running else {
            throw BackendFailure(message: "the container service is not running; container_start_system starts it")
        }
        guard status.versionMatches else {
            throw Refusal(
                .serviceVersionMismatch,
                "the container service is version \(status.serviceVersion ?? "unknown") but this server was built for \(status.expectedServiceVersion)",
                allowed: "container_status only, until the server is rebuilt for the installed container release")
        }
        return status
    }

    private func run(_ tool: ToolName, arguments: [String: Value]?, progress: ProgressSink) async throws -> Output {
        try Schema.validate(arguments, for: tool)
        let arguments = try Arguments(arguments, allowed: tool.argumentNames)
        let policy = tool.isReadOnly || tool == .systemStatus ? nil : try requireConfiguration()
        for name in ToolCatalog.requiredArguments(of: tool) where name != "confirm" && !arguments.wasGiven(name) {
            throw Refusal(.inputInvalid, "\(name) is required", allowed: "the arguments in the tool's input schema")
        }
        if ToolCatalog.requiredArguments(of: tool).contains("confirm") {
            try arguments.requireConfirmation(consequence: tool.consequence)
        }

        switch tool {
        case .systemStatus:
            return try await systemStatus()
        case .systemStart:
            return try await systemStart(policy: policy!, arguments: arguments, progress: progress)
        default:
            break
        }

        let status = try await requireMatchingService()

        switch tool {
        case .systemStatus, .systemStart:
            preconditionFailure("handled above")
        case .containersList:
            let all = try arguments.boolean("all", default: true)
            var containers = try await backend.listContainers()
            if !all { containers = containers.filter(\.isRunning) }
            let protected = configurationState.protectedContainers
            let sorted = containers.sorted { $0.id < $1.id }
            let items = try sorted.map { container -> [String: Any] in
                if protected.contains(container.id) {
                    return ["id": container.id, "status": container.status, "protected": true]
                }
                var item = try Self.jsonFields(container)
                item["owned"] = Policy.isOwned(container.labels)
                item["protected"] = false
                item["infrastructure"] = Policy.isInfrastructure(container.labels)
                return item
            }
            return try Self.listing(
                arguments, key: "containers", things: "containers", rows: items, objects: sorted.map(Self.object),
                defaultLimit: ToolCatalog.defaultContainerLimit, limits: ToolCatalog.containerLimitRange, narrow: true, narrowWith: ToolName.containerInspect.rawValue)
        case .containerInspect:
            let id = try arguments.requiredString("id")
            let container = try await findContainer(id)
            try Policy.approveContainerAccess(.read, on: container, protectedContainers: configurationState.protectedContainers)
            let detail = try await backend.inspectContainer(id: id)
            let description = try Self.serviceJSON(detail.redactedJSON, of: "the container")
            let text = try Self.inspection(
                arguments, label: "the description of \(ToolStandard.echo(id))",
                wrapper: ["owned": Policy.isOwned(detail.summary.labels)], memberKey: "container", description: description)
            return Output(text: text, objects: [Self.object(container)])
        case .containerLogs:
            let id = try arguments.requiredString("id")
            let boot = try arguments.boolean("boot", default: false)
            let limits = configurationState.readableSettings?.effectiveLogLimits ?? Self.readOnlyLogLimits
            let (limit, offset) = try arguments.page(
                defaultLimit: min(ToolCatalog.defaultLogLimit, limits.maximumLines), limits: 1...limits.maximumLines)
            let container = try await findContainer(id)
            try Policy.approveContainerAccess(.read, on: container, protectedContainers: configurationState.protectedContainers)
            let source = try await backend.log(id: id, boot: boot)
            let bytes = arguments.wasGiven("limit") ? limits.maximumBytes : min(limits.maximumBytes, ToolStandard.usualPage)
            return try Self.logPage(
                arguments, container: container, boot: boot, source: source, limit: limit, offset: offset, maximumBytes: bytes)
        case .containerStats:
            let id = try arguments.requiredString("id")
            let container = try await findContainer(id)
            try Policy.approveContainerAccess(.read, on: container, protectedContainers: configurationState.protectedContainers)
            guard container.isRunning else {
                throw Refusal(.stateNotRunning, "\(id) is \(container.status)", allowed: "statistics of running containers")
            }
            let stats = try await backend.stats(id: id)
            return Output(text: Self.render(try Self.jsonObject(stats)), objects: [Self.object(container)])
        case .imagesList:
            let page = try arguments.page(defaultLimit: ToolCatalog.defaultImageLimit, limits: ToolCatalog.imageLimitRange)
            let images = try await backend.listImages().sorted { ($0.reference, $0.digest) < ($1.reference, $1.digest) }
            let owned = await ownedImages.all
            let infrastructure = try await backend.infrastructureImages()
            let shown = images.indices.dropFirst(page.offset).prefix(page.limit)
            var unreadable = 0
            var items: [[String: Any]] = []
            for (position, image) in images.enumerated() {
                var item = try Self.jsonFields(image)
                item["owned"] = owned.contains(image.reference)
                item["infrastructure"] = image.reference == infrastructure.initImage || image.reference == infrastructure.builderImage
                if shown.contains(position) {
                    do {
                        item["sizeBytes"] = try await backend.imageSize(reference: image.reference)
                    } catch {
                        item["sizeBytes"] = "unknown"
                        unreadable += 1
                    }
                }
                items.append(item)
            }
            let sizeNotice = unreadable == 0
                ? [] : ["The container service could not read the size of \(unreadable) image\(unreadable == 1 ? "" : "s") on this page; sizeBytes says unknown there."]
            return Self.listing(
                arguments, key: "images", things: "images", rows: items, objects: images.map(Self.object), page: page,
                notices: sizeNotice)
        case .imageInspect:
            let reference = try arguments.requiredString("reference")
            guard ImageReference.isWellFormed(reference) else {
                throw Refusal(.inputInvalid, "image reference \(ToolStandard.echo(reference)) is not well formed", allowed: "references such as alpine:3.20")
            }
            let detail = try await backend.inspectImage(reference: reference)
            let description = try Self.serviceJSON(detail.json, of: "the image")
            let owned = await ownedImages.all.contains(detail.summary.reference)
            let text = try Self.inspection(
                arguments, label: "the description of \(ToolStandard.echo(detail.summary.reference))",
                wrapper: ["owned": owned], memberKey: "image", description: description)
            return Output(text: text, objects: [Self.object(detail.summary)])
        case .volumesList:
            let volumes = try await backend.listVolumes().sorted { $0.name < $1.name }
            if arguments.wasGiven("name") {
                try arguments.requireOnlyWhole("name")
                let name = try arguments.requiredString("name")
                guard let volume = volumes.first(where: { $0.name == name }) else {
                    throw Refusal(.notFound, "no volume is named \(ToolStandard.echo(name))", allowed: "names as container_list_volumes shows them")
                }
                var row = try Self.jsonFields(volume)
                row["owned"] = Policy.isOwned(volume.labels)
                return try Self.wholeRow(arguments, row: row, label: "Volume \(volume.name):", object: TouchedObject(name: volume.name, identifier: volume.name))
            }
            let items = try volumes.map { volume -> [String: Any] in
                var item = try Self.jsonFields(volume)
                item["owned"] = Policy.isOwned(volume.labels)
                return item
            }
            return try Self.listing(
                arguments, key: "volumes", things: "volumes", rows: items,
                objects: volumes.map { TouchedObject(name: $0.name, identifier: $0.name) },
                defaultLimit: ToolCatalog.defaultVolumeLimit, limits: ToolCatalog.volumeLimitRange, narrow: true,
                narrowWith: "\(ToolName.volumesList.rawValue) (argument name)")
        case .networksList:
            let networks = try await backend.listNetworks().sorted { $0.name < $1.name }
            if arguments.wasGiven("name") {
                try arguments.requireOnlyWhole("name")
                let name = try arguments.requiredString("name")
                guard let network = networks.first(where: { $0.name == name }) else {
                    throw Refusal(.notFound, "no network is named \(ToolStandard.echo(name))", allowed: "names as container_list_networks shows them")
                }
                var row = try Self.jsonFields(network)
                row["owned"] = Policy.isOwned(network.labels)
                return try Self.wholeRow(arguments, row: row, label: "Network \(network.name):", object: TouchedObject(name: network.name, identifier: network.name))
            }
            let items = try networks.map { network -> [String: Any] in
                var item = try Self.jsonFields(network)
                item["owned"] = Policy.isOwned(network.labels)
                return item
            }
            return try Self.listing(
                arguments, key: "networks", things: "networks", rows: items,
                objects: networks.map { TouchedObject(name: $0.name, identifier: $0.name) },
                defaultLimit: ToolCatalog.defaultNetworkLimit, limits: ToolCatalog.networkLimitRange, narrow: true,
                narrowWith: "\(ToolName.networksList.rawValue) (argument name)")
        case .diskUsage:
            let usage = try await backend.diskUsage()
            return Output(text: Self.render(try Self.jsonObject(usage)), objects: [])

        case .containerRun:
            return try await containerRun(arguments, policy: policy!, status: status, progress: progress)
        case .containerStart:
            let expected = try arguments.requiredExpectedName()
            let container = try await findContainer(try arguments.requiredString("id"))
            try Self.verifyName(expected: expected, present: container.id, kind: "container")
            let context = Policy.StartContext(
                volumes: try await backend.listVolumes(), networks: try await backend.listNetworks(),
                containerApplicationRoot: status.applicationRoot)
            try policy!.approveStart(container, context: context)
            if container.isRunning {
                return Output(
                    text: Self.receipt(
                        "Container \(container.id) was already running; nothing was changed.", notices: arguments.notices,
                        ["id": container.id, "status": "running", "changed": false]),
                    objects: [Self.object(container)])
            }
            try await backend.startContainer(id: container.id)
            let after = try await findContainer(container.id)
            return Output(
                text: Self.receipt(
                    "Started container \(container.id) (id \(container.id)). Status read back afterwards: \(after.status).",
                    notices: arguments.notices, ["id": container.id, "status": after.status, "changed": true]),
                objects: [Self.object(after)])
        case .containerStop:
            let expected = try arguments.requiredExpectedName()
            let container = try await findContainer(try arguments.requiredString("id"))
            try Self.verifyName(expected: expected, present: container.id, kind: "container")
            try policy!.approveLifecycle(.stop, on: container)
            let timeout = try arguments.quantity(
                "timeout_seconds", default: ToolCatalog.defaultStopTimeoutSeconds, in: ToolCatalog.stopTimeoutRange)
            if container.status == "stopped" {
                return Output(
                    text: Self.receipt(
                        "Container \(container.id) was already stopped; nothing was changed.", notices: arguments.notices,
                        ["id": container.id, "status": "stopped", "changed": false]),
                    objects: [Self.object(container)])
            }
            try await backend.stopContainer(id: container.id, timeoutSeconds: timeout)
            let after = try await findContainer(container.id)
            return Output(
                text: Self.receipt(
                    "Stopped container \(container.id) (id \(container.id)). Status read back afterwards: \(after.status).",
                    notices: arguments.notices, ["id": container.id, "status": after.status, "changed": true]),
                objects: [Self.object(after)])
        case .containerExec:
            let expected = try arguments.requiredExpectedName()
            let limits = policy!.configuration.effectiveExecLimits
            let input = ExecInput(
                id: try arguments.requiredString("id"), command: try arguments.stringArray("command"),
                environment: try arguments.stringArray("env"), workingDirectory: try arguments.string("workdir"),
                user: try arguments.string("user"),
                timeoutSeconds: try arguments.optionalQuantity("timeout_seconds", in: 1...limits.maximumTimeoutSeconds))
            let container = try await findContainer(input.id)
            try Self.verifyName(expected: expected, present: container.id, kind: "container")
            let specification = try policy!.approveExec(input, on: container)
            let result = try await backend.exec(id: container.id, specification: specification)
            return Self.execResult(
                result, container: container, notices: arguments.notices, timeoutSeconds: specification.timeoutSeconds)
        case .imagePull:
            let reference = try arguments.requiredString("reference")
            let platform = try arguments.string("platform")
            if let platform, platform.range(of: ToolCatalog.platformPattern, options: .regularExpression) == nil {
                throw Refusal(.inputInvalid, "platform \(ToolStandard.echo(platform)) is not os/arch[/variant]", allowed: "values such as linux/arm64")
            }
            try policy!.approveRegistry(for: reference, defaultDomain: try Self.registryDomain(status))
            let normalized = try await backend.normalizeImageReference(reference)
            let wasPresent = try await backend.listImages().contains { $0.reference == normalized }
            let image = try await Self.withTimeout(seconds: policy!.configuration.effectivePullTimeoutSeconds, operation: "pull", look: .imagesList) {
                try await self.backend.pullImage(reference: reference, platform: platform, progress: progress)
            }
            if !wasPresent { await ownedImages.add(image.reference) }
            let owned = await ownedImages.all.contains(image.reference)
            var object = try Self.jsonFields(image)
            object["owned"] = owned
            return Output(
                text: Self.receipt(
                    "Pulled image \(image.reference) (digest \(image.digest)).", notices: arguments.notices, object),
                objects: [Self.object(image)])
        case .imageBuild:
            return try await imageBuild(arguments, policy: policy!, status: status, progress: progress)
        case .volumeCreate:
            let name = try arguments.requiredString("name")
            let size = try policy!.approveVolumeCreate(
                name: name, sizeMiB: try arguments.optionalQuantity("size_mib", in: ToolCatalog.volumeSizeRange), existing: try await backend.listVolumes())
            let volume = try await backend.createVolume(name: name, sizeBytes: size, labels: Policy.ownershipLabels)
            return Output(
                text: Self.receipt("Created volume \(volume.name).", notices: arguments.notices, try Self.jsonObject(volume)),
                objects: [TouchedObject(name: volume.name, identifier: volume.name)])
        case .networkCreate:
            let name = try arguments.requiredString("name")
            let subnet = try arguments.string("subnet")
            try policy!.approveNetworkCreate(name: name, subnet: subnet, existing: try await backend.listNetworks())
            let network = try await backend.createNetwork(
                name: name, hostOnly: try arguments.boolean("internal", default: false), subnet: subnet, labels: Policy.ownershipLabels)
            return Output(
                text: Self.receipt("Created network \(network.name).", notices: arguments.notices, try Self.jsonObject(network)),
                objects: [TouchedObject(name: network.name, identifier: network.name)])

        case .containerDelete:
            let expected = try arguments.requiredExpectedName()
            let container = try await findContainer(try arguments.requiredString("id"))
            try Self.verifyName(expected: expected, present: container.id, kind: "container")
            try policy!.approveContainerDelete(container)
            try await backend.deleteContainer(id: container.id)
            let stillListed = try await backend.listContainers().contains { $0.id == container.id }
            return Output(
                text: Self.receipt(
                    stillListed
                        ? "Asked the service to delete container \(container.id), but it is still listed."
                        : "Deleted container \(container.id) (id \(container.id)); it no longer appears in container_list.",
                    notices: arguments.notices, ["id": container.id, "deleted": !stillListed]),
                objects: [Self.object(container)])
        case .imageDelete:
            let expected = try arguments.requiredExpectedName()
            let reference = try arguments.requiredString("reference")
            guard ImageReference.isWellFormed(reference) else {
                throw Refusal(.inputInvalid, "image reference \(ToolStandard.echo(reference)) is not well formed", allowed: "references such as alpine:3.20")
            }
            let normalized = try await backend.normalizeImageReference(reference)
            guard let image = try await backend.listImages().first(where: { $0.reference == normalized }) else {
                throw Refusal(.notFound, "no image is named \(ToolStandard.echo(normalized))", allowed: "references as container_list_images shows them")
            }
            try Self.verifyName(expected: try await backend.normalizeImageReference(expected), present: image.reference, kind: "image")
            try policy!.approveImageDelete(
                normalizedReference: normalized, ownedImages: await ownedImages.all, infrastructure: try await backend.infrastructureImages())
            try await backend.deleteImage(reference: normalized)
            await ownedImages.remove(normalized)
            let stillListed = try await backend.listImages().contains { $0.reference == normalized }
            return Output(
                text: Self.receipt(
                    stillListed
                        ? "Asked the service to delete image \(normalized), but it is still listed."
                        : "Deleted image \(normalized) (digest \(image.digest)); it no longer appears in container_list_images.",
                    notices: arguments.notices, ["reference": normalized, "deleted": !stillListed]),
                objects: [Self.object(image)])
        case .volumeDelete:
            let expected = try arguments.requiredExpectedName()
            let name = try arguments.requiredString("name")
            guard let volume = try await backend.listVolumes().first(where: { $0.name == name }) else {
                throw Refusal(.notFound, "no volume is named \(ToolStandard.echo(name))", allowed: "names as container_list_volumes shows them")
            }
            try Self.verifyName(expected: expected, present: volume.name, kind: "volume")
            try policy!.approveVolumeDelete(volume)
            try await backend.deleteVolume(name: name)
            let stillListed = try await backend.listVolumes().contains { $0.name == name }
            return Output(
                text: Self.receipt(
                    stillListed
                        ? "Asked the service to delete volume \(name), but it is still listed."
                        : "Deleted volume \(name); it no longer appears in container_list_volumes.",
                    notices: arguments.notices, ["name": name, "deleted": !stillListed]),
                objects: [TouchedObject(name: name, identifier: name)])
        case .networkDelete:
            let expected = try arguments.requiredExpectedName()
            let name = try arguments.requiredString("name")
            guard let network = try await backend.listNetworks().first(where: { $0.name == name }) else {
                throw Refusal(.notFound, "no network is named \(ToolStandard.echo(name))", allowed: "names as container_list_networks shows them")
            }
            try Self.verifyName(expected: expected, present: network.name, kind: "network")
            try policy!.approveNetworkDelete(network)
            try await backend.deleteNetwork(name: name)
            let stillListed = try await backend.listNetworks().contains { $0.name == name }
            return Output(
                text: Self.receipt(
                    stillListed
                        ? "Asked the service to delete network \(name), but it is still listed."
                        : "Deleted network \(name); it no longer appears in container_list_networks.",
                    notices: arguments.notices, ["name": name, "deleted": !stillListed]),
                objects: [TouchedObject(name: name, identifier: name)])
        }
    }

    private func findContainer(_ id: String) async throws -> ContainerSummary {
        guard ContainerName.isValid(id) else {
            throw Refusal(.inputInvalid, "\(ToolStandard.echo(id)) is not a valid container name", allowed: "names of existing containers")
        }
        guard let container = try await backend.listContainers().first(where: { $0.id == id }) else {
            throw Refusal(.notFound, "no container is named \(ToolStandard.echo(id))", allowed: "names as container_list shows them")
        }
        return container
    }

    private func systemStatus() async throws -> Output {
        let status = try await backend.systemStatus()
        var object = try Self.jsonFields(status)
        if status.running { object["versionMatches"] = status.versionMatches }
        switch configurationState {
        case .loaded(let configuration):
            object["configuration"] = [
                "state": "loaded", "source": "extension settings",
                "mountRoots": configuration.mountRoots.map { ["path": $0.path, "writable": $0.writable] },
                "hostPorts": ["min": configuration.hostPorts.minimum, "max": configuration.hostPorts.maximum],
                "registries": configuration.registries,
                "protected": configuration.protectedContainers,
            ]
        case .missing:
            object["configuration"] = ["state": "missing", "effect": "only read tools work: the server was started without policy settings"]
        case .writeToolsDisabled:
            object["configuration"] = ["state": "write tools off", "effect": "only read tools work until the user turns on \"Allow write tools\" in the extension settings"]
        case .invalid(let problem, let protected):
            var settings: [String: Any] = ["state": "invalid", "problem": Self.clipped(problem), "effect": "only read tools work"]
            switch protected {
            case .named(let names): settings["protected"] = names
            case .all: settings["protected"] = "every container, because the protected list cannot be read"
            }
            object["configuration"] = settings
        }
        return Output(text: Self.render(object), objects: [])
    }

    private func systemStart(policy: Policy, arguments: Arguments, progress: ProgressSink) async throws -> Output {
        let before = try await backend.systemStatus()
        if before.running {
            return Output(
                text: Self.receipt(
                    "The container service was already running (version \(before.serviceVersion ?? "unknown")); nothing was changed.",
                    notices: arguments.notices,
                    ["alreadyRunning": true, "serviceVersion": before.serviceVersion ?? "unknown", "versionMatches": before.versionMatches]),
                objects: [])
        }
        let report = try await backend.startSystem(progress: progress)
        let after = try await backend.systemStatus()
        var notes = report.notes
        if after.running, !after.versionMatches {
            notes.append("The service is version \(after.serviceVersion ?? "unknown"); this server needs \(after.expectedServiceVersion), so only container_status works until it is rebuilt.")
        }
        if after.running, after.versionMatches {
            let infrastructure = try await backend.infrastructureImages()
            let local = Set(try await backend.listImages().map(\.reference))
            if !local.contains(infrastructure.initImage) {
                do {
                    try policy.approveRegistry(for: infrastructure.initImage, defaultDomain: try Self.registryDomain(after))
                    _ = try await Self.withTimeout(seconds: policy.configuration.effectivePullTimeoutSeconds, operation: "init image pull", look: .imagesList) {
                        try await self.backend.pullImage(reference: infrastructure.initImage, platform: nil, progress: progress)
                    }
                    notes.append("Pulled the init image \(infrastructure.initImage).")
                } catch let refusal as Refusal {
                    notes.append("The init image \(infrastructure.initImage) is missing and was not pulled: \(refusal.description)")
                }
            }
        }
        return Output(
            text: Self.receipt(
                after.running
                    ? "Started the container service; it answers as version \(after.serviceVersion ?? "unknown")."
                    : "Asked launchd to start the container service, but it does not answer yet.",
                notices: arguments.notices,
                ["alreadyRunning": false, "running": after.running, "serviceVersion": after.serviceVersion ?? "unknown", "notes": notes]),
            objects: [])
    }

    private func containerRun(_ arguments: Arguments, policy: Policy, status: SystemStatus, progress: ProgressSink) async throws -> Output {
        let expectedImage = try arguments.requiredExpectedName()
        let ports = try arguments.objectArray("ports", allowed: ["host_port", "container_port", "protocol"]).map { port throws(Refusal) in
            guard let host = try port.integer("host_port"), let container = try port.integer("container_port") else {
                throw Refusal(.inputInvalid, "every port needs host_port and container_port", allowed: "objects with host_port and container_port")
            }
            return RunInput.Port(hostPort: host, containerPort: container, protocolName: try port.string("protocol") ?? "tcp")
        }
        let mounts = try arguments.objectArray("mounts", allowed: ["host_path", "container_path", "writable"]).map { mount throws(Refusal) in
            RunInput.Mount(
                hostPath: try mount.requiredString("host_path"), containerPath: try mount.requiredString("container_path"),
                writable: try mount.boolean("writable", default: false))
        }
        let volumes = try arguments.objectArray("volumes", allowed: ["volume", "container_path", "read_only"]).map { volume throws(Refusal) in
            RunInput.Volume(
                volume: try volume.requiredString("volume"), containerPath: try volume.requiredString("container_path"),
                readOnly: try volume.boolean("read_only", default: false))
        }
        let input = RunInput(
            image: try arguments.requiredString("image"), name: try arguments.requiredString("name"),
            start: try arguments.boolean("start", default: true), command: try arguments.stringArray("command"),
            entrypoint: try arguments.string("entrypoint"), environment: try arguments.stringArray("env"),
            workingDirectory: try arguments.string("workdir"), user: try arguments.string("user"),
            cpus: try arguments.optionalQuantity("cpus", in: 1...policy.configuration.resources.maximumCPUs),
            memoryMiB: try arguments.optionalQuantity("memory_mib", in: ToolCatalog.smallestMemoryMiB...policy.configuration.resources.maximumMemoryMiB), ports: ports, mounts: mounts,
            volumes: volumes, network: try arguments.string("network"),
            readOnlyRootFilesystem: try arguments.boolean("read_only_rootfs", default: false),
            useInit: try arguments.boolean("init", default: false))

        guard ImageReference.isWellFormed(input.image), ImageReference.isWellFormed(expectedImage) else {
            throw Refusal(.inputInvalid, "image reference \(ToolStandard.echo(input.image)) is not well formed", allowed: "references such as alpine:3.20")
        }
        let normalizedImage = try await backend.normalizeImageReference(input.image)
        try Self.verifyName(expected: try await backend.normalizeImageReference(expectedImage), present: normalizedImage, kind: "image")
        let context = Policy.RunContext(
            normalizedImage: normalizedImage,
            localImages: Set(try await backend.listImages().map(\.reference)),
            defaultRegistryDomain: try Self.registryDomain(status), infrastructure: try await backend.infrastructureImages(),
            existingContainerIDs: Set(try await backend.listContainers().map(\.id)), volumes: try await backend.listVolumes(),
            networks: try await backend.listNetworks(), containerApplicationRoot: status.applicationRoot)
        let specification = try policy.approveRun(input, context: context)
        let wasPresent = context.localImages.contains(specification.image)
        let container = try await Self.withTimeout(seconds: policy.configuration.effectivePullTimeoutSeconds, operation: "run", look: .containersList) {
            try await self.backend.createContainer(specification, progress: progress)
        }
        if !wasPresent { await ownedImages.add(specification.image) }
        var fields = try Self.jsonFields(container)
        fields["owned"] = true
        fields["infrastructure"] = false
        let narrowed = Self.narrowed(fields)
        var notices = arguments.notices
        if narrowed.clipped {
            notices.append(Notice.clipped(field: "Detail", width: ToolCatalog.widestRow, tool: ToolName.containerInspect.rawValue))
        }
        let sentence =
            specification.start
            ? "Created container \(container.id) (id \(container.id)) from image \(specification.image) and started it. Status read back: \(container.status)."
            : "Created container \(container.id) (id \(container.id)) from image \(specification.image) without starting it. Status read back: \(container.status)."
        return Output(
            text: Self.receipt(sentence, notices: notices, narrowed.values),
            objects: [Self.object(container), TouchedObject(name: specification.image)])
    }

    private func imageBuild(_ arguments: Arguments, policy: Policy, status: SystemStatus, progress: ProgressSink) async throws -> Output {
        let input = BuildInput(
            contextPath: try arguments.requiredString("context_path"), tag: try arguments.requiredString("tag"),
            dockerfile: try arguments.string("dockerfile"), buildArguments: try arguments.stringArray("build_args"),
            target: try arguments.string("target"), noCache: try arguments.boolean("no_cache", default: false))
        guard ImageReference.isWellFormed(input.tag) else {
            throw Refusal(.inputInvalid, "tag \(ToolStandard.echo(input.tag)) is not a valid image reference", allowed: "references such as demo:1")
        }
        let normalizedTag = try await backend.normalizeImageReference(input.tag)
        try Self.verifyName(expected: try await backend.normalizeImageReference(try arguments.requiredExpectedName()), present: normalizedTag, kind: "image")
        let context = Policy.BuildContext(
            normalizedTag: normalizedTag,
            localImages: Set(try await backend.listImages().map(\.reference)), ownedImages: await ownedImages.all,
            defaultRegistryDomain: try Self.registryDomain(status), infrastructure: try await backend.infrastructureImages(),
            containerApplicationRoot: status.applicationRoot)
        let specification = try policy.approveBuild(input, context: context)
        let images = try await Self.withTimeout(seconds: policy.configuration.effectiveBuildTimeoutSeconds, operation: "build", look: .imagesList) {
            try await self.backend.buildImage(specification, progress: progress)
        }
        var notices = arguments.notices
        if specification.ignorePatterns == nil {
            notices.append(Self.noIgnoreFileNotice(dockerfile: input.dockerfile ?? "Dockerfile"))
        }
        for image in images { await ownedImages.add(image.reference) }
        let names = images.map(\.reference).joined(separator: ", ")
        return Output(
            text: Self.receipt(
                "Built image \(names.isEmpty ? specification.tag : names) from \(ToolStandard.echo(input.contextPath)).",
                notices: notices, ["images": try images.map { try Self.jsonObject($0) }]),
            objects: images.map(Self.object))
    }

    static func noIgnoreFileNotice(dockerfile: String) -> String {
        "There is no \(ToolStandard.echo(dockerfile)).dockerignore in the build context, so everything in the context was sent to the builder. Ignore patterns are read only from a file with that name."
    }

    static func registryDomain(_ status: SystemStatus) throws -> String {
        guard let domain = status.defaultRegistryDomain else {
            throw BackendFailure(message: "the container service did not give its default registry")
        }
        return domain
    }

    static func withTimeout<T: Sendable>(
        seconds: Int, operation: String, look: ToolName, _ body: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await body() }
            group.addTask {
                try await Task.sleep(for: .seconds(seconds))
                throw BackendFailure(
                    message: "\(operation) did not finish within \(seconds) seconds and was abandoned. The change may still have been made: look with \(look.rawValue) before trying again")
            }
            defer { group.cancelAll() }
            guard let result = try await group.next() else {
                throw BackendFailure(message: "\(operation) produced no result")
            }
            return result
        }
    }

    static func jsonObject<T: Encodable>(_ value: T) throws -> Any {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return try JSONSerialization.jsonObject(with: try encoder.encode(value))
    }

    static func jsonFields<T: Encodable>(_ value: T) throws -> [String: Any] {
        guard let fields = try jsonObject(value) as? [String: Any] else {
            throw BackendFailure(message: "\(T.self) did not encode as a JSON object")
        }
        return fields
    }

    static func serviceJSON(_ data: Data, of subject: String) throws -> Any {
        do {
            return try JSONSerialization.jsonObject(with: data)
        } catch {
            throw BackendFailure(message: "the description of \(subject) is not valid JSON: \(error)")
        }
    }

    static func render(_ object: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed]) else {
            return "{}"
        }
        return String(decoding: data, as: UTF8.self)
    }
}
