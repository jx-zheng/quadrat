import Foundation

/// Append-only UTF-8 names. A name that is ≤32 bytes and seen at least three times is interned.
/// The intern table is capped so a scan of millions of unique filenames does not keep a String per name.
public struct NameBlob: Equatable, Sendable {
    public private(set) var bytes: [UInt8] = []
    private var table: [UInt64: Entry] = [:]
    private static let tableCap = 8192

    private struct Entry: Equatable {
        var offset: UInt32
        var length: UInt8
        var count: UInt32
    }

    public init() {}

    public var storedBytes: Int { bytes.count }

    public mutating func reserveBytes(_ minimumCapacity: Int) {
        bytes.reserveCapacity(minimumCapacity)
    }

    public mutating func add(_ name: String) -> (offset: UInt32, length: UInt8) {
        var copy = name
        return copy.withUTF8 { addBuffer($0) }
    }

    public mutating func addUTF8(_ slice: ArraySlice<UInt8>) -> (offset: UInt32, length: UInt8) {
        slice.withUnsafeBufferPointer { addBuffer($0) }
    }

    private mutating func addBuffer(_ raw: UnsafeBufferPointer<UInt8>) -> (offset: UInt32, length: UInt8) {
        let count = min(255, raw.count)
        let length = UInt8(count)
        if count <= 32 {
            let hash = Self.fnv(raw, count: count)
            if let existing = table[hash], matches(existing, raw, count: count) {
                if existing.count >= 2 {
                    table[hash]!.count = existing.count &+ 1
                    return (existing.offset, existing.length)
                }
                table[hash]!.count = existing.count &+ 1
            } else if table[hash] == nil, table.count < Self.tableCap {
                let offset = appendBuffer(raw, count: count)
                table[hash] = Entry(offset: offset, length: length, count: 1)
                return (offset, length)
            }
        }
        return (appendBuffer(raw, count: count), length)
    }

    private func matches(_ entry: Entry, _ raw: UnsafeBufferPointer<UInt8>, count: Int) -> Bool {
        let start = Int(entry.offset)
        let end = start + Int(entry.length)
        guard end <= bytes.count, count == Int(entry.length) else { return false }
        for index in 0..<count {
            if bytes[start + index] != raw[index] { return false }
        }
        return true
    }

    private static func fnv(_ raw: UnsafeBufferPointer<UInt8>, count: Int) -> UInt64 {
        var hash: UInt64 = 14695981039346656037
        for index in 0..<count {
            hash ^= UInt64(raw[index])
            hash &*= 1099511628211
        }
        return hash
    }

    public func string(offset: UInt32, length: UInt8) -> String {
        let start = Int(offset)
        let end = start + Int(length)
        guard start >= 0, end <= bytes.count, start <= end else { return "" }
        return String(decoding: bytes[start..<end], as: UTF8.self)
    }

    private mutating func appendBuffer(_ raw: UnsafeBufferPointer<UInt8>, count: Int) -> UInt32 {
        let offset = UInt32(bytes.count)
        if count > 0, let base = raw.baseAddress {
            bytes.append(contentsOf: UnsafeBufferPointer(start: base, count: count))
        }
        return offset
    }
}
