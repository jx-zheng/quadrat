import Foundation

/// Hash, UUID, and other machine-generated names. These never get their own labelled tile.
public enum OpaqueName {
    public static func isHashOrUUID(_ name: String) -> Bool {
        let base = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !base.isEmpty else { return false }
        if isOpaqueToken(base) { return true }
        // `deadbeef….asset` is still a generated id. The extension is not the name.
        if let dot = base.lastIndex(of: "."), dot > base.startIndex {
            let stem = String(base[..<dot])
            if stem.count >= 8, isOpaqueToken(stem) { return true }
        }
        return false
    }

    private static func isOpaqueToken(_ base: String) -> Bool {
        if looksLikeUUID(base) || isHexToken(base) { return true }
        let stripped = stripVendorPrefix(base)
        if stripped != base {
            return looksLikeUUID(stripped) || isHexToken(stripped)
        }
        return false
    }

    /// Hex, or hex with `-` / `_` separators, long enough to be a generated id.
    private static func isHexToken(_ name: String) -> Bool {
        let compact = name.filter(\.isHexDigit)
        let extras = name.filter { $0 == "-" || $0 == "_" || $0 == "." }
        guard compact.count + extras.count == name.count, compact.count >= 6 else {
            if compact.count == name.count, compact.count >= 2, compact.count <= 5,
               name == name.uppercased() || name == name.lowercased() {
                return true
            }
            if name.allSatisfy(\.isNumber), name.count >= 5 { return true }
            return false
        }
        return true
    }

    private static func stripVendorPrefix(_ name: String) -> String {
        let lower = name.lowercased()
        let prefixes = ["com.apple.", "com_apple_", "com.google.", "group.com.", "group."]
        for prefix in prefixes where lower.hasPrefix(prefix) {
            return String(name.dropFirst(prefix.count))
        }
        return name
    }

    private static func looksLikeUUID(_ name: String) -> Bool {
        let parts = name.split(separator: "-")
        let lengths = [8, 4, 4, 4, 12]
        guard parts.count == 5 else { return false }
        return zip(parts, lengths).allSatisfy { part, count in
            part.count == count && part.allSatisfy(\.isHexDigit)
        }
    }
}
