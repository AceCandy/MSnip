import Foundation

/// 仅接收 splitSourceLocation 已分离的源码位置。范围跳到首行，行列均从 1 开始。
public struct SelectionSourceLocation: Equatable, Sendable {
    public let line: Int32
    public let column: Int32

    init?(_ suffix: String) {
        guard !suffix.isEmpty else { return nil }
        let numbers = suffix.components(separatedBy: CharacterSet.decimalDigits.inverted).filter { !$0.isEmpty }
        guard let first = numbers.first, let rawLine = Int(first), rawLine > 0, rawLine <= Int(Int32.max) else { return nil }
        let line = Int32(rawLine)
        self.line = line
        if numbers.count == 2 {
            guard let rawSecond = Int(numbers[1]), rawSecond > 0, rawSecond <= Int(Int32.max) else { return nil }
            let second = Int32(rawSecond)
            if !suffix.contains("-") {
                column = second
                return
            }
            guard second >= line else { return nil }
        }
        column = 1
    }

    /// 仅向已知编辑器发送复核后的本机文件。路径按单个参数编码，避免 +、&、# 等改变含义。
    public func editorURL(for file: URL, bundleID: String) -> URL? {
        let local = file as NSURL
        guard local.isFileURL, local.host?.isEmpty != false, !local.hasDirectoryPath else { return nil }
        let id = bundleID.lowercased()
        let scheme: String
        switch id {
        case "com.microsoft.vscode": scheme = "vscode"
        case "com.microsoft.vscodeinsiders", "com.microsoft.vscode.insiders": scheme = "vscode-insiders"
        case "com.todesktop.230313mzl4w4u92", "com.anysphere.cursor": scheme = "cursor"
        case "com.exafunction.windsurf", "com.codeium.windsurf": scheme = "windsurf"
        case "com.vscodium": scheme = "vscodium"
        case "com.jetbrains.intellij", "com.jetbrains.intellij.ce": scheme = "idea"
        case "com.jetbrains.pycharm.ce": scheme = "pycharm"
        default:
            let prefix = "com.jetbrains."
            guard id.hasPrefix(prefix) else { return nil }
            scheme = String(id.dropFirst(prefix.count))
            guard SelectionActionResolver.hasPipeToken(
                "|pycharm|webstorm|phpstorm|rubymine|clion|goland|datagrip|rider|rustrover|", scheme
            ) else { return nil }
        }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~/"))
        guard let path = local.path?.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        if id.hasPrefix("com.jetbrains.") {
            return URL(string: "\(scheme)://open?file=\(path)&line=\(line)&column=\(column)")
        }
        return URL(string: "\(scheme)://file\(path):\(line):\(column)")
    }
}
