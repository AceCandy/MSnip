import Foundation
import MSnipCore

struct ReplayCase {
    let name, trajectory, mode: String
    var key: String { "\(name)/\(trajectory)/\(mode)" }
}

struct CaseReport: Encodable {
    let key: String
    var verdict = "❌", reasons: [String] = []
    var legacyVerdict: String?
    var frames: Int?, width: Int?, outputHeight: Int?, feed: Range<Int>?, selection: Range<Int>?, contextRows: Range<Int>?
    /// 滚到页顶、页底时开头和末尾补上的框外行数
    var edgeRows: [Int]?
    var source: SourceAgreement.Result?
    var coordinateConflicts: [ReplaySourceMotion.Conflict]?
    var geometry: ReplayGeometry.Result?, pixels: ReplayPixels.Result?, ruler: RulerAudit.Result?, golden: GoldenComparison?
    var fixedCopies: ReplayFixedCopies.Result?

    mutating func evaluate(renderHeight: Int) {
        guard let g = geometry, let p = pixels else { return }
        if !["complete", "reported-gap"].contains(g.status) { reasons.append(g.status) }
        if renderHeight != outputHeight { reasons.append("render-height-mismatch") }
        if p.bad > 0 { reasons.append("legacy-bad-rows") }
        // 侧栏补色、去浮层允许局部合成。只有独立证据能把旧门槛放过的行判错。
        if let r = ruler {
            if r.wrong > 0 { reasons.append("wrong-ruler") }
            if r.unreadable > 0 { reasons.append("missing-ruler") }
            if r.kind == "plain", let source {
                if source.varyingRows > 0 { reasons.append("static-source-conflict") }
                if source.outputDiffersOnStableRows > 0 { reasons.append("static-pixel-mismatch") }
            }
        }
        if reasons.isEmpty { verdict = g.status == "reported-gap" ? "🟡" : "✅" }
    }

    var line: String {
        var parts = ["\(verdict) \(key)"]
        if let legacyVerdict { parts.append("原门槛 \(legacyVerdict)") }
        if let g = geometry, let outputHeight, let feed {
            parts.append("高度 \(outputHeight)/\(g.expectedHeight) 采集 \(feed.count) 最大步长 \(g.maxJump) 分量 \(g.components.count) 丢 \(g.lost)")
            parts.append("\(g.status) \(g.top)…\(g.end)")
            if let edgeRows { parts.append("页端补行 \(edgeRows[0])/\(edgeRows[1])") }
            if let violation = g.firstViolation { parts.append(violation) }
        }
        if let p = pixels {
            parts.append("错行 \(p.bad) [\(p.badRuns)]")
            if p.fill > 0 { parts.append("侧栏补色 \(p.fill) [\(p.fillRuns)]") }
            if p.pinned > 0 { parts.append("吸顶副本 \(p.pinned) [\(p.pinnedRuns)]") }
            if let c = fixedCopies, c.rows > 0 { parts.append("固定元素重复 \(c.rows) [\(c.runs)]") }
            parts.append("严格列 \(p.strictRowCheck) 原帧整行 \(p.coherent)/\(p.rows) 各帧一致 \(p.unanimous) 少数分区未匹配 \(p.narrow) [\(p.narrowRuns)] 跨帧拼行 \(p.mosaic) [\(p.mosaicRuns)]")
        }
        if let ruler { parts.append("刻度错 \(ruler.wrong) 不可读 \(ruler.unreadable) 端部遮挡 \(ruler.edgeOccluded)（其中像素待核 \(ruler.edgeUnverified)）") }
        if let conflicts = coordinateConflicts, let c = conflicts.first {
            parts.append("原帧与记录位移冲突 \(conflicts.count) 处，首处 f\(c.index - 1)→f\(c.index) 记录 \(c.recorded) 实测 \(c.observed) px（\(c.bands)/8 列）")
        }
        if !reasons.isEmpty { parts.append(reasons.joined(separator: ",")) }
        if let golden { parts.append(golden.detail) }
        return parts.joined(separator: "\t")
    }
}

func replay(_ test: ReplayCase, options: Options) throws -> CaseReport {
    let dir = options.root.appendingPathComponent("\(test.name)/\(test.trajectory)")
    let meta = try JSONDecoder().decode(Meta.self, from: Data(contentsOf: dir.appendingPathComponent("meta.json")))
    try meta.validate(name: test.name, trajectory: test.trajectory)
    let crop = try ReplayCrop(meta: meta, mode: test.mode)
    let stitcher = ScrollContextStitcher(capture: crop.plan)
    // 框外页端不能给中途跳过的内容作证。仍按定位带核验相邻帧的重叠。
    let alignment = (crop.feed.lowerBound + crop.plan.alignment.lowerBound)..<(crop.feed.lowerBound + crop.plan.alignment.upperBound)
    let tracking = alignment.clamped(to: crop.region)
    var geometry = ReplayGeometry(first: meta.frames[0].offsetPx, feedHeight: tracking.count, selectionHeight: crop.selection.count)
    var lostOffsets = Set<Int>()
    for (index, f) in meta.frames.enumerated() {
        let lost = try autoreleasepool {
            let frame = try copyRows(meta.image(f, in: dir), crop.feed)
            return stitcher.ingest(frame: frame, userScrolling: meta.userScrolling(at: index)).lostOverlap
        }
        if lost { lostOffsets.insert(f.offsetPx) }
        // 和 App 一样：停在页顶或页底还在往外滚，就在这一端补上框外随正文移动的行
        if let atEnd = meta.pushesPastEdge(at: index) { stitcher.confirmEdge(atEnd: atEnd) }
        let edges = stitcher.edgeRows
        geometry.observe(index: index, offset: f.offsetPx, prepend: stitcher.prependedLengthPx,
                         height: stitcher.totalHeightPx - edges.top - edges.bottom, lost: lost)
    }
    let prepend = stitcher.prependedLengthPx, height = stitcher.totalHeightPx, edges = stitcher.edgeRows
    var report = CaseReport(key: test.key)
    report.frames = meta.frames.count; report.feed = crop.feed; report.selection = crop.selection; report.contextRows = stitcher.contextRows
    report.edgeRows = edges.top + edges.bottom > 0 ? [edges.top, edges.bottom] : nil
    guard let image = stitcher.finishAndRender() else { throw ReplayError("没有输出图") }
    guard image.width == meta.viewport.w * meta.dpr else { throw ReplayError("输出宽度不符（\(image.width)）") }
    let g = geometry.evaluate(prepend: prepend, outputHeight: image.height - edges.top - edges.bottom)
    report.geometry = g; report.outputHeight = image.height; report.width = image.width
    let output = try Raster(image), pageTop = g.top + crop.selection.lowerBound - crop.region.lowerBound - edges.top
    let expectedTop = g.components.first!.lowerBound + crop.selection.lowerBound - crop.region.lowerBound - edges.top
    var agreement = SourceAgreement(expected: expectedTop..<(expectedTop + g.expectedHeight + edges.top + edges.bottom))
    var pixels = ReplayPixels(output: output, pageTop: pageTop), ruler: RulerAudit?
    var fixedCopies = ReplayFixedCopies(output: output, pageTop: pageTop)
    var motion = ReplaySourceMotion(), conflicts: [ReplaySourceMotion.Conflict] = []
    for (i, f) in meta.frames.enumerated() {
        try autoreleasepool {
            let frame = try Raster(meta.image(f, in: dir))
            if g.violationFrames > 0, let c = motion.observe(frame, offset: f.offsetPx, index: i, rows: crop.region) {
                conflicts.append(c)
            }
            if i == 0, let kind = meta.rulerType {
                ruler = RulerAudit(ruler: try .locate(in: frame, meta: meta), kind: kind, pageTop: pageTop, output: output)
            }
            try ruler?.observe(frame, offset: f.offsetPx, top: g.top, end: g.end, output: output)
            agreement.observe(frame, offset: f.offsetPx, region: crop.region)
            // 仅允许对应端点的曝光为新增边缘作证，避免窗口外圈的其他帧掩盖中间错行。
            let lo = f.offsetPx == g.top ? min(tracking.lowerBound, crop.selection.lowerBound - edges.top) : tracking.lowerBound
            let hi = f.offsetPx == g.end ? max(tracking.upperBound, crop.selection.upperBound + edges.bottom) : tracking.upperBound
            pixels.observe(frame, offset: f.offsetPx, region: crop.region, movingFeed: (lo..<hi).clamped(to: crop.movingFeed))
            fixedCopies.observe(frame, offset: f.offsetPx, region: crop.region)
        }
    }
    report.fixedCopies = fixedCopies.finish()
    if !conflicts.isEmpty { report.coordinateConflicts = conflicts }
    let p = pixels.result(pinned: { fixedCopies.pinned($0, band: $1) })
    report.pixels = p; report.ruler = ruler?.result; report.source = agreement.compare(output, pageTop: pageTop)
    // 在完全相同的输入和输出上再算一次改动前的门槛，便于区分采集几何变化和判定变化。
    let anchor = g.components.first { $0.contains(meta.frames[0].offsetPx) }!
    let oldExact = p.bad == 0 && g.top == g.components.first!.lowerBound && g.end == g.components.last!.upperBound
    let oldPartial = p.bad == 0 && image.height - edges.top - edges.bottom < g.expectedHeight && g.top == anchor.lowerBound && g.end == anchor.upperBound
        && lostOffsets.contains { $0 < g.top || $0 > g.end }
    report.legacyVerdict = oldExact ? "✅" : oldPartial ? "🟡" : "❌"
    report.evaluate(renderHeight: height)
    let golden = options.golden(test)
    if options.compare { report.golden = GoldenComparison.compare(output, at: golden) }
    if options.saveGolden { try savePNG(image, at: golden) }
    if options.dump == test.key { try savePNG(image, at: options.dumpURL, replaceDump: options.dumpTo == nil) }
    return report
}
