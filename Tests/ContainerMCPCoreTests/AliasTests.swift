import Foundation
import Testing

@testable import ContainerMCPCore

@Suite("Finder aliases through a tool call")
struct AliasTests {

    private func makeAlias(_ alias: String, of original: String) throws {
        let data = try URL(fileURLWithPath: original).bookmarkData(options: .suitableForBookmarkFile)
        try URL.writeBookmarkData(data, to: URL(fileURLWithPath: alias))
    }

    private func build(_ fixture: Fixture, _ context: String) async -> ToolOutput {
        await fixture.call(.imageBuild, ["context_path": .string(context), "tag": "demo:1"])
    }

    private func run(_ fixture: Fixture, mounting hostPath: String) async -> ToolOutput {
        await fixture.call(
            .containerRun,
            [
                "image": "alpine:3.20", "name": "demo",
                "mounts": [.object(["host_path": .string(hostPath), "container_path": "/data"])],
            ])
    }

    @Test func aMountThroughAnAliasIsApprovedAsItsOriginalAndSaysSo() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        try makeAlias(fixture.writableRoot + "/shortcut", of: fixture.readOnlyRoot + "/project")
        let output = await run(fixture, mounting: fixture.writableRoot + "/shortcut/src")
        #expect(!output.isError, "\(output.text)")
        #expect(output.text.contains("is a Finder alias of"))
        #expect(output.text.contains("/Code/project"))
    }

    @Test func aBuildContextAndADockerfileMayBeAliases() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        try makeAlias(fixture.writableRoot + "/context", of: fixture.readOnlyRoot + "/build")
        let output = await build(fixture, fixture.writableRoot + "/context")
        #expect(!output.isError, "\(output.text)")
        #expect(output.text.contains("is a Finder alias of"))

        try makeAlias(fixture.writableRoot + "/app/Dockerfile", of: fixture.readOnlyRoot + "/build/Dockerfile")
        let outside = await build(fixture, fixture.writableRoot + "/app")
        #expect(outside.failure == "Refusal.\(Rule.buildContext.rawValue)", "\(outside.text)")
        #expect(outside.text.contains("resolves outside the build context"))
    }

    @Test(arguments: ["Outside", ".ssh", "Library/Keychains"])
    func anAliasThatLeadsWhereThePolicyDoesNotIsRefusedWithoutNamingTheOriginal(_ folder: String) async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let alias = fixture.readOnlyRoot + "/shortcut"
        try makeAlias(alias, of: fixture.home + "/" + folder)
        for output in [await run(fixture, mounting: alias), await build(fixture, alias)] {
            #expect(output.isError)
            #expect(output.text.contains("is a Finder alias whose original this server cannot read"), "\(output.text)")
            #expect(!output.text.contains(folder))
        }
    }

    @Test func anAliasWhoseOriginalIsGoneSaysSo() async throws {
        let fixture = try await Fixture()
        defer { fixture.remove() }
        let alias = fixture.readOnlyRoot + "/shortcut"
        try makeAlias(alias, of: fixture.readOnlyRoot + "/project")
        try FileManager.default.removeItem(atPath: fixture.readOnlyRoot + "/project")
        let output = await run(fixture, mounting: alias)
        #expect(output.refused(by: .aliasNotFollowed), "\(output.text)")
        #expect(output.text.contains("is a Finder alias whose original cannot be found"))
    }
}
