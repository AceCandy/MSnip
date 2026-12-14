import CoreGraphics
import Foundation
import MSnipCore

/// 小型反例直接测回放工具，不运行产品测试或访问桌面。
func replaySelfTest() throws {
    var checks = 0
    func check(_ condition: Bool, _ message: String) throws {
        guard condition else { throw ReplayError("自测失败 \(message)") }
        checks += 1
    }
    func geometry(_ steps: [(offset: Int, top: Int, end: Int, lost: Bool)]) -> ReplayGeometry.Result {
        let first = steps[0].offset
        var g = ReplayGeometry(first: first, feedHeight: 100, selectionHeight: 40)
        for (i, s) in steps.enumerated() {
            g.observe(index: i, offset: s.offset, prepend: first - s.top, height: 40 + s.end - s.top, lost: s.lost)
        }
        let last = steps.last!
        return g.evaluate(prepend: first - last.top, outputHeight: 40 + last.end - last.top)
    }
    let start = (0, 0, 0, false)
    try check(geometry([start, (100, 0, 100, false)]).status == "unsupported-extension", "相邻但零重叠，等高盲接")
    try check(geometry([start, (101, 0, 0, true)]).status == "reported-gap", "真实缺口，停在首帧")
    try check(geometry([start, (101, 0, 0, false)]).status == "unreported-gap", "静默遗漏")
    try check(geometry([start, (99, 0, 0, true)]).status == "reachable-range-mismatch", "一像素重叠不可直接判黄")
    try check(geometry([start, (150, 0, 0, true), (75, 0, 150, false)]).status == "complete", "回滚搭桥并补上缓存帧")
    try check(geometry([start, (150, 0, 150, true), (75, 0, 150, false)]).firstViolation?.contains("f1 ") == true, "后来搭桥不能洗掉先前盲接")
    try check(geometry([start, (70, 0, 63, false), (71, 0, 71, false)]).status == "unsupported-extension", "一度伸到未观测的落点")
    try check(geometry([(200, 200, 200, false), (150, 150, 200, false), (30, 150, 200, true)]).status == "reported-gap", "向上缺口以首帧而非轨迹最小值为锚")
    try check(geometry([(200, 200, 200, false), (20, 200, 200, true), (320, 200, 200, false)]).status == "unreported-gap", "两侧缺口只提示一侧")

    func sourceConflict(_ a: Int, _ b: Int, recorded: Int, periodic: Bool = false) -> ReplaySourceMotion.Conflict? {
        let width = 128, height = 120
        func image(_ left: Int, _ right: Int) -> Raster {
            var pixels = [UInt8](repeating: 255, count: 4 * width * height)
            for y in 0..<height {
                for x in 0..<width {
                    let row = y + (x < width / 2 ? left : right)
                    pixels[4 * (y * width + x)] = UInt8(truncatingIfNeeded: x * 13 + (periodic ? row % 8 : row))
                }
            }
            return Raster(w: width, h: height, px: pixels)
        }
        var motion = ReplaySourceMotion()
        _ = motion.observe(image(0, 0), offset: 100, index: 0, rows: 4..<116)
        return motion.observe(image(a, b), offset: 100 + recorded, index: 1, rows: 4..<116)
    }
    let conflict = sourceConflict(32, 32, recorded: 68)
    try check(conflict?.observed == 32 && conflict?.recorded == 68 && conflict?.bands == 8, "按原帧区分记录位移与实际移动")
    try check(sourceConflict(-19, -19, recorded: -48)?.observed == -19, "向上位移冲突应带负号")
    try check(sourceConflict(32, 32, recorded: 32) == nil && sourceConflict(32, 32, recorded: 33) == nil, "取整误差不单列")
    try check(sourceConflict(32, 16, recorded: 68) == nil, "两栏实际位移矛盾时不指认录制问题")
    try check(sourceConflict(32, 32, recorded: 68, periodic: true) == nil, "周期图案不提供录制位移证据")

    func meta(_ dpr: Int, _ top: Int, _ h: Int) -> Meta {
        Meta(name: "test", url: "fixture", traj: "fast", dpr: dpr, viewport: .init(w: 1200, h: 800),
             region: .init(topPx: top, heightPx: h), frames: [.init(file: "f000.png", scrollY: 0, offsetPx: 0)], maxScrollY: nil)
    }
    func pushes(_ offsets: [Int], max: Double?) -> [Bool?] {
        let m = Meta(name: "test", url: "fixture", traj: "tail", dpr: 2, viewport: .init(w: 1200, h: 800),
                     region: .init(topPx: 0, heightPx: 1600),
                     frames: offsets.map { .init(file: "f.png", scrollY: Double($0) / 2, offsetPx: $0) }, maxScrollY: max)
        return offsets.indices.map { m.pushesPastEdge(at: $0) }
    }
    try check(pushes([400, 900, 900, 900], max: 450.4) == [nil, nil, true, true], "停在页底继续往外滚")
    try check(pushes([400, 0, 0], max: nil) == [nil, nil, false], "回到页顶继续往外滚")
    try check(pushes([0, 0, 300], max: nil) == [nil, nil, nil], "从页顶起步时停顿不算到顶")
    try check(pushes([400, 700, 700], max: 450) == [nil, nil, nil], "中途停顿不算到底")
    try check(pushes([400, 900, 900], max: nil) == [nil, nil, nil], "没有记录页底位置时不判到底")
    let ret = try ReplayCrop(meta: meta(2, 0, 1600), mode: "short")
    let bounds = CGRect(x: 0, y: 0, width: 1200, height: 800)
    let plan = ScrollCapturePlan(selection: CGRect(x: 0, y: 340, width: 1200, height: 120), within: bounds, scale: 2)
    try check(ret.feed.lowerBound == Int(plan.captureRect.minY * 2) && ret.feed.count == Int(plan.captureRect.height * 2)
              && ret.selection == 680..<920 && ret.selectionInFeed == plan.selection && ret.feed == 0..<1600
              && plan.alignment == 100..<1500, "2x 选区、定位带与页端取景")
    let clipped = try ReplayCrop(meta: meta(1, 30, 140), mode: "short")
    try check(clipped.feed.lowerBound == 0 && clipped.selectionInFeed == 40..<160 && clipped.movingFeed == 30..<170,
              "含固定窗口内容的非零滚动区域")
    let top = try ReplayCrop(meta: meta(2, 0, 1600), mode: "short-top"), bottom = try ReplayCrop(meta: meta(2, 0, 1600), mode: "short-bottom")
    try check(top.selection == 144..<384 && bottom.selection == 1344..<1584 && top.feed == 0..<1600 && bottom.feed == 0..<1600
              && top.selectionInFeed == 144..<384, "贴边矮选区取整个窗口")

    let w = 48, h = 3, pitch = w * 4
    let black = [UInt8](repeating: 0, count: pitch * h), white = [UInt8](repeating: 255, count: pitch * h)
    func audit(_ output: [UInt8], _ inputs: [[UInt8]]) -> ReplayPixels.Result {
        var a = ReplayPixels(output: Raster(w: w, h: h, px: output), pageTop: 40)
        for src in inputs { a.observe(Raster(w: w, h: h, px: src), offset: 40, region: 0..<h, movingFeed: 0..<h) }
        return a.result
    }
    var mixed = black
    mixed.replaceSubrange(0..<pitch / 2, with: white[0..<pitch / 2])
    try check(audit(mixed, [black, white]).mosaic == 1, "所有条都匹配但整行没有来源")
    var speck = black; speck[pitch + 17] = 1
    try check(audit(speck, [black]).narrow == 1 && audit(speck, [black]).bad == 0, "单像素损坏穿过旧四分之一门槛")
    try check(audit(black, [black, black]).unanimous == h, "所有观察一致")
    try check(audit(black, [black, white]).coherent == h && audit(black, [black, white]).unanimous == 0, "动态页只能证明有相同曝光")
    var shifted = ReplayPixels(output: Raster(w: w, h: h, px: black), pageTop: 8)
    shifted.observe(Raster(w: w, h: h, px: white), offset: 9, region: 1..<3, movingFeed: 2..<3)
    try check(shifted.result.noSource == 2 && shifted.result.bad == 3, "原帧顶偏、缺证行与选区坐标")
    func judged(_ p: ReplayPixels.Result, ruler: RulerAudit.Result? = nil, source: SourceAgreement.Result? = nil) -> CaseReport {
        var r = CaseReport(key: "fixture/fast/full")
        r.pixels = p; r.geometry = geometry([start]); r.outputHeight = h; r.ruler = ruler; r.source = source
        r.evaluate(renderHeight: h)
        return r
    }
    try check(judged(audit(mixed, [black, white])).verdict == "✅", "仅跨帧合成不加红")
    func changedBands(_ bands: Int) -> ReplayPixels.Result {
        var out = black
        for i in 0..<bands { out[i * pitch / 24] = 1 }
        return audit(out, [black])
    }
    try check(changedBands(6).strictRowCheck == "unverified-composite" && judged(changedBands(6)).verdict == "✅", "六个分区允许合成")
    try check(changedBands(7).bad == 1 && judged(changedBands(7)).verdict == "❌", "七个分区沿用错行门槛")
    // 侧栏补色：原帧在若干分区里是逐行不同的字，长图里是逐行相同的底色
    func panel(_ bands: Range<Int>, flat: Bool, rows h: Int = 5) -> ReplayPixels.Result {
        let pitch = w * 4, black = [UInt8](repeating: 0, count: pitch * h)
        var frame = black, out = black
        for y in 0..<h {
            for b in bands {
                for x in (b * w / 24)..<((b + 1) * w / 24) {
                    frame[y * pitch + x * 4] = UInt8(40 + y * 30)
                    out[y * pitch + x * 4] = flat ? 250 : UInt8(41 + y * 30)
                }
            }
        }
        var a = ReplayPixels(output: Raster(w: w, h: h, px: out), pageTop: 40)
        a.observe(Raster(w: w, h: h, px: frame), offset: 40, region: 0..<h, movingFeed: 0..<h)
        return a.result
    }
    try check(panel(0..<8, flat: true).fill == 5 && panel(0..<8, flat: true).bad == 0, "左缘连成一片的补色单独统计")
    try check(panel(16..<24, flat: true).fill == 5, "右缘的补色同样单独统计")
    try check(panel(8..<16, flat: true).bad == 5 && panel(8..<16, flat: true).fill == 0, "不贴边的整块平色仍算错行")
    try check(panel(0..<8, flat: false).bad == 5, "逐行不同的错位内容仍算错行")
    try check(panel(0..<13, flat: true).bad == 5, "超过半幅的平色仍算错行")
    try check(panel(0..<8, flat: true, rows: 2).bad == 2 && panel(0..<8, flat: true, rows: 3).bad == 3, "两三像素粗的横线不算拉伸底色")
    func raster(_ rows: Int, _ value: (Int, Int) -> UInt8) -> Raster {
        var px = [UInt8](repeating: 0, count: w * 4 * rows)
        for y in 0..<rows { for x in 0..<w { px[(y * w + x) * 4] = value(x, y); px[(y * w + x) * 4 + 3] = 255 } }
        return Raster(w: w, h: rows, px: px)
    }
    // 固定元素重复：视口 20 行，overlay 是盖在视口上的固定内容，pasted 是长图里贴了这块视口的位置
    func duplicated(page: (Int, Int) -> UInt8, overlay: (Int, Int) -> UInt8?, pasted: [Int], step: Int) -> Int {
        let vh = 20, offsets = Array(stride(from: 0, through: 40, by: step))
        let output = raster(40 + vh) { x, y in pasted.first { (0..<vh).contains(y - $0) }.flatMap { overlay(x, y - $0) } ?? page(x, y) }
        var copies = ReplayFixedCopies(output: output, pageTop: 0)
        for o in offsets { copies.observe(raster(vh) { x, y in overlay(x, y) ?? page(x, o + y) }, offset: o, region: 0..<vh) }
        return copies.finish().rows
    }
    let distinct = { (x: Int, y: Int) in UInt8((y * 37 + x * 101) % 256) }
    let button = { (x: Int, y: Int) -> UInt8? in (4..<10).contains(y) && x >= 40 ? UInt8(x % 2 == 0 ? 0 : 200 - y * 10) : nil }
    try check(duplicated(page: distinct, overlay: button, pasted: [0], step: 10) == 0, "固定块只出现一次")
    try check(duplicated(page: distinct, overlay: button, pasted: [0, 30], step: 10) == 6, "固定块被贴进长图两次")
    try check(duplicated(page: { x, y in UInt8(((y % 10) * 23 + x * 101) % 256) }, overlay: { _, _ in nil }, pasted: [], step: 10) == 0,
              "按滚动步长周期重复的正文不算固定")
    let ruledEdge = { (x: Int, y: Int) in x < 4 ? UInt8(x % 2 == 0 ? 0 : 200) : distinct(x, y) }
    try check(duplicated(page: ruledEdge, overlay: { x, y in y < 3 ? UInt8(x % 2 == 0 ? 30 : 230 - y * 20) : nil }, pasted: [0], step: 4) == 0,
              "吸顶页头盖住一侧时，竖线仍按另一侧认出跟着正文走")
    // 吸顶副本：左边 8 个分区是侧栏，页面滚到 6 时吸顶，夹在 0 和 10 两帧之间。长图在第 top 行贴一屏吸顶后的侧栏，
    // 首帧以下补底色。滚到 10 以后的帧都不在 6，侧栏第 20–25 行在任何一帧的同一页面位置都没出现过
    func stuck(at top: Int, sticks: Bool) -> ReplayPixels.Result {
        let vh = 20, side = { (x: Int, y: Int) in UInt8(x % 2 == 0 ? 0 : 100 + y * 2) }
        let output = raster(40 + vh) { x, y in
            x >= 16 ? distinct(x, y) : (top..<(top + vh)).contains(y) ? side(x, y - top + 6) : y < vh ? side(x, y) : 250
        }
        var pixels = ReplayPixels(output: output, pageTop: 0), copies = ReplayFixedCopies(output: output, pageTop: 0)
        for o in stride(from: 0, through: 40, by: 10) {
            let frame = raster(vh) { x, y in x >= 16 ? distinct(x, o + y) : side(x, y + (sticks ? min(o, 6) : o)) }
            pixels.observe(frame, offset: o, region: 0..<vh, movingFeed: 0..<vh)
            copies.observe(frame, offset: o, region: 0..<vh)
        }
        _ = copies.finish()
        return pixels.result(pinned: { copies.pinned($0, band: $1) })
    }
    try check(stuck(at: 6, sticks: true).bad == 0 && stuck(at: 6, sticks: true).pinned == 6, "吸顶侧栏放在吸顶处，首帧没拍到的那截不算错行")
    try check(stuck(at: 25, sticks: true).bad > 0, "吸顶侧栏放在吸顶区间以外仍算错行")
    try check(stuck(at: 12, sticks: false).bad > 0, "跟着正文走的侧栏错位仍算错行")
    let original = Raster(w: w, h: h, px: black), damaged = Raster(w: w, h: h, px: speck)
    var agreement = SourceAgreement(expected: 0..<h)
    agreement.observe(original, offset: 0, region: 0..<h)
    let source = agreement.compare(damaged, pageTop: 0)
    let plain = RulerAudit.Result(kind: "plain", x: 0, wrong: 0, unreadable: 0, edgeOccluded: 0, edgeUnverified: 0, firstWrong: nil, firstUnreadable: nil)
    try check(source.stableRows == h && source.outputDiffersOnStableRows == 1 &&
              judged(audit(speck, [black]), ruler: plain, source: source).reasons.contains("static-pixel-mismatch"), "静态参考图的单像素错误仍加红")
    agreement.observe(damaged, offset: 0, region: 0..<h)
    try check(agreement.compare(original, pageTop: 0).varyingRows == 1, "原帧冲突独立于待验输出")
    let ruled = ReplayRuler(x: 4, scale: 2), ruleWidth = 84, ruleHeight = 24
    // 录制页给出的第 7 个 CSS 像素的 14 位编码为 3311，2x 对应物理行 14、15。
    func markedRows(_ codes: [Int?]) -> Raster {
        var bytes = [UInt8](repeating: 255, count: codes.count * ruleWidth * 4)
        for (y, code) in codes.enumerated() {
            guard let code else { continue }
            let cells = [1] + (0..<14).map { (code >> $0) & 1 } + [code.nonzeroBitCount % 2, 1]
            for i in cells.indices where cells[i] == 1 {
                for j in 0..<4 {
                    let pixel = 4 * (y * ruleWidth + ruled.x + 4 * i + j)
                    bytes[pixel] = 0; bytes[pixel + 1] = 0; bytes[pixel + 2] = 0
                }
            }
        }
        return Raster(w: ruleWidth, h: codes.count, px: bytes)
    }
    let pair = markedRows([3311, 3311])
    try check(RulerAudit(ruler: ruled, kind: "plain", pageTop: 14, output: pair).result.wrong == 0, "2x 同一 CSS 行可出现两次")
    let misplaced = RulerAudit(ruler: ruled, kind: "effects", pageTop: 15, output: pair).result
    try check(misplaced.wrong == 1 && judged(audit(mixed, [black, white]), ruler: misplaced).verdict == "❌", "一物理像素错位有刻度证据，合成照样加红")
    var codes = (0..<ruleHeight).map { ReplayRuler.code(pagePx: $0, scale: 2) }
    codes[0] = nil; codes[ruleHeight - 1] = nil
    let occluded = markedRows(codes)
    codes[9] = nil
    let erased = markedRows(codes)
    var effect = RulerAudit(ruler: ruled, kind: "effects", pageTop: 0, output: erased)
    try effect.observe(occluded, offset: 0, top: 0, end: 0, output: erased)
    try check(effect.result.edgeOccluded == 2 && effect.result.unreadable == 1 && effect.result.firstUnreadable == 9
              && judged(audit(black, [black]), ruler: effect.result).verdict == "❌", "端部真实遮挡允许，内部被抹掉的刻度加红")
    let gentle = try DesktopFixture("textedit-full-gentle")
    try check((try? gentle.verifySize(width: 990, height: 928)) == nil && gentle.height == 2500, "行号连续、只截到慢滚的前 928 px 也要报错")
    let updown = try DesktopFixture("chrome-short-updown"), terminal = try DesktopFixture("terminal-full-uptop")
    try check(updown.height == 2800 && updown.rulerPageTop == 513 && updown.hiddenTop == 0 && terminal.height == 6640,
              "实机矮选区和终端使用各自的滚动距离")
    var desktopCodes = (0..<ruleHeight).map { ReplayRuler.code(pagePx: $0, scale: 2) }
    desktopCodes[0] = nil
    func desktopAccepts(_ codes: [Int?]) -> Bool {
        let audit = RulerAudit(ruler: ruled, kind: "effects", pageTop: 0, output: markedRows(codes))
        return (try? audit.verifyDesktopRows(hiddenTop: 1)) != nil
    }
    try check(desktopAccepts(desktopCodes), "实机允许标定过的顶端遮挡")
    desktopCodes[9] = nil
    try check(!desktopAccepts(desktopCodes), "实机中段刻度被抹去、前后仍连续时加红")
    desktopCodes[9] = ReplayRuler.code(pagePx: 16, scale: 2)
    try check(!desktopAccepts(desktopCodes), "实机刻度可读但指向其他页行时加红")
    var changedEdge = occluded.px
    changedEdge[4 * ruled.x] = 100
    let otherEdge = Raster(w: ruleWidth, h: ruleHeight, px: changedEdge)
    var otherEffect = RulerAudit(ruler: ruled, kind: "effects", pageTop: 0, output: otherEdge)
    try otherEffect.observe(occluded, offset: 0, top: 0, end: 0, output: otherEdge)
    try check(otherEffect.result.unreadable == 0 && otherEffect.result.edgeUnverified == 1, "边界帧本已盖住刻度，遮挡像素变化单列待核")
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let target = dir.appendingPathComponent("golden.png")
    try saveNew(Data([1]), at: target)
    var refused = false
    do { try saveNew(Data([2]), at: target) } catch { refused = true }
    let content = try Data(contentsOf: target)
    try check(refused && content == Data([1]), "已有 golden 不能覆盖")
    var stripes = [UInt8]()
    for y in 0..<4 { for _ in 0..<w { stripes.append(contentsOf: [UInt8(40 * y), 0, 0, 255]) } }
    guard let provider = CGDataProvider(data: Data(stripes) as CFData),
          let image = CGImage(width: w, height: 4, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: pitch,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                              provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { throw ReplayError("条纹输入图构造失败") }
    let crop = try copyRows(image, 1..<3), actual = try Raster(crop)
    try check(actual.h == 2 && actual.px == Array(stripes[pitch..<(3 * pitch)]), "真实 PNG 像素按顶部起算裁切、BGRA 转换无色序误差")
    let png = dir.appendingPathComponent("dump.png")
    try savePNG(crop, at: png)
    try check(GoldenComparison.compare(actual, at: png).status == "identical", "已解码 RGBA 精确对比")
    var changed = actual.px; changed[0] ^= 1
    try check(GoldenComparison.compare(Raster(w: w, h: 2, px: changed), at: png).status == "pixels", "相同尺寸但一个通道变一个单位也会报告 golden 差异")
    try savePNG(image, at: png, replaceDump: true)
    try check(GoldenComparison.compare(actual, at: png).status == "size", "沿用默认 dump 路径反复导出")
    print("Replay 自测通过 \(checks) 项")
}
