import Foundation

/// 刻度页把 CSS 页内行号打散后编码为 17 个黑白格。只从原始首帧定位，不能在待验证长图里挑最像的列。
struct ReplayRuler {
    let x, scale: Int
    var width: Int { 34 * scale }

    static func code(pagePx: Int, scale: Int) -> Int? {
        guard pagePx >= 0, pagePx / scale < 1 << 14 else { return nil }
        var v = pagePx / scale
        v ^= v >> 7
        v = (v * 0x2db5) & 0x3fff
        v ^= v >> 5
        v = (v * 0x1b3d) & 0x3fff
        return v ^ (v >> 6)
    }

    /// 两端必须常黑、校验正确、每格的所有物理像素均是同一个不透明黑或白。
    func read(row: UnsafeRawPointer) -> Int? {
        let start = row + 4 * x, cell = 2 * scale
        var value = 0
        for i in 0..<17 {
            let p = start + 4 * cell * i
            let color = UInt32(littleEndian: p.loadUnaligned(as: UInt32.self))
            let black = color == 0xff00_0000
            guard black || color == 0xffff_ffff, (i != 0 && i != 16) || black else { return nil }
            for j in 1..<cell where UInt32(littleEndian: (p + 4 * j).loadUnaligned(as: UInt32.self)) != color { return nil }
            if (1...14).contains(i), black { value |= 1 << (i - 1) }
            if i == 15, black != (value.nonzeroBitCount % 2 == 1) { return nil }
        }
        return value
    }

    static func locate(in frame: Raster, meta: Meta) throws -> Self {
        let scale = meta.dpr, top = meta.region.topPx, h = meta.region.heightPx
        // 采集端用整数倍 DPR，对超过 14 位编码范围的素材不能沿用这把尺。
        guard frame.w >= 34 * scale, h >= 16, meta.region.topPx == 0,
              code(pagePx: meta.frames.map(\.offsetPx).max()! + h - 1, scale: scale) != nil else {
            throw ReplayError("刻度页超出编码范围")
        }
        let samples = (0..<12).map { top + h / 4 + $0 * h / 24 }
        let offset = meta.frames[0].offsetPx
        let xs: [Int] = frame.px.withUnsafeBytes { raw in
            (0...(frame.w - 34 * scale)).filter { x in
                let ruler = Self(x: x, scale: scale)
                return samples.allSatisfy { y in
                    ruler.read(row: raw.baseAddress! + y * frame.w * 4) == code(pagePx: offset + y - top, scale: scale)
                }
            }
        }
        guard xs.count == 1 else { throw ReplayError("首帧无法唯一定位刻度（\(xs.count) 处）") }
        return Self(x: xs[0], scale: scale)
    }
}

struct RulerAudit {
    let ruler: ReplayRuler
    let kind: String
    let pageTop: Int
    private var wrong = [Int](), unreadable = Set<Int>()
    private var occludedEdge = Set<Int>(), matchingEdge = Set<Int>()

    init(ruler: ReplayRuler, kind: String, pageTop: Int, output: Raster) {
        self.ruler = ruler; self.kind = kind; self.pageTop = pageTop
        output.px.withUnsafeBytes { raw in
            for r in 0..<output.h {
                guard let code = ruler.read(row: raw.baseAddress! + r * output.w * 4) else { unreadable.insert(r); continue }
                if code != ReplayRuler.code(pagePx: pageTop + r, scale: ruler.scale) { wrong.append(r) }
            }
        }
    }

    /// 实机取景已标定顶栏高度。刻度列取自测试页布局，每一条可读行都要对上它的绝对页坐标。
    func verifyDesktopRows(hiddenTop: Int) throws {
        let missing = unreadable.filter { $0 >= hiddenTop }.sorted()
        guard wrong.isEmpty, missing.isEmpty else {
            throw ReplayError("刻度错 \(wrong.count) 行 [\(runs(wrong))]，正文不可读 \(missing.count) 行 [\(runs(missing))]")
        }
    }

    /// 端部可读范围由对应边界帧确定。被顶栏、底栏盖住的刻度没有位置真值，另记遮挡像素能否复核。
    mutating func observe(_ frame: Raster, offset: Int, top: Int, end: Int, output: Raster) throws {
        var first = frame.h, last = -1, readable = 0
        try frame.px.withUnsafeBytes { raw in
            let src = raw.baseAddress!, pitch = frame.w * 4
            for y in 0..<frame.h {
                guard let code = ruler.read(row: src + pitch * y) else { continue }
                guard code == ReplayRuler.code(pagePx: offset + y, scale: ruler.scale) else {
                    throw ReplayError("原帧刻度与 offsetPx 冲突，offset=\(offset) y=\(y)")
                }
                readable += 1; first = min(first, y); last = y
            }
            guard readable >= frame.h / 2, readable == last - first + 1, kind != "plain" || readable == frame.h else {
                throw ReplayError("原帧刻度可读区域异常，offset=\(offset)")
            }
            guard kind == "effects", offset == top || offset == end else { return }
            output.px.withUnsafeBytes { out in
                for y in 0..<frame.h where (offset == top && y < first) || (offset == end && y > last) {
                    let r = offset + y - pageTop
                    guard unreadable.contains(r) else { continue }
                    occludedEdge.insert(r)
                    if memcmp(src + y * pitch + 4 * ruler.x, out.baseAddress! + r * pitch + 4 * ruler.x, 4 * ruler.width) == 0 {
                        matchingEdge.insert(r)
                    }
                }
            }
        }
    }

    struct Result: Encodable {
        let kind: String
        let x, wrong, unreadable, edgeOccluded, edgeUnverified: Int
        let firstWrong, firstUnreadable: Int?
    }
    var result: Result {
        let missing = unreadable.subtracting(occludedEdge)
        return Result(kind: kind, x: ruler.x, wrong: wrong.count, unreadable: missing.count, edgeOccluded: occludedEdge.count,
                      edgeUnverified: occludedEdge.count - matchingEdge.count,
                      firstWrong: wrong.first, firstUnreadable: missing.min())
    }
}
