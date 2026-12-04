import Foundation

/// The outcome of reading the policy at startup. Anything but `.loaded` leaves the server in
/// read-only mode.
public enum ConfigurationState: Sendable, Equatable {
    case loaded(Configuration)
    /// The server was started without policy options, for example outside the desktop extension.
    case missing
    /// The user left the extension's "Allow write tools" setting off. The settings are still read,
    /// so that the protected list keeps applying to the read tools.
    case writeToolsDisabled(Configuration)
    /// The settings could not be used. `protected` is what could still be read of the
    /// protected list, which the read tools keep following.
    case invalid(problem: String, protected: ProtectedContainers = .all)

    /// The settings when write tools may use them.
    public var configuration: Configuration? {
        if case .loaded(let configuration) = self { return configuration }
        return nil
    }

    /// The settings whenever they could be read, which is what the read tools follow.
    public var readableSettings: Configuration? {
        switch self {
        case .loaded(let configuration), .writeToolsDisabled(let configuration): return configuration
        case .missing, .invalid: return nil
        }
    }

    /// The containers no tool may touch. Started without settings, the server has no list;
    /// with settings it cannot read, it keeps what it could read of the list.
    public var protectedContainers: ProtectedContainers {
        switch self {
        case .loaded(let configuration), .writeToolsDisabled(let configuration): return .named(configuration.protectedContainers)
        case .missing: return .named([])
        case .invalid(_, let protected): return protected
        }
    }
}

public enum ConfigurationLoader {
    /// Reads the policy from the server's launch arguments.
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

/// The containers no tool may touch.
public enum ProtectedContainers: Sendable, Equatable {
    case named([String])
    /// The list could not be read, so no container is known to be safe to touch.
    case all

    public func contains(_ id: String) -> Bool {
        switch self {
        case .named(let names): return names.contains(id)
        case .all: return true
        }
    }
}

/// Naming rules the container service applies; checked early so refusals are clear.
public enum ContainerName {
    /// `ManagedContainer.nameValid` in apple/container 1.7.1.
    static let containerPattern = #"^[a-zA-Z0-9][a-zA-Z0-9_.-]+$"#
    static let longestContainerName = 63
    /// `VolumeStorage.isValidVolumeName` in apple/container 1.7.1.
    static let volumePattern = #"^[A-Za-z0-9][A-Za-z0-9_.-]*$"#
    static let longestVolumeName = 255
    /// `NetworkResource.nameValid` in apple/container 1.7.1: the pattern itself holds the length.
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
