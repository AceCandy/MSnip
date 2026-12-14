import Foundation

/// 界面文案本地化：源码以简体中文原文作键，`Resources/<语言>.lproj/Localizable.strings` 提供英文与繁体中文译文，
/// 当前语言没有译文时回落中文原文（繁体界面先把原文逐字转成繁体）。插值文案写成 `L("已复制 %@ 项", count)`，译文可用 `%1$@` 调整参数顺序。
public enum MSnipL10n {
    /// 已解析的界面语言（不含「跟随系统」）
    public enum Language: Sendable, Equatable {
        case simplifiedChinese, traditionalChinese, english

        /// 按语言标识（`en-GB`、`zh-Hant-TW`、`zh-HK`…）认出界面语言；既不是中文也不是英文时为 nil
        init?(identifier: String) {
            if identifier.hasPrefix("en") { self = .english; return }
            guard identifier.hasPrefix("zh") else { return nil }
            let traditional = ["zh-Hant", "zh-TW", "zh-HK", "zh-MO"].contains { identifier.hasPrefix($0) }
            self = traditional ? .traditionalChinese : .simplifiedChinese
        }

        /// 译文表所在的本地化；简体中文直接显示源码原文，没有译文表
        var tableLocalization: String? {
            switch self {
            case .simplifiedChinese:  return nil
            case .traditionalChinese: return "zh-Hant"
            case .english:            return "en"
            }
        }
    }

    /// 一种界面语言与它的译文表（简体中文为空表）
    private struct Catalog {
        let language: Language
        let table: [String: String]
    }

    private static let lock = NSLock()
    private static var overrideCatalog: Catalog?
    /// 简体原文转繁体的结果：只转界面固定文案与语种名，条目有限
    private static var traditionalCache: [String: String] = [:]

    /// 注入一张固定译文表及其语言（单测与调试截图用）；传 nil 恢复为读取主 Bundle 的 `Localizable.strings`
    public static func setOverrideTable(_ table: [String: String]?, language: Language = .english) {
        lock.lock()
        overrideCatalog = table.map { Catalog(language: language, table: $0) }
        lock.unlock()
    }

    private static var catalog: Catalog {
        lock.lock()
        let injected = overrideCatalog
        lock.unlock()
        return injected ?? bundleCatalog
    }

    /// 当前界面语言：注入了译文表时取注入的语言，否则看主 Bundle 选中的本地化（进程内固定，切换语言需重启）
    public static var language: Language { catalog.language }

    /// 界面文案是否为英文（排版宽度按英文留位）；繁体与简体中文同样按中文排版
    public static var usesEnglish: Bool { language == .english }

    /// 由系统按 Bundle 内的 lproj 与用户语言偏好选出的首选本地化决定界面语言；认不出时用简体中文原文
    public static func resolveLanguage(preferredLocalizations: [String]) -> Language {
        preferredLocalizations.first.flatMap(Language.init(identifier:)) ?? .simplifiedChinese
    }

    /// 主 Bundle 的界面语言与译文表，进程内只解析一次。
    /// 不走 `Bundle.localizedString`：zh-Hans.lproj 没有 Localizable.strings 时，系统会回落到开发语言（en）的表，
    /// 导致选了简体中文仍显示英文。
    private static let bundleCatalog: Catalog = {
        let language = resolveLanguage(preferredLocalizations: Bundle.main.preferredLocalizations)
        let table = language.tableLocalization.flatMap { localization in
            (Bundle.main.url(forResource: "Localizable.strings", withExtension: "lzma", subdirectory: nil, localization: localization)
                ?? Bundle.main.url(forResource: "Localizable", withExtension: "strings", subdirectory: nil, localization: localization))
                .flatMap(loadTable(contentsOf:))
        }
        // 读不到英文表（如单测进程）时显示中文原文，保证 usesEnglish 与实际文案一致；繁体缺表时逐字转换，照常可用
        if language == .english && table == nil { return Catalog(language: .simplifiedChinese, table: [:]) }
        return Catalog(language: language, table: table ?? [:])
    }()

    /// 读取 `.strings` 译文表。`bundle.sh` 打包时用 LZMA 把译文表压成 `Localizable.strings.lzma`（英文表 93 KB → 约 29 KB），
    /// 这里按扩展名先解压（连同解析约 3 ms，进程内只做一次）；未压缩的 `.strings` 原样解析
    public static func loadTable(contentsOf url: URL) -> [String: String]? {
        guard var data = try? Data(contentsOf: url) else { return nil }
        if url.pathExtension == "lzma" {
            guard let raw = try? (data as NSData).decompressed(using: .lzma) as Data else { return nil }
            data = raw
        }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: String]
    }

    public static func lookup(_ key: String) -> String {
        let catalog = self.catalog
        if let translated = catalog.table[key] { return translated }
        return catalog.language == .traditionalChinese ? traditional(key) : key
    }

    /// 中文文案按界面字形输出：繁体界面把简体原文逐字转成繁体，其余界面原样返回。
    /// 用于不经 `L()` 的中文名称（如语种名）；用户输入或识别出的文字不要传进来
    public static func chineseForDisplay(_ text: String) -> String {
        language == .traditionalChinese ? traditional(text) : text
    }

    /// ICU「Hans-Hant」逐字简转繁（不改词汇），结果缓存
    private static func traditional(_ text: String) -> String {
        lock.lock()
        let cached = traditionalCache[text]
        lock.unlock()
        if let cached { return cached }
        let converted = text.applyingTransform(StringTransform("Hans-Hant"), reverse: false) ?? text
        lock.lock()
        traditionalCache[text] = converted
        lock.unlock()
        return converted
    }

    /// 只识别 `%@`、`%1$@`…`%9$@` 与 `%%`：参数一律先转成字符串，个数不足时留空，
    /// 不会像 `String(format:)` 那样因译文占位符与参数类型或个数不符而崩溃；其余 `%` 原样保留。
    /// 英文译文里的 `(s)` 按它前面最近一个参数（前面没有参数时用第一个）取单复数，见 `resolvePlural`。
    public static func format(_ template: String, _ args: [String]) -> String {
        guard template.contains("%") else { return template }
        var out = ""
        var sequential = 0
        var lastArg: String?
        for token in tokenize(template) {
            switch token {
            case .text(let s):
                out += s.contains("(s)") ? resolvePlural(String(s), count: lastArg ?? args.first) : String(s)
            case .next:
                lastArg = sequential < args.count ? args[sequential] : nil
                out += lastArg ?? ""
                sequential += 1
            case .position(let n):
                lastArg = n <= args.count ? args[n - 1] : nil
                out += lastArg ?? ""
            }
        }
        return out
    }

    /// `(s)` 单复数：数量是 1 时去掉，其他数字补成 s（「1 item」「0 items」「3 items」）；
    /// 参数不是数字时原样保留 `(s)`，不猜
    static func resolvePlural(_ text: String, count: String?) -> String {
        guard let raw = count?.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ""),
              let value = Double(raw) else { return text }
        return text.replacingOccurrences(of: "(s)", with: value == 1 ? "" : "s")
    }

    /// 模板用到的参数序号（`%@ %@` 与 `%2$@ %1$@` 都是 [1, 2]），用于校验译文与原文的占位符一致
    public static func placeholderSignature(_ template: String) -> [Int] {
        var used: [Int] = []
        var sequential = 0
        for token in tokenize(template) {
            switch token {
            case .text: break
            case .next:
                sequential += 1
                if !used.contains(sequential) { used.append(sequential) }
            case .position(let n):
                if !used.contains(n) { used.append(n) }
            }
        }
        return used.compactSorted()
    }

    private enum Token { case text(Substring), next, position(Int) }

    private static func tokenize(_ template: String) -> [Token] {
        var tokens: [Token] = []
        var literalStart = template.startIndex
        var i = template.startIndex
        func flush(upTo end: String.Index) {
            if literalStart < end { tokens.append(.text(template[literalStart..<end])) }
        }
        while i < template.endIndex {
            guard template[i] == "%" else { i = template.index(after: i); continue }
            let rest = template[template.index(after: i)...]
            if rest.hasPrefix("@") {
                flush(upTo: i); tokens.append(.next)
                i = template.index(i, offsetBy: 2)
            } else if rest.hasPrefix("%") {
                flush(upTo: i); tokens.append(.text("%"))
                i = template.index(i, offsetBy: 2)
            } else if let d = rest.first?.wholeNumberValue, d >= 1, rest.dropFirst().hasPrefix("$@") {
                flush(upTo: i); tokens.append(.position(d))
                i = template.index(i, offsetBy: 4)
            } else {
                i = template.index(after: i)
                continue
            }
            literalStart = i
        }
        flush(upTo: template.endIndex)
        return tokens
    }
}

/// 界面语言偏好：写入本应用域的 `AppleLanguages`（与「系统设置 › 语言与地区 › App」同一机制），重启后生效
public enum MSnipInterfaceLanguage: String, CaseIterable, Sendable {
    case system, simplifiedChinese = "zh-Hans", traditionalChinese = "zh-Hant", english = "en"

    /// 语言名称始终用该语言自身书写，任何界面语言下都认得出来
    public var nativeName: String {
        switch self {
        case .system:             return L("跟随系统")
        case .simplifiedChinese:  return "简体中文"
        case .traditionalChinese: return "繁體中文"
        case .english:            return "English"
        }
    }

    public static func current(defaults: UserDefaults = .standard, bundleID: String? = Bundle.main.bundleIdentifier) -> MSnipInterfaceLanguage {
        guard let bundleID,
              let langs = defaults.persistentDomain(forName: bundleID)?["AppleLanguages"] as? [String],
              let first = langs.first else { return .system }
        switch MSnipL10n.Language(identifier: first) {
        case .simplifiedChinese:  return .simplifiedChinese
        case .traditionalChinese: return .traditionalChinese
        case .english:            return .english
        case nil:                 return .system
        }
    }

    public static func apply(_ language: MSnipInterfaceLanguage, defaults: UserDefaults = .standard, bundleID: String? = Bundle.main.bundleIdentifier) {
        guard let bundleID else { return }
        var domain = defaults.persistentDomain(forName: bundleID) ?? [:]
        if language == .system {
            domain.removeValue(forKey: "AppleLanguages")
        } else {
            domain["AppleLanguages"] = [language.rawValue]
        }
        defaults.setPersistentDomain(domain, forName: bundleID)
    }
}

/// 提示文案的语气（决定 Toast 图标与配色）：同时识别简体、繁体与英文措辞，界面语言切换后仍一致
public enum MessageTone: Sendable, Equatable {
    case warning, success, neutral

    /// 句首出现即为警告的中文措辞（繁体含台湾常用说法「辨識」）
    private static let zhWarnPrefixes = ["⚠", "未识别", "未識別", "未辨識", "未能", "未找到", "请先", "請先"]
    /// 句中出现即为警告的中文措辞（繁体含台湾常用说法「偵測」）
    private static let zhWarnWords = ["失败", "失敗", "冲突", "衝突", "未检测", "未檢測", "未偵測", "暂无", "暫無", "读不到", "讀不到"]
    /// 英文译文的对应措辞：失败类词、「… first」（请先…）、「No …」（未检测到 / 暂无…）
    private static let enWarnWords = ["failed", "couldn't", "could not", "cannot", "can't", "unable", "error", "denied",
                                      "timed out", "not found", "unavailable", "too short", " first", " has no "]

    public static func classify(_ message: String) -> MessageTone {
        let lower = message.lowercased()
        if zhWarnPrefixes.contains(where: { message.hasPrefix($0) }) || zhWarnWords.contains(where: { message.contains($0) })
            || message.hasPrefix("No ") || message.hasPrefix("Nothing ") || enWarnWords.contains(where: { lower.contains($0) }) {
            return .warning
        }
        // 成功：✓ 开头、中文含「已」，或英文以过去分词开头（Copied / Saved / Pinned …）
        let firstWord = message.split(separator: " ").first.map(String.init) ?? ""
        if message.hasPrefix("✓") || message.contains("已")
            || (firstWord.count > 3 && firstWord.hasSuffix("ed") && firstWord.first?.isUppercase == true) {
            return .success
        }
        return .neutral
    }
}

@inline(never)
public func L(_ key: String) -> String {
    MSnipL10n.lookup(key)
}

// 常见的数字和字符串直接传值，把参数数组的构造留在函数内，减少各调用处重复的装箱代码。
@inline(never)
public func L(_ key: String, _ value: String) -> String {
    MSnipL10n.format(MSnipL10n.lookup(key), [value])
}

@inline(never)
public func L(_ key: String, _ value: Int) -> String {
    MSnipL10n.format(MSnipL10n.lookup(key), [String(value)])
}

@inline(never)
public func L(_ key: String, _ first: String, _ second: String) -> String {
    MSnipL10n.format(MSnipL10n.lookup(key), [first, second])
}

@inline(never)
public func L(_ key: String, _ args: CustomStringConvertible...) -> String {
    MSnipL10n.format(MSnipL10n.lookup(key), args.map { $0.description })
}
