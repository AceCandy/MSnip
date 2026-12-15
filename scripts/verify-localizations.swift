import Foundation

/// 编译在临时验证包内。主 Bundle 读取实际发布资源，对照表读取仓库中的原始 .strings。
@main
struct VerifyLocalizations {
    private static func fail(_ reason: String) -> Never {
        fputs("打包文案核对失败：\(reason)\n", stderr)
        exit(1)
    }

    static func main() {
        let locale = CommandLine.arguments[1]
        guard let language = MSnipL10n.Language(identifier: locale), MSnipL10n.language == language else {
            fail("未能加载 \(locale)")
        }
        func table(_ name: String) -> [String: String] {
            let url = URL(fileURLWithPath: "Resources/\(name).lproj/Localizable.strings")
            guard let raw = MSnipL10n.loadTable(contentsOf: url) else { fail("无法读取 \(name) 源文件") }
            return raw
        }
        let english = table("en")
        let keys = english.keys.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
        guard keys.count == BundledLocalization.count else { fail("键数量不匹配") }
        // 先保存打包后各个重载的结果，再切换繁体词组表，避免覆盖正在核对的主 Bundle。
        let actual = keys.indices.map { id in
            [L(id), L(id, 1), L(id, "3"), L(id, "2", "4"), L(id, 2, "x", 4, "Z")]
        }
        if language == .traditionalChinese {
            MSnipL10n.setOverrideTable(table("zh-Hant"), language: .traditionalChinese)
        }
        for (id, key) in keys.enumerated() {
            let text: String
            switch language {
            case .simplifiedChinese: text = key
            case .english: text = english[key] ?? ""
            case .traditionalChinese: text = MSnipL10n.chineseForDisplay(key)
            }
            let expected = [text, MSnipL10n.format(text, ["1"]), MSnipL10n.format(text, ["3"]),
                            MSnipL10n.format(text, ["2", "4"]), MSnipL10n.format(text, ["2", "x", "4", "Z"])]
            for (value, reference) in zip(actual[id], expected) where !value.utf8.elementsEqual(reference.utf8) {
                fail("\(locale) 编号 \(id) 与源文案不一致：\(key)")
            }
        }
        print("  ✓ \(locale) 已逐字节核对 \(keys.count) 条文案的 5 种调用")
    }
}
