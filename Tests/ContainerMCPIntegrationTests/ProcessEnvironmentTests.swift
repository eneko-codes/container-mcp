import ContainerizationOCI
import Foundation
import Testing

@testable import ContainerMCPCore
@testable import ContainerMCPNative

@Suite(.serialized) struct ProcessEnvironmentTests {
    static func specification(environment: [String]) -> RunSpecification {
        RunSpecification(
            name: "web", image: "docker.io/library/alpine:latest", command: ["sleep", "10"], entrypoint: nil,
            environment: environment, workingDirectory: nil, user: nil, cpus: 1, memoryMiB: 512, ports: [], bindMounts: [],
            volumeMounts: [], network: nil, readOnlyRootFilesystem: false, useInit: false, start: true, labels: [:])
    }

    @Test func theHostEnvironmentNeverReachesTheContainer() throws {
        setenv("CONTAINER_MCP_TEST_SECRET", "from-host", 1)
        defer { unsetenv("CONTAINER_MCP_TEST_SECRET") }
        let image = ImageConfig(env: ["PATH=/usr/bin", "KEYONLY", "MODE=image"])
        let process = try NativeBackend.process(
            for: Self.specification(environment: ["MODE=dev", "CONTAINER_MCP_TEST_SECRET="]), imageConfiguration: image)
        #expect(process.environment == ["PATH=/usr/bin", "MODE=dev", "CONTAINER_MCP_TEST_SECRET="])
        #expect(!process.environment.contains { $0.contains("from-host") })
        #expect(process.executable == "sleep")
        #expect(process.arguments == ["10"])
    }
}
