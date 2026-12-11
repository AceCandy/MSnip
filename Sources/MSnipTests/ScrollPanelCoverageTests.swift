import CoreGraphics
import MSnipCore

/// 从页面中段先滚到顶，再越过起点滚到底。左目录有容器上下界，右目录一直固定。
/// 页头与目录同底色，只有字迹能说明应该保留原图。页脚跨栏，最后一帧只有部分页脚跟前帧重叠。
func testScrollPanelCoverage() {
    testFullWidthRuleInContextGap()
    let width = 320, height = 220, pageHeight = 1290, left = 69, right = 244, start = 470
    let header = 113, footer = 1157, cardY = 166
    let paper = CGColor(gray: 1, alpha: 1), ink = CGColor(gray: 0.12, alpha: 1)
    let page = EffectRaster(width: width, height: pageHeight, background: paper) { ctx in
        for (i, y) in stride(from: 4, to: pageHeight, by: 17).enumerated() {
            effectTextLine(ctx, x: 83 + i % 4, y: y, chars: 12 + i % 5, seed: 1301 + i, color: ink)
            if y + 10 < header || y >= footer {
                effectTextLine(ctx, x: 4 + i % 7, y: y, chars: 6, seed: 291 + i, color: ink)
            }
        }
        ctx.setFillColor(ink); ctx.fill(CGRect(x: 3, y: footer, width: 222, height: 2))
    }
    let menu = EffectRaster(width: width, height: height, background: paper) { ctx in
        for (i, y) in stride(from: 10, to: height - 10, by: 19).enumerated() {
            effectTextLine(ctx, x: 3, y: y, chars: 6 + i % 2, seed: 50 + i, color: ink)
            effectTextLine(ctx, x: right + 4, y: y + 2, chars: 6 + i % 2, seed: 301 + i, color: ink)
        }
    }
    func copy(_ src: EffectRaster, row: Int, to dst: inout EffectRaster, at y: Int, columns: Range<Int>) {
        let from = src.i(columns.lowerBound, row), to = dst.i(columns.lowerBound, y), bytes = columns.count * 4
        dst.px.replaceSubrange(to..<(to + bytes), with: src.px[from..<(from + bytes)])
    }
    func same(_ a: EffectRaster, from ay: Int, _ b: EffectRaster, from by: Int, rows: Int, columns: Range<Int>) -> Bool {
        for n in 0..<rows {
            let i = a.i(columns.lowerBound, ay + n), j = b.i(columns.lowerBound, by + n), count = columns.count * 4
            if a.px[i..<(i + count)] != b.px[j..<(j + count)] { return false }
        }
        return true
    }
    func frame(_ offset: Int, card: Bool) -> EffectRaster {
        var r = page.slice(offset, height)
        let panelTop = min(max(header, offset), footer - height)
        for y in 0..<height {
            let menuY = offset + y - panelTop
            if (0..<height).contains(menuY) { copy(menu, row: menuY, to: &r, at: y, columns: 0..<left) }
            copy(menu, row: y, to: &r, at: y, columns: right..<width)
        }
        if card {
            r.fill(right, cardY, width - right, height - cardY, 214, 218, 222)
            r.fill(right + 6, cardY + 6, 52, 3, 40, 42, 44)
        }
        return r
    }
    let last = pageHeight - height
    for card in [false, true] {
        let s = BidirectionalScrollStitcher()
        let offsets = [start, 419, 363, 308, 264, 218, 170, 121, 69, 21, 0,
                       58, 119, 183, 249, 315, 378, 438, 500, 556, 601, 655, 712, 768, 821, 880, 936, 989, 1040, last]
        for offset in offsets { _ = s.ingest(frame: frame(offset, card: card).image()) }
        guard let output = s.finishAndRender(), output.height == pageHeight, output.width == width else {
            check(false, "双侧目录折返应截全页"); continue
        }
        let result = EffectRaster(output)
        check(same(result, from: 0, page, from: 0, rows: header, columns: 0..<left), "回到页顶时保留与目录同底色的导航文字")
        check(same(result, from: footer, page, from: footer, rows: pageHeight - footer, columns: 0..<left), "侧栏被顶走后保留全段页脚")
        check(same(result, from: 0, page, from: 0, rows: pageHeight, columns: 83..<230), "侧栏覆盖不能改动正文列")
        let anchor = frame(start, card: card)
        check(same(result, from: start, anchor, from: 0, rows: height, columns: right..<width), "始终固定的右栏在起点完整保留一份")
        let blank = EffectRaster(width: width, height: pageHeight, background: paper)
        check(same(result, from: 0, blank, from: 0, rows: start, columns: right..<width), "左栏遇到页头时右栏仍应去重")
        let rightEnd = card ? last + cardY : pageHeight
        check(same(result, from: start + height, blank, from: 0, rows: rightEnd - start - height, columns: right..<width), "左栏遇到页脚时右栏仍应去重")
        if card {
            check(same(result, from: last + cardY, frame(last, card: true), from: cardY, rows: height - cardY, columns: right..<width),
                  "最后一屏右栏下方的整张卡片应与原帧逐像素一致")
        }
    }
    testLateBannerAcrossPanels()
    testLateSecondPanel()
    testLateSecondPanel(button: true)
    testLatePanelHighlight()
    testPageFollowingPanelTexture()
    testPageFollowingPanelTexture(.animated)
    testPageFollowingPanelTexture(.fixedInk)
}

/// 左栏一开始就固定；右侧目录在页头下面跟着正文走，滚过页头才吸顶。首次确认只有左栏，
/// 右栏吸顶后再确认时补上：之后接上的行里右栏只补底色，不再一截截照搬目录。
/// button 时视口右下角另有一个悬浮按钮盖在右栏上，首帧已拍到它，目录挪到吸顶处时不能把它一起挪过去
private func testLateSecondPanel(button: Bool = false) {
    let width = 320, height = 220, pageHeight = 1290, left = 69, right = 244, header = 113
    let paper = CGColor(gray: 1, alpha: 1), ink = CGColor(gray: 0.12, alpha: 1)
    let page = EffectRaster(width: width, height: pageHeight, background: paper) { ctx in
        for (i, y) in stride(from: 4, to: pageHeight, by: 17).enumerated() {
            effectTextLine(ctx, x: 83 + i % 4, y: y, chars: 12 + i % 5, seed: 1301 + i, color: ink)
        }
    }
    let menu = EffectRaster(width: width, height: height, background: paper) { ctx in
        for (i, y) in stride(from: 10, to: height - 10, by: 19).enumerated() {
            effectTextLine(ctx, x: 3, y: y, chars: 6 + i % 2, seed: 50 + i, color: ink)
            effectTextLine(ctx, x: right + 4, y: y + 2, chars: 6 + i % 2, seed: 301 + i, color: ink)
        }
    }
    func copy(_ src: EffectRaster, row: Int, to dst: inout EffectRaster, at y: Int, columns: Range<Int>) {
        let from = src.i(columns.lowerBound, row), to = dst.i(columns.lowerBound, y), bytes = columns.count * 4
        dst.px.replaceSubrange(to..<(to + bytes), with: src.px[from..<(from + bytes)])
    }
    func frame(_ offset: Int) -> EffectRaster {
        var r = page.slice(offset, height)
        let tocTop = max(header, offset)
        for y in 0..<height {
            copy(menu, row: y, to: &r, at: y, columns: 0..<left)
            if (0..<height).contains(offset + y - tocTop) { copy(menu, row: offset + y - tocTop, to: &r, at: y, columns: right..<width) }
        }
        if button { r.fill(266, 172, 30, 26, 60, 60, 64); r.fill(278, 180, 6, 10, 236, 236, 236) }
        return r
    }
    let s = BidirectionalScrollStitcher()
    for offset in stride(from: 0, through: pageHeight - height, by: 41) + [pageHeight - height] { _ = s.ingest(frame: frame(offset).image()) }
    guard let output = s.finishAndRender(), output.height == pageHeight else { check(false, "右栏后吸顶的页面应截全页"); return }
    let result = EffectRaster(output), blank = EffectRaster(width: width, height: pageHeight, background: paper)
    func same(_ a: EffectRaster, _ b: EffectRaster, rows: Range<Int>, columns: Range<Int>) -> Bool {
        rows.allSatisfy { y in a.px[a.i(columns.lowerBound, y)..<a.i(columns.upperBound, y)] == b.px[b.i(columns.lowerBound, y)..<b.i(columns.upperBound, y)] }
    }
    check(same(result, page, rows: 0..<pageHeight, columns: 83..<230), "补上右栏不能改动正文列")
    check(same(result, blank, rows: height..<pageHeight, columns: 0..<left), "一开始就固定的左栏只出现一次")
    let first = frame(0), covered = button ? 172..<198 : 0..<0
    check((0..<height).allSatisfy { y in
        let source = covered.contains(header + y) ? first : menu, row = covered.contains(header + y) ? header + y : y
        return covered.contains(y) || result.px[result.i(right, header + y)..<result.i(width - 12, header + y)]
            == source.px[source.i(right, row)..<source.i(width - 12, row)]
    }, "右栏留在吸顶前的页面位置")
    check(same(result, blank, rows: (header + height)..<pageHeight, columns: right..<(width - 12)), "右栏吸顶后不再重复")
    if button {
        check(same(result, blank, rows: (header + covered.lowerBound)..<(header + covered.upperBound), columns: 266..<296),
              "悬浮按钮不随右栏挪到吸顶处")
    }
}

/// 从中段快滚到顶时，每对帧的正文重叠不足以连续两步确认侧栏。折返后才确认，旧端帧也已撤出缓存。
/// 3px 高亮特意放在行特征的采样列上；相同大小、却随正文走的色块应保留。
private func testLatePanelHighlight() {
    let w = 320, h = 240, top = 30, bottom = 24, start = 810, end = 1200
    var page = EffectRaster(width: w, height: end + h, background: CGColor(gray: 1, alpha: 1)) { ctx in
        for (i, y) in stride(from: 5, to: end + h, by: 18).enumerated() {
            effectTextLine(ctx, x: 108, y: y, chars: 5 + i * 7 % 16, seed: i / 4, color: CGColor(gray: 0.2, alpha: 1))
        }
    }
    for y in 0..<page.height {
        let v = UInt8(truncatingIfNeeded: ((y ^ (y >> 5)) * 179) >> 2)
        page.fill(97, y, 7, 1, v, v, v)
    }
    page.fill(104, 124, 3, 12, 30, 110, 230)
    let menu = EffectRaster(width: 92, height: h - top - bottom, background: CGColor(gray: 0.93, alpha: 1)) { ctx in
        ctx.setFillColor(CGColor(gray: 0.72, alpha: 1)); ctx.fill(CGRect(x: 90, y: 0, width: 2, height: h))
        for (i, y) in stride(from: 12, to: h - top - bottom - 14, by: 18).enumerated() {
            effectTextLine(ctx, x: 8, y: y, chars: 7 + i % 2, seed: 700 + i, color: CGColor(gray: 0.25, alpha: 1))
        }
    }
    func sidebar(in r: inout EffectRaster, offset: Int, from y: Int, at dest: Int, blank: Bool) {
        let src = menu.i(0, blank ? 0 : y), dst = r.i(0, dest), n = menu.width * 4
        r.px.replaceSubrange(dst..<(dst + n), with: menu.px[src..<(src + n)])
        let lit = 20 + (offset / 150 % 8) * 18
        if !blank && (lit..<(lit + 12)).contains(y) { r.fill(5, dest, 3, 1, 30, 110, 230) }
    }
    func bars(_ r: inout EffectRaster) {
        r.fill(0, 0, w, top, 239, 242, 245)
        r.fill(0, r.height - bottom, w, bottom, 42, 44, 49)
        for x in stride(from: 14, to: 104, by: 9) {
            r.fill(x, 10, 3, 10, 51, 51, 51)
            r.fill(x, r.height - bottom + 7, 3, 10, 201, 201, 201)
        }
        r.fill(0, top - 2, w, 2, 181, 181, 181)
    }
    let st = BidirectionalScrollStitcher(undoByteBudget: 1)
    for offset in [start, 657, 521, 364, 222, 69, 0, 0, 151, 309, 440, 593, 744, 902, 1033, 1186, end] {
        var frame = page.slice(offset, h)
        for y in 0..<menu.height { sidebar(in: &frame, offset: offset, from: y, at: top + y, blank: false) }
        bars(&frame)
        _ = st.ingest(frame: frame.image())
    }
    // 目录始终固定在顶栏下面：滚到页顶后，长图最上面一屏取页顶那一帧的目录（含当时的高亮），其余补底色
    var expected = page
    for y in top..<(expected.height - bottom) {
        let local = y - top
        sidebar(in: &expected, offset: 0, from: local, at: y, blank: !(0..<menu.height).contains(local))
    }
    bars(&expected)
    check(st.finishAndRender().map { EffectRaster($0).px == expected.px } == true,
          "首步 153 像素的负坐标快滚折返，采样列上的目录高亮只在最上面一屏出现，正文色块逐像素保留")
}

private enum FooterTexture { case plain, animated, fixedInk }

/// 目录和页头、页脚都是同一深灰底色。页面上的浅网纹跟着正文走，目录里的同色网纹固定在视口。
private func testPageFollowingPanelTexture(_ footer: FooterTexture = .plain) {
    let width = 320, height = 220, pageHeight = 1160, menuWidth = 72, start = 456
    let headerEnd = 142, footerStart = 891, dynamicX = 54
    let menuColumns = 0..<menuWidth
    var page = EffectRaster(width: width, height: pageHeight, background: CGColor(gray: 1, alpha: 1)) { ctx in
        for (i, y) in stride(from: 4, to: pageHeight, by: 17).enumerated() {
            effectTextLine(ctx, x: 93 + i % 3, y: y, chars: 9 + i % 13, seed: i + 711, color: CGColor(gray: 0.15, alpha: 1))
        }
    }
    func texture(_ r: inout EffectRaster, row: Int, phase: Int) {
        for x in 0..<menuWidth where (x % 4 + phase) % 4 == 0 { r.set(x, row, 32, 32, 35) }
    }
    page.fill(0, 0, menuWidth, pageHeight, 31, 31, 34)
    for y in 0..<pageHeight where y < headerEnd || y >= footerStart {
        if footer == .animated && y >= footerStart && y.isMultiple(of: 5) { continue }
        texture(&page, row: y, phase: y)
    }
    var menu = EffectRaster(width: menuWidth, height: height, background: CGColor(gray: 0, alpha: 1))
    menu.fill(0, 0, menuWidth, height, 31, 31, 34)
    for y in 24..<66 { texture(&menu, row: y, phase: y) }
    for (i, y) in stride(from: 8, to: height - 3, by: 17).enumerated() {
        menu.fill(6 + i % 3, y, 59 + i % 4, 3, 203, 212, 215)
    }
    // 窄目录在屏幕坐标不动，两旁却能看见页脚。每行的位置变化用来区分目录与竖直分隔线。
    func marker(_ row: Int) -> Int { 24 + row % 19 }
    if footer == .fixedInk {
        for y in 0..<height { menu.fill(marker(y), y, 3, 1, 173, 96, 219) }
    }
    let steps = [start, 405, 350, 299, 244, 191, 138, 85, 34, 0, 58, 111, 164, 218, 273, 326, 381, 435,
                 487, 542, 597, 652, 707, 762, 815, 870, 925, pageHeight - height]
    let st = BidirectionalScrollStitcher()
    for (frameNo, offset) in steps.enumerated() {
        var frame = page.slice(offset, height)
        for y in 0..<height where (headerEnd..<footerStart).contains(offset + y) {
            let from = menu.i(0, y), to = frame.i(0, y), n = 4 * menuWidth
            frame.px.replaceSubrange(to..<(to + n), with: menu.px[from..<(from + n)])
        }
        // 同页的窄块在两次曝光间变色，旁边的页脚网纹按页面坐标完全一致。
        if footer == .animated {
            for y in 0..<height where offset + y >= footerStart {
                frame.fill(dynamicX, y, menuWidth - dynamicX, 1, 31, 31, 34)
                for x in dynamicX..<menuWidth where x % 4 == frameNo % 4 { frame.set(x, y, 32, 32, 35) }
            }
        }
        if footer == .fixedInk {
            for y in 0..<height where offset + y >= footerStart {
                frame.fill(marker(y), y, 3, 1, 173, 96, 219)
            }
        }
        _ = st.ingest(frame: frame.image())
    }
    guard let image = st.finishAndRender(), image.width == width, image.height == pageHeight else {
        check(false, "深灰目录折返应涵盖完整页面"); return
    }
    let result = EffectRaster(image)
    func matches(_ rows: Range<Int>, columns: Range<Int>) -> Bool {
        rows.allSatisfy { y in
            let row = page.i(columns.lowerBound, y)..<page.i(columns.upperBound, y)
            return result.px[row] == page.px[row]
        }
    }
    let footerColumns = footer == .animated ? 0..<dynamicX : menuColumns
    if footer == .fixedInk {
        let overlap = 944..<1048
        check(matches(overlap, columns: 0..<22) && matches(overlap, columns: 48..<menuWidth),
              "固定目录窄笔画两侧有多次曝光的页脚浅纹应逐像素保留")
        let duplicates = overlap.contains { y in
            (24..<45).contains { x in
                let i = result.i(x, y)
                return result.px[i] == 173 && result.px[i + 1] == 96 && result.px[i + 2] == 219
            }
        }
        check(!duplicates, "保留页脚网纹时，不能把同屏目录笔画再接到页脚")
        check(matches(0..<pageHeight, columns: 93..<width), "页脚局部保护须保留整页正文原像素")
    } else {
        check(matches(footerStart..<pageHeight, columns: footerColumns), footer == .animated
              ? "同一行有动态内容时，已随页面走的页脚网纹仍应逐像素保留" : "随页面走的页脚浅网纹应逐像素保留")
    }
    check(matches(0..<headerEnd, columns: menuColumns), "负页面坐标下随页面走的页头浅网纹应逐像素保留")
    let anchoredMenu = (0..<height).allSatisfy { y in
        let src = menu.i(0, y), dst = result.i(0, start + y), n = 4 * menuWidth
        return result.px[dst..<(dst + n)] == menu.px[src..<(src + n)]
    }
    let outsideMenu = matches(headerEnd..<start, columns: menuColumns) && matches((start + height)..<footerStart, columns: menuColumns)
    check(anchoredMenu && outsideMenu, "固定目录里的同色浅网纹与笔画只在锚点保留一份")
}

/// 目录吸顶时才出现的白底横幅。正文从半透明阴影下经过，横幅两端与目录同底色。
private func testLateBannerAcrossPanels() {
    let w = 360, h = 260, header = 109, border = 206, shadow = border - 3
    let left = 72, right = 287, offsets = [0, 49, 95, 137, 183, 234, 290, 337, 392, 449, 503, 551, 613]
    let last = offsets.last!, white = CGColor(gray: 1, alpha: 1), ink = CGColor(gray: 0.2, alpha: 1)
    let page = EffectRaster(width: w, height: h + last, background: white) { ctx in
        for (i, y) in stride(from: 3, to: h + last, by: 17).enumerated() {
            effectTextLine(ctx, x: 94 + i % 4, y: y, chars: 12 + i % 8, seed: 1771 + i, color: ink)
        }
    }
    let panel = EffectRaster(width: w, height: h, background: white) { ctx in
        for (i, y) in stride(from: 11, to: h - 10, by: 18).enumerated() where !(y..<(y + 11)).overlaps(shadow..<(border + 2)) {
            effectTextLine(ctx, x: 6, y: y, chars: 5 + i % 2, seed: 623 + i, color: ink)
            effectTextLine(ctx, x: right + 6, y: y, chars: 5, seed: 138 + i, color: ink)
        }
        ctx.setFillColor(ink); ctx.fill(CGRect(x: 11, y: shadow - 1, width: 13, height: 1))
    }
    func frame(_ offset: Int, banner: Bool) -> EffectRaster {
        var r = page.slice(offset, h)
        let top = max(0, header - offset)
        for y in top..<h {
            for xs in [0..<left, right..<w] {
                let src = panel.i(xs.lowerBound, y - top), dst = r.i(xs.lowerBound, y), n = xs.count * 4
                r.px.replaceSubrange(dst..<(dst + n), with: panel.px[src..<(src + n)])
            }
        }
        if banner {
            for (i, shade) in [2, 7, 18].enumerated() {
                for x in 0..<w {
                    let j = r.i(x, shadow + i)
                    for k in j..<(j + 3) { r.px[k] = UInt8(Int(r.px[k]) * (255 - shade) / 255) }
                }
            }
            r.fill(0, border, w, h - border, 255, 255, 255)
            r.fill(0, border, w, 2, 141, 152, 160)
            for x in stride(from: 5, to: w - 8, by: 31) { r.fill(x, border + 12, 6, 19, 36, 92, 161) }
        }
        return r
    }
    func checkBanner(_ img: CGImage?, at offset: Int, label: String) {
        guard let img, img.height == offset + h else { check(false, "\(label)应接到最后一帧"); return }
        let result = EffectRaster(img), source = frame(offset, banner: true)
        let cut = source.i(0, shadow), end = source.px.count
        check(result.px.suffix(end - cut).elementsEqual(source.px[cut..<end]), "\(label)应逐像素保留横幅、阴影和两侧按钮")
        let anchor = header + shadow
        for x in [12, right + 12] {
            check((anchor..<(anchor + 3)).allSatisfy { result.px[result.i(x, $0)] == 255 }, "\(label)不应将横幅阴影抄进目录锚点")
        }
        check(result.px[result.i(12, anchor - 1)] == panel.px[panel.i(12, shadow - 1)], "紧贴阴影上方的目录笔画仍在原锚点")
    }
    for dismiss in [false, true] {
        let s = BidirectionalScrollStitcher()
        for offset in offsets { _ = s.ingest(frame: frame(offset, banner: offset >= header && (!dismiss || offset < offsets[offsets.count - 2])).image()) }
        if dismiss {
            // 关闭横幅后，两次曝光重新拍到了原地不动的目录。若沿用旧的底栏范围，会把目录接第二次。
            if let view = s.renderPreview(crossPx: w, longPx: last + h) {
                let r = EffectRaster(view.image)
                check((last + border..<(last + h)).allSatisfy { y in (0..<left).allSatisfy { x in r.px[r.i(x, y)] == 255 } },
                      "横幅关闭后恢复末帧目录去重")
            } else { check(false, "横幅关闭后应能预览") }
            check(s.undoLastAppend() && s.undoLastAppend(), "可撤回关闭横幅后的两步")
            checkBanner(s.finishAndRender(), at: offsets[offsets.count - 3], label: "撤回后")
        } else {
            checkBanner(s.finishAndRender(), at: last, label: "导出")
        }
    }

    // 横幅关闭后，最后一步跨过整项，表格的横线在两帧同一行重合，同时也按正文位移对得上。
    // 线下始终固定在视口的目录笔画仍应去重，表格在正文中的分隔线应保留。
    let table = BidirectionalScrollStitcher(), previous = offsets[offsets.count - 2]
    let period = last - previous, start = previous + border
    for offset in offsets {
        var r = frame(offset, banner: offset >= header && offset < offsets[offsets.count - 4])
        for y in 0..<h where offset + y >= start {
            let phase = (offset + y - start) % period
            r.fill(left, y, right - left, 1, 255, 255, 255)
            if phase < 2 { r.fill(0, y, w, 1, 141, 152, 160) }
            if (12..<35).contains(phase) {
                for x in stride(from: left + 13, to: right - 8, by: 21) { r.fill(x, y, 4, 1, 45, 77, 101) }
            }
        }
        _ = table.ingest(frame: r.image())
    }
    guard let image = table.finishAndRender(), image.height == last + h else { check(false, "周期表格应接到最后一帧"); return }
    let result = EffectRaster(image)
    check(result.px[result.i(w / 2, last + border)] == 141, "跨过整项时保留正文表格的横线")
    check(((last + border + 2)..<(last + h)).allSatisfy { y in
        (0..<left).allSatisfy { x in result.px[result.i(x, y)] == 255 }
    }, "跨过整项时不能把表格边界认作底栏，再次接入固定目录")
}

/// 两次矮选区曝光之间的横线只能从上下文取得。横线进入固定栏时仍是正文，停在原位的目录只出现一次。
private func testFullWidthRuleInContextGap() {
    let width = 384, height = 260, rail = 284, selection = 102..<158, line = 183
    var page = EffectRaster(width: width, height: 880, background: CGColor(gray: 0.1, alpha: 1)) { ctx in
        for (i, y) in stride(from: 3, to: 880, by: 17).enumerated() {
            effectTextLine(ctx, x: 9 + i % 4, y: y, chars: 14 + i % 12, seed: i + 200, color: CGColor(gray: 0.65, alpha: 1))
        }
    }
    page.fill(0, line - 4, width, 10, 18, 21, 23)
    for entersRail in [true, false] {
        let s = ScrollContextStitcher()
        s.setSelection(rows: selection)
        for offset in [0, 112, 171, 216, 280, 333, 397, 468, 532, 593] {
            var frame = page.slice(offset, height)
            frame.fill(rail, 0, width - rail, height, 18, 21, 23)
            for (i, y) in stride(from: 6, to: height - 4, by: 9).enumerated() {
                frame.fill(rail + 3 + i % 7, y, 83 + i % 5, 3, 113, 70, 55)
            }
            frame.fill(0, line - offset, entersRail ? width : rail, 2, 201, 211, 223)
            _ = s.ingest(frame: frame.image())
        }
        let picture = s.finishAndRender().map { EffectRaster($0) }
        guard let out = picture, out.height == selection.count + 593 else { check(false, "矮选区分隔线场景须到达末帧"); continue }
        let row = line - selection.lowerBound
        let expected: (UInt8, UInt8, UInt8) = entersRail ? (201, 211, 223) : (18, 21, 23)
        let matched = (row..<(row + 2)).allSatisfy { y in
            (rail..<width).allSatisfy { x in
                let i = out.i(x, y)
                return (out.px[i], out.px[i + 1], out.px[i + 2]) == expected
            }
        }
        check(matched, entersRail ? "跨过固定栏的整宽横线应保留到最后一列" : "只画到正文边缘的横线不能带出固定栏里的目录笔画")
        let originalLabel = (selection.lowerBound..<selection.upperBound).first { ($0 - 6) % 9 == 0 }!
        let label = out.i(rail + 20, originalLabel - selection.lowerBound)
        check(out.px[label] == 113 && out.px[out.i(rail + 20, originalLabel + 112 - selection.lowerBound)] == 18,
              "首帧中的目录文字保留一份，选区外继续补底色")
    }
}
