import Foundation

/// The manual shows DJI Mic Mini-XXXXXX. Accept the bare name and the
/// compact/separated macOS spellings, never an arbitrary model suffix.
/// This is a discovery filter, not proof of identity.
public enum MiniName {
    public static func matches(_ name: String) -> Bool {
        let label = name.lowercased().trimmingCharacters(in: .whitespaces)
        for prefix in ["dji mic mini", "djimicmini"] where label.hasPrefix(prefix) {
            let rest = label.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
            if rest.isEmpty { return true }
            let id: Substring
            if rest.first == "(", rest.last == ")" {
                id = rest.dropFirst().dropLast()
            } else if rest.first == "-" || rest.first == "_" {
                id = rest.dropFirst()
            } else {
                return false
            }
            let code = id.trimmingCharacters(in: .whitespaces).utf8
            return code.count == 6 && code.allSatisfy { (48...57).contains($0) || (97...122).contains($0) }
        }
        return false
    }
}
