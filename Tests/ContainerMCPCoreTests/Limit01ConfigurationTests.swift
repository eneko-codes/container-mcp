import Foundation
import Testing

@testable import ContainerMCPCore

/// Limit 1: the policy is the user's. It comes from the extension's settings as launch arguments,
/// is read once, can be changed by no tool, and without it, or with write tools switched off,
/// only read tools work.
@Suite struct ConfigurationTests {
    /// Three folders made for one test in the temporary folder, resolved, and removed after it.
    struct Folders {
        let base: String

        init() throws {
            let created = NSTemporaryDirectory() + "container-mcp-settings-" + UUID().uuidString
            for name in ["first", "second", "third"] {
                try FileManager.default.createDirectory(atPath: created + "/" + name, withIntermediateDirectories: true)
            }
            base = try #require(PathResolution.resolveExisting(created))
        }

        var first: String { base + "/first" }
        var second: String { base + "/second" }
        var third: String { base + "/third" }

        func remove() {
            try? FileManager.default.removeItem(atPath: base)
        }
    }

    /// The problem when `state` is invalid, `nil` otherwise.
    static func problem(_ state: ConfigurationState) -> String? {
        if case .invalid(let problem, _) = state { return problem }
        return nil
    }

    /// What the extension passes with its default settings and write tools on.
    static func arguments(_ folders: Folders, _ overrides: [String: String] = [:]) -> [String] {
        var values: [String: String] = [
            "write-tools-enabled": "true", "read-only-folders": folders.first, "writable-folders": "",
            "host-port-min": "8000", "host-port-max": "8999", "registries": "docker.io,ghcr.io",
            "default-cpus": "2", "max-cpus": "4", "default-memory-mib": "1024", "max-memory-mib": "4096",
            "log-max-lines": "500", "log-max-bytes": "65536", "exec-timeout-seconds": "60",
            "exec-max-output-bytes": "65536", "pull-timeout-seconds": "600", "build-timeout-seconds": "1800",
            "protected-containers": "example-db",
        ]
        for (key, value) in overrides { values[key] = value }
        return ConfigurationArguments.options.flatMap { name in values[name].map { ["--\(name)", $0] } ?? [] }
    }

    @Test func extensionSettingsLoad() throws {
        let folders = try Folders()
        defer { folders.remove() }
        // A path through a link is kept as given and checked as resolved.
        let link = folders.base + "/link"
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: folders.first)
        let configuration = try #require(ConfigurationLoader.load(arguments: Self.arguments(folders, ["read-only-folders": link])).configuration)
        #expect(configuration.mountRoots == [.init(path: link, resolvedPath: folders.first, writable: false)])
        #expect(configuration.registries == ["docker.io", "ghcr.io"])
        #expect(configuration.protectedContainers == ["example-db"])
        #expect(configuration.hostPorts == .init(minimum: 8000, maximum: 8999))
        #expect(configuration.resources == .init(defaultCPUs: 2, maximumCPUs: 4, defaultMemoryMiB: 1024, maximumMemoryMiB: 4096))
        #expect(configuration.logs == .init(maximumLines: 500, maximumBytes: 65536))
        #expect(configuration.exec == .init(maximumTimeoutSeconds: 60, maximumOutputBytes: 65536))
        #expect(configuration.pullTimeoutSeconds == 600)
        #expect(configuration.buildTimeoutSeconds == 1800)
    }

    @Test func listsAreSplitOnCommasAndEmptyListsAreEmpty() throws {
        let folders = try Folders()
        defer { folders.remove() }
        let configuration = try #require(
            ConfigurationLoader.load(
                arguments: Self.arguments(
                    folders,
                    ["read-only-folders": "\(folders.first), \(folders.second)", "writable-folders": folders.third, "protected-containers": ""])
            ).configuration)
        #expect(configuration.mountRoots.map(\.path) == [folders.first, folders.second, folders.third])
        #expect(configuration.mountRoots.map(\.writable) == [false, false, true])
        #expect(configuration.protectedContainers.isEmpty)
    }

    /// The desktop app expands a list of folders into one argument per folder, and passes an
    /// unset option as its own placeholder.
    @Test func desktopFormWithLooseListsAndPlaceholdersLoads() throws {
        let folders = try Folders()
        defer { folders.remove() }
        var arguments = Self.arguments(folders, ["writable-folders": "", "protected-containers": ""])
        let readOnly = try #require(arguments.firstIndex(of: "--read-only-folders"))
        arguments.insert(folders.second, at: readOnly + 2)
        let writable = try #require(arguments.firstIndex(of: "--writable-folders"))
        arguments[writable + 1] = "${user_config.writable_folders}"
        let configuration = try #require(ConfigurationLoader.load(arguments: arguments).configuration)
        #expect(configuration.mountRoots.map(\.path) == [folders.first, folders.second])
        #expect(configuration.protectedContainers.isEmpty)
    }

    @Test func placeholderForASingleValueIsInvalid() throws {
        let folders = try Folders()
        defer { folders.remove() }
        #expect(Self.problem(ConfigurationLoader.load(arguments: Self.arguments(folders, ["max-cpus": "${user_config.max_cpus}"]))) != nil)
    }

    @Test func noArgumentsMeansMissing() {
        #expect(ConfigurationLoader.load(arguments: []) == .missing)
    }

    @Test func writeToolsOffMeansDisabled() throws {
        let folders = try Folders()
        defer { folders.remove() }
        guard case .writeToolsDisabled(let configuration) = ConfigurationLoader.load(arguments: Self.arguments(folders, ["write-tools-enabled": "false"])) else {
            Issue.record("expected write tools off")
            return
        }
        // The settings are still read, so the protected list keeps applying.
        #expect(configuration.protectedContainers == ["example-db"])
    }

    @Test func unknownOptionMakesTheSettingsInvalid() throws {
        let folders = try Folders()
        defer { folders.remove() }
        guard case .invalid(let problem, _) = ConfigurationLoader.load(arguments: Self.arguments(folders) + ["--allow-everything", "true"]) else {
            Issue.record("expected invalid")
            return
        }
        #expect(problem.contains("allow-everything"))
    }

    @Test func missingOrRepeatedOptionMakesTheSettingsInvalid() throws {
        let folders = try Folders()
        defer { folders.remove() }
        let withoutPorts = Self.arguments(folders).enumerated().filter { index, _ in
            let pairStart = index - index % 2
            return Self.arguments(folders)[pairStart] != "--host-port-max"
        }.map(\.element)
        #expect(Self.problem(ConfigurationLoader.load(arguments: withoutPorts)) != nil)
        #expect(Self.problem(ConfigurationLoader.load(arguments: Self.arguments(folders) + ["--max-cpus", "64"])) != nil)
        var withoutValue = Self.arguments(folders)
        withoutValue.remove(at: withoutValue.firstIndex(of: "--max-cpus")! + 1)
        #expect(Self.problem(ConfigurationLoader.load(arguments: withoutValue)) != nil)
    }

    @Test func badValuesMakeTheSettingsInvalid() throws {
        let folders = try Folders()
        defer { folders.remove() }
        for override in [
            ["read-only-folders": "relative/path"], ["read-only-folders": folders.base + "/missing"],
            ["host-port-min": "80"], ["host-port-min": "9000", "host-port-max": "8000"], ["max-cpus": "four"],
            ["default-memory-mib": "100"], ["write-tools-enabled": "yes"], ["registries": "docker.io/library"],
            ["protected-containers": "-bad name"], ["max-cpus": "\(ConfigurationArguments.cpuRange.upperBound + 1)"],
            ["max-memory-mib": "\(ConfigurationArguments.memoryMiBRange.upperBound + 1)"],
            ["log-max-lines": "0"], ["exec-max-output-bytes": "\(ConfigurationArguments.outputBytesRange.upperBound + 1)"],
            ["exec-timeout-seconds": "\(ConfigurationArguments.execTimeoutRange.upperBound + 1)"], ["pull-timeout-seconds": "0"],
        ] {
            #expect(Self.problem(ConfigurationLoader.load(arguments: Self.arguments(folders, override))) != nil, "\(override)")
        }
    }

    @Test func withoutSettingsOnlyReadToolsWork() async throws {
        let folders = try Folders()
        defer { folders.remove() }
        let readOnly = try #require(ConfigurationLoader.load(arguments: Self.arguments(folders)).configuration)
        for state in [ConfigurationState.missing, .writeToolsDisabled(readOnly)] {
            let fixture = try await Fixture(containers: [Fixture.owned("web")], configurationState: state)
            defer { fixture.remove() }
            for tool in ToolName.allCases where tool.isReadOnly && ![.containerStats, .containerInspect, .imageInspect, .containerLogs].contains(tool) {
                #expect(await fixture.call(tool).isError != true, "\(tool.rawValue) should work in state \(state)")
            }
            #expect(await fixture.call(.containerLogs, ["id": "web"]).isError != true)
            let expected: Rule = state == .missing ? .configurationMissing : .configurationWriteToolsOff
            for tool in ToolName.allCases where !tool.isReadOnly {
                #expect(await fixture.call(tool).refused(by: expected), "\(tool.rawValue) must be refused in state \(state)")
            }
            #expect(await fixture.backend.calls.isEmpty)
        }
    }

    @Test func invalidSettingsAlsoRefuseWriteTools() async throws {
        let fixture = try await Fixture(configurationState: .invalid(problem: "bad"))
        defer { fixture.remove() }
        #expect(await fixture.call(.volumeCreate, ["name": "data"]).refused(by: .configurationInvalid))
        #expect(await fixture.call(.volumesList).isError != true)
    }

    /// Settings that cannot be used still name containers the read tools must not touch.
    @Test func invalidSettingsKeepTheProtectedListTheyCanRead() throws {
        let folders = try Folders()
        defer { folders.remove() }
        let state = ConfigurationLoader.load(arguments: Self.arguments(folders, ["max-cpus": "four"]))
        guard case .invalid(_, let protected) = state else {
            Issue.record("expected invalid, got \(state)")
            return
        }
        #expect(protected == .named(["example-db"]))
        let unknown = ConfigurationLoader.load(arguments: Self.arguments(folders) + ["--allow-everything", "true"])
        #expect(unknown.protectedContainers == .named(["example-db"]))
    }

    @Test func settingsWithAnUnreadableProtectedListProtectEveryContainer() throws {
        let folders = try Folders()
        defer { folders.remove() }
        var withoutList = Self.arguments(folders, ["max-cpus": "four"])
        let flag = try #require(withoutList.firstIndex(of: "--protected-containers"))
        withoutList.removeSubrange(flag...(flag + 1))
        let twice = Self.arguments(folders) + ["--protected-containers", "other"]
        for arguments in [withoutList, Self.arguments(folders, ["protected-containers": "-bad name"]), twice] {
            #expect(ConfigurationLoader.load(arguments: arguments).protectedContainers == .all, "\(arguments)")
        }
    }

    @Test func withSettingsThatCannotBeReadEveryContainerIsProtectedFromTheReadTools() async throws {
        let fixture = try await Fixture(
            containers: [Fixture.owned("web"), Fixture.foreign("db")], configurationState: .invalid(problem: "unreadable", protected: .all))
        defer { fixture.remove() }
        for (tool, arguments) in [(ToolName.containerInspect, ["id": Value.string("web")]), (.containerLogs, ["id": "db"]), (.containerStats, ["id": "web"])] {
            let result = await fixture.call(tool, arguments)
            #expect(result.refused(by: .ownershipProtected), "\(tool.rawValue): \(result.text)")
        }
        let text = await fixture.call(.containersList).text
        let start = try #require(text.firstIndex(of: "{"))
        let object = try #require(try JSONSerialization.jsonObject(with: Data(text[start...].utf8)) as? [String: Any])
        let rows = try #require(object["containers"] as? [[String: Any]])
        #expect(rows.map { Set($0.keys) } == [["id", "status", "protected"], ["id", "status", "protected"]])
    }

    @Test func withSettingsThatCannotBeUsedTheReadableProtectedListStillApplies() async throws {
        let fixture = try await Fixture(
            containers: [Fixture.owned("web"), Fixture.foreign("db")], configurationState: .invalid(problem: "bad", protected: .named(["db"])))
        defer { fixture.remove() }
        #expect(await fixture.call(.containerLogs, ["id": "db"]).refused(by: .ownershipProtected))
        #expect(await fixture.call(.containerLogs, ["id": "web"]).isError != true)
    }
}
