final class Arguments {
    private let values: [String: Value]
    private let place: String

    private(set) var notices: [String] = []

    init(_ values: [String: Value]?, allowed: Set<String>, place: String = "arguments") throws(Refusal) {
        let values = values ?? [:]
        if let unknown = values.keys.sorted().first(where: { !allowed.contains($0) }) {
            throw Refusal(.inputInvalid, "unknown field \"\(ToolStandard.echo(unknown))\" in \(place)", allowed: "only the fields in the tool's input schema: \(allowed.sorted().joined(separator: ", "))")
        }
        self.values = values
        self.place = place
    }

    private func invalid(_ key: String, _ expected: String) -> Refusal {
        Refusal(.inputInvalid, "\(place).\(key) must be \(expected)", allowed: "values matching the tool's input schema")
    }

    func string(_ key: String) throws(Refusal) -> String? {
        guard let value = values[key], !value.isNull else { return nil }
        guard let text = value.stringValue else { throw invalid(key, "a string") }
        return text
    }

    func requiredString(_ key: String) throws(Refusal) -> String {
        guard let text = try string(key) else { throw invalid(key, "present") }
        return text
    }

    func integer(_ key: String) throws(Refusal) -> Int? {
        guard let value = values[key], !value.isNull else { return nil }
        guard let number = value.intValue else { throw invalid(key, "an integer") }
        return number
    }

    func wasGiven(_ key: String) -> Bool {
        guard let value = values[key] else { return false }
        return !value.isNull
    }

    func optionalQuantity(_ key: String, in range: ClosedRange<Int>) throws(Refusal) -> Int? {
        guard let asked = try integer(key) else { return nil }
        return ToolStandard.clamp(asked, to: range, argument: key, notices: &notices)
    }

    func quantity(_ key: String, default fallback: Int, in range: ClosedRange<Int>) throws(Refusal) -> Int {
        try optionalQuantity(key, in: range) ?? fallback
    }

    func page(defaultLimit: Int, limits: ClosedRange<Int>) throws(Refusal) -> (limit: Int, offset: Int) {
        (
            try quantity("limit", default: defaultLimit, in: limits),
            try quantity("offset", default: 0, in: ToolCatalog.offsetRange)
        )
    }

    static let maxCharactersRange = 1...(ToolStandard.longestResult / 2)

    func window() throws(Refusal) -> (characterOffset: Int, maxCharacters: Int) {
        (
            try quantity("character_offset", default: 0, in: ToolCatalog.offsetRange),
            try quantity("max_characters", default: ToolStandard.usualPage, in: Self.maxCharactersRange)
        )
    }

    func requireOnlyWhole(_ name: String) throws(Refusal) {
        for other in ["limit", "offset"] where wasGiven(other) {
            throw Refusal(.inputInvalid, "\(other) cannot be given with \(name), which returns one row whole", allowed: "either \(name), or limit and offset")
        }
    }

    func requireConfirmation(consequence: String) throws(Refusal) {
        guard try boolean("confirm", default: false) else {
            throw Refusal(
                .confirmationMissing, "this call needs confirm=true. \(consequence)",
                allowed: "the same call with confirm=true, once the person has agreed")
        }
    }

    func requiredExpectedName() throws(Refusal) -> String {
        let name = try requiredString("expected_name")
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw invalid("expected_name", "the name the caller believes the object has, not empty")
        }
        return name
    }

    func boolean(_ key: String, default fallback: Bool) throws(Refusal) -> Bool {
        guard let value = values[key], !value.isNull else { return fallback }
        guard let flag = value.boolValue else { throw invalid(key, "true or false") }
        return flag
    }

    func stringArray(_ key: String) throws(Refusal) -> [String] {
        guard let value = values[key], !value.isNull else { return [] }
        guard let items = value.arrayValue else { throw invalid(key, "an array of strings") }
        var result: [String] = []
        for (index, item) in items.enumerated() {
            guard case .string(let text) = item else { throw invalid("\(key)[\(index)]", "a string") }
            result.append(text)
        }
        return result
    }

    func objectArray(_ key: String, allowed: Set<String>) throws(Refusal) -> [Arguments] {
        guard let value = values[key], !value.isNull else { return [] }
        guard let items = value.arrayValue else { throw invalid(key, "an array of objects") }
        var result: [Arguments] = []
        for (index, item) in items.enumerated() {
            guard let object = item.objectValue else { throw invalid("\(key)[\(index)]", "an object") }
            result.append(try Arguments(object, allowed: allowed, place: "\(place).\(key)[\(index)]"))
        }
        return result
    }
}
