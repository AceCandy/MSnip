import Darwin
import Foundation

/// 只处理 MSnip 自己产生的临时文件。历史、手动暂存和保存目录不参加扫描。
package enum TemporaryMedia {
    case recordings, clipboard, drag

    package func directory(in root: URL = FileManager.default.temporaryDirectory) -> URL {
        let name: String = switch self {
        case .recordings: "MSnipClips"
        case .clipboard: "MSnipClipboard"
        case .drag: "MSnipDrag"
        }
        return root.appendingPathComponent(name, isDirectory: true)
    }

    /// 终端和拖放都在实际请求文件时生成 PNG，沿用各自的文件命名。
    package static func writePNG(_ data: Data, prefix: String? = nil,
                                 in root: URL = FileManager.default.temporaryDirectory) -> URL? {
        let group: Self = prefix == nil ? .clipboard : .drag
        let dir = group.directory(in: root)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            group.prune(in: root)
            let template = prefix.map { "\($0)-{time}" } ?? SaveFilenameTemplate.defaultTemplate
            let name = SaveFilenameTemplate.render(template: template, fileExtension: "png", appendMillisIfNoMillis: true)
            let url = dir.appendingPathComponent(name)
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            MSnipLog.error(.export, "Writing temporary PNG failed", error: error)
            return nil
        }
    }

    // 录屏文件名使用毫秒时间戳。快存和另存使用有分隔符的日期，即便在同一目录也要保留。
    private var filePattern: String {
        switch self {
        case .recordings:
            return #"^(?:MSnip-(?:edit-)?[0-9]{13}\.(?:gif|mp4)|\.msnip-(?:(?:gifspool|mp4togif)-[0-9A-Fa-f-]{36}\.bin|mix-[0-9A-Fa-f-]{36}\.mp4))\z"#
        case .clipboard:
            return #"^MSnip-\d{8}-\d{6}-\d{3}\.png\z"#
        case .drag:
            return #"^MSnip-(?:Pin|Preview|OpenPreview|Share)-\d{6}-\d{3}\.png\z"#
        }
    }

    /// 在同一个目录描述符下检查和删除，拒绝符号链接。unlinkat 不会递归删除目录。
    package func prune(in root: URL = FileManager.default.temporaryDirectory, now: Date = Date(),
                       keeping: (([String]) -> [String])? = nil, canDelete: (() -> Bool)? = nil) {
        let path = directory(in: root).path
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return }
        defer { close(fd) }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: path) else { return }
        let protected = keeping?(names) ?? []
        let cutoff = Int(now.timeIntervalSince1970) - (self == .recordings ? 24 : 2) * 3600
        for name in names where !protected.contains(name) {
            var info = stat()
            guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
                  info.st_mode & S_IFMT == S_IFREG, info.st_mtimespec.tv_sec < cutoff,
                  name.range(of: filePattern, options: .regularExpression) != nil else { continue }
            if canDelete?() == false { return }
            unlinkat(fd, name, 0)
        }
    }
}
