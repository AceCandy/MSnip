import Foundation

/// 单测与打包共用，确保审计过的键与实际替换的键完全一致。
/// 极简 Swift 词法扫描：跳过注释与普通/原始/多行字符串，但会进入插值表达式继续寻找嵌套的 `L(`
struct LocalizationScanner {
    private let chars: [Unicode.Scalar]
    private var i = 0
    private var line = 1
    private(set) var literals: [(range: Range<Int>, value: String)] = []
    private(set) var problems: [String] = []

    init(_ source: String) {
        chars = Array(source.unicodeScalars)
        scanCode(untilCloseParen: false)
    }

    /// 保留注释、插值外壳和参数，只替换键字面量（包括引号）。范围和原文均按 Unicode 标量计。
    func replacingKeys(using ids: [String: Int]) -> String? {
        guard problems.isEmpty else { return nil }
        var result = String.UnicodeScalarView(), cursor = 0
        for (range, value) in literals {
            guard let id = ids[value], range.lowerBound >= cursor else { return nil }
            result.append(contentsOf: chars[cursor..<range.lowerBound])
            result.append(contentsOf: String(id).unicodeScalars)
            cursor = range.upperBound
        }
        result.append(contentsOf: chars[cursor...])
        return String(result)
    }

    private func at(_ k: Int) -> Unicode.Scalar? { k < chars.count ? chars[k] : nil }
    private func isIdent(_ c: Unicode.Scalar) -> Bool { CharacterSet.alphanumerics.contains(c) || c == "_" }

    private mutating func scanCode(untilCloseParen: Bool) {
        var depth = 0
        while let c = at(i) {
            switch c {
            case "\n":
                line += 1; i += 1
            case "/" where at(i + 1) == "/":
                while let d = at(i), d != "\n" { i += 1 }
            case "/" where at(i + 1) == "*":
                i += 2
                var nesting = 1
                while let d = at(i), nesting > 0 {
                    if d == "/", at(i + 1) == "*" { nesting += 1; i += 2 }
                    else if d == "*", at(i + 1) == "/" { nesting -= 1; i += 2 }
                    else { if d == "\n" { line += 1 }; i += 1 }
                }
            case "(":
                depth += 1; i += 1
            case ")":
                i += 1
                if untilCloseParen && depth == 0 { return }
                depth -= 1
            case "#" where at(i + 1) == "\"" || at(i + 1) == "#":
                skipRawString()
            case "\"":
                _ = readString()
            case "L" where at(i + 1) == "(" && (i == 0 || !(isIdent(chars[i - 1]) || chars[i - 1] == ".")):
                let before = String(String.UnicodeScalarView(chars[max(0, i - 5)..<i]))
                i += 2
                depth += 1
                if before.hasSuffix("func ") { continue }
                guard at(i) == "\"" else { problems.append("第 \(line) 行 L( 后不是字符串字面量"); continue }
                let startLine = line, start = i
                let (value, interpolated, multiline) = readString()
                if multiline {
                    problems.append("第 \(startLine) 行 L() 不支持多行字符串")
                } else if interpolated {
                    problems.append("第 \(startLine) 行 L() 的键含插值，请改为 %@ 占位符")
                } else {
                    literals.append((start..<i, value))
                }
            default:
                i += 1
            }
        }
    }

    /// 读取以 `"` 或 `"""` 开头的字符串，遇到 `\(` 时递归扫描插值表达式
    private mutating func readString() -> (String, Bool, Bool) {
        let multiline = at(i + 1) == "\"" && at(i + 2) == "\""
        i += multiline ? 3 : 1
        var value = String.UnicodeScalarView()
        var interpolated = false
        while let c = at(i) {
            if c == "\"" {
                if !multiline { i += 1; break }
                if at(i + 1) == "\"" && at(i + 2) == "\"" { i += 3; break }
            }
            if c == "\n" {
                line += 1
                if !multiline { i += 1; break }
            }
            if c == "\\", let e = at(i + 1) {
                i += 2
                switch e {
                case "n": value.append("\n")
                case "t": value.append("\t")
                case "r": value.append("\r")
                case "0": value.append("\0")
                case "(":
                    interpolated = true
                    scanCode(untilCloseParen: true)
                case "u":
                    var hex = ""
                    i += 1
                    while let h = at(i), h != "}" { hex.unicodeScalars.append(h); i += 1 }
                    i += 1
                    if let v = UInt32(hex, radix: 16), let s = Unicode.Scalar(v) { value.append(s) }
                default: value.append(e)
                }
                continue
            }
            value.append(c)
            i += 1
        }
        return (String(value), interpolated, multiline)
    }

    private mutating func skipRawString() {
        var hashes = 0
        while at(i) == "#" { hashes += 1; i += 1 }
        guard at(i) == "\"" else { return }
        let multiline = at(i + 1) == "\"" && at(i + 2) == "\""
        let quotes = multiline ? 3 : 1
        i += quotes
        while let c = at(i) {
            if c == "\n" { line += 1 }
            if c == "\\" {
                var k = i + 1
                while k <= i + hashes, at(k) == "#" { k += 1 }
                if k == i + hashes + 1, let escaped = at(k) {
                    i = k + 1
                    if escaped == "(" { scanCode(untilCloseParen: true) }
                    continue
                }
            }
            if c == "\"" {
                var k = i
                var q = 0
                while at(k) == "\"", q < quotes { q += 1; k += 1 }
                var h = 0
                while at(k) == "#", h < hashes { h += 1; k += 1 }
                if q == quotes && h == hashes { i = k; return }
            }
            i += 1
        }
    }
}
