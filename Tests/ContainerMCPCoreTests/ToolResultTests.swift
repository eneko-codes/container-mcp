import Foundation
import Testing

@testable import ContainerMCPCore

private let alpine = ImageSummary(reference: "docker.io/library/alpine:latest", digest: "sha256:a")

/// The JSON of a result, after any sentence about what it left out.
private func object(_ result: ToolOutput) -> [String: Any] {
    let text = result.text
    let start = text.firstIndex(of: "{") ?? text.startIndex
    return (try? JSONSerialization.jsonObject(with: Data(text[start...].utf8))) as? [String: Any] ?? [:]
}

/// What each tool returns when it works, and the refusals its description states that the
/// limit suites do not already cover. Every container, image, volume and network is invented.
@Suite struct ToolResultTests {

    // MARK: Reading

    @Test func statusReportsTheServiceTheVersionsAndTheSettings() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let status = object(await fixture.call(.systemStatus))
        #expect(status["running"] as? Bool == true)
        #expect(status["serviceVersion"] as? String == "1.7.1")
        #expect(status["expectedServiceVersion"] as? String == "1.7.1")
        #expect(status["versionMatches"] as? Bool == true)
        let settings = try #require(status["configuration"] as? [String: Any])
        #expect(settings["state"] as? String == "loaded")
        #expect(settings["registries"] as? [String] == ["docker.io", "ghcr.io"])

        for (state, word) in [
            (ConfigurationState.missing, "missing"), (.writeToolsDisabled(fixture.configuration), "write tools off"),
            (.invalid(problem: "bad value"), "invalid"),
        ] {
            let other = try await Fixture(configurationState: state)
            defer { other.remove() }
            let settings = object(await other.call(.systemStatus))["configuration"] as? [String: Any]
            #expect(settings?["state"] as? String == word, "\(state)")
        }
    }

    @Test func statusAnswersWhileTheServiceIsDown() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        await fixture.backend.set(running: false)
        let result = await fixture.call(.systemStatus)
        #expect(result.isError != true, "\(result.text)")
        #expect(object(result)["running"] as? Bool == false)
        // Every other tool needs the service.
        #expect(await fixture.call(.containersList).isError == true)
    }

    @Test func listMarksOwnedInfrastructureAndProtectedContainers() async throws {
        let fixture = try await Fixture(
            containers: [Fixture.owned("ours"), Fixture.foreign("theirs"), Fixture.foreign("kept"), OwnershipTests.builder],
            protected: ["kept"])
        defer { fixture.remove() }
        let rows = try #require(object(await fixture.call(.containersList))["containers"] as? [[String: Any]])
        let byID = Dictionary(uniqueKeysWithValues: rows.compactMap { row in (row["id"] as? String).map { ($0, row) } })
        #expect(rows.compactMap { $0["id"] as? String } == ["buildkit", "kept", "ours", "theirs"])
        #expect(byID["ours"]?["owned"] as? Bool == true)
        #expect(byID["theirs"]?["owned"] as? Bool == false)
        #expect(byID["theirs"]?["image"] as? String == "docker.io/library/redis:7")
        #expect(byID["buildkit"]?["infrastructure"] as? Bool == true)
        #expect(byID["kept"].map { Set($0.keys) } == ["id", "status", "protected"])
    }

    @Test func stoppedContainersAreListedUnlessLeftOut() async throws {
        let fixture = try await Fixture(containers: [Fixture.owned("up"), Fixture.owned("down", status: "stopped")])
        defer { fixture.remove() }
        let all = try #require(object(await fixture.call(.containersList))["containers"] as? [[String: Any]])
        #expect(all.count == 2)
        let running = try #require(object(await fixture.call(.containersList, ["all": false]))["containers"] as? [[String: Any]])
        #expect(running.compactMap { $0["id"] as? String } == ["up"])
    }

    /// The redaction itself happens in the native backend; `RedactionTests` covers it.
    @Test func inspectPassesTheDescriptionOnWithWhetherTheServerCreatedIt() async throws {
        let fixture = try await Fixture(containers: [Fixture.foreign("web")])
        defer { fixture.remove() }
        await fixture.backend.set(inspectJSON: Data(#"{"id":"web","configuration":{"labels":{"tier":"front"}}}"#.utf8))
        let result = object(await fixture.call(.containerInspect, ["id": "web"]))
        #expect(Set(result.keys) == ["owned", "container"])
        #expect(result["owned"] as? Bool == false)
        let container = try #require(result["container"] as? [String: Any])
        #expect(container["id"] as? String == "web")
        #expect((container["configuration"] as? [String: Any])?["labels"] as? [String: String] == ["tier": "front"])
    }

    @Test func inspectOfADescriptionThatIsNotJSONIsAnError() async throws {
        let fixture = try await Fixture(containers: [Fixture.owned("web")])
        defer { fixture.remove() }
        await fixture.backend.set(inspectJSON: Data("not json".utf8))
        let result = await fixture.call(.containerInspect, ["id": "web"])
        #expect(result.isError == true)
        #expect(result.text.hasPrefix("The container service reported an error: the description of the container is not valid JSON"), "\(result.text)")
    }

    @Test func statsAreReadFromARunningContainerOnly() async throws {
        let fixture = try await Fixture(containers: [Fixture.owned("up"), Fixture.owned("down", status: "stopped")])
        defer { fixture.remove() }
        let stats = object(await fixture.call(.containerStats, ["id": "up"]))
        #expect(stats["id"] as? String == "up")
        #expect(stats["processCount"] as? Int == 1)
        #expect(await fixture.call(.containerStats, ["id": "down"]).refused(by: .stateNotRunning))
    }

    @Test func imagesSayWhichTheServerOwnsAndWhichTheServiceNeeds() async throws {
        let fixture = try await Fixture(
            images: [alpine, ImageSummary(reference: "docker.io/library/demo:1", digest: "sha256:d")],
            ownedImageReferences: ["docker.io/library/demo:1"])
        defer { fixture.remove() }
        let infrastructure = fixture.backend.infrastructure
        await fixture.backend.set(imageSizes: [
            "docker.io/library/demo:1": 42, alpine.reference: 7, infrastructure.initImage: 1, infrastructure.builderImage: 2,
        ])
        let rows = try #require(object(await fixture.call(.imagesList))["images"] as? [[String: Any]])
        let byReference = Dictionary(uniqueKeysWithValues: rows.compactMap { row in (row["reference"] as? String).map { ($0, row) } })
        #expect(byReference["docker.io/library/demo:1"]?["owned"] as? Bool == true)
        #expect(byReference["docker.io/library/demo:1"]?["sizeBytes"] as? Int == 42)
        #expect(byReference["docker.io/library/alpine:latest"]?["owned"] as? Bool == false)
        #expect(byReference["ghcr.io/apple/containerization/vminit:0.54.0"]?["infrastructure"] as? Bool == true)
        #expect(byReference["docker.io/library/alpine:latest"]?["infrastructure"] as? Bool == false)
    }

    @Test func onlyThePagesImagesAreSizedAndAnUnreadableSizeIsSaidToBeUnknown() async throws {
        let fixture = try await Fixture(images: [alpine, ImageSummary(reference: "docker.io/library/demo:1", digest: "sha256:d")])
        defer { fixture.remove() }
        // In reference order: alpine, demo, then the two images the service needs.
        let infrastructure = fixture.backend.infrastructure
        await fixture.backend.set(imageSizes: [alpine.reference: 7])
        await fixture.backend.set(unreadableImageSizes: ["docker.io/library/demo:1", infrastructure.initImage, infrastructure.builderImage])
        let result = await fixture.call(.imagesList, ["limit": 2])
        let notices = result.text.prefix { $0 != "{" }.split(separator: "\n").map(String.init)
        #expect(notices.first == "The container service could not read the size of 1 image on this page; sizeBytes says unknown there.", "\(notices)")
        let rows = try #require(object(result)["images"] as? [[String: Any]])
        #expect(rows.map { $0["reference"] as? String } == [alpine.reference, "docker.io/library/demo:1"])
        #expect(rows[0]["sizeBytes"] as? Int == 7)
        #expect(rows[1]["sizeBytes"] as? String == "unknown")
        // The next page's rows are sized when that page is read, not before.
        let next = await fixture.call(.imagesList, ["limit": 2, "offset": 2])
        #expect(next.text.hasPrefix("The container service could not read the size of 2 images on this page"), "\(next.text.prefix(200))")
    }

    @Test func imageInspectReturnsTheDescriptionWhole() async throws {
        let fixture = try await Fixture(images: [alpine])
        defer { fixture.remove() }
        await fixture.backend.set(imageInspectJSON: Data(#"{"index":{"digest":"sha256:a"},"configuration":{"os":"linux"}}"#.utf8))
        let result = await fixture.call(.imageInspect, ["reference": "alpine"])
        #expect(result.text.hasPrefix("{"), "\(result.text)")
        #expect(object(result)["owned"] as? Bool == false)
        #expect(((object(result)["image"] as? [String: Any]).map { Set($0.keys) }) == ["index", "configuration"])
        #expect(await fixture.call(.imageInspect, ["reference": "bad reference!"]).refused(by: .inputInvalid))
    }

    @Test func volumesAndNetworksSayWhichTheServerCreated() async throws {
        let fixture = try await Fixture(
            volumes: [VolumeSummary(name: "ours", labels: Fixture.ownedLabels), VolumeSummary(name: "theirs", labels: [:])],
            networks: [
                NetworkSummary(name: "default", labels: [:], mode: "nat", builtin: true),
                NetworkSummary(name: "lab", labels: Fixture.ownedLabels, mode: "nat", builtin: false),
            ])
        defer { fixture.remove() }
        let volumes = try #require(object(await fixture.call(.volumesList))["volumes"] as? [[String: Any]])
        #expect(volumes.map { $0["name"] as? String } == ["ours", "theirs"])
        #expect(volumes.map { $0["owned"] as? Bool } == [true, false])
        let networks = try #require(object(await fixture.call(.networksList))["networks"] as? [[String: Any]])
        #expect(networks.map { $0["name"] as? String } == ["default", "lab"])
        #expect(networks.map { $0["owned"] as? Bool } == [false, true])
    }

    @Test func diskUsageCoversImagesContainersAndVolumes() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let usage = object(await fixture.call(.diskUsage))
        #expect(Set(usage.keys) == ["images", "containers", "volumes"])
        #expect(((usage["images"] as? [String: Any]).map { Set($0.keys) }) == ["total", "active", "sizeBytes", "reclaimableBytes"])
    }

    // MARK: Containers

    @Test func runCreatesAndStartsUnlessToldNotTo() async throws {
        let fixture = try await Fixture(images: [alpine])
        defer { fixture.remove() }
        let started = object(await fixture.call(.containerRun, ["image": "alpine", "name": "web"]))
        #expect(started["id"] as? String == "web")
        #expect(started["status"] as? String == "running")
        let created = object(await fixture.call(.containerRun, ["image": "alpine", "name": "idle", "start": false]))
        #expect(created["status"] as? String == "stopped")
        #expect(await fixture.call(.containerRun, ["image": "alpine", "name": "web"]).refused(by: .inputInvalid), "the name is taken")
    }

    @Test func runRefusesANetworkTheServerDidNotCreateButNotTheDefault() async throws {
        let fixture = try await Fixture(
            images: [alpine],
            networks: [
                NetworkSummary(name: "default", labels: [:], mode: "nat", builtin: true),
                NetworkSummary(name: "user-net", labels: [:], mode: "nat", builtin: false),
                NetworkSummary(name: "lab", labels: Fixture.ownedLabels, mode: "nat", builtin: false),
            ])
        defer { fixture.remove() }
        #expect(await fixture.call(.containerRun, ["image": "alpine", "name": "aa", "network": "user-net"]).refused(by: .networkNotAllowed))
        #expect(await fixture.call(.containerRun, ["image": "alpine", "name": "bb", "network": "missing"]).refused(by: .inputInvalid))
        #expect(await fixture.call(.containerRun, ["image": "alpine", "name": "cc", "network": "default"]).isError != true)
        #expect(await fixture.call(.containerRun, ["image": "alpine", "name": "dd", "network": "lab"]).isError != true)
        #expect(await fixture.backend.calls.count == 2)
    }

    @Test func runRefusesAWritableMountOutsideAWritableRoot() async throws {
        let fixture = try await Fixture(images: [alpine])
        defer { fixture.remove() }
        let result = await fixture.call(.containerRun, [
            "image": "alpine", "name": "web",
            "mounts": [["host_path": .string(fixture.readOnlyRoot + "/project"), "container_path": "/work", "writable": true]],
        ])
        #expect(result.refused(by: .mountWritableNotAllowed))
        #expect(await fixture.backend.calls.isEmpty)
    }

    @Test func runGivesUpAtThePullTimeout() async throws {
        let fixture = try await Fixture(images: [alpine], pullTimeoutSeconds: 1)
        defer { fixture.remove() }
        await fixture.backend.set(createDelaySeconds: 5)
        let started = Date()
        let result = await fixture.call(.containerRun, ["image": "alpine", "name": "web"])
        #expect(result.isError == true)
        #expect(result.text.contains("run did not finish within 1 seconds"), "\(result.text)")
        #expect(result.text.contains("look with container_list "), "\(result.text)")
        #expect(Date().timeIntervalSince(started) < 4)
    }

    @Test func startAndStopLeaveAContainerAlreadyInThatStateAlone() async throws {
        let fixture = try await Fixture(containers: [Fixture.owned("up"), Fixture.owned("down", status: "stopped")])
        defer { fixture.remove() }
        #expect(object(await fixture.call(.containerStart, ["id": "up"]))["changed"] as? Bool == false)
        #expect(object(await fixture.call(.containerStop, ["id": "down"]))["changed"] as? Bool == false)
        #expect(await fixture.backend.calls.isEmpty)
        #expect(object(await fixture.call(.containerStart, ["id": "down"]))["changed"] as? Bool == true)
        #expect(object(await fixture.call(.containerStop, ["id": "up"]))["changed"] as? Bool == true)
        #expect(await fixture.backend.calls == [.start("down"), .stop("up", ToolCatalog.defaultStopTimeoutSeconds)])
    }

    @Test func theContainerToolsOwnContainerCannotBeStarted() async throws {
        var builder = OwnershipTests.builder
        builder.status = "stopped"
        let fixture = try await Fixture(containers: [builder])
        defer { fixture.remove() }
        #expect(await fixture.call(.containerStart, ["id": "buildkit"]).refused(by: .ownershipInfrastructure))
        #expect(await fixture.backend.calls.isEmpty)
    }

    @Test func execReturnsTheExitCodeAndBothStreams() async throws {
        let fixture = try await Fixture(containers: [Fixture.owned("api")])
        defer { fixture.remove() }
        await fixture.backend.set(execResult: ExecResult(exitCode: 3, timedOut: false, standardOutput: "out\n", standardError: "err\n"))
        let result = object(await fixture.call(.containerExec, ["id": "api", "command": ["false"]]))
        #expect(result["exitCode"] as? Int == 3)
        #expect(result["standardOutput"] as? String == "out\n")
        #expect(result["standardError"] as? String == "err\n")
        #expect(result["timedOut"] as? Bool == false)
    }

    // MARK: Images

    @Test func buildStopsAtTheConfiguredTimeout() async throws {
        let fixture = try await Fixture(buildTimeoutSeconds: 1)
        defer { fixture.remove() }
        await fixture.backend.set(buildDelaySeconds: 5)
        let started = Date()
        let result = await fixture.call(.imageBuild, ["context_path": .string(fixture.readOnlyRoot + "/build"), "tag": "demo:1"])
        #expect(result.isError == true)
        #expect(result.text.contains("build did not finish within 1 seconds"), "\(result.text)")
        #expect(Date().timeIntervalSince(started) < 4)
    }

    @Test func buildReturnsTheImageWhichBecomesTheServersOwnAndDeletable() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let context = fixture.readOnlyRoot + "/build"
        let result = await fixture.call(.imageBuild, ["context_path": .string(context), "tag": "demo:1"])
        let images = try #require(object(result)["images"] as? [[String: Any]], "\(result.text)")
        #expect(images.map { $0["reference"] as? String } == ["docker.io/library/demo:1"])
        #expect(images.first?["digest"] as? String == "sha256:built")
        let rows = try #require(object(await fixture.call(.imagesList))["images"] as? [[String: Any]])
        #expect(rows.first { $0["reference"] as? String == "docker.io/library/demo:1" }?["owned"] as? Bool == true)
        let deleted = object(await fixture.call(.imageDelete, ["reference": "demo:1"]))
        #expect(deleted["reference"] as? String == "docker.io/library/demo:1")
        #expect(deleted["deleted"] as? Bool == true)
        // Deleted, it is no longer the server's: a new image under that tag would be a fresh one.
        #expect(await fixture.ownedImages.all.isEmpty)
    }

    @Test func buildSendsTheIgnoreFileNamedAfterTheDockerfile() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let context = fixture.readOnlyRoot + "/build"
        try Data(".env\n".utf8).write(to: URL(fileURLWithPath: context + "/Dockerfile.dockerignore"))
        _ = await fixture.call(.imageBuild, ["context_path": .string(context), "tag": "demo:1"])
        guard case .build(let specification) = await fixture.backend.calls.first else {
            Issue.record("expected build")
            return
        }
        #expect(specification.ignorePatterns == Data(".env\n".utf8))
    }

    @Test func buildRefusesAnIgnoreFileOutsideTheContextOrTooLarge() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let context = fixture.readOnlyRoot + "/build"
        let arguments: [String: Value] = ["context_path": .string(context), "tag": "demo:1"]
        try FileManager.default.createSymbolicLink(atPath: context + "/Dockerfile.dockerignore", withDestinationPath: fixture.home + "/Outside/ignore")
        try Data("x\n".utf8).write(to: URL(fileURLWithPath: fixture.home + "/Outside/ignore"))
        #expect(await fixture.call(.imageBuild, arguments).refused(by: .buildContext))
        try FileManager.default.removeItem(atPath: context + "/Dockerfile.dockerignore")
        try Data(repeating: 0x23, count: Policy.maximumIgnoreFileBytes).write(to: URL(fileURLWithPath: context + "/Dockerfile.dockerignore"))
        #expect(await fixture.call(.imageBuild, arguments).refused(by: .inputInvalid))
        #expect(await fixture.backend.calls.isEmpty)
    }

    /// BuildKit fetches the frontend this argument names, and its value is never repeated.
    @Test func buildRefusesTheFrontendArgument() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let result = await fixture.call(.imageBuild, [
            "context_path": .string(fixture.readOnlyRoot + "/build"), "tag": "demo:1",
            "build_args": ["BUILDKIT_SYNTAX=quay.io/example/frontend:1"],
        ])
        #expect(result.refused(by: .imageRegistry))
        #expect(!result.text.contains("quay.io"), "\(result.text)")
        #expect(await fixture.backend.calls.isEmpty)
    }

    @Test func deleteSaysWhatItDeleted() async throws {
        let fixture = try await Fixture(
            containers: [Fixture.owned("old", status: "stopped")],
            volumes: [VolumeSummary(name: "data", labels: Fixture.ownedLabels)],
            networks: [
                NetworkSummary(name: "default", labels: [:], mode: "nat", builtin: true),
                NetworkSummary(name: "lab", labels: Fixture.ownedLabels, mode: "nat", builtin: false),
            ])
        defer { fixture.remove() }
        #expect(object(await fixture.call(.containerDelete, ["id": "old"])) as NSDictionary == ["id": "old", "deleted": true])
        #expect(object(await fixture.call(.volumeDelete, ["name": "data"])) as NSDictionary == ["name": "data", "deleted": true])
        #expect(object(await fixture.call(.networkDelete, ["name": "lab"])) as NSDictionary == ["name": "lab", "deleted": true])
        #expect(await fixture.backend.calls == [.deleteContainer("old"), .deleteVolume("data"), .deleteNetwork("lab")])
    }

    @Test func buildRefusesADockerfileAtTheServiceLimit() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let header = "FROM alpine:3.20\n"
        func write(_ size: Int) throws {
            let padding = String(repeating: "#", count: size - header.utf8.count - 1) + "\n"
            try Data((header + padding).utf8).write(to: URL(fileURLWithPath: fixture.readOnlyRoot + "/build/Dockerfile"))
        }
        let arguments: [String: Value] = ["context_path": .string(fixture.readOnlyRoot + "/build"), "tag": "demo:1"]
        try write(Policy.maximumDockerfileBytes)
        #expect(await fixture.call(.imageBuild, arguments).refused(by: .inputInvalid))
        #expect(await fixture.backend.calls.isEmpty)
        try write(Policy.maximumDockerfileBytes - 1)
        #expect(await fixture.call(.imageBuild, arguments).isError != true)
    }

    @Test func pullReturnsTheImageAndWhetherTheServerOwnsIt() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let result = object(await fixture.call(.imagePull, ["reference": "alpine:3.20"]))
        #expect(result["reference"] as? String == "docker.io/library/alpine:3.20")
        #expect(result["owned"] as? Bool == true)
        #expect(await fixture.call(.imagePull, ["reference": "alpine:3.20", "platform": "linux"]).refused(by: .inputInvalid))
    }

    // MARK: Volumes and networks

    @Test func volumeCreateRefusesAnInvalidOrTakenName() async throws {
        let fixture = try await Fixture(volumes: [VolumeSummary(name: "taken", labels: [:])])
        defer { fixture.remove() }
        #expect(await fixture.call(.volumeCreate, ["name": "-bad"]).refused(by: .inputInvalid))
        #expect(await fixture.call(.volumeCreate, ["name": "taken"]).refused(by: .inputInvalid))
        #expect(await fixture.backend.calls.isEmpty)
        let created = object(await fixture.call(.volumeCreate, ["name": "data", "size_mib": 64]))
        #expect(created["name"] as? String == "data")
        #expect(created["sizeBytes"] as? Int == 64 * 1_048_576)
    }

    @Test func networkCreateRefusesAnInvalidOrTakenNameAndASubnetThatIsNotIPv4() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        #expect(await fixture.call(.networkCreate, ["name": "Upper"]).refused(by: .inputInvalid))
        #expect(await fixture.call(.networkCreate, ["name": "default"]).refused(by: .inputInvalid))
        for subnet in ["10.0.0.0", "10.0.0.0/33", "256.1.1.0/24", "10.0.0/24", "fd00::/64", "+10.0.0.0/8"] {
            #expect(await fixture.call(.networkCreate, ["name": "lab", "subnet": .string(subnet)]).refused(by: .inputInvalid), "\(subnet)")
        }
        #expect(await fixture.backend.calls.isEmpty)
        let created = object(await fixture.call(.networkCreate, ["name": "lab", "subnet": "192.168.100.0/24", "internal": true]))
        #expect(created["subnet"] as? String == "192.168.100.0/24")
        #expect(created["mode"] as? String == "hostOnly")
    }

    // MARK: The service

    @Test func startSystemLeavesARunningServiceAlone() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let result = object(await fixture.call(.systemStart))
        #expect(result["alreadyRunning"] as? Bool == true)
        #expect(await fixture.backend.calls.isEmpty)
    }

    @Test func startSystemStartsTheServiceAndPassesOnWhatItFound() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        await fixture.backend.set(running: false)
        await fixture.backend.set(startNotes: ["No default Linux kernel is configured."])
        let result = object(await fixture.call(.systemStart))
        #expect(result["alreadyRunning"] as? Bool == false)
        #expect(result["running"] as? Bool == true)
        #expect(result["notes"] as? [String] == ["No default Linux kernel is configured."])
        #expect(await fixture.backend.calls == [.startSystem])
    }

    @Test func startSystemPullsAMissingInitImageOnlyFromAListedRegistry() async throws {
        let listed = try await Fixture()
        defer { listed.remove() }
        let initImage = listed.backend.infrastructure.initImage
        await listed.backend.set(running: false)
        await listed.backend.remove(image: initImage)
        let pulled = object(await listed.call(.systemStart))
        #expect(pulled["notes"] as? [String] == ["Pulled the init image \(initImage)."])
        #expect(await listed.backend.calls == [.startSystem, .pull(initImage)])

        let unlisted = try await Fixture(registries: ["docker.io"])
        defer { unlisted.remove() }
        await unlisted.backend.set(running: false)
        await unlisted.backend.remove(image: initImage)
        let refused = object(await unlisted.call(.systemStart))
        let notes = try #require(refused["notes"] as? [String])
        #expect(notes.count == 1)
        #expect(notes.first?.hasPrefix("The init image \(initImage) is missing and was not pulled: Refused by rule image.registry:") == true, "\(notes)")
        #expect(await unlisted.backend.calls == [.startSystem])
    }
}
