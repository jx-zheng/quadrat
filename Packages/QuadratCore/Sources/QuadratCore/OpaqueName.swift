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

    /// A label for a hash or asset id: the largest readable descendant, or the content type.
    public static func meaningfulLabel(store: NodeStore, id: UInt32, metric: SizeMetric) -> String {
        let raw = store.name(of: id)
        if !raw.isEmpty, !isHashOrUUID(raw), !store.flags(id).contains(.opaqueName) {
            return raw
        }
        var bestName = ""
        var bestScore = Int.min
        var bestBytes: UInt64 = 0
        var seen = 0
        func consider(_ name: String, _ bytes: UInt64) {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || isHashOrUUID(trimmed) || boring(trimmed) { return }
            let score = interest(trimmed)
            if score > bestScore || (score == bestScore && bytes >= bestBytes) {
                bestName = trimmed
                bestScore = score
                bestBytes = bytes
            }
        }
        func walk(_ node: UInt32, _ depth: Int) {
            if depth > 4 || seen > 48 { return }
            var ranked: [(UInt32, UInt64)] = []
            var count = 0
            store.forEachChild(node) { child in
                if count >= 24 { return }
                count += 1
                seen += 1
                ranked.append((child, store.bytes(child, metric)))
            }
            ranked.sort { $0.1 > $1.1 }
            for (child, bytes) in ranked.prefix(8) {
                consider(store.name(of: child), bytes)
                if store.isDirectory(child) { walk(child, depth + 1) }
            }
        }
        walk(id, 0)
        if !bestName.isEmpty { return bestName }
        let lower = raw.lowercased()
        if lower.contains("simulatorruntime") || lower.contains("simulator") { return "Simulator Runtime" }
        let kind = store.kind(id).legendTitle
        if !kind.isEmpty, kind != "Other" { return kind }
        return raw
    }

    private static func boring(_ name: String) -> Bool {
        let lower = name.lowercased()
        let blocked = ["data", "contents", "assetdata", "info.plist", "payload", "restore", "system", "library"]
        return blocked.contains(lower)
    }

    private static func interest(_ name: String) -> Int {
        let lower = name.lowercased()
        var score = 0
        if lower.contains("ios") || lower.contains("xros") || lower.contains("watchos") || lower.contains("tvos") { score += 6 }
        if lower.contains("simulator") || lower.contains("runtime") { score += 5 }
        if lower.hasSuffix(".dmg") || lower.hasSuffix(".ipsw") || lower.hasSuffix(".cryptex") { score += 4 }
        if lower.contains(".") { score += 1 }
        return score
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
