import Foundation

public enum Rule: String, Sendable, Codable, CaseIterable {
    case configurationMissing = "config.missing"
    case configurationInvalid = "config.invalid"
    case configurationWriteToolsOff = "config.write-tools-off"
    case serviceVersionMismatch = "service.version-mismatch"
    case inputInvalid = "input.invalid"
    case aliasNotFollowed = "path.alias"
    case mountOutsideRoots = "mount.outside-roots"
    case mountProtected = "mount.protected"
    case mountWritableNotAllowed = "mount.writable-not-allowed"
    case mountVolumeNotOwned = "mount.volume-not-owned"
    case networkNotAllowed = "network.not-allowed"
    case portOutOfRange = "port.out-of-range"
    case portDuplicate = "port.duplicate"
    case environmentKeyOnly = "env.key-only"
    case environmentInvalid = "env.invalid"
    case ownershipUnlabelled = "ownership.unlabelled"
    case ownershipProtected = "ownership.protected"
    case ownershipInfrastructure = "ownership.infrastructure"
    case ownershipImageNotOwned = "ownership.image-not-owned"
    case ownershipImageTagTaken = "ownership.image-tag-taken"
    case stateNotRunning = "state.not-running"
    case stateRunning = "state.running"
    case boundsResultSize = "bounds.result-size"
    case imageRegistry = "image.registry"
    case buildContext = "build.context"
    case nameMismatch = "name.mismatch"
    case notFound = "object.not-found"
    case confirmationMissing = "confirm.missing"
    case storedConfiguration = "start.stored-configuration"
}

public struct Refusal: Error, Sendable, Equatable, CustomStringConvertible {
    public let rule: Rule
    public let reason: String
    public let allowed: String

    public init(_ rule: Rule, _ reason: String, allowed: String) {
        self.rule = rule
        self.reason = reason
        self.allowed = allowed
    }

    static let listedEntries = 5

    static func list(_ entries: [String]) -> String {
        let shown = entries.prefix(listedEntries).map(ToolStandard.echo).joined(separator: ", ")
        let others = entries.count - listedEntries
        return others > 0 ? "\(shown) and \(others) more" : shown
    }

    public var description: String {
        "Refused by rule \(rule.rawValue): \(reason). Allowed: \(allowed)"
    }
}
