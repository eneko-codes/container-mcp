import Foundation

public enum ImageReference {
    static let dockerHubAliases: Set<String> = ["docker.io", "registry-1.docker.io", "index.docker.io"]

    static let longestReference = 512

    public static func isWellFormed(_ reference: String) -> Bool {
        guard !reference.isEmpty, reference.count <= longestReference else { return false }
        return reference.range(of: #"^[A-Za-z0-9][A-Za-z0-9._/:@+-]*$"#, options: .regularExpression) != nil
    }

    public static func domain(of reference: String, defaultDomain: String) -> String {
        guard let slash = reference.firstIndex(of: "/") else { return defaultDomain.lowercased() }
        let first = String(reference[..<slash])
        if first.contains(".") || first.contains(":") || first == "localhost" {
            return first.lowercased()
        }
        return defaultDomain.lowercased()
    }

    public static func isAllowed(domain: String, registries: [String]) -> Bool {
        let domain = domain.lowercased()
        if registries.contains(domain) { return true }
        if dockerHubAliases.contains(domain) {
            return registries.contains { dockerHubAliases.contains($0) }
        }
        return false
    }
}
