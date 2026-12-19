import CoreGraphics
import Foundation

/// 实况文本光标位置（行索引 + 行内字符边界 `0...charCount`）
public struct LiveTextPosition: Comparable, Equatable, Sendable {
    public let line: Int
    public let char: Int

    public init(line: Int, char: Int) {
        self.line = line
        self.char = char
    }

    public static func < (lhs: LiveTextPosition, rhs: LiveTextPosition) -> Bool {
        lhs.line != rhs.line ? lhs.line < rhs.line : lhs.char < rhs.char
    }
}

/// 实况文本选区（保留拖选锚点与当前端点，便于反向拖选与 Shift 扩选）
public struct LiveTextSelection: Equatable, Sendable {
    public let anchor: LiveTextPosition
    public let head: LiveTextPosition

    public init(anchor: LiveTextPosition, head: LiveTextPosition) {
        self.anchor = anchor
        self.head = head
    }

    public var start: LiveTextPosition { min(anchor, head) }
    public var end: LiveTextPosition { max(anchor, head) }
    public var isEmpty: Bool { anchor == head }
}

/// 图中可交互链接或二维码热区（归一化左下角坐标系 `0..1`）
public struct LiveTextLink: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case url
        case email
        case barcode
    }

    public let kind: Kind
    public let value: String
    public let openURL: URL?
    public let box: CGRect
    public let lineIndex: Int?
    public let charRange: Range<Int>?

    public init(
        kind: Kind,
        value: String,
        openURL: URL?,
        box: CGRect,
        lineIndex: Int? = nil,
        charRange: Range<Int>? = nil
    ) {
        self.kind = kind
        self.value = value
        self.openURL = openURL
        self.box = box
        self.lineIndex = lineIndex
        self.charRange = charRange
    }
}

/// 实况文本单行布局与字符级水平边界（`box` 与 `charEdges` 均为归一化左下角坐标系 `0..1`）
public struct LiveTextLine: Sendable {
    public let box: CGRect
    public let text: String
    /// 长度为 `characters.count + 1` 的单调递增归一化 X 边界，保证选区逐字对齐且无白缝
    public let charEdges: [Float]
    public let rowIndex: Int
    public let characters: [Character]

    public var charCount: Int { characters.count }

    public init(box: CGRect, text: String, charEdges: [Float] = [], rowIndex: Int = 0) {
        self.box = box
        self.text = text
        let chars = Array(text)
        self.characters = chars
        self.rowIndex = rowIndex
        if charEdges.count == chars.count + 1 && !chars.isEmpty {
            self.charEdges = charEdges
        } else {
            self.charEdges = Self.uniformCharEdges(lineBox: box, count: chars.count)
        }
    }

    /// 将子进程提取的逐字 `(minX, maxX)` 归一化成单调无重叠的 `N + 1` 条字符边界
    public static func buildCharEdges(lineBox: CGRect, charBounds: [(minX: CGFloat, maxX: CGFloat)?]) -> [Float] {
        let n = charBounds.count
        guard n > 0 else { return [] }
        let minLineX = max(0, min(1, lineBox.minX))
        let maxLineX = max(minLineX, min(1, lineBox.maxX))
        guard maxLineX > minLineX else { return [Float](repeating: Float(minLineX), count: n + 1) }

        var validIndices: [Int] = []
        validIndices.reserveCapacity(n)
        for i in 0..<n where charBounds[i] != nil { validIndices.append(i) }
        guard !validIndices.isEmpty else { return uniformCharEdges(lineBox: lineBox, count: n) }

        // 若多数相邻字符中心呈右→左倒序（如阿拉伯语/希伯来语或倒置文字），回退均匀切分避免边界折叠
        if validIndices.count >= 2 {
            var ltrSteps = 0, rtlSteps = 0
            for k in 1..<validIndices.count {
                let a = charBounds[validIndices[k - 1]]!
                let b = charBounds[validIndices[k]]!
                let ca = (a.minX + a.maxX) * 0.5
                let cb = (b.minX + b.maxX) * 0.5
                if cb >= ca - 0.001 { ltrSteps += 1 } else { rtlSteps += 1 }
            }
            if rtlSteps > ltrSteps { return uniformCharEdges(lineBox: lineBox, count: n) }
        }

        // 先对缺失字符做区间线性插值
        var lefts = [CGFloat](repeating: minLineX, count: n)
        var rights = [CGFloat](repeating: maxLineX, count: n)
        for i in 0..<n {
            if let b = charBounds[i] {
                lefts[i] = max(0, min(1, b.minX))
                rights[i] = max(lefts[i], min(1, b.maxX))
            }
        }
        var lastKnown = -1
        for i in 0...n {
            let known = i < n && charBounds[i] != nil
            if known || i == n {
                let gapStart = lastKnown + 1
                let gapCount = i - gapStart
                if gapCount > 0 {
                    let spanStart = lastKnown >= 0 ? rights[lastKnown] : minLineX
                    let spanEnd = (i < n) ? lefts[i] : maxLineX
                    let lo = min(spanStart, spanEnd)
                    let hi = max(spanStart, spanEnd)
                    let step = (hi - lo) / CGFloat(gapCount)
                    for g in 0..<gapCount {
                        lefts[gapStart + g] = lo + step * CGFloat(g)
                        rights[gapStart + g] = lo + step * CGFloat(g + 1)
                    }
                }
                lastKnown = i
            }
        }

        var edges = [Float](repeating: 0, count: n + 1)
        let firstEdge = max(0, min(minLineX, lefts[0]))
        let lastEdge = min(1, max(maxLineX, rights[n - 1]))
        edges[0] = Float(firstEdge)
        for i in 1..<n {
            let mid = (rights[i - 1] + lefts[i]) * 0.5
            let clamped = max(CGFloat(edges[i - 1]), min(lastEdge, mid))
            edges[i] = Float(clamped)
        }
        edges[n] = max(edges[n - 1], Float(lastEdge))
        return edges
    }

    public static func uniformCharEdges(lineBox: CGRect, count: Int) -> [Float] {
        guard count > 0 else { return [] }
        let lo = max(0, min(1, lineBox.minX))
        let hi = max(lo, min(1, lineBox.maxX))
        let step = (hi - lo) / CGFloat(count)
        var out: [Float] = []
        out.reserveCapacity(count + 1)
        for i in 0...count {
            out.append(Float(lo + step * CGFloat(i)))
        }
        return out
    }

    /// 归一化 X 映射为最近的光标插入位 `0...charCount`
    public func caretIndex(forUnitX x: CGFloat) -> Int {
        guard !characters.isEmpty, charEdges.count == characters.count + 1 else { return 0 }
        let fx = Float(x)
        if fx <= charEdges[0] { return 0 }
        if fx >= charEdges[characters.count] { return characters.count }
        for i in 0..<characters.count {
            let mid = (charEdges[i] + charEdges[i + 1]) * 0.5
            if fx < mid { return i }
        }
        return characters.count
    }

    /// 区间 `[lo, hi)` 在归一化图像坐标系下的矩形
    public func spanRect(from lo: Int, to hi: Int) -> CGRect {
        let a = max(0, min(lo, characters.count))
        let b = max(a, min(hi, characters.count))
        guard b > a, charEdges.count == characters.count + 1 else { return .zero }
        let x0 = CGFloat(charEdges[a])
        let x1 = CGFloat(charEdges[b])
        return CGRect(x: x0, y: box.minY, width: max(0.001, x1 - x0), height: box.height)
    }

    public func substring(from lo: Int, to hi: Int) -> String {
        let a = max(0, min(lo, characters.count))
        let b = max(a, min(hi, characters.count))
        guard b > a else { return "" }
        return String(characters[a..<b])
    }
}

/// 命中结果：文字光标或二维码热区
public enum LiveTextHit: Equatable, Sendable {
    case text(line: Int, char: Int)
    case barcode(Int)
}

/// 主进程零 VisionKit 实况文本布局与选区引擎：
/// - 消费 `--vision-worker` 返回的归一化行框、逐字边界与条码框；
/// - 提供精确命中检测、拖选光标计算、双击选词、三击选行、多行复制拼接与轻量 URL/邮箱提取。
public struct LiveTextDocument: Sendable {
    public let lines: [LiveTextLine]
    public let links: [LiveTextLink]

    public var isEmpty: Bool { lines.isEmpty && links.isEmpty }

    public init(observations: [OCRLineObservation], barcodes: [DetectedBarcode] = []) {
        let rows = OCRTextFormatter.groupIntoVisualRows(observations)
        var builtLines: [LiveTextLine] = []
        builtLines.reserveCapacity(observations.count)
        for (rowIdx, row) in rows.enumerated() {
            for obs in row where !obs.text.isEmpty {
                builtLines.append(LiveTextLine(box: obs.box, text: obs.text, charEdges: obs.charEdges, rowIndex: rowIdx))
            }
        }
        self.lines = builtLines

        var foundLinks: [LiveTextLink] = []
        for bc in barcodes where bc.box.width > 0.002 && bc.box.height > 0.002 {
            let trimmed = bc.payload.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let low = trimmed.lowercased()
            let url = (low.hasPrefix("http://") || low.hasPrefix("https://")) ? URL(string: trimmed) : nil
            foundLinks.append(LiveTextLink(kind: .barcode, value: trimmed, openURL: url, box: bc.box))
        }
        for (lineIdx, line) in builtLines.enumerated() {
            foundLinks.append(contentsOf: Self.detectInlineLinks(in: line, lineIndex: lineIdx))
        }
        self.links = foundLinks
    }

    // MARK: - 命中与光标

    public func hitTest(unitPoint p: CGPoint, padX: CGFloat = 0, padY: CGFloat = 0) -> LiveTextHit? {
        var bestLine: Int?
        var bestDist = CGFloat.greatestFiniteMagnitude
        for (i, line) in lines.enumerated() {
            let expanded = line.box.insetBy(dx: -padX, dy: -padY)
            if expanded.contains(p) {
                let d = hypot(p.x - line.box.midX, (p.y - line.box.midY) * 2.0)
                if d < bestDist {
                    bestDist = d
                    bestLine = i
                }
            }
        }
        if let idx = bestLine {
            return .text(line: idx, char: lines[idx].caretIndex(forUnitX: p.x))
        }
        for (i, link) in links.enumerated() where link.kind == .barcode {
            if link.box.insetBy(dx: -padX, dy: -padY).contains(p) {
                return .barcode(i)
            }
        }
        return nil
    }

    public func hasInteractiveItem(atUnitPoint p: CGPoint, padX: CGFloat = 0, padY: CGFloat = 0) -> Bool {
        hitTest(unitPoint: p, padX: padX, padY: padY) != nil
    }

    public func link(atUnitPoint p: CGPoint, padX: CGFloat = 0, padY: CGFloat = 0) -> LiveTextLink? {
        for link in links where link.kind != .barcode {
            if link.box.insetBy(dx: -padX, dy: -padY).contains(p) { return link }
        }
        for link in links where link.kind == .barcode {
            if link.box.insetBy(dx: -padX, dy: -padY).contains(p) { return link }
        }
        return nil
    }

    /// 拖选过程中的平滑光标定位：即使拖到行间距、页首上方或页尾下方也能顺滑衔接最近字符
    public func nearestPosition(forUnitPoint p: CGPoint) -> LiveTextPosition? {
        guard !lines.isEmpty else { return nil }
        // 视觉坐标系：y 越大越靠上
        var topMaxY = -CGFloat.greatestFiniteMagnitude
        var botMinY = CGFloat.greatestFiniteMagnitude
        for line in lines {
            if line.box.maxY > topMaxY { topMaxY = line.box.maxY }
            if line.box.minY < botMinY { botMinY = line.box.minY }
        }
        if p.y > topMaxY + 0.02 {
            return LiveTextPosition(line: 0, char: 0)
        }
        if p.y < botMinY - 0.02 {
            let last = lines.count - 1
            return LiveTextPosition(line: last, char: lines[last].charCount)
        }

        // 先找垂直方向最近的一行（或包含 p.y 的视觉行）
        var bestLine = 0
        var bestVDist = CGFloat.greatestFiniteMagnitude
        var bestHDist = CGFloat.greatestFiniteMagnitude
        for (i, line) in lines.enumerated() {
            let vDist: CGFloat
            if p.y >= line.box.minY && p.y <= line.box.maxY {
                vDist = 0
            } else {
                vDist = p.y < line.box.minY ? (line.box.minY - p.y) : (p.y - line.box.maxY)
            }
            let hDist: CGFloat
            if p.x >= line.box.minX && p.x <= line.box.maxX {
                hDist = 0
            } else {
                hDist = p.x < line.box.minX ? (line.box.minX - p.x) : (p.x - line.box.maxX)
            }
            if vDist + 0.0005 < bestVDist || (abs(vDist - bestVDist) <= 0.0005 && hDist < bestHDist) {
                bestVDist = vDist
                bestHDist = hDist
                bestLine = i
            }
        }
        return LiveTextPosition(line: bestLine, char: lines[bestLine].caretIndex(forUnitX: p.x))
    }

    // MARK: - 选词 / 选行 / 全选

    public func wordSelection(at pos: LiveTextPosition) -> LiveTextSelection? {
        guard lines.indices.contains(pos.line) else { return nil }
        let line = lines[pos.line]
        let n = line.charCount
        guard n > 0 else { return nil }
        let pivot = min(max(0, pos.char == n ? n - 1 : pos.char), n - 1)
        let bucket = Self.wordBucket(for: line.characters[pivot])
        var lo = pivot
        var hi = pivot + 1
        if bucket != .punctuation {
            while lo > 0 && Self.wordBucket(for: line.characters[lo - 1]) == bucket { lo -= 1 }
            while hi < n && Self.wordBucket(for: line.characters[hi]) == bucket { hi += 1 }
        }
        return LiveTextSelection(
            anchor: LiveTextPosition(line: pos.line, char: lo),
            head: LiveTextPosition(line: pos.line, char: hi)
        )
    }

    public func lineSelection(atLine lineIdx: Int) -> LiveTextSelection? {
        guard lines.indices.contains(lineIdx) else { return nil }
        let n = lines[lineIdx].charCount
        guard n > 0 else { return nil }
        return LiveTextSelection(
            anchor: LiveTextPosition(line: lineIdx, char: 0),
            head: LiveTextPosition(line: lineIdx, char: n)
        )
    }

    public func selectAll() -> LiveTextSelection? {
        guard let lastIdx = lines.indices.last else { return nil }
        let endChar = lines[lastIdx].charCount
        guard lines.count > 1 || endChar > 0 else { return nil }
        return LiveTextSelection(
            anchor: LiveTextPosition(line: 0, char: 0),
            head: LiveTextPosition(line: lastIdx, char: endChar)
        )
    }

    public func selectionRects(for selection: LiveTextSelection) -> [CGRect] {
        guard !selection.isEmpty, !lines.isEmpty else { return [] }
        let start = selection.start
        let end = selection.end
        let firstLine = max(0, min(start.line, lines.count - 1))
        let lastLine = max(firstLine, min(end.line, lines.count - 1))
        var rects: [CGRect] = []
        rects.reserveCapacity(lastLine - firstLine + 1)
        for idx in firstLine...lastLine {
            let line = lines[idx]
            let lo = (idx == firstLine) ? start.char : 0
            let hi = (idx == lastLine) ? end.char : line.charCount
            let rect = line.spanRect(from: lo, to: hi)
            if rect.width > 0.0005 && rect.height > 0.0005 {
                rects.append(rect)
            }
        }
        return rects
    }

    public func selectedText(for selection: LiveTextSelection) -> String {
        guard !selection.isEmpty, !lines.isEmpty else { return "" }
        let start = selection.start
        let end = selection.end
        let firstLine = max(0, min(start.line, lines.count - 1))
        let lastLine = max(firstLine, min(end.line, lines.count - 1))
        var out = ""
        var prevRowIndex: Int?
        for idx in firstLine...lastLine {
            let line = lines[idx]
            let lo = (idx == firstLine) ? start.char : 0
            let hi = (idx == lastLine) ? end.char : line.charCount
            let seg = line.substring(from: lo, to: hi)
            guard !seg.isEmpty else { continue }
            if let prevRow = prevRowIndex {
                if prevRow == line.rowIndex {
                    out += OCRTextFormatter.smartInlineJoiner(left: out, right: seg) + seg
                } else {
                    out += "\n" + seg
                }
            } else {
                out = seg
            }
            prevRowIndex = line.rowIndex
        }
        return out
    }

    /// 查找子串对应的首个选区（供对位检查与单元测试复用）
    public func selection(matching substring: String, caseInsensitive: Bool = true) -> LiveTextSelection? {
        guard !substring.isEmpty else { return nil }
        let opts: String.CompareOptions = caseInsensitive ? [.caseInsensitive] : []
        for (idx, line) in lines.enumerated() {
            if let range = line.text.range(of: substring, options: opts) {
                let lo = line.text.distance(from: line.text.startIndex, to: range.lowerBound)
                let hi = line.text.distance(from: line.text.startIndex, to: range.upperBound)
                return LiveTextSelection(
                    anchor: LiveTextPosition(line: idx, char: lo),
                    head: LiveTextPosition(line: idx, char: hi)
                )
            }
        }
        return nil
    }

    // MARK: - 轻量字类切分与内联链接提取（零 NaturalLanguage / DataDetectors 依赖）

    private enum WordBucket: Equatable { case whitespace, latinWord, cjk, punctuation }

    private static func wordBucket(for ch: Character) -> WordBucket {
        if ch.isWhitespace { return .whitespace }
        if ch == "_" { return .latinWord }
        guard let scalar = ch.unicodeScalars.first else { return .punctuation }
        let v = scalar.value
        if (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v)
            || (0x3040...0x30FF).contains(v) || (0xAC00...0xD7AF).contains(v) {
            return .cjk
        }
        if ch.isLetter || ch.isNumber { return .latinWord }
        return .punctuation
    }

    private static func detectInlineLinks(in line: LiveTextLine, lineIndex: Int) -> [LiveTextLink] {
        let chars = line.characters
        let n = chars.count
        guard n >= 5 else { return [] }
        var out: [LiveTextLink] = []
        var i = 0
        while i < n {
            if chars[i].isWhitespace { i += 1; continue }
            var j = i
            while j < n && !chars[j].isWhitespace { j += 1 }
            // 去掉首尾包裹标点（引号、括号、句号、逗号等）
            var lo = i
            var hi = j
            while lo < hi && isTrimLeadPunct(chars[lo]) { lo += 1 }
            while hi > lo && isTrimTrailPunct(chars[hi - 1]) { hi -= 1 }
            if hi - lo >= 5 {
                let token = String(chars[lo..<hi])
                let low = token.lowercased()
                if (low.hasPrefix("https://") || low.hasPrefix("http://")),
                   token.count > 10, let url = URL(string: token), url.host?.contains(".") == true {
                    out.append(LiveTextLink(
                        kind: .url, value: token, openURL: url,
                        box: line.spanRect(from: lo, to: hi), lineIndex: lineIndex, charRange: lo..<hi
                    ))
                } else if low.hasPrefix("www."), token.count > 7,
                          let url = URL(string: "https://" + token), url.host?.contains(".") == true {
                    out.append(LiveTextLink(
                        kind: .url, value: token, openURL: url,
                        box: line.spanRect(from: lo, to: hi), lineIndex: lineIndex, charRange: lo..<hi
                    ))
                } else if let at = token.firstIndex(of: "@"),
                          at > token.startIndex,
                          token.distance(from: at, to: token.endIndex) >= 5,
                          !token.contains("://") {
                    let domain = token[token.index(after: at)...]
                    if domain.contains("."), !domain.hasPrefix("."), !domain.hasSuffix("."),
                       let url = URL(string: "mailto:" + token) {
                        out.append(LiveTextLink(
                            kind: .email, value: token, openURL: url,
                            box: line.spanRect(from: lo, to: hi), lineIndex: lineIndex, charRange: lo..<hi
                        ))
                    }
                }
            }
            i = j
        }
        return out
    }

    private static func isTrimLeadPunct(_ c: Character) -> Bool {
        "([{\"<'「『（【《".contains(c)
    }

    private static func isTrimTrailPunct(_ c: Character) -> Bool {
        ")]}\">'.,;:!?，。；：！？、」』）】》".contains(c)
    }
}
