import Foundation

/// 吸顶侧栏、悬浮按钮这类固定元素在长图里只应出现一次。按页面位置核对看不出它被重复贴进长图：
/// 照搬的每一段都确实在某一帧的同一页面位置出现过。这里只看原帧和输出图：
/// 相邻两帧页面移动了，同一视口行的某个分区却逐字节相同、带笔画、又不是周期纹理，记为固定内容；
/// 长图里有两处（相距超过 2 行）逐字节等于同一视口行的同一分区，后出现的那处就是重复贴进去的。
struct ReplayFixedCopies {
    private static let bands = 24
    private let output: Raster
    private let pageTop: Int
    private var held: (frame: Raster, offset: Int, region: Range<Int>, fixed: [UInt32])?
    /// 键由视口行、分区和这一段像素算出，值为输出图里逐字节等于它的行
    private var copies: [Int: [Int]] = [:]

    init(output: Raster, pageTop: Int) { self.output = output; self.pageTop = pageTop }

    mutating func observe(_ frame: Raster, offset: Int, region: Range<Int>) {
        precondition(output.w == frame.w)
        var fixed = [UInt32](repeating: 0, count: frame.h)
        if var h = held {
            let shift = offset - h.offset
            if abs(shift) >= 4 { Self.mark(h.frame, frame, shift: shift, rows: region, earlier: &h.fixed, later: &fixed) }
            record(h.frame, offset: h.offset, region: h.region, fixed: h.fixed)
        }
        held = (frame, offset, region, fixed)
    }

    private static func span(_ b: Int, width w: Int) -> Range<Int> { (b * w / bands * 4)..<((b + 1) * w / bands * 4) }

    /// 后一帧第 y 行就是前一帧第 y + shift 行（页面向下移动时 shift > 0）
    private static func mark(_ a: Raster, _ b: Raster, shift: Int, rows: Range<Int>, earlier: inout [UInt32], later: inout [UInt32]) {
        let pitch = a.w * 4
        a.px.withUnsafeBytes { pa in
            b.px.withUnsafeBytes { pb in
                let ra = pa.baseAddress!, rb = pb.baseAddress!
                for y in rows.clamped(to: 0..<min(a.h, b.h)) {
                    for band in 0..<bands {
                        let x = span(band, width: a.w)
                        let here = rb + y * pitch + x.lowerBound
                        guard memcmp(ra + y * pitch + x.lowerBound, here, x.count) == 0, inked(here, count: x.count) else { continue }
                        // 页面恰好按 shift 的周期重复（竖线、等高列表）时，原地相同也可能是跟着正文走。
                        // 两帧各看一处：吸顶栏或底栏只可能盖住其中一处
                        let ahead = y - shift, behind = y + shift
                        let inB = (0..<b.h).contains(ahead), inA = (0..<a.h).contains(behind)
                        guard inB || inA,
                              !(inB && memcmp(rb + ahead * pitch + x.lowerBound, here, x.count) == 0),
                              !(inA && memcmp(ra + behind * pitch + x.lowerBound, here, x.count) == 0) else { continue }
                        // 网纹、竖线、等距横线在长图里本来就处处相同，认不出是哪一份
                        let nearby = max(0, y - 96)..<min(b.h, y + 97)
                        guard !nearby.contains(where: { $0 != y && memcmp(rb + $0 * pitch + x.lowerBound, here, x.count) == 0 }) else { continue }
                        earlier[y] |= 1 << band; later[y] |= 1 << band
                    }
                }
            }
        }
    }

    /// 这一段像素的亮度相差足够大，是字迹或图标，不是一片底色
    private static func inked(_ p: UnsafeRawPointer, count: Int) -> Bool {
        var lo = Int.max, hi = 0
        for i in stride(from: 0, to: count, by: 4) {
            let v = Int(p.load(fromByteOffset: i, as: UInt8.self)) + Int(p.load(fromByteOffset: i + 1, as: UInt8.self))
                + Int(p.load(fromByteOffset: i + 2, as: UInt8.self))
            lo = min(lo, v); hi = max(hi, v)
            if hi - lo >= 72 { return true }
        }
        return false
    }

    private mutating func record(_ frame: Raster, offset: Int, region: Range<Int>, fixed: [UInt32]) {
        let pitch = output.w * 4, delta = offset - region.lowerBound - pageTop
        frame.px.withUnsafeBytes { raw in
            output.px.withUnsafeBytes { out in
                for y in region.clamped(to: 0..<frame.h) where fixed[y] != 0 {
                    let r = y + delta
                    guard r >= 0, r < output.h else { continue }
                    for band in 0..<Self.bands where fixed[y] & (1 << band) != 0 {
                        let x = Self.span(band, width: output.w), tile = raw.baseAddress! + y * pitch + x.lowerBound
                        guard memcmp(tile, out.baseAddress! + r * pitch + x.lowerBound, x.count) == 0 else { continue }
                        var key = Hasher()
                        key.combine(y); key.combine(band); key.combine(bytes: UnsafeRawBufferPointer(start: tile, count: x.count))
                        copies[key.finalize(), default: []].append(r)
                    }
                }
            }
        }
    }

    struct Result: Encodable {
        /// 至少两个分区重复的行
        let rows: Int
        let runs: String
    }

    mutating func finish() -> Result {
        if let h = held { record(h.frame, offset: h.offset, region: h.region, fixed: h.fixed); held = nil }
        var repeated = [Int](repeating: 0, count: output.h)
        for rows in copies.values {
            var last: Int?, first = true
            for r in Set(rows).sorted() {
                if let l = last, r - l > 2 { first = false }
                if !first { repeated[r] += 1 }
                last = r
            }
        }
        let dup = repeated.indices.filter { repeated[$0] >= 2 }
        return Result(rows: dup.count, runs: runs(dup))
    }
}
