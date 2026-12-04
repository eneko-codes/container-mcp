import ContainerResource
import ContainerizationOCI
import Testing

@testable import ContainerMCPNative

/// The redaction `container_inspect` applies to a container's environment before it leaves
/// the native backend. It needs no container service, so it runs with every `swift test`.
@Suite struct RedactionTests {

    @Test func aValueIsReplacedAndItsKeyKept() {
        #expect(NativeBackend.redact("API_TOKEN=example-value") == "API_TOKEN=<redacted>")
        #expect(NativeBackend.redact("URL=https://user:pass@example.com/a=b") == "URL=<redacted>")
        #expect(NativeBackend.redact("EMPTY=") == "EMPTY=<redacted>")
    }

    @Test func anEntryWithoutAValueHasNothingToHide() {
        #expect(NativeBackend.redact("KEYONLY") == "KEYONLY")
    }

    @Test func theDescriptionCarriesNoEnvironmentValue() throws {
        let process = ProcessConfiguration(
            executable: "/bin/sh", arguments: [], environment: ["API_TOKEN=example-value", "PATH=/usr/bin"],
            workingDirectory: "/", terminal: false, user: .id(uid: 0, gid: 0))
        let image = ImageDescription(
            reference: "docker.io/library/alpine:latest",
            descriptor: Descriptor(mediaType: "application/vnd.oci.image.index.v1+json", digest: "sha256:a", size: 1))
        let snapshot = ContainerSnapshot(
            configuration: ContainerConfiguration(id: "web", image: image, process: process), status: .running, networks: [])
        let redacted = NativeBackend.redactingEnvironment(of: snapshot)
        #expect(redacted.configuration.initProcess.environment == ["API_TOKEN=<redacted>", "PATH=<redacted>"])
        #expect(redacted.configuration.initProcess.executable == "/bin/sh")
    }
}
