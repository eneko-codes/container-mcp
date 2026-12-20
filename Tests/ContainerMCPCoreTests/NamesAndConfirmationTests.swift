import Foundation
import Testing

@testable import ContainerMCPCore

private let alpine = ImageSummary(reference: "docker.io/library/alpine:latest", digest: "sha256:a")

@Suite("Names and confirmation")
struct NamesAndConfirmationTests {
    static let changingTools: [ToolName] = [
        .containerRun, .containerStart, .containerStop, .containerExec, .imageBuild, .systemStart,
        .containerDelete, .imageDelete, .volumeDelete, .networkDelete,
    ]

    static func fixture() async throws -> Fixture {
        try await Fixture(
            containers: [Fixture.owned("web"), Fixture.owned("old", status: "stopped")],
            images: [alpine, ImageSummary(reference: "docker.io/library/demo:1", digest: "sha256:d")],
            volumes: [VolumeSummary(name: "data", labels: Fixture.ownedLabels)],
            networks: [
                NetworkSummary(name: "default", labels: [:], mode: "nat", builtin: true),
                NetworkSummary(name: "lab", labels: Fixture.ownedLabels, mode: "nat", builtin: false),
            ],
            ownedImageReferences: ["docker.io/library/demo:1"])
    }

    static let arguments: [ToolName: [String: Value]] = [
        .containerRun: ["image": "alpine", "name": "fresh"],
        .containerStart: ["id": "old"],
        .containerStop: ["id": "web"],
        .containerExec: ["id": "web", "command": ["true"]],
        .imageBuild: ["context_path": "/nowhere", "tag": "demo:2"],
        .systemStart: [:],
        .containerDelete: ["id": "old"],
        .imageDelete: ["reference": "demo:1"],
        .volumeDelete: ["name": "data"],
        .networkDelete: ["name": "lab"],
    ]

    @Test("A tool that changes, runs or deletes is refused without confirm, before the service is read", arguments: changingTools)
    func confirmIsRequired(_ tool: ToolName) async throws {
        let fixture = try await Self.fixture()
        defer { fixture.remove() }
        let result = await fixture.call(tool, Self.arguments[tool] ?? [:], confirmed: false)
        #expect(result.refused(by: .confirmationMissing), "\(result.text)")
        #expect(result.failure == "Refusal.confirm.missing")
        #expect(await fixture.backend.calls.isEmpty)
        #expect(await fixture.backend.reads == 0)
    }

    @Test("The refusal of a missing confirm says what the call would do", arguments: changingTools)
    func confirmRefusalStatesTheConsequence(_ tool: ToolName) async throws {
        let fixture = try await Self.fixture()
        defer { fixture.remove() }
        let result = await fixture.call(tool, Self.arguments[tool] ?? [:], confirmed: false)
        #expect(result.text.contains(tool.consequence), "\(result.text)")
    }

    @Test("confirm=false is refused like a missing confirm", arguments: changingTools)
    func confirmFalseIsRefused(_ tool: ToolName) async throws {
        let fixture = try await Self.fixture()
        defer { fixture.remove() }
        var arguments = Self.arguments[tool] ?? [:]
        arguments["confirm"] = false
        let result = await fixture.call(tool, arguments, confirmed: false)
        #expect(result.refused(by: .confirmationMissing))
        #expect(await fixture.backend.calls.isEmpty)
    }

    @Test("An argument the schema does not list is refused before the service is read")
    func unknownArgumentIsRefusedFirst() async throws {
        let fixture = try await Self.fixture()
        defer { fixture.remove() }
        let result = await fixture.call(.containerStop, ["id": "web", "force": true])
        #expect(result.refused(by: .inputInvalid))
        #expect(result.text.contains("expected_name"))
        #expect(await fixture.backend.reads == 0)
        #expect(await fixture.backend.calls.isEmpty)
    }

    static let mismatches: [(ToolName, [String: Value])] = [
        (.containerRun, ["image": "alpine", "name": "fresh", "expected_name": "redis"]),
        (.imageBuild, ["context_path": "/nowhere", "tag": "demo:2", "expected_name": "demo:3"]),
        (.containerStart, ["id": "old", "expected_name": "web"]),
        (.containerStop, ["id": "web", "expected_name": "old"]),
        (.containerExec, ["id": "web", "command": ["true"], "expected_name": "old"]),
        (.containerDelete, ["id": "old", "expected_name": "web"]),
        (.imageDelete, ["reference": "demo:1", "expected_name": "alpine"]),
        (.volumeDelete, ["name": "data", "expected_name": "logs"]),
        (.networkDelete, ["name": "lab", "expected_name": "default"]),
    ]

    @Test("A name that differs from the present one changes nothing and gives both names", arguments: mismatches)
    func mismatchChangesNothing(_ tool: ToolName, _ arguments: [String: Value]) async throws {
        let fixture = try await Self.fixture()
        defer { fixture.remove() }
        let result = await fixture.call(tool, arguments)
        #expect(result.refused(by: .nameMismatch), "\(result.text)")
        #expect(result.text.contains("not "))
        #expect(await fixture.backend.calls.isEmpty)
    }

    @Test("Letter case and surrounding spaces of the expected name are ignored, and nothing else")
    func caseAndSpacesAreIgnored() async throws {
        let fixture = try await Self.fixture()
        defer { fixture.remove() }
        let allowed = await fixture.call(.containerDelete, ["id": "old", "expected_name": "  OLD "])
        #expect(!allowed.isError, "\(allowed.text)")
        #expect(await fixture.backend.calls == [.deleteContainer("old")])
        let refused = await fixture.call(.containerStop, ["id": "web", "expected_name": "we b"])
        #expect(refused.refused(by: .nameMismatch))
    }

    @Test("A deletion says what it deleted, names the object by name and identifier, and reads the absence back")
    func deletionReceipt() async throws {
        let fixture = try await Self.fixture()
        defer { fixture.remove() }
        let result = await fixture.call(.imageDelete, ["reference": "demo:1"])
        #expect(!result.isError)
        #expect(result.text.contains("Deleted image docker.io/library/demo:1 (digest sha256:d); it no longer appears in container_list_images."))
        #expect(result.objects == [TouchedObject(name: "docker.io/library/demo:1", identifier: "sha256:d")])
        let container = await fixture.call(.containerDelete, ["id": "old"])
        #expect(container.objects == [TouchedObject(name: "old", identifier: "old")])
        #expect(container.text.contains("Deleted container old (id old)"))
    }

    @Test("A failure names its object where it is known, with the kind of error and never its text")
    func failureNamesItsObject() async throws {
        let fixture = try await Self.fixture()
        defer { fixture.remove() }
        let missing = await fixture.call(.containerDelete, ["id": "ghost"])
        #expect(missing.isError)
        #expect(missing.failure == "Refusal.object.not-found")
        #expect(missing.objects == [TouchedObject(name: "ghost", identifier: "ghost")])
        let running = await fixture.call(.containerDelete, ["id": "web"])
        #expect(running.failure == "Refusal.state.running")
        #expect(running.objects == [TouchedObject(name: "web", identifier: "web")])
    }

    @Test("Listings name every row they hold, an image by its reference and digest")
    func listingsNameTheirRows() async throws {
        let fixture = try await Self.fixture()
        defer { fixture.remove() }
        let containers = await fixture.call(.containersList)
        #expect(containers.objects.map(\.name) == ["old", "web"])
        let images = await fixture.call(.imagesList, ["limit": 1])
        #expect(images.objects.count == 1)
        #expect(images.objects.first?.identifier?.hasPrefix("sha256:") == true)
        #expect(images.count == 1)
        #expect(await fixture.call(.systemStatus).objects.isEmpty)
    }

    @Test("A container started later is approved again: mounts, volumes, ports and networks are checked as at run")
    func startApprovesTheStoredConfiguration() async throws {
        func stopped(
            mounts: [MountSummary] = [], ports: [PortMapping] = [], networks: [String] = []
        ) -> ContainerSummary {
            ContainerSummary(
                id: "web", image: "alpine", status: "stopped", labels: Fixture.ownedLabels, ports: ports, mounts: mounts,
                networks: networks)
        }
        let fixture = try await Fixture(
            containers: [stopped()], images: [alpine],
            volumes: [
                VolumeSummary(name: "own", labels: Fixture.ownedLabels), VolumeSummary(name: "foreign", labels: [:]),
            ],
            networks: [
                NetworkSummary(name: "default", labels: [:], mode: "nat", builtin: true),
                NetworkSummary(name: "foreign-net", labels: [:], mode: "nat", builtin: false),
            ])
        defer { fixture.remove() }
        let inside = fixture.readOnlyRoot + "/project"
        let outside = fixture.home + "/Outside"
        let cases: [(String, ContainerSummary, Rule?)] = [
            ("a read-only bind mount inside a root", stopped(mounts: [.init(kind: .bind, source: inside, destination: "/src", readOnly: true)]), nil),
            ("a writable bind mount inside a writable root", stopped(mounts: [.init(kind: .bind, source: fixture.writableRoot + "/app", destination: "/out", readOnly: false)]), nil),
            ("a bind mount outside every root", stopped(mounts: [.init(kind: .bind, source: outside, destination: "/x", readOnly: true)]), .storedConfiguration),
            ("a writable bind mount inside a read-only root", stopped(mounts: [.init(kind: .bind, source: inside, destination: "/src", readOnly: false)]), .storedConfiguration),
            ("a bind mount of a protected folder", stopped(mounts: [.init(kind: .bind, source: fixture.home + "/.ssh", destination: "/ssh", readOnly: true)]), .storedConfiguration),
            ("a bind mount that no longer exists", stopped(mounts: [.init(kind: .bind, source: fixture.readOnlyRoot + "/gone", destination: "/g", readOnly: true)]), .storedConfiguration),
            ("a volume this server created", stopped(mounts: [.init(kind: .volume, source: "own", destination: "/d", readOnly: false)]), nil),
            ("a volume this server did not create", stopped(mounts: [.init(kind: .volume, source: "foreign", destination: "/d", readOnly: false)]), .storedConfiguration),
            ("a tmpfs", stopped(mounts: [.init(kind: .tmpfs, source: "", destination: "/tmp", readOnly: false)]), nil),
            ("a mount of another kind", stopped(mounts: [.init(kind: .other, source: "x", destination: "/o", readOnly: false)]), .storedConfiguration),
            ("a loopback port in range", stopped(ports: [.init(hostAddress: "127.0.0.1", hostPort: 8080, containerPort: 80, protocolName: "tcp")]), nil),
            ("a port outside the range", stopped(ports: [.init(hostAddress: "127.0.0.1", hostPort: 22, containerPort: 22, protocolName: "tcp")]), .storedConfiguration),
            ("a port on every address", stopped(ports: [.init(hostAddress: "0.0.0.0", hostPort: 8080, containerPort: 80, protocolName: "tcp")]), .storedConfiguration),
            ("the default network", stopped(networks: ["default"]), nil),
            ("a network this server did not create", stopped(networks: ["foreign-net"]), .storedConfiguration),
        ]
        for (label, container, rule) in cases {
            try FileManager.default.createDirectory(atPath: inside, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(atPath: fixture.writableRoot + "/app", withIntermediateDirectories: true)
            await fixture.backend.set(containers: [container])
            let before = await fixture.backend.calls.count
            let result = await fixture.call(.containerStart, ["id": "web"])
            let after = await fixture.backend.calls.count
            if let rule {
                #expect(result.refused(by: rule), "\(label): \(result.text)")
                #expect(after == before, "\(label) must not reach the service")
            } else {
                #expect(!result.isError, "\(label): \(result.text)")
                #expect(after == before + 1, "\(label)")
            }
        }
    }

    @Test("Starting a container reads its status back, and one that already runs is left alone")
    func startReceipt() async throws {
        let fixture = try await Self.fixture()
        defer { fixture.remove() }
        let started = await fixture.call(.containerStart, ["id": "old"])
        #expect(started.text.contains("Started container old (id old). Status read back afterwards: running."))
        let again = await fixture.call(.containerStart, ["id": "old"])
        #expect(again.text.contains("was already running; nothing was changed."))
        #expect(await fixture.backend.calls == [.start("old")])
    }
}

@Suite("The bounds the schema states are enforced")
struct SchemaBoundsTests {
    @Test("A text, a list or an entry over the bound its schema states is refused before the service is read")
    func boundsAreEnforced() async throws {
        let fixture = try await Fixture(containers: [Fixture.owned("web")], images: [alpine])
        defer { fixture.remove() }
        let longPath = "/" + String(repeating: "a", count: Schema.longestPath)
        let cases: [(ToolName, [String: Value])] = [
            (.containerRun, ["image": "alpine", "name": "web2", "mounts": .array((0..<33).map { _ in ["host_path": "/a", "container_path": "/b"] })]),
            (.containerRun, ["image": "alpine", "name": "web2", "volumes": .array((0..<33).map { _ in ["volume": "v", "container_path": "/b"] })]),
            (.containerRun, ["image": "alpine", "name": "web2", "env": .array((0...Policy.maximumArguments).map { _ in "A=1" })]),
            (.containerRun, ["image": "alpine", "name": "web2", "env": [.string("A=" + String(repeating: "x", count: Policy.longestArgument))]]),
            (.containerRun, ["image": "alpine", "name": "web2", "workdir": .string(longPath)]),
            (.containerRun, ["image": "alpine", "name": "web2", "user": .string(String(repeating: "u", count: Schema.longestName + 1))]),
            (.containerExec, ["id": "web", "command": ["true"], "workdir": .string(longPath)]),
            (.imageBuild, ["context_path": .string(longPath), "tag": "demo:1"]),
            (.imageBuild, ["context_path": "/a", "tag": "demo:1", "build_args": .array((0...128).map { _ in "A=1" })]),
            (.imagePull, ["reference": "alpine", "platform": .string("linux/" + String(repeating: "a", count: 64))]),
            (.containerInspect, ["id": "web", "fields": .array((0...64).map { .string("f\($0)") })]),
        ]
        for (tool, arguments) in cases {
            let result = await fixture.call(tool, arguments)
            #expect(result.refused(by: .inputInvalid), "\(tool.rawValue): \(result.text)")
        }
        #expect(await fixture.backend.reads == 0)
        #expect(await fixture.backend.calls.isEmpty)
    }
}

@Suite("One volume or network whole")
struct WholeRowTests {
    static let labels = Dictionary(uniqueKeysWithValues: (0..<400).map { ("label-\($0)", String(repeating: "v", count: 40)) })

    func fixture() async throws -> Fixture {
        try await Fixture(
            volumes: [VolumeSummary(name: "data", labels: Fixture.ownedLabels.merging(Self.labels) { first, _ in first })],
            networks: [
                NetworkSummary(name: "default", labels: [:], mode: "nat", builtin: true),
                NetworkSummary(name: "lab", labels: Fixture.ownedLabels.merging(Self.labels) { first, _ in first }, mode: "nat", builtin: false),
            ])
    }

    @Test("A clipped row says which argument reads it, and that argument returns every label in chained windows")
    func clippedRowIsReachable() async throws {
        let fixture = try await fixture()
        defer { fixture.remove() }
        for (tool, list, name) in [(ToolName.volumesList, "container_list_volumes", "data"), (.networksList, "container_list_networks", "lab")] {
            let listing = await fixture.call(tool)
            #expect(listing.text.hasPrefix("Detail is clipped to \(ToolCatalog.widestRow) characters in each row. Read one in full with \(list) (argument name)."), "\(listing.text.prefix(200))")
            var offset = 0
            var found = 0
            while true {
                let part = await fixture.call(tool, ["name": .string(name), "character_offset": .int(offset), "max_characters": 7_000])
                #expect(!part.isError, "\(part.text.prefix(200))")
                found += part.text.filter { $0 == "v" }.count
                offset += 7_000
                if part.text.contains("That is all.") || !part.text.contains("Pass character_offset") { break }
                if offset > 200_000 { Issue.record("never ended"); break }
            }
            #expect(found >= 400 * 40, "\(list) returned \(found) of the \(400 * 40) characters of its label values")
        }
    }

    @Test("A name nothing has, or a name with limit or offset, is refused")
    func refusals() async throws {
        let fixture = try await fixture()
        defer { fixture.remove() }
        #expect(await fixture.call(.volumesList, ["name": "ghost"]).refused(by: .notFound))
        #expect(await fixture.call(.networksList, ["name": "ghost"]).refused(by: .notFound))
        #expect(await fixture.call(.volumesList, ["name": "data", "limit": 5]).refused(by: .inputInvalid))
        #expect(await fixture.call(.networksList, ["name": "lab", "offset": 1]).refused(by: .inputInvalid))
    }
}
