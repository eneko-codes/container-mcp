enum Schema {
    static func object(_ properties: [String: Value], required: [String] = []) -> Value {
        var schema: [String: Value] = [
            "type": "object",
            "properties": .object(properties),
            "additionalProperties": false,
        ]
        if !required.isEmpty { schema["required"] = .array(required.map { .string($0) }) }
        return .object(schema)
    }

    static func string(_ description: String, pattern: String? = nil, maxLength: Int? = nil) -> Value {
        var schema: [String: Value] = ["type": "string", "description": .string(description)]
        if let pattern { schema["pattern"] = .string(pattern) }
        if let maxLength { schema["maxLength"] = .int(maxLength) }
        return .object(schema)
    }

    static func enumeration(_ description: String, _ values: [String], default fallback: String? = nil) -> Value {
        var schema: [String: Value] = ["type": "string", "description": .string(description), "enum": .array(values.map { .string($0) })]
        if let fallback { schema["default"] = .string(fallback) }
        return .object(schema)
    }

    static func integer(_ description: String, minimum: Int? = nil, maximum: Int? = nil, default fallback: Int? = nil) -> Value {
        var schema: [String: Value] = ["type": "integer", "description": .string(description)]
        if let minimum { schema["minimum"] = .int(minimum) }
        if let maximum { schema["maximum"] = .int(maximum) }
        if let fallback { schema["default"] = .int(fallback) }
        return .object(schema)
    }

    static func boolean(_ description: String, default fallback: Bool? = nil) -> Value {
        var schema: [String: Value] = ["type": "boolean", "description": .string(description)]
        if let fallback { schema["default"] = .bool(fallback) }
        return .object(schema)
    }

    static func array(_ items: Value, _ description: String, maxItems: Int) -> Value {
        .object(["type": "array", "description": .string(description), "items": items, "maxItems": .int(maxItems)])
    }

    static let longestPath = 4_096
    static let longestName = 128

    static let containerID = string("Name of the container, which is also its ID.", pattern: ContainerName.containerPattern, maxLength: ContainerName.longestContainerName)
    static let environment = array(
        string("KEY=value.", pattern: Policy.environmentEntryPattern, maxLength: Policy.longestArgument),
        "Environment variables as KEY=value entries.", maxItems: Policy.maximumArguments)
    static let arguments = array(
        string("One argument.", maxLength: Policy.longestArgument),
        "Argument array; the first element is the executable.", maxItems: Policy.maximumArguments)
}

extension Schema {
    static func validate(_ arguments: [String: Value]?, for tool: ToolName) throws(Refusal) {
        guard let schema = ToolCatalog.tools.first(where: { $0.name == tool.rawValue })?.inputSchema else { return }
        try validate(.object(arguments ?? [:]), against: schema, path: "arguments")
    }

    static func validate(_ value: Value, against schema: Value, path: String) throws(Refusal) {
        guard let fields = schema.objectValue else { return }
        switch (fields["type"]?.stringValue, value) {
        case ("string", .string(let text)):
            if let maximum = fields["maxLength"]?.intValue, text.unicodeScalars.count > maximum {
                throw Refusal(.inputInvalid, "\(path) is \(text.unicodeScalars.count) characters long", allowed: "at most \(maximum) characters")
            }
            if let allowed = fields["enum"]?.arrayValue?.compactMap(\.stringValue), !allowed.contains(text) {
                throw Refusal(.inputInvalid, "\(path) is not one of the values allowed", allowed: allowed.joined(separator: ", "))
            }
        case ("array", .array(let items)):
            if let maximum = fields["maxItems"]?.intValue, items.count > maximum {
                throw Refusal(.inputInvalid, "\(path) holds \(items.count) entries", allowed: "at most \(maximum) entries")
            }
            if let element = fields["items"] {
                for (index, item) in items.enumerated() { try validate(item, against: element, path: "\(path)[\(index)]") }
            }
        case ("object", .object(let members)):
            let properties = fields["properties"]?.objectValue ?? [:]
            for (name, member) in members.sorted(by: { $0.key < $1.key }) {
                if let memberSchema = properties[name] { try validate(member, against: memberSchema, path: "\(path).\(name)") }
            }
        default:
            break
        }
    }
}
