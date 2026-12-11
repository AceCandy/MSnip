import CoreGraphics
import Foundation
import MSnipCore

// 长截图遇到网页常见动效：毛玻璃顶栏、固定渐变背景、正在播放的视频、悬浮按钮、Cookie 框、滚动隐藏的顶栏、
// 吸顶的分节标题。整页按触控板轻扫或快速甩动切成视口帧（每帧再叠上动效），拼出的长图每一行须与整页一致
// （动效区域不比；开始和结束时屏幕上本来就是那样的整帧也算对）。除最后两个外，旧版拼接器在这些场景里都会接错或重复。
// 每个场景几十帧，新增场景前先看单测总时长（核心库不优化编译时每帧约 60 ms）

let effectsSpace = CGColorSpace(name: CGColorSpace.sRGB)!
let effectsWidth = 320
private let effectsViewport = 260

struct EffectRaster {
    let width: Int, height: Int
    var px: [UInt8]

    init(width: Int, height: Int, background: CGColor, draw: (CGContext) -> Void = { _ in }) {
        self.width = width; self.height = height
        var buf = [UInt8](repeating: 0, count: width * height * 4)
        buf.withUnsafeMutableBytes { raw in
            let ctx = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                space: effectsSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.translateBy(x: 0, y: CGFloat(height)); ctx.scaleBy(x: 1, y: -1)
            ctx.setFillColor(background); ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            draw(ctx)
        }
        px = buf
    }

    init(_ img: CGImage) {
        self.init(width: img.width, height: img.height, background: CGColor(gray: 0, alpha: 1)) { ctx in
            ctx.scaleBy(x: 1, y: -1); ctx.translateBy(x: 0, y: -CGFloat(img.height))
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
        }
    }

    func slice(_ offset: Int, _ h: Int) -> EffectRaster {
        var r = EffectRaster(width: width, height: h, background: CGColor(gray: 0, alpha: 1))
        r.px.replaceSubrange(0..<(h * width * 4), with: px[(offset * width * 4)..<((offset + h) * width * 4)])
        return r
    }

    func image() -> CGImage {
        CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: effectsSpace,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: CGDataProvider(data: Data(px) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }

    func i(_ x: Int, _ y: Int) -> Int { (y * width + x) * 4 }
    func lum(_ x: Int, _ y: Int) -> Int { let k = i(x, y); return (Int(px[k]) * 3 + Int(px[k + 1]) * 6 + Int(px[k + 2])) / 10 }

    mutating func set(_ x: Int, _ y: Int, _ r: UInt8, _ g: UInt8, _ b: UInt8) {
        guard x >= 0, x < width, y >= 0, y < height else { return }
        let k = i(x, y); px[k] = r; px[k + 1] = g; px[k + 2] = b; px[k + 3] = 255
    }

    mutating func fill(_ x0: Int, _ y0: Int, _ w: Int, _ h: Int, _ r: UInt8, _ g: UInt8, _ b: UInt8) {
        let ys = max(0, y0), ye = min(height, y0 + h), xs = max(0, x0), xe = min(width, x0 + w)
        guard ys < ye, xs < xe else { return }
        for y in ys..<ye { for x in xs..<xe { set(x, y, r, g, b) } }
    }
}

/// 2px 细笔画的一行「字」：错开 1px 就对不上
func effectTextLine(_ ctx: CGContext, x: Int, y: Int, chars: Int, seed: Int, color: CGColor) {
    ctx.setFillColor(color)
    var s = UInt32(truncatingIfNeeded: seed &* 2_654_435_761 &+ 12_345)
    for c in 0..<chars {
        s = s &* 1_103_515_245 &+ 12_345
        let gx = x + c * 9
        ctx.fill(CGRect(x: gx + Int(s >> 28) % 6, y: y, width: 2, height: 10))
        ctx.fill(CGRect(x: gx, y: y + Int((s >> 20) & 7), width: 7, height: 2))
    }
}

/// 文章页：标题、段落与浅蓝卡片
func effectArticle(height: Int = 900) -> EffectRaster {
    EffectRaster(width: effectsWidth, height: height, background: CGColor(gray: 1, alpha: 1)) { ctx in
        var y = 16, i = 0
        while y < height - 30 {
            if i % 9 == 0 {
                effectTextLine(ctx, x: 14, y: y + 4, chars: 8 + i % 5, seed: 9000 + i, color: CGColor(gray: 0.05, alpha: 1))
                y += 30
            } else if i % 13 == 5 {
                ctx.setFillColor(CGColor(srgbRed: 0.93, green: 0.95, blue: 0.99, alpha: 1)); ctx.fill(CGRect(x: 12, y: y, width: 290, height: 54))
                effectTextLine(ctx, x: 22, y: y + 10, chars: 20, seed: 5000 + i, color: CGColor(srgbRed: 0.1, green: 0.2, blue: 0.5, alpha: 1))
                effectTextLine(ctx, x: 22, y: y + 30, chars: 14, seed: 6000 + i, color: CGColor(srgbRed: 0.1, green: 0.2, blue: 0.5, alpha: 1))
                y += 66
            } else {
                effectTextLine(ctx, x: 14, y: y, chars: 12 + (i * 7) % 20, seed: i, color: CGColor(gray: 0.2, alpha: 1))
                y += 19
            }
            i += 1
        }
    }
}

/// 触控板轨迹：每次拨动按初速逐帧衰减，停住时重复一帧
func effectTrackpad(maxOffset: Int, from: Int = 0, speeds: [Double], decay: Double) -> [Int] {
    var out = [from, from], pos = Double(from), i = 0
    while pos < Double(maxOffset) {
        var v = speeds[i % speeds.count]; i += 1
        while v > 1.2, pos < Double(maxOffset) {
            pos = min(Double(maxOffset), pos + v); v *= decay
            out.append(Int(pos.rounded()))
        }
        out.append(Int(pos.rounded()))
    }
    return out + [Int(pos.rounded()), Int(pos.rounded())]
}

let gentleSpeeds: [Double] = [41, 53, 37, 47], fastSpeeds: [Double] = [97, 111, 83]

private struct EffectScenario {
    let name: String
    let page: EffectRaster
    let offsets: [Int]
    /// 第 index 帧（页面位置 offset）的实际画面
    var frame: (_ index: Int, _ offset: Int, _ clean: EffectRaster) -> EffectRaster = { _, _, clean in clean }
    /// 页面坐标里不比较的区域（视频、动画）
    var dontCare: [(rows: Range<Int>, cols: Range<Int>)] = []
    /// 只比较深色字（固定渐变背景这类底色本来就没有唯一答案）
    var textMask = false
    /// 悬浮按钮场景：不逐行比，只看最后一屏以外有没有出现一整个按钮（它刚出现时步长小、没认全的那一两帧，
    /// 以及一帧滚过大半屏、被盖住的正文没在别的帧里露出来时，会留下几行）
    var floatingButton = false
}

/// 拼接并逐行比较，返回问题描述；没问题返回 nil
private func runEffect(_ s: EffectScenario) -> String? {
    let vp = effectsViewport
    let frames = s.offsets.enumerated().map { i, o in s.frame(i, o, s.page.slice(o, vp)) }
    let stitcher = BidirectionalScrollStitcher()
    for f in frames { _ = stitcher.ingest(frame: f.image()) }
    guard let rendered = stitcher.finishAndRender() else { return "没有输出" }
    let out = EffectRaster(rendered)
    let from = s.offsets.min()!, maxO = s.offsets.max()!
    guard out.height == maxO - from + vp else { return "高度 \(out.height)，应为 \(maxO - from + vp)" }
    if s.floatingButton {
        let rows = (0..<(out.height - vp)).filter { y in
            (268..<308).contains { x in let k = out.i(x, y); return out.px[k] == 30 && out.px[k + 1] == 120 && out.px[k + 2] == 230 }
        }
        return rows.count < 40 ? nil : "最后一屏以外有 \(rows.count) 行悬浮按钮（首 \(rows.first!)）"
    }
    // 开始与结束时屏幕上本来就是这样的整帧
    var allowed: [(top: Int, r: EffectRaster)] = [(s.offsets[0] - from, frames[0])]
    for (i, o) in s.offsets.enumerated() where o == maxO { allowed.append((o - from, frames[i])) }
    let rb = effectsWidth * 4
    func same(_ a: ArraySlice<UInt8>, _ b: ArraySlice<UInt8>) -> Bool {
        guard s.textMask else { return a.elementsEqual(b) }
        var ia = a.startIndex, ib = b.startIndex
        while ia < a.endIndex {
            let da = (Int(a[ia]) * 3 + Int(a[ia + 1]) * 6 + Int(a[ia + 2])) / 10 < 128
            let db = (Int(b[ib]) * 3 + Int(b[ib + 1]) * 6 + Int(b[ib + 2])) / 10 < 128
            if da != db { return false }
            ia += 4; ib += 4
        }
        return true
    }
    func rowOK(_ y: Int) -> Bool {
        let a = out.px[(y * rb)..<((y + 1) * rb)], pageRow = from + y
        let skip = s.dontCare.filter { $0.rows.contains(pageRow) }.map(\.cols).sorted { $0.lowerBound < $1.lowerBound }
        func matches(_ b: ArraySlice<UInt8>) -> Bool {
            var start = 0
            for c in skip + [effectsWidth..<effectsWidth] {
                if c.lowerBound > start, !same(a[(a.startIndex + start * 4)..<(a.startIndex + c.lowerBound * 4)],
                                               b[(b.startIndex + start * 4)..<(b.startIndex + c.lowerBound * 4)]) { return false }
                start = max(start, c.upperBound)
            }
            return true
        }
        if matches(s.page.px[(pageRow * rb)..<((pageRow + 1) * rb)]) { return true }
        return allowed.contains { y >= $0.top && y < $0.top + vp && matches($0.r.px[((y - $0.top) * rb)..<((y - $0.top + 1) * rb)]) }
    }
    let bad = (0..<out.height).filter { !rowOK($0) }
    return bad.isEmpty ? nil : "长图与整页不一致 \(bad.count) 行（首 \(bad.first!)）"
}

/// 悬浮按钮：蓝底白色图标，停在画面右侧
private func drawFloatingButton(_ f: inout EffectRaster, y: Int) {
    f.fill(268, y, 40, 40, 30, 120, 230)
    f.fill(278, y + 12, 20, 4, 255, 255, 255); f.fill(286, y + 12, 4, 18, 255, 255, 255)
}

private func effectScenarios() -> [EffectScenario] {
    let article = effectArticle(), vp = effectsViewport, w = effectsWidth
    let maxO = article.height - vp
    let gentle = effectTrackpad(maxOffset: maxO, speeds: gentleSpeeds, decay: 0.8)
    let fast = effectTrackpad(maxOffset: maxO, speeds: fastSpeeds, decay: 0.75)
    var list: [EffectScenario] = []
    func both(_ name: String, dontCare: [(rows: Range<Int>, cols: Range<Int>)] = [], textMask: Bool = false, floatingButton: Bool = false,
              _ frame: @escaping (Int, Int, EffectRaster) -> EffectRaster) {
        for (tag, offsets) in [("轻扫", gentle), ("快速甩动", fast)] {
            list.append(EffectScenario(name: "\(name)（\(tag)）", page: article, offsets: offsets, frame: frame, dontCare: dontCare,
                                       textMask: textMask, floatingButton: floatingButton))
        }
    }

    // 半透明毛玻璃顶栏：正文从下面经过，顶栏颜色跟着变，顶栏上的字不动
    list.append(EffectScenario(name: "毛玻璃顶栏（快速甩动）", page: article, offsets: fast) { _, _, clean in
        var f = clean
        let bar = 40
        for y in 0..<bar { for x in 0..<w {
            var acc = (0, 0, 0), n = 0
            for dy in -2...2 { for dx in -2...2 {
                let k = clean.i(min(w - 1, max(0, x + dx)), min(clean.height - 1, max(0, y + dy)))
                acc.0 += Int(clean.px[k]); acc.1 += Int(clean.px[k + 1]); acc.2 += Int(clean.px[k + 2]); n += 1
            } }
            f.set(x, y, UInt8((acc.0 / n * 30 + 245 * 70) / 100), UInt8((acc.1 / n * 30 + 245 * 70) / 100), UInt8((acc.2 / n * 30 + 245 * 70) / 100))
        } }
        var s: UInt32 = 77
        for c in 0..<10 {
            s = s &* 1_103_515_245 &+ 12_345
            f.fill(14 + c * 9 + Int(s >> 28) % 6, 14, 2, 10, 20, 20, 20); f.fill(14 + c * 9, 14 + Int((s >> 20) & 7), 7, 2, 20, 20, 20)
        }
        f.fill(0, bar - 1, w, 1, 200, 200, 200)
        return f
    })
    // 固定渐变背景（background-attachment: fixed）：字跟着滚，底色不动
    list.append(EffectScenario(name: "固定渐变背景（快速甩动）", page: article, offsets: fast, frame: { _, _, clean in
        var f = clean
        for y in 0..<f.height { for x in 0..<w where f.lum(x, y) >= 200 {
            let t = Double(y) / Double(f.height)
            f.set(x, y, UInt8(205 + 40 * t), UInt8(215 + 30 * t), 250)
        } }
        return f
    }, textMask: true))
    // 正在播放的视频：画面每帧都变
    let videoRows = 520..<632, videoCols = 40..<240
    both("正在播放的视频", dontCare: [(videoRows, videoCols)]) { i, o, clean in
        var f = clean
        var seed = UInt64(i) &* 2_862_933_555_777_941_757 &+ 3_037_000_493
        for py in stride(from: videoRows.lowerBound, to: videoRows.upperBound, by: 8) {
            for px in stride(from: videoCols.lowerBound, to: videoCols.upperBound, by: 8) {
                seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                let g = UInt8(seed >> 56)
                f.fill(px, py - o, 8, 8, g, g / 2, 255 - g)
            }
        }
        return f
    }
    // 悬浮按钮：中途出现在接缝上方，滚动时一直停在原处，长图里只应在最后一屏出现
    both("中途出现的悬浮按钮", floatingButton: true) { i, _, clean in
        var f = clean
        if i >= 6 { drawFloatingButton(&f, y: vp * 30 / 100) }
        return f
    }
    // 从底部滑入后停住的 Cookie 框
    both("滑入的 Cookie 框") { i, _, clean in
        var f = clean
        let rise = min(80, max(0, (i - 3) * 20))
        guard rise > 0 else { return f }
        let top = vp - rise
        f.fill(60, top, 200, 80, 35, 35, 40)
        f.fill(72, top + 14, 150, 8, 240, 240, 240); f.fill(72, top + 32, 110, 8, 240, 240, 240); f.fill(72, top + 54, 50, 14, 90, 160, 250)
        return f
    }
    // 往下滚就藏起、往上滚又出现的顶栏
    var hiding = effectTrackpad(maxOffset: 500, speeds: gentleSpeeds, decay: 0.8) + [490, 460, 420, 390, 375, 370, 370]
    hiding += effectTrackpad(maxOffset: maxO, from: 370, speeds: gentleSpeeds, decay: 0.8).dropFirst(2)
    var hide: [Int] = [], h = 0
    for (i, o) in hiding.enumerated() {
        if i > 0 { h = o > hiding[i - 1] ? min(36, h + 9) : o < hiding[i - 1] ? max(0, h - 9) : h }
        hide.append(h)
    }
    list.append(EffectScenario(name: "滚动隐藏的顶栏", page: article, offsets: hiding) { i, _, clean in
        var f = clean
        let y0 = -hide[i]
        f.fill(0, y0, w, 36, 248, 248, 250)
        for c in 0..<9 { f.fill(14 + c * 11, y0 + 13, 7, 10, 40, 40, 40) }
        f.fill(0, y0 + 35, w, 1, 200, 200, 200)
        return f
    })
    // 分节标题吸顶（表格表头、PR 文件头），被下一节标题顶走
    let secH = 260, headH = 24
    let sections = EffectRaster(width: w, height: 900, background: CGColor(gray: 1, alpha: 1)) { ctx in
        for s in 0..<(900 / secH + 1) {
            let top = s * secH
            ctx.setFillColor(CGColor(srgbRed: 0.92, green: 0.94, blue: 0.97, alpha: 1)); ctx.fill(CGRect(x: 0, y: top, width: w, height: headH))
            effectTextLine(ctx, x: 12, y: top + 7, chars: 10 + s % 4, seed: 8100 + s, color: CGColor(gray: 0.1, alpha: 1))
            for (k, y) in stride(from: top + headH + 8, to: top + secH - 14, by: 19).enumerated() {
                effectTextLine(ctx, x: 14, y: y, chars: 12 + (k * 7 + s) % 20, seed: s * 100 + k, color: CGColor(gray: 0.25, alpha: 1))
            }
        }
    }
    let sticky: (Int, Int, EffectRaster) -> EffectRaster = { _, o, clean in
        var f = clean
        let sectionTop = o / secH * secH
        guard sectionTop < o else { return f }
        let y0 = min(0, sectionTop + secH - headH - o)
        let rb = w * 4
        for r in 0..<headH where y0 + r >= 0 {
            f.px.replaceSubrange(((y0 + r) * rb)..<((y0 + r + 1) * rb), with: sections.px[((sectionTop + r) * rb)..<((sectionTop + r + 1) * rb)])
        }
        return f
    }
    list.append(EffectScenario(name: "吸顶的分节标题（快速甩动）", page: sections,
                               offsets: effectTrackpad(maxOffset: sections.height - vp, speeds: fastSpeeds, decay: 0.75), frame: sticky))
    return list
}

/// 页面停住，内嵌演示仍在向上播。四周的正文留在原地，不能把演示内部的位移接到整页上。
private func testMotionInsideStationaryPage() {
    let page = effectArticle(), source = effectArticle(height: 450)
    let height = effectsViewport, w = effectsWidth, stitcher = BidirectionalScrollStitcher()
    func frame(_ top: Int, animation: Int) -> CGImage {
        var f = page.slice(top, height)
        let x = 94..<217, y = 72..<164
        for row in y {
            let read = ((row + animation) * w + 14) * 4
            let dest = (row * w + x.lowerBound) * 4
            f.px.replaceSubrange(dest..<(dest + x.count * 4), with: source.px[read..<(read + x.count * 4)])
        }
        return f.image()
    }
    for shift in [0, 5, 11, 18, 18] { _ = stitcher.ingest(frame: frame(0, animation: shift)) }
    check(stitcher.totalHeightPx == height && stitcher.prependedLengthPx == 0,
          "内嵌演示自行移动时，页面仍应只保留首帧，实际 \(stitcher.totalHeightPx) 行")
    _ = stitcher.ingest(frame: frame(65, animation: 22))
    check(stitcher.totalHeightPx == height + 65 && stitcher.prependedLengthPx == 0, "动画仍在播放时，能跟上真正滚动的正文")
}

/// 透明顶栏随着正文变色，底下一条线固定。折返越过起点后，目录两侧仍应保留页顶那张帧的整条线。
private func testHeaderLineOverFixedDirectory() {
    let w = 320, h = 220, bar = 24, left = 72
    let page = effectArticle(height: 1160)
    let stitcher = BidirectionalScrollStitcher()
    for pos in [412, 352, 299, 238, 177, 115, 61, 0, 61, 119, 183, 245, 313, 375, 437, 500] {
        var f = page.slice(pos, h)
        f.fill(0, 0, left, h, 255, 255, 255)
        for y in stride(from: bar + 12, to: h - 5, by: 17) { f.fill(5, y, 58 - y % 11, 3, 45, 48, 54) }
        for y in 0..<bar { for x in left..<w {
            let i = f.i(x, y)
            let v = UInt8(160 + Int(f.px[i]) / 3)
            f.set(x, y, v, v, v)
        } }
        f.fill(0, bar, w, 1, 130, 130, 130)
        _ = stitcher.ingest(frame: f.image())
    }
    guard let image = stitcher.finishAndRender(), image.height == h + 500 else {
        check(false, "半透明顶栏下有固定目录时，折返应涵盖整段页面"); return
    }
    let out = EffectRaster(image)
    check((0..<w).allSatisfy { out.lum($0, bar) == 130 }, "折返到页顶，横跨正文与固定目录的单像素栏边须完整保留")
}

/// 滚动期间弹出登录窗，正文蒙上半透明黑色，滚动条仍能带着窗后的文章走。
/// 暂停时画布和定位框都须反映失步。关闭弹窗、回滚后逐像素核对整张图。
private func testDimmedSignInSheet() {
    let page = effectArticle(), h = 224
    for direction in [1, -1] {
        let start = 280, stitcher = ScrollContextStitcher()
        func capture(_ distance: Int, sheet: Bool = false) -> ScrollStitcher.StepResult {
            var f = page.slice(start + direction * distance, h)
            if sheet {
                for i in f.px.indices where i % 4 != 3 { f.px[i] = UInt8(Int(f.px[i]) * 3 / 5) }
                f.fill(70, 57, 180, 110, 255, 255, 255)
                f.fill(112, 122, 96, 19, 42, 98, 198)
            }
            return stitcher.ingest(frame: f.image())
        }
        for d in [0, 29, 55] { _ = capture(d) }
        for d in [76, 98, 122, 144] {
            let step = capture(d, sheet: true)
            let preview = stitcher.renderPreview(crossPx: 64, longPx: 80)
            check(step == .mismatchLostOverlap && stitcher.totalHeightPx == h + 55 && preview != nil && preview?.viewStartPx == nil,
                  "登录窗盖住滚动正文时应暂停，方向 \(direction)，第 \(d) 行，得到 \(step)")
        }
        for d in [64, 85, 120, 153] { _ = capture(d) }
        let top = direction == 1 ? start : start - 153, expected = page.slice(top, h + 153)
        let actual = stitcher.finishAndRender().map(EffectRaster.init)
        check(actual?.px == expected.px, "关闭登录窗并滚回后，整张长图须等于原文，方向 \(direction)")
    }
}

func testScrollStitcherPageEffects() {
    testDimmedSignInSheet()
    testScrollInsetPanel()
    testHeaderLineOverFixedDirectory()
    testMotionInsideStationaryPage()
    for s in effectScenarios() {
        let problem = runEffect(s)
        check(problem == nil, "长截图遇到\(s.name)：\(problem ?? "")")
    }
}
