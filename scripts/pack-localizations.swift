import Foundation

/// 由 bundle.sh 在宿主机编译。只在新建的 Sources 副本里改写 L()，日常构建和单测仍读原始源码。
@main
struct PackLocalizations {
    private static func fail(_ reason: String) -> Never {
        fputs("文案打包失败：\(reason)\n", stderr)
        exit(1)
    }

    static func main() {
        guard CommandLine.arguments.count == 2 else { fail("需要临时构建目录") }
        do {
            try generate(in: URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true))
        } catch {
            fail(error.localizedDescription)
        }
    }

    private static func generate(in output: URL) throws {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true)
        let englishURL = root.appendingPathComponent("Resources/en.lproj/Localizable.strings")
        guard let english = MSnipL10n.loadTable(contentsOf: englishURL), !english.isEmpty else {
            fail("无法读取 \(englishURL.path)")
        }
        // 用确定的字节顺序分配编号，不能依赖文件枚举、字典顺序或构建机器的界面语言。
        let keys = english.keys.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
        let ids = Dictionary(uniqueKeysWithValues: keys.enumerated().map { ($0.element, $0.offset) })
        let values = keys.map { key -> String in
            guard let value = english[key], !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  MSnipL10n.placeholderSignature(key) == MSnipL10n.placeholderSignature(value) else {
                fail("英文译文为空或占位符不一致：\(key)")
            }
            return value
        }

        let sources = output.appendingPathComponent("Sources")
        try fm.copyItem(at: root.appendingPathComponent("Sources"), to: sources)
        var used = Set<String>(), calls = 0
        for target in ["MSnip", "MSnipCore"] {
            let dir = sources.appendingPathComponent(target)
            for path in try fm.subpathsOfDirectory(atPath: dir.path) where path.hasSuffix(".swift") {
                let file = dir.appendingPathComponent(path)
                let scan = LocalizationScanner(try String(contentsOf: file, encoding: .utf8))
                if let problem = scan.problems.first { fail("\(path) \(problem)") }
                guard !scan.literals.isEmpty else { continue }
                for (_, key) in scan.literals {
                    guard let id = ids[key], keys[id].utf8.elementsEqual(key.utf8) else {
                        fail("\(path) 英文表缺少完全匹配的键：\(key)")
                    }
                    used.insert(key)
                }
                guard let converted = scan.replacingKeys(using: ids) else { fail("\(path) 无法生成文案编号") }
                try converted.write(to: file, atomically: true, encoding: .utf8)
                calls += scan.literals.count
            }
        }
        if let unused = keys.first(where: { !used.contains($0) }) { fail("英文表有未使用的键：\(unused)") }

        let source = try compress(keys)
        let translated = try compress(values)
        let constants = """
        enum BundledLocalization {
            static let count = \(keys.count)
            static let sourceSize = \(source.count)
            static let sourceDigest = "\(IndexedStrings.digest(source))"
            static let englishDigest = "\(IndexedStrings.digest(translated))"
        }
        """
        // 生成文件名若与以后新增的业务文件冲突，拒绝打包，不能覆盖副本后继续编译。
        let generated = sources.appendingPathComponent("MSnipCore/BundledLocalization.swift")
        try Data(constants.utf8).write(to: generated, options: .withoutOverwriting)
        try source.write(to: output.appendingPathComponent("Source.lzma"), options: .atomic)
        try translated.write(to: output.appendingPathComponent("Localizable.values.lzma"), options: .atomic)
        try packLatexShellIfPresent(from: root, to: output)
        print("  ✓ 已校验 \(keys.count) 条简中与英文文案，转换临时副本中的 \(calls) 处 L() 调用")
    }

    /// 提取并 LZMA 压缩 LaTeX 预览 HTML 模板，写入只读段 `__TEXT,__msnip_latex` 以节省约 5.5 KB。
    private static func packLatexShellIfPresent(from root: URL, to output: URL) throws {
        let srcURL = root.appendingPathComponent("Sources/MSnip/OCR/LatexResultController.swift")
        guard FileManager.default.fileExists(atPath: srcURL.path) else { return }
        let content = try String(contentsOf: srcURL, encoding: .utf8)
        let startMark = "private static let shellTemplate = #\"\"\"\n"
        let endMark = "\n\"\"\"#"
        guard let startRange = content.range(of: startMark),
              let endRange = content.range(of: endMark, range: startRange.upperBound..<content.endIndex) else {
            fail("无法从 LatexResultController.swift 提取公式预览模板")
        }
        let plain = Data(content[startRange.upperBound..<endRange.lowerBound].utf8)
        let compressed = try (plain as NSData).compressed(using: .lzma) as Data
        guard let decoded = try? (compressed as NSData).decompressed(using: .lzma) as Data,
              decoded == plain else {
            fail("LaTeX 预览模板 LZMA 压缩后无法逐字节还原")
        }
        try compressed.write(to: output.appendingPathComponent("Latex.lzma"), options: .atomic)
    }

    private static func compress(_ strings: [String]) throws -> Data {
        var bytes = Data()
        for text in strings {
            guard !text.isEmpty, !text.utf8.contains(0) else { fail("文案为空或含 NUL：\(text)") }
            bytes.append(contentsOf: text.utf8)
            bytes.append(0)
        }
        let data = try (bytes as NSData).compressed(using: .lzma) as Data
        guard let decoded = IndexedStrings(compressed: data, digest: IndexedStrings.digest(data), count: strings.count),
              strings.indices.allSatisfy({ decoded[$0]?.utf8.elementsEqual(strings[$0].utf8) == true }) else {
            fail("压缩后未能逐条还原")
        }
        return data
    }
}
