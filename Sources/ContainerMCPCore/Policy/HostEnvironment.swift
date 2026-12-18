import Darwin
import Foundation

public enum HostEnvironment {
    public static let kept: Set<String> = ["HOME", "USER", "LOGNAME", "TMPDIR", "PATH"]

    public static func scrub() {
        for name in namesToRemove(from: currentNames()) {
            unsetenv(name)
        }
        setenv("PATH", "/usr/bin:/bin:/usr/sbin:/sbin", 1)
    }

    static func namesToRemove(from names: [String]) -> [String] {
        names.filter { !kept.contains($0) }
    }

    static func currentNames() -> [String] {
        var names: [String] = []
        var pointer = environ
        while let entry = pointer.pointee {
            let text = String(cString: entry)
            if let equals = text.firstIndex(of: "=") { names.append(String(text[..<equals])) }
            pointer += 1
        }
        return names
    }
}
