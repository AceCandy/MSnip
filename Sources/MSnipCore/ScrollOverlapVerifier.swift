import CoreGraphics
import Foundation

// MARK: - 滚动重叠区二次精度校验器

/// 滚动长截图位移搜索与 2D 纹理像素精确验证引擎（抗暗色模式纯背景误配、重复表格干扰及局部悬浮按钮干扰）
enum ScrollOverlapVerifier {
    struct MatchResult {
        let dy: Int
        let margins: (matchTop: Int, matchBottom: Int, stickyTop: Int, stickyBottom: Int)
        /// 纹理像素逐点核对的平均误差（每通道 0–255），0 表示重叠区逐像素吻合
        let exactError: Double
        /// 逐行特征的加权差异，越小越吻合
        let score: Double
        /// 帧顶部没跟着正文走的行数（毛玻璃顶栏：背后的内容滚过去时颜色在变，认不成固定栏）。
        /// 取新条带和去滚动条滑块时都要避开，否则一下滚得多时会把顶栏的下半截接进长图；0 表示没有
        var unfollowedTop = 0

        func isMoreAccurate(than other: MatchResult) -> Bool {
            exactError + 0.05 < other.exactError || (abs(exactError - other.exactError) <= 0.05 && score < other.score)
        }
    }

    /// 先按逐行特征查找多个独立的位移候选。单向拼接器再核对二维纹理，页面坐标拼接器拿它与横线或逐点颜色交叉验证。
    private struct RowSearch {
        let anchor: ScrollFrameDigest, curr: ScrollFrameDigest
        let margins: (matchTop: Int, matchBottom: Int, stickyTop: Int, stickyBottom: Int)
        let workTop, workBottom, workH, minOverlap: Int
        let activeBands: (mask: UInt16, count: Int32)
        let sidePanelText: Bool

        init?(anchor: ScrollFrameDigest, curr: ScrollFrameDigest, lockedTop: Int, lockedBottom: Int, ignoreBands: UInt16) {
            self.anchor = anchor; self.curr = curr
            let h = curr.rows.count
            margins = ScrollFrameDigest.refineStaticMargins(
                ScrollFrameDigest.detectStaticMargins(a: anchor.rows, b: curr.rows, height: h), a: anchor, b: curr, height: h
            )
            workTop = min(h * 32 / 100, max(lockedTop, margins.matchTop))
            workBottom = h - min(h * 32 / 100, max(lockedBottom, margins.matchBottom))
            workH = workBottom - workTop
            guard workH >= 32 else { return nil }

            minOverlap = max(20, workH * 12 / 100)
            var activeBands = ScrollFrameDigest.detectActiveBands(
                a: anchor.rows, b: curr.rows, workTop: workTop, workBottom: workBottom
            )
            // 已认出的侧栏分区不参与对齐（见 ScrollSidePanels.bandMask）
            let kept = activeBands.mask & ~ignoreBands
            if kept != activeBands.mask, kept != 0 { activeBands = (kept, Int32(kept.nonzeroBitCount)) }
            // 不随正文滚动的分区里有字（固定侧栏、目录）时，整行边缘强度在任何位移下都对不上，
            // 侧栏的字还会让正文留白的行也像「有字」。这时只看正文分区：不比整行边缘强度，有没有字也只看正文分区
            let staticMask = ~activeBands.mask
            var staticTextured = 0
            if activeBands.count < 16 {
                for y in workTop..<workBottom where anchor.rows[y].hasTexture(in: staticMask) || curr.rows[y].hasTexture(in: staticMask) {
                    staticTextured += 1
                }
            }
            self.activeBands = activeBands
            sidePanelText = staticTextured * 25 >= workH
        }

        func rowTextured(_ r: ScrollRowSig) -> Bool { sidePanelText ? r.hasTexture(in: activeBands.mask) : r.grad >= 3 }

        // 不内联：粗扫、精扫与核对三处调用各展开一份会多出 1KB 左右，函数调用开销相对逐行循环可以忽略
        @inline(never) func score1D(at dy: Int, rowStep: Int) -> Double {
            let ovS = max(workTop, workTop - dy), ovE = min(workBottom, workBottom - dy)
            if ovE - ovS < minOverlap { return .greatestFiniteMagnitude }
            var wDiff = 0.0, wSum = 0.0, textured = 0, cy = ovS
            while cy < ovE {
                let ra = anchor.rows[cy + dy], rc = curr.rows[cy]
                let d = Double(ra.maskedDiff(to: rc, activeMask: activeBands.mask, activeCount: activeBands.count,
                                             wholeRowGrad: !sidePanelText))
                let isTex = rowTextured(ra) || rowTextured(rc)
                let wgt = isTex ? 4.0 : 0.18
                if isTex { textured += 1 }
                wDiff += d * wgt
                wSum += wgt
                cy += rowStep
            }
            // 重叠区几乎没有文字和边缘时，任何位移都能对上，不能作为证据；
            // 否则留白多的页面会选中一个空白对空白的随意位移，把同一行文字拼两遍。隔 3 行粗扫时细线只采到一两行，门槛相应放低
            guard wSum > 0, textured >= (rowStep >= 3 ? 2 : 3) else { return .greatestFiniteMagnitude }
            return (wDiff / wSum) * (1.0 + Double(abs(dy)) / Double(workH * 10))
        }

        func candidates(in shifts: ClosedRange<Int>) -> [(dy: Int, sc: Double)] {
            // 粗扫保留前 5 个候选波谷，避免重复表格分隔线干扰主峰。每个波谷只留一个代表（相距至少 8px）：
            // 留白多的页面上，一个错误的宽波谷能占满全部名额；真实位移为奇数时粗扫差 1px，细字错开得分偏高，会被挤出候选
            var coarse: [(dy: Int, sc: Double)] = []
            var cDy = shifts.lowerBound
            while cDy <= shifts.upperBound {
                let sc = score1D(at: cDy, rowStep: 3)
                if sc < .greatestFiniteMagnitude { coarse.append((cDy, sc)) }
                cDy += 1
            }
            coarse.compactSort { $0.sc < $1.sc }
            var topCands: [(dy: Int, sc: Double)] = []
            for cand in coarse where !topCands.contains(where: { abs($0.dy - cand.dy) < 8 }) {
                topCands.append(cand)
                if topCands.count == 5 { break }
            }

            // 按逐行误差细查每个候选附近的位置，合并距离不足三像素的结果。
            var everyCand: [(dy: Int, sc: Double)] = []
            for cand in topCands {
                var localBestDy = cand.dy, localBestSc = Double.greatestFiniteMagnitude
                for dy in max(shifts.lowerBound, cand.dy - 3)...min(shifts.upperBound, cand.dy + 3) {
                    let sc = score1D(at: dy, rowStep: 1)
                    if sc < localBestSc { localBestSc = sc; localBestDy = dy }
                }
                guard localBestSc < .greatestFiniteMagnitude, !everyCand.contains(where: { abs($0.dy - localBestDy) <= 2 }) else { continue }
                everyCand.append((localBestDy, localBestSc))
            }
            return everyCand
        }
    }

    /// 分隔线或已有地标给出方向后，在这个方向独立搜索逐行位移。只有最低误差与次低误差明显分开才返回。
    static func distinctRowDisplacement(anchor: ScrollFrameDigest, curr: ScrollFrameDigest, mask: ScrollStaticMask, direction: Int) -> Int? {
        guard let rows = RowSearch(anchor: anchor, curr: curr, lockedTop: mask.top, lockedBottom: mask.bottom, ignoreBands: mask.ignoredBands) else { return nil }
        let limit = rows.workH - rows.minOverlap
        let candidates = rows.candidates(in: direction > 0 ? 0...limit : -limit...0)
        var best = Double.infinity, runner = Double.infinity, dy = 0
        for candidate in candidates {
            if candidate.sc < best { runner = best; best = candidate.sc; dy = candidate.dy }
            else { runner = min(runner, candidate.sc) }
        }
        return best <= 8 && runner >= best * 1.5 + 1 ? dy : nil
    }

    static func matchDisplacement(
        anchor: ScrollFrameDigest,
        curr: ScrollFrameDigest,
        width w: Int,
        height h: Int,
        lockedTop: Int,
        lockedBottom: Int,
        searchBothWays: Bool,
        ignoreBands: UInt16 = 0,
        expectedDy: Int? = nil
    ) -> MatchResult? {
        guard let rows = RowSearch(anchor: anchor, curr: curr, lockedTop: lockedTop, lockedBottom: lockedBottom, ignoreBands: ignoreBands) else { return nil }
        let workTop = rows.workTop, workBottom = rows.workBottom, activeBands = rows.activeBands, margins = rows.margins
        let maxForwardDy = rows.workH - rows.minOverlap
        let minBackwardDy = searchBothWays ? -maxForwardDy : -min(rows.workH / 2, 260)
        let everyCand = rows.candidates(in: minBackwardDy...maxForwardDy)
        var fineCands = everyCand.filter { $0.sc <= 20 }
        fineCands.compactSort { $0.sc < $1.sc }
        // 整体打分与核对都通不过时，看是不是画面里有一块不跟着正文走的区域（见 robustMatch）
        func robust() -> MatchResult? {
            guard let r = robustMatch(anchor: anchor, curr: curr, width: w, height: h, workTop: workTop, workBottom: workBottom,
                                      activeMask: activeBands.mask, candidates: everyCand.map(\.dy),
                                      dyRange: minBackwardDy...maxForwardDy, expected: expectedDy) else { return nil }
            return MatchResult(dy: r.dy, margins: margins, exactError: r.exact,
                               score: everyCand.first(where: { abs($0.dy - r.dy) <= 3 })?.sc ?? 20, unfollowedTop: unfollowedTop(r.dy))
        }
        func unfollowedTop(_ dy: Int) -> Int {
            Self.unfollowedTop(anchor: anchor, curr: curr, dy: dy, bottom: workBottom, mask: activeBands.mask, sidePanelText: rows.sidePanelText)
        }
        guard !fineCands.isEmpty else { return robust() }

        // 2D 纹理像素精校：用 ±1px 亚像素容差做准入核验，再用无模糊精确误差 exactErr（辅以全行 1D 分数破平）锁定 0px 峰值
        var verifiedDy: Int?
        var verifiedExact = Double.greatestFiniteMagnitude
        var verified1D = Double.greatestFiniteMagnitude
        for cand in fineCands.prefix(3) {
            let lo = max(minBackwardDy, cand.dy - 1)
            let hi = min(maxForwardDy, cand.dy + 1)
            for dy in lo...hi {
                if let exactErr = verify2DTextured(
                    anchor: anchor, curr: curr, width: w, height: h,
                    workTop: workTop, workBottom: workBottom, dy: dy, activeMask: activeBands.mask
                ) {
                    let s1d = rows.score1D(at: dy, rowStep: 1)
                    let isBetter = exactErr + 0.05 < verifiedExact
                        || (abs(exactErr - verifiedExact) <= 0.05 && s1d < verified1D)
                    if isBetter {
                        verifiedExact = exactErr
                        verified1D = s1d
                        verifiedDy = dy
                    }
                }
            }
        }
        guard let bestDy = verifiedDy else { return robust() }
        // 整体核对勉强通过时也去掉对不上的那片区域再核一次：盖在正文上的 Cookie 框占了不少纹理点，
        // 真实位移和错一像素的位移整体误差差不多，可能挑错
        if verifiedExact > 1.5, let r = robust(), abs(r.dy - bestDy) <= 3, r.exactError < verifiedExact { return r }
        return MatchResult(dy: bestDy, margins: margins, exactError: verifiedExact, score: verified1D, unfollowedTop: unfollowedTop(bestDy))
    }

    /// 位移确定后，从顶边找第一段随正文移动的字迹。毛玻璃顶栏会随背后内容变色，单凭「原地没变」识别不了。
    static func unfollowedTop(anchor: ScrollFrameDigest, curr: ScrollFrameDigest, dy: Int, bottom: Int, mask: UInt16, sidePanelText: Bool) -> Int {
        guard dy > 0, bottom > dy else { return 0 }
        var band = 0, agreeing = 0
        for y in 0..<min(bottom - dy, curr.rows.count * 32 / 100) {
            let rc = curr.rows[y], ra = anchor.rows[y + dy]
            let same = rc.maskedDiff(to: ra, activeMask: mask, activeCount: Int32(mask.nonzeroBitCount), wholeRowGrad: false) <= 6
            let tc = sidePanelText ? rc.hasTexture(in: mask) : rc.grad >= 3
            let ta = sidePanelText ? ra.hasTexture(in: mask) : ra.grad >= 3
            if !tc && !ta { if !same { band = y + 1 } }
            else if same {
                // 一侧是平底时对上不能说明跟着正文走：毛玻璃顶栏的平底行会碰巧对上正文里侧栏以外的空白
                if tc && ta { agreeing += 1; if agreeing >= 4 { break } }
            }
            else { agreeing = 0; band = y + 1 }
        }
        return band
    }

    /// 画面里有一块不跟着正文滚动的区域时（毛玻璃顶栏、正在播放的视频或动画、刚加载出来的图片、盖在正文上的 Cookie 框），
    /// 整体打分与逐像素核对都会被它拖垮，一帧接不上就只能盲接，内容重复。这里把重叠区分成「分区组 × 行块」的小格，
    /// 逐格看每个候选位移能对上哪些格。对不上的格只有两种可以不算：在任一帧里原地没动（盖在正文上的浮层），或哪个候选位移
    /// 都对不上（自己在变）。能被另一个位移对上的格说明有歧义（重复的列表、视差），这个位移作废；可不算的格须集中成至多两段，
    /// 零散的对不上多半是错位。对得上的格还要占够有字的格子，并在去掉可不算的格后通过同样严格的逐像素核对
    private static func robustMatch(
        anchor: ScrollFrameDigest, curr: ScrollFrameDigest, width w: Int, height h: Int,
        workTop: Int, workBottom: Int, activeMask: UInt16, candidates: [Int], dyRange: ClosedRange<Int>, expected: Int?
    ) -> (dy: Int, exact: Double)? {
        let blockRows = max(8, h / 32), blocks = (workBottom - workTop + blockRows - 1) / blockRows
        var groups: [UInt16] = [], groupOfBand = [Int](repeating: -1, count: 16)
        for g in 0..<4 where activeMask & (0xF << (g * 4)) != 0 {
            for b in (g * 4)..<(g * 4 + 4) where activeMask & (1 << b) != 0 { groupOfBand[b] = groups.count }
            groups.append(activeMask & (0xF << (g * 4)))
        }
        let groupCount = groups.count
        guard blocks >= 4, groupCount > 0 else { return nil }
        let hyps = candidates.filter { $0 != 0 }
        guard !hyps.isEmpty else { return nil }

        // 每行先减去各分区的中位数再比：不随正文滚动的渐变底色（固定背景、透出桌面的半透明窗口）会让同一行整体偏亮或偏暗，
        // 减掉后只剩字和边
        func medians(_ d: ScrollFrameDigest) -> [(Int16, Int16)] {
            var bands = [Int16](), chroma = [Int16]()
            return d.rows.map { r in
                bands.removeAll(keepingCapacity: true); chroma.removeAll(keepingCapacity: true)
                for i in 0..<16 where activeMask & (1 << i) != 0 { bands.append(r.bands[i]); chroma.append(r.chroma[i]) }
                bands.sort(); chroma.sort()
                return (bands[bands.count / 2], chroma[chroma.count / 2])
            }
        }
        let currLevel = medians(curr), anchorLevel = medians(anchor)
        func cost(_ y: Int, _ ay: Int, _ mask: UInt16, leveled: Bool) -> Int32 {
            let rc = curr.rows[y], ra = anchor.rows[ay]
            let db = leveled ? currLevel[y].0 &- anchorLevel[ay].0 : 0, dc = leveled ? currLevel[y].1 &- anchorLevel[ay].1 : 0
            var sum: Int32 = 0, n: Int32 = 0
            for i in 0..<16 where mask & (1 << i) != 0 {
                sum += (Int32(abs(rc.bands[i] &- ra.bands[i] &- db)) + Int32(abs(rc.chroma[i] &- ra.chroma[i] &- dc))) / 3
                n += 1
            }
            return sum / max(1, n)
        }
        // 每行每组：两帧同一位置都有字且一模一样（盖在正文上的浮层，正文滚过去它不动）
        var still = [Bool](repeating: false, count: h * groupCount)
        for y in workTop..<workBottom {
            for (g, mask) in groups.enumerated() where curr.rows[y].hasTexture(in: mask) && anchor.rows[y].hasTexture(in: mask) {
                still[y * groupCount + g] = cost(y, y, mask, leveled: false) <= 6
            }
        }
        // 每格在位移 dy 下：-1 不在重叠区或没有字，0 对不上，1 对得上，2 对不上但一半以上的行在任一帧里是原地不动的浮层，
        // 3 减去每行中位数后才对得上（只用来认可这个位移；低对比度的毛玻璃减掉底色后和空白也像，不能拿来否定别的位移）
        func classify(_ dy: Int) -> [Int8] {
            var out = [Int8](repeating: -1, count: blocks * groupCount)
            for b in 0..<blocks {
                let y0 = workTop + b * blockRows, y1 = min(workBottom, y0 + blockRows)
                for (g, mask) in groups.enumerated() {
                    var total: Int32 = 0, leveledTotal: Int32 = 0, textured: Int32 = 0, inside = 0, overlay: Int32 = 0
                    for y in y0..<y1 where y + dy >= workTop && y + dy < workBottom {
                        inside += 1
                        // 帧的首尾两行做上下平滑时缺一边邻行，有字时总会差一点，不作数
                        guard y > 0, y < h - 1, y + dy > 0, y + dy < h - 1 else { continue }
                        let rc = curr.rows[y], ra = anchor.rows[y + dy]
                        guard rc.hasTexture(in: mask) || ra.hasTexture(in: mask) else { continue }
                        total += cost(y, y + dy, mask, leveled: false); leveledTotal += cost(y, y + dy, mask, leveled: true); textured += 1
                        if still[y * groupCount + g] || still[(y + dy) * groupCount + g] { overlay += 1 }
                    }
                    guard inside * 2 >= y1 - y0, textured > 0 else { continue }
                    out[b * groupCount + g] = total <= 6 * textured ? 1 : overlay * 2 >= textured ? 2 : leveledTotal <= 6 * textured ? 3 : 0
                }
            }
            return out
        }
        let maps = hyps.map(classify)
        // 离惯性估计近的位移里对上格子最多的那个（只有它能靠惯性压过反证）
        let tolerance = expected.map { max(8, abs($0) / 4) } ?? 0
        let favored = expected.flatMap { e in
            hyps.indices.filter { abs(hyps[$0] - e) <= tolerance }.max { a, b in
                maps[a].filter { $0 == 1 || $0 == 3 }.count < maps[b].filter { $0 == 1 || $0 == 3 }.count
            }
        }

        var found: [(dy: Int, exact: Double)] = []
        for (i, dy) in hyps.enumerated() {
            let m = maps[i]
            var textured = 0, inliers = 0, contrary = 0, inlierBlocks = Set<Int>()
            var excused = [Bool](repeating: false, count: m.count)
            for c in 0..<m.count where m[c] >= 0 {
                if m[c] == 1 || m[c] == 3 { textured += 1; inliers += 1; inlierBlocks.insert(c / groupCount); continue }
                excused[c] = true
                // 浮层不说明位移对不对，不计入有字的格子
                if m[c] == 2 { continue }
                textured += 1
                if hyps.indices.contains(where: { $0 != i && abs(hyps[$0] - dy) > 2 && maps[$0][c] == 1 }) { contrary += 1; excused[c] = false }
            }
            // 两片内容各按各的位移走（视差横幅比正文慢）时互相都是反证，只能靠惯性：离按上一步估计的位移近的那个算正文，
            // 另一片当作可忽略的区域，但它也得集中成一块；离估计远的位移照旧作废
            // 正文和那片区域各占整块的行：同一行块里既有对上又有对不上的格不超过两块（两片的交界处）。快滚时惯性估计偏小，
            // 错的位移也会零星对上几格，那样的对不上散在各处，不能当成一片区域放过
            let mixedBlocks = (0..<blocks).filter { b in
                let cells = (0..<groupCount).map { m[b * groupCount + $0] }
                return cells.contains { $0 == 0 } && cells.contains { $0 == 1 || $0 == 3 }
            }.count
            if contrary * 25 > textured, i == favored, mixedBlocks <= 2 {
                for c in 0..<m.count where m[c] == 0 { excused[c] = true }
                contrary = 0
            }
            var runs = 0, last = -10
            for b in 0..<blocks where (0..<groupCount).contains(where: { excused[b * groupCount + $0] }) {
                if b - last > 2 { runs += 1 }
                last = b
            }
            // 没有要忽略的格（减去每行中位数后全对上，如固定的渐变底色）也行
            // 离惯性估计很远、又有格子能被别的位移对上时也不认（视差横幅占了大半个重叠区时，它的位移反而对上最多）
            let nearExpected = expected.map { abs(dy - $0) <= tolerance } ?? true
            guard runs <= 2, inliers >= 6, inlierBlocks.count >= 3, contrary * 25 <= textured, contrary == 0 || nearExpected else { continue }
            // 对得上的格要占四成；对不上的格集中成一整块、也没有哪个位移能对上时（正在播放的大视频），两成也行
            let enough = inliers * 100 >= textured * 40
                || (contrary == 0 && runs == 1 && inliers >= 12 && inlierBlocks.count >= 4 && inliers * 100 >= textured * 20)
            guard enough else { continue }
            let x0 = min(4, w / 16), span = max(16, max(x0 + 16, w - ScrollFrameDigest.scrollerZoneWidth(forWidth: w)) - x0)
            let skip: (Int, Int) -> Bool = { y, x in
                let b = (y - workTop) / blockRows, g = groupOfBand[min(15, max(0, (x - x0) * 16 / span))]
                return b >= 0 && b < blocks && g >= 0 && excused[b * groupCount + g]
            }
            var best: (dy: Int, exact: Double)?
            for d in max(dyRange.lowerBound, dy - 1)...min(dyRange.upperBound, dy + 1) {
                if let e = verify2DTextured(anchor: anchor, curr: curr, width: w, height: h, workTop: workTop, workBottom: workBottom,
                                            dy: d, activeMask: activeMask, skip: skip),
                   best.map({ e < $0.exact }) ?? true { best = (d, e) }
            }
            if let best { found.append(best) }
        }
        // 两个相距较远的位移都说得通时无从判断
        guard let first = found.first, !found.contains(where: { abs($0.dy - first.dy) > 2 }) else { return nil }
        return found.min { $0.exact < $1.exact }
    }

    /// 严格逐行校验上洁净区 `[workTop ..< seamY]` 是否纹丝不动、且仅下尾段发生局部渐隐变化：
    /// - 只要上区存在任何纹理行移动（即便是极稀疏页面上仅 2 行文字微滚 4px），立即返回 false，绝不误吞滚动；
    /// - 仅当上区静止且下区有局部变化（如 ChatGPT `↓` 按钮或系统滚动条淡出）时返回 true。
    static func isSettledTailRefresh(
        a: ScrollFrameDigest,
        b: ScrollFrameDigest,
        workTop: Int,
        seamY: Int,
        height: Int
    ) -> Bool {
        guard seamY - workTop >= 16, height > seamY else { return false }
        var upperChanged = 0, hasStationaryDetail = false
        for y in workTop..<seamY {
            let d = a.rows[y].fullDiff(to: b.rows[y])
            if d > 3 {
                upperChanged += 1
                if a.rows[y].grad >= 3 || b.rows[y].grad >= 3 || upperChanged > 1 { return false }
            } else if a.rows[y].grad >= 3 {
                hasStationaryDetail = true
            }
        }
        guard hasStationaryDetail else { return false }
        let tailSpan = height - seamY
        var lowerChanged = 0
        for y in seamY..<height where a.rows[y].fullDiff(to: b.rows[y]) > 3 {
            lowerChanged += 1
        }
        return lowerChanged > 0 && lowerChanged * 100 <= tailSpan * 48
    }

    /// 二维纹理像素鲁棒验证（直方图 85% 截断均值）：
    /// - 重点考核具备局部边缘/对比度的纹理像素，杜绝暗色模式 88% 纯黑底稀释误差导致的错行误配；
    /// - 截断最差 15% 离群点，天然吸收 ChatGPT 悬浮 `↓` 按钮、闪烁光标或动图引起的局部差异。
    private static func verify2DTextured(
        anchor: ScrollFrameDigest,
        curr: ScrollFrameDigest,
        width: Int,
        height: Int,
        workTop: Int,
        workBottom: Int,
        dy: Int,
        activeMask: UInt16,
        skip: ((_ y: Int, _ x: Int) -> Bool)? = nil
    ) -> Double? {
        let startY = max(workTop, workTop - dy)
        let endY = min(workBottom, workBottom - dy)
        guard endY - startY >= 16 else { return nil }

        let rightMargin = ScrollFrameDigest.scrollerZoneWidth(forWidth: width)
        let x0 = min(4, width / 16)
        let span = max(16, max(x0 + 16, width - rightMargin) - x0)

        var xs: [Int] = []
        xs.reserveCapacity(32)
        for b in 0..<16 where (activeMask & (1 << b)) != 0 {
            let cx = min(width - 2, x0 + (span * (b * 2 + 1)) / 32)
            xs.append(cx)
            if activeMask.nonzeroBitCount <= 8 {
                xs.append(min(width - 2, cx + max(2, span / 48)))
            }
        }
        if xs.isEmpty { xs = [width * 30 / 100, width * 50 / 100, width * 70 / 100] }

        // 优先采样真实包含文字/边缘的纹理行（绝不被固定步长跳过 5px 细字行），不足时再用均匀网格补足
        var sampleYs: [Int] = []
        sampleYs.reserveCapacity(52)
        var texRows: [Int] = []
        for y in startY..<endY where curr.rows[y].grad >= 2 || anchor.rows[y + dy].grad >= 2 {
            texRows.append(y)
        }
        if !texRows.isEmpty {
            let tStep = max(1, texRows.count / 44)
            var idx = 0
            while idx < texRows.count { sampleYs.append(texRows[idx]); idx += tStep }
        }
        if sampleYs.count < 24 {
            let stepY = max(1, (endY - startY) / 32)
            var y = startY
            while y < endY { sampleYs.append(y); y += stepY }
        }

        // 三张 256 档直方图首尾相接：纹理点 ±1px 误差（texBase）、纹理点逐像素误差（exactBase）、全部点 ±1px 误差（allBase）
        let texBase = 0, exactBase = 256, allBase = 512
        typealias Tally = (hist: [Int], exactAllSum: Int, texTotal: Int, texAgreed: Int, allTotal: Int)
        let dxProbe = max(1, min(3, span / 64))
        func tally(xs: [Int], ys: [Int]) -> Tally {
            var t: Tally = ([Int](repeating: 0, count: 768), 0, 0, 0, 0)
            for cy in ys {
                let ay = cy + dy
                let ayPrev = max(0, ay - 1)
                let ayNext = min(height - 1, ay + 1)
                for x in xs where !(skip?(cy, x) ?? false) {
                    let pc = samplePixel(curr.sampler, x, cy)
                    let p0 = samplePixel(anchor.sampler, x, ay)
                    let e0 = rgbDistance(p0, pc)

                    let err3: Int
                    if e0 <= 9 {
                        err3 = e0
                    } else {
                        let pPrev = samplePixel(anchor.sampler, x, ayPrev)
                        let pNext = samplePixel(anchor.sampler, x, ayNext)
                        let ePrev = rgbDistance(pPrev, pc) + 3
                        let eNext = rgbDistance(pNext, pc) + 3
                        let eMid = abs(((p0.0 + pNext.0) >> 1) - pc.0)
                            + abs(((p0.1 + pNext.1) >> 1) - pc.1)
                            + abs(((p0.2 + pNext.2) >> 1) - pc.2) + 2
                        err3 = min(min(e0, eMid), min(ePrev, eNext))
                    }
                    let perCh = min(255, err3 / 3)
                    let exactCh = min(255, e0 / 3)
                    t.hist[allBase + perCh] += 1
                    t.exactAllSum += exactCh
                    t.allTotal += 1

                    let pcR = samplePixel(curr.sampler, min(width - 1, x + dxProbe), cy)
                    let p0R = samplePixel(anchor.sampler, min(width - 1, x + dxProbe), ay)
                    let cGrad = rgbDistance(pc, pcR)
                    let aGrad = rgbDistance(p0, p0R)
                    let p0D = samplePixel(anchor.sampler, x, ayNext)
                    let vGrad = rgbDistance(p0, p0D)
                    if cGrad >= 24 || aGrad >= 24 || vGrad >= 24 {
                        t.hist[texBase + perCh] += 1
                        t.hist[exactBase + exactCh] += 1
                        t.texTotal += 1
                        if perCh <= 22 { t.texAgreed += 1 }
                    }
                }
            }
            return t
        }

        func trimmedMean(_ hist: [Int], base: Int, total: Int, keepPercent: Int) -> Double {
            let keep = max(1, total * keepPercent / 100)
            var rem = keep, acc = 0
            for v in 0..<256 where hist[base + v] > 0 {
                let take = min(rem, hist[base + v])
                acc += take * v
                rem -= take
                if rem == 0 { break }
            }
            return Double(acc) / Double(keep)
        }

        var t = tally(xs: xs, ys: sampleYs)
        guard t.allTotal > 0 else { return nil }
        var minTextured = 20
        // 文字很少时（如 1x 屏上只有一两个字的短行），每个分区只抽一两列几乎碰不到笔画，错开几像素也会「通过」：
        // 在有文字的行上按列加密再核对一次，笔画对不上就否决
        if t.texTotal < minTextured, !texRows.isEmpty {
            var denseXs: [Int] = [], denseYs: [Int] = []
            var x = x0, i = 0
            while x < x0 + span { denseXs.append(x); x += max(2, span / 320) }
            while i < texRows.count { denseYs.append(texRows[i]); i += max(1, texRows.count / 48) }
            let dense = tally(xs: denseXs, ys: denseYs)
            if dense.texTotal >= 8 { t = dense; minTextured = 8 }
        }
        let allTrim = trimmedMean(t.hist, base: allBase, total: t.allTotal, keepPercent: 85)
        if t.texTotal >= minTextured {
            let texTrim = trimmedMean(t.hist, base: texBase, total: t.texTotal, keepPercent: 85)
            let agreeRatio = Double(t.texAgreed) / Double(t.texTotal)
            let exactShare = Double(t.hist[exactBase] + t.hist[exactBase + 1] + t.hist[exactBase + 2] + t.hist[exactBase + 3]) / Double(t.texTotal)
            guard texTrim <= 18.0 && agreeRatio >= 0.66 && allTrim <= 16.0 else { return nil }
            // 逐像素吻合的纹理点不到六成时，只有误差都在 ±1px 以内（亚像素渲染差异）才算数，
            // 否则多半是横向色块边缘碰巧对上；真实位移超出搜索范围时，范围边上的位移常这样蒙混过关
            guard exactShare >= 0.6 || (texTrim <= 6 && agreeRatio >= 0.9) else { return nil }
            let exact = trimmedMean(t.hist, base: exactBase, total: t.texTotal, keepPercent: 95)
            // 只有零星几行文字或边时，±1px 的容差会让色块横边错开一行也「对上」：这时须逐像素吻合
            if (minTextured < 20 || texRows.count < 6) && exact > 6 { return nil }
            return exact
        }
        guard allTrim <= 12.0 else { return nil }
        return Double(t.exactAllSum) / Double(t.allTotal)
    }
}
