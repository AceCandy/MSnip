import Foundation

/// 按 CDP 偏移逐字节比对原帧，一行有超过 6 个分区对不上才计入错行。同帧整行见证和局部合成另计。
/// 固定侧栏补底色单独统计为「侧栏补色」：长图只保留一份侧栏，其余位置把一行底色拉伸铺满，原帧里那里是侧栏的字。
struct ReplayPixels {
    private static let bands = 24
    private static let all = UInt32(1 << bands) - 1
    private let output: Raster
    private let pageTop: Int
    private var masks: [UInt32]
    private var coherent, observed, differs: [Bool]

    init(output: Raster, pageTop: Int) {
        self.output = output; self.pageTop = pageTop
        masks = .init(repeating: 0, count: output.h)
        coherent = .init(repeating: false, count: output.h)
        observed = coherent; differs = coherent
    }

    mutating func observe(_ frame: Raster, offset: Int, region: Range<Int>, movingFeed: Range<Int>) {
        precondition(output.w == frame.w)
        let pitch = output.w * 4, delta = offset - region.lowerBound - pageTop
        let lo = max(region.lowerBound, -delta), hi = min(region.upperBound, output.h - delta)
        guard lo < hi else { return }
        frame.px.withUnsafeBytes { raw in
            output.px.withUnsafeBytes { out in
                for y in lo..<hi {
                    let r = y + delta, inFeed = movingFeed.contains(y)
                    // 一旦同一原帧完全相符、且另有不同的曝光，两项证据都已取得。
                    if coherent[r] && differs[r] { continue }
                    let src = raw.baseAddress! + y * pitch, dst = out.baseAddress! + r * pitch
                    if inFeed { observed[r] = true }
                    if memcmp(src, dst, pitch) == 0 {
                        if inFeed { coherent[r] = true; masks[r] = Self.all }
                    } else {
                        // 没喂给 short 拼接器的上下文也可独立核验「静态整页」，但不能为拼接提供见证。
                        differs[r] = true
                        if !inFeed || masks[r] == Self.all { continue }
                        for b in 0..<Self.bands {
                            let bit = UInt32(1) << b
                            if masks[r] & bit != 0 { continue }
                            let x0 = b * output.w / Self.bands * 4, x1 = (b + 1) * output.w / Self.bands * 4
                            if memcmp(src + x0, dst + x0, x1 - x0) == 0 { masks[r] |= bit }
                        }
                    }
                }
            }
        }
    }

    /// 对不上的分区处在至少 4 行逐字节相同的一段里（拉伸铺开的底色；两三像素粗的横线不算），并从左缘或右缘连成一片（边上最多先有两个对得上的留白分区），
    /// 两侧合计不超过半幅，才算侧栏补色。错位的正文不会逐行相同，也不会只落在边上
    private func fillBands(_ r: Int, matched: UInt32, missing: UInt32, pinned: UInt32 = 0) -> UInt32 {
        var flat = pinned
        let pitch = output.w * 4
        output.px.withUnsafeBytes { out in
            for b in 0..<Self.bands where missing & (1 << b) != 0 {
                let x0 = b * output.w / Self.bands * 4, x1 = (b + 1) * output.w / Self.bands * 4
                let row = out.baseAddress! + r * pitch + x0
                func same(_ y: Int) -> Bool { y >= 0 && y < output.h && memcmp(row, out.baseAddress! + y * pitch + x0, x1 - x0) == 0 }
                var up = 0, down = 0
                while up < 3, same(r - up - 1) { up += 1 }
                while down < 3, up + down < 3, same(r + down + 1) { down += 1 }
                if up + down >= 3 { flat |= 1 << b }
            }
        }
        func run(_ order: [Int]) -> UInt32 {
            var got: UInt32 = 0, margin = 0
            for b in order {
                let bit = UInt32(1) << b
                if flat & bit != 0 { got |= bit }
                else if got == 0 && matched & bit != 0 && margin < 2 { margin += 1 }
                else { break }
            }
            return got
        }
        let side = run(Array(0..<Self.bands)) | run(Array((0..<Self.bands).reversed()))
        return side.nonzeroBitCount <= Self.bands / 2 ? side : 0
    }

    struct Result: Encodable {
        let rows, unanimous, coherent, mosaic, narrow, bad, fill, pinned, noSource, differingExposure: Int
        let badRuns, fillRuns, pinnedRuns, narrowRuns, mosaicRuns: String
        let strictRowCheck: String
    }
    var result: Result { result(pinned: { _, _ in false }) }

    /// pinned(r, b)：第 r 行第 b 个分区是吸顶内容，放在它吸顶那一刻的页面位置。
    /// 补色之外，贴边的分区也可以是这样的吸顶副本，同样不超过半幅、其余照旧按原规则判
    func result(pinned: (Int, Int) -> Bool) -> Result {
        var bad = [Int](), fill = [Int](), held = [Int](), narrow = [Int](), mosaic = [Int](), unanimous = 0
        for r in masks.indices {
            if coherent[r] {
                if !differs[r] { unanimous += 1 }
            } else {
                let missing = Self.bands - masks[r].nonzeroBitCount, unmatched = Self.all & ~masks[r]
                if missing > Self.bands / 4 {
                    let side = fillBands(r, matched: masks[r], missing: unmatched)
                    if side != 0 && missing - side.nonzeroBitCount <= Self.bands / 4 { fill.append(r); continue }
                    let pins = (0..<Self.bands).reduce(UInt32(0)) { unmatched & (1 << $1) != 0 && pinned(r, $1) ? $0 | 1 << $1 : $0 }
                    let both = pins == 0 ? 0 : fillBands(r, matched: masks[r], missing: unmatched, pinned: pins)
                    if both != 0 && missing - both.nonzeroBitCount <= Self.bands / 4 { held.append(r) } else { bad.append(r) }
                }
                else if missing > 0 { narrow.append(r) }
                else { mosaic.append(r) }
            }
        }
        let coherentRows = output.h - bad.count - fill.count - held.count - narrow.count - mosaic.count
        let strict = !bad.isEmpty ? "bad-rows" : coherentRows == output.h ? "witnessed" : "unverified-composite"
        return Result(rows: output.h, unanimous: unanimous, coherent: coherentRows, mosaic: mosaic.count,
                      narrow: narrow.count, bad: bad.count, fill: fill.count, pinned: held.count, noSource: observed.filter { !$0 }.count,
                      differingExposure: differs.filter { $0 }.count, badRuns: runs(bad), fillRuns: runs(fill), pinnedRuns: runs(held),
                      narrowRuns: runs(narrow), mosaicRuns: runs(mosaic), strictRowCheck: strict)
    }
}

func runs(_ rows: [Int]) -> String {
    var result = [String](), i = 0
    while i < rows.count && result.count < 6 {
        let start = i
        i += 1
        while i < rows.count && rows[i] == rows[i - 1] + 1 { i += 1 }
        result.append("\(rows[start])+\(i - start)")
    }
    if i < rows.count { result.append("…") }
    return result.joined(separator: " ")
}

struct GoldenComparison: Encodable {
    let status: String
    let detail: String
    static func compare(_ output: Raster, at url: URL) -> Self {
        guard FileManager.default.fileExists(atPath: url.path) else { return Self(status: "missing", detail: "无基准") }
        do {
            let prev = try Raster(readImage(url))
            guard prev.w == output.w, prev.h == output.h else {
                return Self(status: "size", detail: "基准尺寸 \(prev.w)×\(prev.h)→\(output.w)×\(output.h)")
            }
            let pitch = output.w * 4
            let diff = output.px.withUnsafeBytes { new in
                prev.px.withUnsafeBytes { old in
                    (0..<output.h).filter { memcmp(old.baseAddress! + $0 * pitch, new.baseAddress! + $0 * pitch, pitch) != 0 }
                }
            }
            if diff.isEmpty { return Self(status: "identical", detail: "与基准一致") }
            return Self(status: "pixels", detail: "基准像素差 \(diff.count) 行 [\(runs(diff))]")
        } catch { return Self(status: "invalid", detail: "基准无法解码") }
    }
}

/// 核对原始视口在同一页坐标看见的 RGBA 是否一致。候选真值取自原帧，不取长图、拼接器的掩码或 golden。
/// 有冲突就释放该行的副本。按看见的行分配，跳过大缺口不占内存。
struct SourceAgreement {
    let expected: Range<Int>
    private var rows: [Int: [UInt8]] = [:]
    private var varying = Set<Int>()

    init(expected: Range<Int>) { self.expected = expected }

    mutating func observe(_ frame: Raster, offset: Int, region: Range<Int>) {
        let delta = offset - region.lowerBound, pitch = 4 * frame.w
        let lo = max(region.lowerBound, expected.lowerBound - delta), hi = min(region.upperBound, expected.upperBound - delta)
        guard lo < hi else { return }
        frame.px.withUnsafeBytes { raw in
            for y in lo..<hi {
                let p = delta + y
                if varying.contains(p) { continue }
                let src = raw.baseAddress! + pitch * y
                if let previous = rows[p] {
                    if !previous.withUnsafeBytes({ memcmp($0.baseAddress!, src, pitch) == 0 }) {
                        varying.insert(p); rows.removeValue(forKey: p)
                    }
                } else {
                    rows[p] = Array(UnsafeRawBufferPointer(start: src, count: pitch))
                }
            }
        }
    }

    struct Result: Encodable {
        let expectedRows, stableRows, varyingRows, unseenRows, outputDiffersOnStableRows: Int
        let firstStableDifference: Int?
    }

    func compare(_ output: Raster, pageTop: Int) -> Result {
        let pitch = 4 * output.w
        var mismatches = 0, first: Int?
        output.px.withUnsafeBytes { out in
            for r in 0..<output.h {
                if let row = rows[pageTop + r], !row.withUnsafeBytes({ memcmp($0.baseAddress!, out.baseAddress! + r * pitch, pitch) == 0 }) {
                    if first == nil { first = r }; mismatches += 1
                }
            }
        }
        return Result(expectedRows: expected.count, stableRows: rows.count, varyingRows: varying.count,
                      unseenRows: expected.count - rows.count - varying.count, outputDiffersOnStableRows: mismatches, firstStableDifference: first)
    }
}
