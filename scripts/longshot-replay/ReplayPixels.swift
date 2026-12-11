import Foundation

/// 按 CDP 偏移逐字节比对原帧，一行有超过 6 个分区对不上才计入错行。同帧整行见证和局部合成另计。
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

    struct Result: Encodable {
        let rows, unanimous, coherent, mosaic, narrow, bad, noSource, differingExposure: Int
        let badRuns, narrowRuns, mosaicRuns: String
        let strictRowCheck: String
    }
    var result: Result {
        var bad = [Int](), narrow = [Int](), mosaic = [Int](), unanimous = 0
        for r in masks.indices {
            if coherent[r] {
                if !differs[r] { unanimous += 1 }
            } else {
                let missing = Self.bands - masks[r].nonzeroBitCount
                if missing > Self.bands / 4 { bad.append(r) }
                else if missing > 0 { narrow.append(r) }
                else { mosaic.append(r) }
            }
        }
        let coherentRows = output.h - bad.count - narrow.count - mosaic.count
        let strict = !bad.isEmpty ? "bad-rows" : coherentRows == output.h ? "witnessed" : "unverified-composite"
        return Result(rows: output.h, unanimous: unanimous, coherent: coherentRows, mosaic: mosaic.count,
                      narrow: narrow.count, bad: bad.count, noSource: observed.filter { !$0 }.count,
                      differingExposure: differs.filter { $0 }.count, badRuns: runs(bad), narrowRuns: runs(narrow),
                      mosaicRuns: runs(mosaic), strictRowCheck: strict)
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
