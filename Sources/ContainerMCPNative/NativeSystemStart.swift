import ContainerAPIClient
import ContainerMCPCore
import ContainerPersistence
import ContainerPlugin
import ContainerizationError
import Foundation
import SystemPackage

extension NativeBackend {
    static let installRoot = FilePath("/usr/local")
    static let serviceLabel = "com.apple.container.apiserver"

    public func startSystem(progress: ProgressSink) async throws -> SystemStartReport {
        if (try? await ClientHealthCheck.ping(timeout: .seconds(3))) != nil {
            return SystemStartReport(notes: [])
        }
        let bridge = ProgressBridge(progress)
        await bridge.step("Registering the container service")

        let appRoot = ApplicationRoot.defaultPath
        try ConfigurationLoader.copyConfigurationToReadOnly(to: appRoot)

        let apiServer = Self.installRoot.appending("bin").appending("container-apiserver")
        guard let resolved = PathResolution.resolveExisting(apiServer.string) else {
            throw ContainerizationError(.notFound, message: "\(apiServer.string) not found; is the container package installed?")
        }

        let dataPath = appRoot.appending("apiserver")
        try FileManager.default.createDirectory(atPath: dataPath.string, withIntermediateDirectories: true)
        let plist = LaunchPlist(
            label: Self.serviceLabel, arguments: [resolved, "start"],
            environment: [
                ApplicationRoot.environmentName: appRoot.string,
                InstallRoot.environmentName: Self.installRoot.string,
            ],
            limitLoadToSessionType: [.Aqua, .Background, .System], runAtLoad: true, machServices: [Self.serviceLabel])
        let plistPath = dataPath.appending("apiserver.plist")
        try plist.encode().write(to: URL(fileURLWithPath: plistPath.string))
        try ServiceManager.register(plistPath: plistPath.string)

        await bridge.step("Waiting for the container service")
        do {
            _ = try await ClientHealthCheck.ping(timeout: .seconds(60))
        } catch {
            throw ContainerizationError(.internalError, message: "the container service did not answer after registration: \(error)")
        }

        var notes: [String] = []
        if (try? await ClientKernel.getDefaultKernel(for: .current)) == nil {
            notes.append("No default Linux kernel is configured, so containers cannot start yet. The user can install the recommended one in Terminal with: container system kernel set --recommended")
        }
        return SystemStartReport(notes: notes)
    }
}
