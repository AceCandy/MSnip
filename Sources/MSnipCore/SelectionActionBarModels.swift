import CoreGraphics
import Darwin
import Foundation

/// 划词动作条内置可执行动作（按用户自选顺序排列，支持精简单图标、多动作胶囊与按内容自动显隐的上下文动作）
public enum SelectionActionKind: String, CaseIterable, Codable, Equatable, Hashable, Sendable {
    case openLink
    case openPath
    case translate
    case copy
    case search
    case pin
    case shelf
    case polish
    case explain
    case speak

    public static let defaultEnabled: [SelectionActionKind] = [.openLink, .openPath, .translate, .search, .pin]

    /// 仅在选中对应内容（网址 / 本地路径）时自动浮出的上下文动作，普通划词不占栏位
    public var isContextOnly: Bool {
        self == .openLink || self == .openPath
    }

    public var title: String {
        switch self {
        case .openLink:  return L("打开链接")
        case .openPath:  return L("打开路径")
        case .translate: return L("翻译")
        case .copy:      return L("复制")
        case .search:    return L("搜索")
        case .pin:       return L("贴便签")
        case .shelf:     return L("加入暂存架")
        case .polish:    return L("AI 润色")
        case .explain:   return L("AI 解释")
        case .speak:     return L("朗读")
        }
    }

    public var subtitle: String {
        switch self {
        case .openLink:  return L("选中网址时直接打开")
        case .openPath:  return L("选文件路径时打开或在访达显示")
        case .translate: return L("弹窗翻译与查词")
        case .copy:      return L("⌥ 追加 · ⇧ 复制为一行")
        case .search:    return L("在浏览器中搜索")
        case .pin:       return L("钉到桌面；色值贴色卡，图片贴原图")
        case .shelf:     return L("暂存选中文字，稍后使用")
        case .polish:    return L("用 AI 润色改写文字")
        case .explain:   return L("用 AI 解释词句含义")
        case .speak:     return L("朗读选中文字")
        }
    }

    public var symbolName: String {
        switch self {
        case .openLink:  return "safari"
        case .openPath:  return "folder"
        case .translate: return "character.bubble"
        case .copy:      return "doc.on.doc"
        case .search:    return "magnifyingglass"
        case .pin:       return "pin"
        case .shelf:     return "bookmark"
        case .polish:    return "wand.and.stars"
        case .explain:   return "lightbulb"
        case .speak:     return "speaker.wave.2"
        }
    }

    /// 去重并保证至少保留 1 项有效动作
    public static func sanitized(_ raw: [SelectionActionKind]) -> [SelectionActionKind] {
        // 动作不多，直接检查已保留的短列表。
        var deduped: [SelectionActionKind] = []
        for kind in raw where !deduped.contains(kind) { deduped.append(kind) }
        return deduped.isEmpty ? [.translate] : deduped
    }

    /// 补齐全部动作的完整显示顺序（勾选与取消勾选时原地保持行位置，不跳到底部或顶部）
    public static func fullOrder(_ preferred: [SelectionActionKind]) -> [SelectionActionKind] {
        var order: [SelectionActionKind] = []
        for kind in preferred where !order.contains(kind) { order.append(kind) }
        for kind in allCases where !order.contains(kind) { order.append(kind) }
        return order
    }
}

/// 划词搜索所用的网页搜索引擎
public enum SelectionSearchEngine: String, CaseIterable, Codable, Equatable, Sendable {
    case bing
    case google
    case baidu

    public var title: String {
        switch self {
        case .google: return "Google"
        case .bing:   return "Bing"
        case .baidu:  return L("百度")
        }
    }

    public func searchURL(for rawQuery: String) -> URL? {
        let singleLine = rawQuery
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !singleLine.isEmpty else { return nil }
        let clipped = String(singleLine.prefix(300))
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+=?#")
        guard let encoded = clipped.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        let urlString: String
        switch self {
        case .google: urlString = "https://www.google.com/search?q=\(encoded)"
        case .bing:   urlString = "https://www.bing.com/search?q=\(encoded)"
        case .baidu:  urlString = "https://www.baidu.com/s?wd=\(encoded)"
        }
        return URL(string: urlString)
    }
}

/// 划词命中的本机已存在文件或文件夹路径
public struct SelectionLocalPath: Equatable, Sendable {
    public let url: URL
    public var isDirectory: Bool { target.isDirectory }
    public let isImage: Bool
    public let isExecutableOrBundle: Bool
    fileprivate let target: SelectionPathProbeResult
    public let sourceLocation: SelectionSourceLocation?

    /// 选区出现到用户点击之间可能换了文件。只对原目标执行打开/贴图，无法再安全访问时取消。
    public func revalidated(_ action: SelectionResolvedAction) -> SelectionResolvedAction? {
        guard let current = SelectionActionResolver.defaultPathProbe(url.path), let path = current.resolvedPath else { return nil }
        let reveal = SelectionResolvedAction.revealInFinder(url)
        guard target == current, !isExecutableOrBundle else { return reveal }
        let checked = URL(fileURLWithPath: path, isDirectory: isDirectory)
        switch action {
        case .openFile, .openRelativePath: return .openFile(checked, isDirectory: isDirectory)
        case .pinImageFile where isImage: return .pinImageFile(checked)
        default: return reveal
        }
    }
}

extension SelectionLocalPath {
    /// 手动构造的路径可以用于动作预览，没有本机文件标识时不会直接打开。
    public init(url: URL, isDirectory: Bool, isImage: Bool, isExecutableOrBundle: Bool) {
        self.init(url: url, isImage: isImage, isExecutableOrBundle: isExecutableOrBundle,
                  target: SelectionPathProbeResult(isDirectory: isDirectory, isExecutable: isExecutableOrBundle),
                  sourceLocation: nil)
    }
}

/// 测试可注入路径类型，实际探测另记录目标路径、设备和文件编号供点击时核对。
public struct SelectionPathProbeResult: Equatable, Sendable {
    public let isDirectory: Bool
    public let isExecutable: Bool
    var resolvedPath: String?
    fileprivate var device: dev_t = 0
    fileprivate var inode: ino_t = 0

    public init(isDirectory: Bool, isExecutable: Bool = false) {
        self.isDirectory = isDirectory
        self.isExecutable = isExecutable
    }
}

/// 结合选中内容上下文解析后的实际展示项（含自动识别的「打开链接 / 本地路径 / 贴图 / 色卡」形态）
public enum SelectionResolvedAction: Equatable, Sendable {
    case openURL(URL)
    case openRelativePath(SelectionRelativePath)
    case openFile(URL, isDirectory: Bool)
    case revealInFinder(URL)
    case pinImageFile(URL)
    case pinColor(RGBAColor)
    case copyMenu
    case standard(SelectionActionKind)

    public var title: String {
        switch self {
        case .openURL:                     return L("打开链接")
        case .openRelativePath(let path):  return L("查找本机路径") + " · " + path.fileName + path.location
        case .openFile(_, let isDir):      return isDir ? L("打开文件夹") : L("打开文件")
        case .revealInFinder:              return L("在访达中显示")
        case .pinImageFile:                return L("贴图到桌面")
        case .pinColor:                    return L("贴成色卡")
        case .copyMenu:                    return L("更多复制方式")
        case .standard(let k):             return k.title
        }
    }

    public var symbolName: String {
        switch self {
        case .openURL:                     return "safari"
        case .openFile(_, let isDir):      return isDir ? "folder" : "arrow.up.forward.app"
        case .revealInFinder, .openRelativePath: return "folder"
        case .pinImageFile:                return "photo.on.rectangle"
        case .pinColor:                    return "pin"
        case .copyMenu:                    return "chevron.down"
        case .standard(let k):             return k.symbolName
        }
    }

    public var isContextInjected: Bool {
        switch self {
        case .standard, .copyMenu: return false
        default: return true
        }
    }
}

/// 划词动作条的纯上下文解析与链接/本地路径/色值检测（100% 零 AppKit 依赖、可单测）
public enum SelectionActionResolver {
    private static let bareDomain = #"^(?:[a-z0-9-]+\.)+(?:com|cn|org|net|io|dev|app|ai|online|me|co|edu|gov|top|xyz|site|tech|cc|uk|jp|de|fr|hk|tw|kr|sg)(?=[:/?#]|\z)"#
    private static let imageExtensions = "|png|jpg|jpeg|webp|gif|heic|heif|bmp|tif|tiff|"
    /// 脚本、应用、安装包和会转交另一目标的快捷方式仅允许在访达中定位。
    private static let execOrBundleExtensions = "|app|pkg|mpkg|dmg|command|sh|zsh|bash|csh|fish|ksh|py|rb|pl|scpt|scptd|applescript|workflow|action|tool|bin|run|jar|exe|msi|bat|cmd|ps1|terminal|webloc|inetloc|fileloc|url|"

    static func hasPipeToken(_ table: String, _ token: String) -> Bool {
        !token.isEmpty && !token.contains("|") && table.contains("|\(token)|")
    }

    private static func isMatchingPair(_ l: Character, _ r: Character) -> Bool {
        switch l {
        case "<": return r == ">"
        case "(": return r == ")"
        case "[": return r == "]"
        case "\"": return r == "\""
        case "'": return r == "'"
        case "`": return r == "`"
        case "「": return r == "」"
        case "『": return r == "』"
        case "“": return r == "”"
        case "‘": return r == "’"
        case "（": return r == "）"
        default: return false
        }
    }

    static func stripWrappers(_ raw: String, trailing: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for _ in 0..<2 {
            while let last = s.last, trailing.contains(last) { s.removeLast() }
            if s.count >= 3, let f = s.first, let l = s.last, isMatchingPair(f, l) {
                s.removeFirst(); s.removeLast()
            }
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func defaultPathProbe(_ path: String) -> SelectionPathProbeResult? {
        // 逐级展开链接，在访问下一层之前拦下网络卷或设备目录。不能直接对整条路径做 stat。
        guard path.hasPrefix("/"), !path.contains("\0") else { return nil }
        var pending = Array(path.components(separatedBy: "/").reversed())
        var resolved = ""
        var links = 0
        var info = stat()
        while let part = pending.popLast() {
            if part.isEmpty || part == "." { continue }
            if part == ".." {
                resolved = (resolved as NSString).deletingLastPathComponent
                if resolved == "/" { resolved = "" }
                continue
            }
            let next = resolved + "/" + part
            guard !isBlockedLocalPath(next), lstat(next, &info) == 0 else { return nil }
            if info.st_mode & S_IFMT == S_IFLNK {
                links += 1
                guard links <= 32, let dest = try? FileManager.default.destinationOfSymbolicLink(atPath: next) else { return nil }
                if dest.hasPrefix("/") { resolved = "" }
                pending.append(contentsOf: dest.components(separatedBy: "/").reversed())
            } else {
                resolved = next
            }
        }
        guard !resolved.isEmpty, lstat(resolved, &info) == 0 else { return nil }
        let type = info.st_mode & S_IFMT
        let directory = type == S_IFDIR
        guard directory || type == S_IFREG else { return nil }
        let url = URL(fileURLWithPath: resolved, isDirectory: directory)
        let attrs = try? url.resourceValues(forKeys: [.isAliasFileKey, .isPackageKey, .isApplicationKey, .isExecutableKey])
        let executable = !directory && (info.st_mode & 0o111 != 0 || attrs?.isExecutable != false)
        let restricted = executable || attrs?.isPackage != false || attrs?.isAliasFile != false || attrs?.isApplication != false
        var result = SelectionPathProbeResult(isDirectory: directory, isExecutable: restricted)
        result.resolvedPath = resolved
        result.device = info.st_dev
        result.inode = info.st_ino
        return result
    }

    private nonisolated(unsafe) static var detectLocalPathImpl: (String, String, (String) -> SelectionPathProbeResult?) -> SelectionLocalPath? = runDetectLocalPath

    /// 识别单行文本中的本机已存在文件/文件夹路径（支持 `/...`、`~/...`、`file://...`、空格、终端 `\ ` 转义、引号/括号与 `:行号` / `#L行号`，并宽容抽取前后多带的文字）
    @inline(never)
    public static func detectLocalPath(
        in raw: String,
        homeDirectory: String = NSHomeDirectory(),
        probe: (String) -> SelectionPathProbeResult? = defaultPathProbe
    ) -> SelectionLocalPath? {
        detectLocalPathImpl(raw, homeDirectory, probe)
    }

    @inline(never)
    private static func runDetectLocalPath(
        in raw: String,
        homeDirectory: String,
        probe: (String) -> SelectionPathProbeResult?
    ) -> SelectionLocalPath? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.contains("/"), trimmed.count <= 1024,
              !trimmed.contains("\n"), !trimmed.contains("\r"), !trimmed.contains("\0"),
              detectURL(in: trimmed) == nil else {
            return nil
        }

        if let hit = resolveLocalPathToken(trimmed, homeDirectory: homeDirectory, probe: probe) {
            return hit
        }
        guard trimmed.count <= 320, SelectionRelativePath(trimmed) == nil else { return nil }
        // 说明文字中带 URL 时，不把查询串或片段中的斜杠当成独立文件路径。
        let hasScheme = trimmed.contains("://")
        if hasScheme && trimmed.replacingOccurrences(of: "file:///", with: "", options: .caseInsensitive).contains("://") {
            return nil
        }
        for snippet in extractEmbeddedPathSnippets(from: trimmed) {
            if hasScheme && !snippet.lowercased().hasPrefix("file:///") { continue }
            if let hit = resolveLocalPathToken(snippet, homeDirectory: homeDirectory, probe: probe) {
                return hit
            }
        }
        return nil
    }

    private static func isBlockedLocalPath(_ path: String) -> Bool {
        let s = path.lowercased() + "/"
        return s.hasPrefix("/volumes/") || s.hasPrefix("/network/") || s.hasPrefix("/net/")
            || s.hasPrefix("/dev/") || s.hasPrefix("/system/volumes/")
    }

    static func localFileURLPath(_ token: String) -> String? {
        guard !token.contains("%00"), let url = URL(string: token), url.isFileURL,
              url.user == nil, url.password == nil, url.port == nil else { return nil }
        let host = url.host?.lowercased() ?? ""
        return host.isEmpty || host == "localhost" ? url.path : nil
    }

    private static func resolveLocalPathToken(
        _ rawToken: String,
        homeDirectory: String,
        probe: (String) -> SelectionPathProbeResult?
    ) -> SelectionLocalPath? {
        let s = stripWrappers(rawToken, trailing: ",;!?，；！？。")
        guard !s.isEmpty else { return nil }

        let basePath: String
        let isFileURL = s.prefix(7).lowercased() == "file://"
        if isFileURL {
            // 先分离源码位置再解码 URL，%23 和 %3A 始终属于文件名。
            basePath = s
        } else if s.hasPrefix("~/") {
            let cleanHome = homeDirectory.hasSuffix("/") ? String(homeDirectory.dropLast()) : homeDirectory
            guard !cleanHome.isEmpty else { return nil }
            basePath = cleanHome + "/" + s.dropFirst(2)
        } else if s.hasPrefix("/") && !s.hasPrefix("//") {
            basePath = s
        } else {
            return nil
        }

        func match(_ raw: String, location: String) -> SelectionLocalPath? {
            guard let p = isFileURL ? localFileURLPath(raw) : raw else { return nil }
            guard p.count > 1, p.hasPrefix("/"), !p.hasPrefix("//"), !p.contains("\0"), !isBlockedLocalPath(p) else { return nil }
            let std = URL(fileURLWithPath: p, isDirectory: false).standardized.path
            guard std.count > 1, !isBlockedLocalPath(std) else { return nil }
            return localItem(at: std, location: location, probe: probe)
        }

        func resolve(_ token: String) -> SelectionLocalPath? {
            let split = splitSourceLocation(token)
            // file:// 的 #L 是片段，其他情况优先匹配完整文件名。
            if isFileURL && split.location.hasPrefix("#") && !split.path.contains("#") {
                return match(split.path, location: split.location)
            }
            if let exact = match(token, location: "") { return exact }
            return split.location.isEmpty ? nil : match(split.path, location: split.location)
        }
        func resolveWithPunctuation(_ token: String) -> SelectionLocalPath? {
            if let hit = resolve(token) { return hit }
            var trimmed = token
            while let last = trimmed.last, last == "." || last == ":" { trimmed.removeLast() }
            return trimmed == token ? nil : resolve(trimmed)
        }
        if let hit = resolveWithPunctuation(basePath) { return hit }
        let unescaped = unescapeShellPath(basePath)
        return unescaped == basePath ? nil : resolveWithPunctuation(unescaped)
    }

    /// 拼好的路径必须精确命中，不能再次从中抽取子串或去掉文件名末尾的字符。
    static func localItem(at path: String, within root: String? = nil, location: String = "",
                          probe: (String) -> SelectionPathProbeResult? = defaultPathProbe) -> SelectionLocalPath? {
        guard let target = probe(path) else { return nil }
        if let root, target.resolvedPath?.hasPrefix(root + "/") != true { return nil }
        let url = URL(fileURLWithPath: path, isDirectory: target.isDirectory)
        let ext = ((target.resolvedPath ?? path) as NSString).pathExtension.lowercased()
        let restricted = target.isExecutable || hasPipeToken(execOrBundleExtensions, url.pathExtension.lowercased())
            || hasPipeToken(execOrBundleExtensions, ext)
        let image = !target.isDirectory && !restricted && hasPipeToken(imageExtensions, ext)
        let position = target.isDirectory || restricted || image ? nil : SelectionSourceLocation(location)
        return SelectionLocalPath(url: url, isImage: image, isExecutableOrBundle: restricted,
                                  target: target, sourceLocation: position)
    }

    static func unescapeShellPath(_ path: String) -> String {
        guard path.contains("\\") else { return path }
        var out = ""
        out.reserveCapacity(path.count)
        var i = path.startIndex
        while i < path.endIndex {
            let ch = path[i]
            let next = path.index(after: i)
            if ch == "\\", next < path.endIndex, " ()[]'\"&;,~$#*?".contains(path[next]) {
                out.append(path[next])
                i = path.index(after: next)
                continue
            }
            out.append(ch)
            i = next
        }
        return out
    }

    static func splitSourceLocation(_ path: String) -> (path: String, location: String) {
        // :行、:行:列、:起始行-结束行、#L起始行[-L结束行]。保留原后缀供候选列表显示。
        guard path.contains(":") || path.contains("#"),
              let suffix = path.range(of: #"(?i)(?:#L[0-9]+(?:-L?[0-9]+)?|:[0-9]+(?:[:-][0-9]+)?)\z"#,
                                      options: .regularExpression) else { return (path, "") }
        return (String(path[..<suffix.lowerBound]), String(path[suffix]))
    }

    // 路径须从单词边界开始，普通空格结束首个候选，终端转义的空格仍属于文件名。
    private static let embeddedPath = try? NSRegularExpression(
        pattern: #"(?i)(?<![a-z0-9/._-])(?:~/|file:///|/(?![/\s]))(?:\\ |[^\s)\]}"'\x60」』），,;。！？!])+"#
    )

    private static func extractEmbeddedPathSnippets(from text: String) -> [String] {
        guard let embeddedPath else { return [] }
        var snippets: [String] = []
        for match in embeddedPath.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range, in: text) else { continue }
            if text[range].count > 2 { snippets.append(String(text[range])) }
            // 还原到行尾，兼容路径里的空格。不要把两侧的引号或括号算进路径。
            if range.upperBound < text.endIndex {
                var rest = text[range.lowerBound...]
                if range.lowerBound > text.startIndex, let end = rest.last,
                   isMatchingPair(text[text.index(before: range.lowerBound)], end) {
                    rest = rest.dropLast()
                }
                snippets.append(String(rest))
            }
            if snippets.count >= 8 { break }
        }
        return snippets
    }

    /// 判断选中的单行文本是否为可直接打开的网页链接（支持 `https://`、`http://`、`www.` 与常见顶级域名裸链，排除邮箱与代码表达式）
    public static func detectURL(in raw: String) -> URL? {
        let s = stripWrappers(raw, trailing: ".,;:!?。，；：！？")
        guard !s.isEmpty, s.count <= 2048,
              !s.contains("\n"), !s.contains("\r"), !s.contains(" "), !s.contains("\t") else {
            return nil
        }
        let lower = s.lowercased()

        if lower.hasPrefix("https://") || lower.hasPrefix("http://") {
            guard let url = URL(string: s), let host = url.host, !host.isEmpty else { return nil }
            return url
        }
        guard !s.contains("\\"), !s.contains("("), !s.contains(")"),
              lower.hasPrefix("www.") || lower.range(of: bareDomain, options: .regularExpression) != nil,
              let url = URL(string: "https://" + s), url.user == nil, let host = url.host else { return nil }
        if lower.hasPrefix("www."), host.split(separator: ".").count < 3 { return nil }
        return url
    }

    /// 识别 `#RGB` / `#RRGGBB` / `rgb(...)` 色值，供划词栏直接展示实色圆点并贴成桌面色卡
    public static func detectColor(in raw: String) -> RGBAColor? {
        RGBAColor.parseColorString(raw, allowBareHex: false)
    }

    /// 生成最终展示在悬浮胶囊上的动作列表：
    /// - 命中专属内容（网址 / 本地路径 / 图片路径 / 色值）的最匹配动作自动置顶到最左（竖线左侧，内部仍保留用户相对顺序）；
    /// - 其余常规文字动作严格按用户在设置中拖动的顺序排在右侧，绝不重复。
    public static func resolvedActions(
        for rawText: String,
        configured: [SelectionActionKind],
        localPath: SelectionLocalPath? = nil
    ) -> [SelectionResolvedAction] {
        let base = SelectionActionKind.sanitized(configured)
        let detectedURL = detectURL(in: rawText)
        let localPath = detectedURL == nil ? localPath : nil
        let color = (localPath == nil && detectedURL == nil) ? detectColor(in: rawText) : nil
        var leading: [SelectionResolvedAction] = []
        var regular: [SelectionResolvedAction] = []

        for kind in base {
            switch kind {
            case .openLink:
                if let url = detectedURL { leading.append(.openURL(url)) }
            case .openPath:
                if let local = localPath {
                    if local.isExecutableOrBundle {
                        leading.append(.revealInFinder(local.url))
                    } else if local.isDirectory {
                        leading.append(.openFile(local.url, isDirectory: true))
                    } else {
                        leading.append(.openFile(local.url, isDirectory: false))
                        leading.append(.revealInFinder(local.url))
                    }
                } else if detectedURL == nil, let path = SelectionRelativePath(rawText) {
                    leading.append(.openRelativePath(path))
                }
            case .pin:
                if let local = localPath, local.isImage {
                    leading.append(.pinImageFile(local.url))
                } else if let color {
                    leading.append(.pinColor(color))
                } else {
                    regular.append(.standard(.pin))
                }
            default:
                regular.append(.standard(kind))
            }
        }
        return leading + regular
    }
}

/// 多选下拉列表的快速批量选择纯逻辑（支持 `⇧ + 点击` 范围连选/取消、`⇧ + ↑/↓` 连续扩展、`⌘A` 全选/收起，100% 可单测）
public enum MultiSelectRangePlanner {
    public struct Entry: Equatable, Sendable {
        public let id: String
        public let isSelected: Bool
        public let isSelectable: Bool

        public init(id: String, isSelected: Bool, isSelectable: Bool = true) {
            self.id = id
            self.isSelected = isSelected
            self.isSelectable = isSelectable
        }
    }

    public struct Anchor: Equatable, Sendable {
        public let id: String
        public let row: Int
        public let targetSelected: Bool

        public init(id: String, row: Int, targetSelected: Bool) {
            self.id = id
            self.row = row
            self.targetSelected = targetSelected
        }
    }

    /// 计算 `⇧ + 点击`（或 `⇧ + 方向键`）落在 `targetRow` 时应批量切换的条目 ID 列表及目标勾选态
    public static func rangeBatch(
        entries: [Entry],
        targetRow: Int,
        anchor: Anchor?,
        maxSelection: Int? = nil,
        minSelection: Int = 1
    ) -> (ids: [String], targetSelected: Bool)? {
        guard entries.indices.contains(targetRow), entries[targetRow].isSelectable else { return nil }
        let targetSelected = !entries[targetRow].isSelected

        let startRow: Int
        if let anchor, anchor.targetSelected == targetSelected {
            if targetSelected, let curAnchorRow = entries.firstIndex(where: { $0.id == anchor.id }) {
                startRow = curAnchorRow
            } else {
                let lastChecked = entries.lastIndex(where: \.isSelected) ?? targetRow
                startRow = targetSelected
                    ? min(max(0, anchor.row), entries.count - 1)
                    : min(max(0, anchor.row), lastChecked)
            }
        } else if targetSelected {
            startRow = entries.firstIndex(where: { $0.isSelectable && !$0.isSelected }) ?? targetRow
        } else {
            startRow = entries.lastIndex(where: { $0.isSelectable && $0.isSelected }) ?? targetRow
        }

        return collectRange(
            entries: entries,
            lo: min(startRow, targetRow),
            hi: max(startRow, targetRow),
            targetSelected: targetSelected,
            maxSelection: maxSelection,
            minSelection: minSelection
        )
    }

    /// 计算 `⌘A` 全选 / 精简切换的批量条目 ID 列表（未选满时按序选至上限，已全选或达上限时保留首项取消其余）
    public static func toggleSelectAllBatch(
        entries: [Entry],
        maxSelection: Int? = nil,
        minSelection: Int = 1
    ) -> (ids: [String], targetSelected: Bool)? {
        guard !entries.isEmpty else { return nil }
        var selectedCount = 0
        var hasUnselected = false
        for e in entries {
            if e.isSelected { selectedCount += 1 }
            else if e.isSelectable { hasUnselected = true }
        }
        let cap = maxSelection ?? entries.count
        if selectedCount < cap && hasUnselected {
            return collectRange(
                entries: entries, lo: 0, hi: entries.count - 1,
                targetSelected: true, maxSelection: maxSelection, minSelection: minSelection
            )
        }
        var kept = 0
        var ids: [String] = []
        for e in entries where e.isSelected && e.isSelectable {
            if kept < minSelection { kept += 1; continue }
            ids.append(e.id)
        }
        return ids.isEmpty ? nil : (ids, false)
    }

    private static func collectRange(
        entries: [Entry],
        lo: Int,
        hi: Int,
        targetSelected: Bool,
        maxSelection: Int?,
        minSelection: Int
    ) -> (ids: [String], targetSelected: Bool)? {
        var selectedCount = 0
        for e in entries where e.isSelected { selectedCount += 1 }
        var ids: [String] = []
        for idx in lo...hi {
            let e = entries[idx]
            guard e.isSelectable, e.isSelected != targetSelected else { continue }
            if targetSelected {
                if let cap = maxSelection, selectedCount >= cap { break }
                ids.append(e.id)
                selectedCount += 1
            } else {
                if selectedCount <= minSelection { break }
                ids.append(e.id)
                selectedCount -= 1
            }
        }
        return ids.isEmpty ? nil : (ids, targetSelected)
    }
}
