import Foundation

public enum ConfigurationState: Sendable, Equatable {
    case loaded(Configuration)
    case missing
    case writeToolsDisabled(Configuration)
    case invalid(problem: String, protected: ProtectedContainers = .all)

    public var configuration: Configuration? {
        if case .loaded(let configuration) = self { return configuration }
        return nil
    }

    public var readableSettings: Configuration? {
        switch self {
        case .loaded(let configuration), .writeToolsDisabled(let configuration): return configuration
        case .missing, .invalid: return nil
        }
    }

    public var protectedContainers: ProtectedContainers {
        switch self {
        case .loaded(let configuration), .writeToolsDisabled(let configuration): return .named(configuration.protectedContainers)
        case .missing: return .named([])
        case .invalid(_, let protected): return protected
        }
    }
}

public enum ConfigurationLoader {
    public static func load(arguments: [String]) -> ConfigurationState {
        guard !arguments.isEmpty else { return .missing }
        do {
            let writeToolsEnabled = try ConfigurationArguments.writeToolsEnabled(arguments)
            var configuration = try ConfigurationArguments.parse(arguments)
            for index in configuration.mountRoots.indices {
                let root = configuration.mountRoots[index]
                guard let resolved = PathResolution.resolveExisting(root.path) else {
                    return .invalid(problem: "the folder \(root.path) does not exist", protected: .named(configuration.protectedContainers))
                }
                configuration.mountRoots[index].resolvedPath = resolved
            }
            for name in configuration.protectedContainers where !ContainerName.isValid(name) {
                return .invalid(problem: "protected container name \"\(name)\" is not a valid container name", protected: .all)
            }
            return writeToolsEnabled ? .loaded(configuration) : .writeToolsDisabled(configuration)
        } catch {
            return .invalid(problem: "\(error)", protected: ConfigurationArguments.protectedContainersAlone(arguments))
        }
    }
}

public enum ProtectedContainers: Sendable, Equatable {
    case named([String])
    case all

    public func contains(_ id: String) -> Bool {
        switch self {
        case .named(let names): return names.contains(id)
        case .all: return true
        }
    }
}

public enum ContainerName {
    static let containerPattern = #"^[a-zA-Z0-9][a-zA-Z0-9_.-]+$"#
    static let longestContainerName = 63
    static let volumePattern = #"^[A-Za-z0-9][A-Za-z0-9_.-]*$"#
    static let longestVolumeName = 255
    static let longestNetworkName = 63
    static let networkPattern = "^[a-z0-9](?:[a-z0-9._-]{0,\(longestNetworkName - 2)}[a-z0-9])?$"

    public static func isValid(_ name: String) -> Bool {
        name.count <= longestContainerName && name.range(of: containerPattern, options: .regularExpression) != nil
    }

    public static func isValidVolume(_ name: String) -> Bool {
        name.count <= longestVolumeName && name.range(of: volumePattern, options: .regularExpression) != nil
    }

    public static func isValidNetwork(_ name: String) -> Bool {
        name.range(of: networkPattern, options: .regularExpression) != nil
    }
}
