import Foundation
import XCTest

/// User-facing copy stays flat. The banned list is the Anti-Slop Protocol adapted for UI strings.
final class CopyAuditTests: XCTestCase {
    private let phrases = [
        "oops", "great!", "enjoy",
        "might", "could", "may", "simply", "just", "easily",
        "in many cases", "could potentially",
        "experience", "solution", "seamless", "powerful", "insights",
        "unlock", "streamline", "effortless",
        "at a glance", "all in one place", "get started", "take control",
        "10x"
    ]

    private let uiFiles = [
        "App/Views.swift",
        "App/QuadratApp.swift",
        "App/AppModel.swift",
        "App/BuildInfo.swift",
        "Packages/QuadratCore/Sources/QuadratCore/ContentKind.swift"
    ]

    func testUIStringsAvoidTheBannedList() throws {
        let root = repoRoot()
        var failures: [String] = []
        for relative in uiFiles {
            let text = try String(contentsOf: root.appendingPathComponent(relative), encoding: .utf8)
            for literal in stringLiterals(in: text) {
                failures.append(contentsOf: problems(in: literal, where: relative))
            }
        }
        let readme = try String(contentsOf: root.appendingPathComponent("README.md"), encoding: .utf8)
        failures.append(contentsOf: problems(in: readme, where: "README.md"))
        if readme.contains("—") || readme.contains("–") {
            failures.append("README.md contains an em dash or an en dash")
        }
        XCTAssertTrue(failures.isEmpty, failures.joined(separator: "\n"))
    }

    private func problems(in text: String, where file: String) -> [String] {
        var found: [String] = []
        let folded = text.lowercased()
        for phrase in phrases where containsWord(phrase, in: folded) {
            found.append("\(file): \"\(text)\" contains \"\(phrase)\"")
        }
        if text.contains("!") {
            found.append("\(file): \"\(text)\" contains '!'")
        }
        if text.unicodeScalars.contains(where: { $0.value >= 0x1F300 && $0.value <= 0x1FAFF }) {
            found.append("\(file): \"\(text)\" contains an emoji")
        }
        return found
    }

    private func containsWord(_ phrase: String, in text: String) -> Bool {
        let pattern = "\\b" + NSRegularExpression.escapedPattern(for: phrase) + "\\b"
        guard let expression = try? NSRegularExpression(pattern: pattern, options: []) else { return false }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return expression.firstMatch(in: text, options: [], range: range) != nil
    }

    /// Double-quoted Swift literals, including the simple escapes `\"` and `\\`.
    private func stringLiterals(in source: String) -> [String] {
        var literals: [String] = []
        var index = source.startIndex
        while index < source.endIndex {
            guard source[index] == "\"" else {
                index = source.index(after: index)
                continue
            }
            var cursor = source.index(after: index)
            var body = ""
            var closed = false
            while cursor < source.endIndex {
                let character = source[cursor]
                if character == "\\" {
                    let next = source.index(after: cursor)
                    guard next < source.endIndex else { break }
                    body.append(source[next])
                    cursor = source.index(after: next)
                    continue
                }
                if character == "\"" {
                    closed = true
                    cursor = source.index(after: cursor)
                    break
                }
                body.append(character)
                cursor = source.index(after: cursor)
            }
            if closed, !body.isEmpty { literals.append(body) }
            index = cursor
        }
        return literals
    }

    private func repoRoot() -> URL {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<6 {
            url.deleteLastPathComponent()
            if FileManager.default.fileExists(atPath: url.appendingPathComponent("README.md").path),
               FileManager.default.fileExists(atPath: url.appendingPathComponent("App").path) {
                return url
            }
        }
        XCTFail("repo root not found from \(#filePath)")
        return url
    }
}
