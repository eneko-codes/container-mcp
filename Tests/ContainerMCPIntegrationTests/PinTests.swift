import Foundation
import Testing

@testable import ContainerMCPNative

@Suite("The packages the container service's messages depend on are pinned")
struct PinTests {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    @Test("Every dependency of Package.swift is pinned with exact")
    func everyDependencyIsExact() throws {
        let package = try String(contentsOf: Self.root.appending(path: "Package.swift"), encoding: .utf8)
        let declarations = package.components(separatedBy: "\n").filter { $0.contains(".package(url:") }
        #expect(!declarations.isEmpty)
        for declaration in declarations {
            #expect(declaration.contains("exact:"), "Pin it with exact: \(declaration)")
        }
    }

    @Test("The release the server expects is the one Package.swift and Package.resolved pin")
    func expectedServiceVersionIsPinned() throws {
        let package = try String(contentsOf: Self.root.appending(path: "Package.swift"), encoding: .utf8)
        #expect(package.contains("apple/container.git\", exact: \"\(NativeBackend.expectedServiceVersion)\""))
        let resolved = try Data(contentsOf: Self.root.appending(path: "Package.resolved"))
        let pins = try #require(
            (try JSONSerialization.jsonObject(with: resolved) as? [String: Any])?["pins"] as? [[String: Any]])
        let container = try #require(pins.first { $0["identity"] as? String == "container" })
        #expect((container["state"] as? [String: Any])?["version"] as? String == NativeBackend.expectedServiceVersion)
    }
}
