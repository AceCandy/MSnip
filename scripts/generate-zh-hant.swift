#!/usr/bin/env swift
// 由英文译文表生成繁体中文（台湾用语）译文表 Resources/zh-Hant.lproj/Localizable.strings：
// 逐行沿用 en 表的键序与分组注释，每个键（简体原文）先按 scripts/zh-hant-terms.tsv 的 source 规则改写，
// 再整批交给 OpenCC s2twp 转换，然后依次替换 phrase 词组、套用 entry 整条覆盖。重复运行结果逐字节相同。
// 用法：swift scripts/generate-zh-hant.swift（需先 brew install opencc，从 PATH 中查找）
import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("❌ \(message)\n".utf8))
    exit(1)
}

let root = URL(fileURLWithPath: #filePath).standardizedFileURL.deletingLastPathComponent().deletingLastPathComponent()
let enURL = root.appendingPathComponent("Resources/en.lproj/Localizable.strings")
let termsURL = root.appendingPathComponent("scripts/zh-hant-terms.tsv")
let outURL = root.appendingPathComponent("Resources/zh-Hant.lproj/Localizable.strings")

let header = [
    "/* MSnip 繁體中文（台灣）介面文案，由 scripts/generate-zh-hant.swift 生成，請改 scripts/zh-hant-terms.tsv 後重新生成，不要直接編輯。 */",
    "/* 鍵是 Swift 裡傳給 L(\"…\") 的簡體原文；缺少的條目在執行時自動轉成繁體。%@ / %1$@ 佔位符須與鍵一致，每條註解只能寫在一行：bundle.sh 會刪掉整行註解。 */",
]

// 条目行：「"键" = "值";」，键值都是 .strings 的转义写法（\" \n \\ 原样保留）
let entryPattern = try! Regex(#"^"((?:[^"\\]|\\.)*)" = "((?:[^"\\]|\\.)*)";$"#)
let escapedBody = try! Regex(#"^(?:[^"\\]|\\.)*$"#)
let placeholder = try! Regex(#"%(?:\d+\$@|@|%)?"#)
let escape = try! Regex(#"\\."#)

func signature(_ text: String, _ pattern: Regex<AnyRegexOutput>) -> [Substring] {
    text.matches(of: pattern).map { text[$0.range] }
}

// 1. 读 en 表：开头连续的注释行是英文说明，换成上面的繁体说明；其余注释与空行原样保留
guard let enText = try? String(contentsOf: enURL, encoding: .utf8) else { fail("读不到 \(enURL.path)") }
var enLines = enText.components(separatedBy: "\n")
if enLines.last == "" { enLines.removeLast() }
let headerCount = enLines.prefix { $0.hasPrefix("/*") }.count
var keys: [String] = []
var keyLineIndex: [Int] = []
for (i, line) in enLines.enumerated() where line.hasPrefix("\"") {
    guard let m = line.wholeMatch(of: entryPattern), let key = m.output[1].substring else {
        fail("en 表第 \(i + 1) 行不是单行条目：\(line)")
    }
    keys.append(String(key))
    keyLineIndex.append(i)
}

// 2. 读用语表：source 行在 OpenCC 之前改写简体原文，phrase 行替换 OpenCC 输出，都按行序执行；entry 行按源键整条覆盖
struct Phrase { let from: String, to: String, line: Int; var hits = 0 }
var sources: [Phrase] = [], phrases: [Phrase] = []
var overrides: [String: (value: String, line: Int)] = [:]
guard let termsText = try? String(contentsOf: termsURL, encoding: .utf8) else { fail("读不到 \(termsURL.path)") }
for (i, raw) in termsText.components(separatedBy: "\n").enumerated() where !raw.isEmpty && !raw.hasPrefix("#") {
    let cols = raw.components(separatedBy: "\t")
    guard cols.count == 3, !cols[1].isEmpty else { fail("用语表第 \(i + 1) 行应为「类型<TAB>原文<TAB>替换」：\(raw)") }
    switch cols[0] {
    case "source": sources.append(Phrase(from: cols[1], to: cols[2], line: i + 1))
    case "phrase": phrases.append(Phrase(from: cols[1], to: cols[2], line: i + 1))
    case "entry":
        guard keys.contains(cols[1]) else { fail("用语表第 \(i + 1) 行覆盖的键已不在 en 表：\(cols[1])") }
        guard overrides[cols[1]] == nil else { fail("用语表第 \(i + 1) 行重复覆盖：\(cols[1])") }
        overrides[cols[1]] = (cols[2], i + 1)
    default: fail("用语表第 \(i + 1) 行类型只能是 source、phrase 或 entry：\(raw)")
    }
}

func apply(_ rules: inout [Phrase], to text: String) -> String {
    var text = text
    for r in rules.indices where text.contains(rules[r].from) {
        text = text.replacingOccurrences(of: rules[r].from, with: rules[r].to)
        rules[r].hits += 1
    }
    return text
}

// 3. 所有键一次交给 OpenCC，每行一个键（键里的换行是转义写法 \n，不会拆行）
let pathDirs = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":")
guard let opencc = pathDirs.map({ "\($0)/opencc" }).first(where: FileManager.default.isExecutableFile(atPath:)) else {
    fail("PATH 中找不到 opencc，请先 brew install opencc")
}
let inputs = keys.map { apply(&sources, to: $0) }
let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("msnip-zh-hant-\(getpid())")
try! FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: tmp) }
let tmpIn = tmp.appendingPathComponent("in.txt"), tmpOut = tmp.appendingPathComponent("out.txt")
try! (inputs.joined(separator: "\n") + "\n").write(to: tmpIn, atomically: true, encoding: .utf8)
let process = Process()
process.executableURL = URL(fileURLWithPath: opencc)
process.arguments = ["-c", "s2twp", "-i", tmpIn.path, "-o", tmpOut.path]
do { try process.run() } catch { fail("OpenCC 启动失败：\(error)") }
process.waitUntilExit()
guard process.terminationStatus == 0, let converted = try? String(contentsOf: tmpOut, encoding: .utf8) else {
    fail("OpenCC 转换失败（退出码 \(process.terminationStatus)）")
}
var values = converted.components(separatedBy: "\n")
if values.last == "" { values.removeLast() }
guard values.count == keys.count else { fail("OpenCC 输出 \(values.count) 行，键有 \(keys.count) 个") }

// 4. 套用词组替换与整条覆盖，逐条核对占位符、转义与引号
for i in values.indices {
    values[i] = apply(&phrases, to: values[i])
    if let o = overrides[keys[i]] {
        guard o.value != values[i] else { fail("用语表第 \(o.line) 行的整条覆盖与词组替换结果相同，可删掉：\(keys[i])") }
        values[i] = o.value
    }
    let key = keys[i], value = values[i]
    guard value.wholeMatch(of: escapedBody) != nil else { fail("译文含未转义的引号或反斜杠：\(key) → \(value)") }
    guard signature(value, placeholder) == signature(key, placeholder) else { fail("占位符与键不一致：\(key) → \(value)") }
    guard signature(value, escape) == signature(key, escape) else { fail("转义字符与键不一致：\(key) → \(value)") }
    // 首尾空格会拼进相邻文字（如「识字 · 」后接内容），编辑器保存 .tsv 时又容易被删掉
    guard value.prefix(while: \.isWhitespace) == key.prefix(while: \.isWhitespace),
          value.reversed().prefix(while: \.isWhitespace).count == key.reversed().prefix(while: \.isWhitespace).count
    else { fail("首尾空格与键不一致：\"\(key)\" → \"\(value)\"") }
    // OpenCC 把「界面」和「接口」都转成「介面」，接口（API）要在转换前用 source 规则改写
    guard !value.contains("介面") || key.contains("界面") else { fail("「接口」被转成了「介面」，请加 source 规则：\(key) → \(value)") }
}
if let dead = (sources + phrases).first(where: { $0.hits == 0 }) {
    fail("用语表第 \(dead.line) 行的词组「\(dead.from)」没有命中任何条目，请删掉")
}

// 5. 写出并回读：语法正确、条目数与 en 表一致才算成功
var outLines = header + enLines.dropFirst(headerCount)
for (n, lineIndex) in keyLineIndex.enumerated() {
    outLines[lineIndex - headerCount + header.count] = "\"\(keys[n])\" = \"\(values[n])\";"
}
let outText = outLines.joined(separator: "\n") + "\n"
try! FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
try! outText.write(to: outURL, atomically: true, encoding: .utf8)
let parsed = try? PropertyListSerialization.propertyList(from: Data(outText.utf8), format: nil) as? [String: String]
let enParsed = try? PropertyListSerialization.propertyList(from: Data(enText.utf8), format: nil) as? [String: String]
guard let parsed, let enParsed, parsed.count == enParsed.count, Set(parsed.keys) == Set(enParsed.keys) else {
    fail("生成的译文表无法解析或键与 en 表不一致")
}
print("✓ 已生成 \(outURL.path)：\(keys.count) 条（转换前规则 \(sources.count) 条、词组规则 \(phrases.count) 条、整条覆盖 \(overrides.count) 条）")
