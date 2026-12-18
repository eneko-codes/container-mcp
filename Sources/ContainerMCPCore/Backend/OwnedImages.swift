import Foundation

public actor OwnedImages {
    private struct State: Codable {
        var version = 1
        var ownedImages: [String] = []
    }

    private let path: String?
    private var references: Set<String>

    public init(path: String?) {
        self.path = path
        references = []
        guard let path, FileManager.default.fileExists(atPath: path) else { return }
        do {
            let state = try JSONDecoder().decode(State.self, from: try Data(contentsOf: URL(fileURLWithPath: path)))
            references = Set(state.ownedImages)
        } catch {
            FileHandle.standardError.write(Data("container-mcp: cannot read the owned image list: \(Self.kind(of: error))\n".utf8))
        }
    }

    public var all: Set<String> { references }

    private static func kind(of error: Error) -> String {
        let bridged = error as NSError
        return "\(bridged.domain)#\(bridged.code)"
    }

    public func add(_ reference: String) {
        references.insert(reference)
        save()
    }

    public func remove(_ reference: String) {
        references.remove(reference)
        save()
    }

    private func save() {
        guard let path else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            let directory = (path as NSString).deletingLastPathComponent
            try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let data = try encoder.encode(State(ownedImages: references.sorted()))
            try data.write(to: URL(fileURLWithPath: path), options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        } catch {
            FileHandle.standardError.write(Data("container-mcp: cannot save the owned image list: \(Self.kind(of: error))\n".utf8))
        }
    }
}
