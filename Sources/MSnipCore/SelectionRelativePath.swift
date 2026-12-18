import Darwin
import Foundation

/// 划词时仅解析选中的单个路径。起始目录和磁盘上的实际目标在用户点击后才确定。
public struct SelectionRelativePath: Equatable, Sendable {
    public let path: String
    public let location: String
    public var fileName: String { (path as NSString).lastPathComponent }

    /// 无目录的文件名比带目录的路径更容易和网页、代码、普通单词混淆。
    private static let bareExtensions = "|swift|m|mm|h|c|cpp|hpp|rs|go|py|rb|js|jsx|ts|tsx|vue|java|kt|php|sh|zsh|bash|css|scss|html|xml|json|jsonc|yaml|yml|toml|ini|conf|plist|strings|sql|md|mdx|txt|log|csv|pdf|docx|xlsx|pptx|png|jpg|jpeg|gif|webp|heic|svg|icns|mp4|mov|zip|"
    private static let forbidden = CharacterSet.alphanumerics.union(.nonBaseCharacters)
        .union(CharacterSet(charactersIn: "._-+/ ()[]")).inverted

    public init?(_ raw: String) {
        typealias Resolver = SelectionActionResolver
        guard raw.utf8.count <= 1024 else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var token = Resolver.stripWrappers(trimmed, trailing: ",;!?，；！？。")
        if token.hasSuffix("."), !token.hasSuffix("..") { token.removeLast() }
        guard !token.isEmpty, !token.hasPrefix("/"), !token.hasPrefix("~"), !token.contains("//"),
              Resolver.detectURL(in: token) == nil else { return nil }
        let unescaped = Resolver.unescapeShellPath(token)
        let (path, location) = Resolver.splitSourceLocation(unescaped)
        guard path.rangeOfCharacter(from: Self.forbidden) == nil else { return nil }
        let directory = path.hasSuffix("/")
        var parts = path.components(separatedBy: "/")
        if directory { parts.removeLast() }
        guard let first = parts.first, let last = parts.last, !last.hasSuffix(".") else { return nil }
        let explicit = first == "." || first == ".."
        if !explicit && path.rangeOfCharacter(from: .letters) == nil { return nil }
        var leadingParents = first == ".."
        for part in parts.dropFirst(first == "." ? 1 : 0) {
            if part == ".." && leadingParents { continue }
            leadingParents = false
            guard part != ".", part != "..", part.utf8.count <= 255,
                  !part.hasPrefix(" "), !part.hasSuffix(" ") else { return nil }
        }
        if first.contains(" "), trimmed.hasPrefix(token), token == unescaped { return nil }
        let ext = (last as NSString).pathExtension.lowercased()
        let special = Resolver.hasPipeToken("|Makefile|Dockerfile|.gitignore|.gitmodules|.editorconfig|.env|", last)
        if !explicit && !directory && !special {
            guard !ext.isEmpty else { return nil }
            if parts.count == 1 && !Resolver.hasPipeToken(Self.bareExtensions, ext) { return nil }
        }
        self.path = path
        self.location = location
    }

    /// nil 表示可按文件名查索引。空数组表示起点不可靠或路径越界，不能改从别处猜测。
    public func contextualMatches(document: String?) -> [SelectionLocalPath]? {
        typealias Resolver = SelectionActionResolver
        let up = path.hasPrefix("../")
        guard let document,
              let raw = document.hasPrefix("/") ? document : Resolver.localFileURLPath(document),
              let probe = Resolver.defaultPathProbe(raw), let actual = probe.resolvedPath else {
            return up ? [] : nil
        }
        let base = probe.isDirectory ? actual : (actual as NSString).deletingLastPathComponent
        guard base != "/" else { return [] }
        let project = Self.projectRoot(from: base)
        let anchored = up || path.hasPrefix("./")
        let root = project ?? base
        var folder = base
        var matches: [SelectionLocalPath] = []
        while true {
            let candidate = URL(fileURLWithPath: folder + "/" + path, isDirectory: false).standardized.path
            guard candidate.hasPrefix(root + "/") else { return [] }
            if let hit = Resolver.localItem(at: candidate, within: root, location: location),
               !path.hasSuffix("/") || hit.isDirectory {
                matches.append(hit)
            }
            if anchored || folder == root { break }
            folder = root
        }
        return matches.isEmpty && !anchored ? nil : matches
    }

    /// 只看文档所在目录及有限层父目录的固定标记，不遍历目录树，也不跟随标记链接。
    private static func projectRoot(from base: String) -> String? {
        var dir = base
        let home = NSHomeDirectory()
        for _ in 0..<8 {
            if dir == home || dir == "/" { break }
            var info = stat()
            for marker in ["/.git", "/Package.swift", "/package.json", "/Cargo.toml", "/go.mod", "/pyproject.toml"] {
                if lstat(dir + marker, &info) == 0, info.st_mode & S_IFMT != S_IFLNK { return dir }
            }
            dir = (dir as NSString).deletingLastPathComponent
        }
        return nil
    }

    /// 包含前导斜线，避免 Sources/Foo.swift 误中 OtherSources/Foo.swift。
    public var suffix: String {
        let name = path.dropFirst(path.hasPrefix("./") ? 2 : 0).dropLast(path.hasSuffix("/") ? 1 : 0)
        return "/" + name
    }

    public static let menuLimit = 10

    /// 目录只会在访达中打开。索引找到的文件如果只有文件名或原工作目录未命中，需要确认位置。
    public func canOpenIndexedMatch(_ hits: [SelectionLocalPath], partial: Bool, hasDocument: Bool) -> Bool {
        guard hits.count == 1, !partial else { return false }
        return hits[0].isDirectory || (!hasDocument && suffix.dropFirst().contains("/"))
    }

    /// Spotlight 只提供候选。上次确认的目录只影响排序，不会添加索引以外的文件或跳过检查。
    public func indexedMatches(_ paths: [String], scope: String, preferredRoot: String? = nil) -> [SelectionLocalPath] {
        guard !path.hasPrefix("../"), !paths.isEmpty,
              let root = SelectionActionResolver.defaultPathProbe(scope)?.resolvedPath else { return [] }
        let prefix = scope + "/"
        let tail = suffix
        let preferred = preferredRoot.map { $0 + tail }
        let order = CompactSort.sortedIndices(count: paths.count) { a, b in
            if let preferred, paths[a] == preferred || paths[b] == preferred {
                return paths[a] == preferred && paths[b] != preferred
            }
            return paths[a] < paths[b]
        }
        var matches: [SelectionLocalPath] = []
        for index in order {
            let candidate = paths[index]
            guard candidate.hasPrefix(prefix), candidate.dropFirst(scope.count).hasSuffix(tail),
                  !candidate.hasPrefix(prefix + "Library/"), !candidate.contains("/.Trash/"),
                  !candidate.contains("/.git/"), !candidate.contains("/.build/"),
                  !candidate.contains("/node_modules/"), !candidate.contains("/../"),
                  matches.last?.url.path != candidate else { continue }
            let base = root + candidate.dropFirst(scope.count).dropLast(tail.count)
            guard let item = SelectionActionResolver.localItem(at: candidate, within: base, location: location),
                  !path.hasSuffix("/") || item.isDirectory else { continue }
            matches.append(item)
            if matches.count > Self.menuLimit { break }
        }
        return matches
    }
}
