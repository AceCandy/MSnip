/// 两帧共用的地标核对。只读采样结果，所有候选和计数都只在这一次比较内存活。
extension ScrollLandmarks {
    struct Votes {
        var count = 0, center = 0, low = Int.max, high = Int.min, lanes: UInt16 = 0
        @inline(never) mutating func add(_ y: Int, lane: Int, central: Bool) {
            count += 1
            if central { center += 1 }
            low = min(low, y); high = max(high, y); lanes |= 1 << lane
        }
        var distinctive: Bool { count >= 5 && (high - low >= 8 || high - low >= 3 && lanes.nonzeroBitCount >= 2) }
        /// 同一视口中的第二种运动需要横跨四个分区。快甩的小段重叠另行核准。
        func isMotion(_ step: Int, in height: Int) -> Bool {
            count >= height / 2 && step != 0 && lanes.nonzeroBitCount >= 4 && abs(step) * 3 < height * 2
        }

        var foreground: Bool { count >= 20 && lanes.nonzeroBitCount >= 2 && high - low >= 8 }
    }

    struct Coverage {
        var agree = 0, contrary = 0
        var centerAgree = 0, centerContrary = 0
        var currentContrary = 0, priorContrary = 0
        var firstCenterMatch = Int.max, lastCenterMatch = 0
        var supportedLanes: UInt16 = 0

        var centerLanes: Int { (supportedLanes & 0x0ff0).nonzeroBitCount }
        var coherent: Bool { agree >= max(32, contrary * 9) && centerLanes >= 2 }

        func verified(by votes: Votes, overlap: Int) -> Bool {
            // 重复段落可能零星对齐。重叠区平均每行不足一个唯一地标且干扰较多时，
            // 至少要有中央两列或全幅三列以相符笔画为主。地标密集时仍须核对整段和中央的笔画。
            if votes.count < overlap, agree < 2 * contrary, centerLanes < 2, supportedLanes.nonzeroBitCount < 3 { return false }
            guard agree >= 4, agree * 4 >= contrary, agree >= contrary || votes.count * 4 >= agree else { return false }
            if centerAgree + centerContrary >= 12 {
                return centerAgree >= 4 && centerAgree * 3 >= centerContrary * 2
            }
            return agree * 3 >= contrary * 2
        }
    }

    /// 在整个有效重叠区检查笔画。原地不动的纹理（侧栏、盖在正文上的按钮）在任一帧挡住
    /// 对应位置时都不能作证。留白也不作证，字对空白或不相符的字都记为反证。
    func coverage(at dy: Int, from ref: ScrollLandmarks, body: Range<Int>, ignoring bands: UInt16, fullColor: Bool = false) -> Coverage {
        var result = Coverage()
        let pairs = ScrollOverlapVerifier.overlappingRows(body, dy: dy).dropLast()
        guard !pairs.isEmpty else { return result }
        for lane in 0..<Self.lanes where bands & (1 << lane) == 0 {
            let mid = (4..<12).contains(lane), base = lane * height
            // 两个分屏可以各自滚动。比较位移冲突时保留两侧的证据，原色复核仍只用中央正文。
            let includeSide = !mid && !fullColor
            let priorAgree = includeSide ? result.agree : result.centerAgree
            let priorContrary = includeSide ? result.contrary : result.centerContrary
            for y in pairs {
                let i = base + y, j = i + dy
                let a = ref.samples[j], b = samples[i], an = ref.samples[j + 1], bn = samples[i + 1]
                let variedA = a.changesShape(to: an), variedB = b.changesShape(to: bn)
                guard variedA || variedB else { continue }
                if dy != 0 {
                    if variedA && a.matches(samples[j]) && an.matches(samples[j + 1]) { continue }
                    if variedB && b.matches(ref.samples[i]) && bn.matches(ref.samples[i + 1]) { continue }
                }
                let interior = min(y, y + dy) >= height / 8 && max(y, y + dy) < height * 7 / 8
                let central = mid && (fullColor || interior)
                let sameColors = a.rgb == b.rgb && an.rgb == bn.rgb
                let sameEdges = !fullColor && a.edges == b.edges && an.edges == bn.edges
                // 两行笔画都一样、只有底色不同，无法分辨竖直相位（尤其是 2× 的双行）。
                if !sameColors && sameEdges && a.edges == an.edges { continue }
                if sameColors || sameEdges {
                    result.agree += 1
                    if central {
                        result.centerAgree += 1
                        result.firstCenterMatch = min(result.firstCenterMatch, y)
                        result.lastCenterMatch = max(result.lastCenterMatch, y)
                    }
                } else {
                    result.contrary += 1
                    if central {
                        result.centerContrary += 1
                        if fullColor {
                            let middle = (height / 8)..<(height * 7 / 8)
                            if middle.contains(y) { result.currentContrary += 1 }
                            if middle.contains(y + dy) { result.priorContrary += 1 }
                        }
                    }
                }
            }
            let agree = (includeSide ? result.agree : result.centerAgree) - priorAgree
            let contrary = (includeSide ? result.contrary : result.centerContrary) - priorContrary
            if agree >= Self.span && (fullColor ? contrary == 0 : agree >= 2 * contrary) {
                result.supportedLanes |= 1 << lane
            }
        }
        return result
    }

    @inline(never) func sameRowPair(at i: Int, in ref: ScrollLandmarks, at j: Int) -> Bool {
        samples[i].matches(ref.samples[j]) && samples[i + 1].matches(ref.samples[j + 1])
    }

    /// 正负位移对称。每个候选先要有两帧里都唯一的多行地标，再核验其余正文。
    /// 位移只落在重叠区域的正负行数内。按位移计数，避免为每个地标查一遍散列表。
    func displacementVotes(from ref: ScrollLandmarks, rows: Range<Int>, ignoring bands: UInt16) -> [Votes] {
        let zeroIndex = rows.count - 1
        var votes = [Votes](repeating: Votes(), count: 2 * zeroIndex + 1)
        for (key, y) in unique where y >= rows.lowerBound && y + Self.span < rows.upperBound {
            let lane = key & 15
            guard bands & (1 << lane) == 0, let old = ref.unique[key], old >= rows.lowerBound,
                  old + Self.span < rows.upperBound else { continue }
            let mid = (4..<12).contains(lane) && min(old, y) >= height / 8 && max(old, y) < height * 7 / 8
            votes[zeroIndex + old - y].add(y, lane: lane, central: mid)
        }
        return votes
    }

    /// 地标只取第 0、1、3、6 行。用原色作证时，还要分别核对跳过的三行。
    @inline(never) private func colorMatches(from ref: ScrollLandmarks, rows: Range<Int>, ignoring bands: UInt16,
                              step: Int? = nil, visit: (Int, Int, Int) -> Void) {
        for (key, y) in unique where key & 16 == 0 && y >= rows.lowerBound && y + Self.span < rows.upperBound {
            let lane = key & 15
            guard bands & (1 << lane) == 0, let old = ref.unique[key], old >= rows.lowerBound,
                  old + Self.span < rows.upperBound, step == nil || old - y == step else { continue }
            let i = lane * height + y, j = lane * height + old
            guard samples[i + 2].rgb == ref.samples[j + 2].rgb && samples[i + 4].rgb == ref.samples[j + 4].rgb &&
                  samples[i + 5].rgb == ref.samples[j + 5].rgb else { continue }
            visit(key, y, old)
        }
    }

    /// 整行被动画打断时，只用各自唯一且离开原位的彩色笔画提议位移，后续还要核对版面。
    func foregroundVotes(from ref: ScrollLandmarks, rows: Range<Int>, ignoring bands: UInt16) -> [Votes] {
        var result = [Votes](repeating: Votes(), count: rows.count / 3 + 1)
        colorMatches(from: ref, rows: rows, ignoring: bands) { key, y, old in
            let lane = key & 15, i = lane * height + y, step = old - y
            guard step >= 12, step < result.count, samples[i].rgb != samples[i + 1].rgb,
                  !sameRowPair(at: i, in: ref, at: i) else { return }
            result[step].add(y, lane: lane, central: false)
        }
        return result
    }

    /// 动效会盖掉中央轮廓。重用位移候选，以两帧各自唯一的原色地标核对外围正文。
    /// 还要对上生成地标时未用的第 2、4、5 行，且匹配分布在重叠区的多个行段和列区。
    func distributedColor(at dy: Int, votes: Votes, from ref: ScrollLandmarks,
                                  rows: Range<Int>, ignoring bands: UInt16) -> Bool {
        let overlap = rows.count - abs(dy), required = max(6, (~bands).nonzeroBitCount / 2)
        guard votes.count >= 8 * required, votes.lanes.nonzeroBitCount >= required, votes.high - votes.low >= overlap / 2 else { return false }
        var lanes = [Votes](repeating: Votes(), count: Self.lanes), matched = Votes()
        var quarters = [Votes](repeating: Votes(), count: 4)
        colorMatches(from: ref, rows: rows, ignoring: bands, step: dy) { key, y, _ in
            let lane = key & 15
            lanes[lane].add(y, lane: lane, central: false)
            quarters[lane / 4].add(y, lane: lane, central: false)
            matched.add(y, lane: lane, central: false)
        }
        guard matched.count >= overlap, matched.high - matched.low >= overlap / 2 else { return false }
        var support: UInt16 = 0
        for (lane, v) in lanes.enumerated() where v.count >= 8 && v.high - v.low >= overlap / 8 { support |= 1 << lane }
        return support.nonzeroBitCount >= required && (support & 0x0ff0).nonzeroBitCount >= 4
            || votes.center > 0 && quarters.allSatisfy { $0.count >= 8 && $0.lanes.nonzeroBitCount >= 2 && $0.high - $0.low >= 4 * Self.span }
    }

    /// 从动效期间的缓存帧重新定位。共享笔画须在停顿前后保持原位，再随下一步滚动。
    /// 局部笔画不足时，另要求原帧与缓存帧在多列显示完全相同的图框边界。
    func confirmsRepaint(from ref: ScrollLandmarks, via still: ScrollLandmarks, dy: Int, rows: Range<Int>,
                         ignoring bands: UInt16, sameBounds: () -> Bool) -> Bool {
        let overlap = ScrollOverlapVerifier.overlappingRows(rows, dy: dy)
        var upper = Votes(), lower = Votes(), all = Votes()
        colorMatches(from: ref, rows: rows, ignoring: bands, step: dy) { key, y, old in
            let lane = key & 15, i = lane * height + y
            guard still.unique[key] == old, samples[i].rgb != samples[i + 1].rgb,
                  !sameRowPair(at: i, in: ref, at: i) else { return }
            all.add(y, lane: lane, central: false)
            if y < overlap.lowerBound + overlap.count / 3 { upper.add(y, lane: lane, central: false) }
            if y >= overlap.upperBound - overlap.count / 3 { lower.add(y, lane: lane, central: false) }
        }
        if all.count >= overlap.count / 2, all.lanes.nonzeroBitCount >= 12, (all.high - all.low) * 3 >= overlap.count { return true }
        if all.lanes.nonzeroBitCount >= 4, abs(dy) >= 12, sameBounds() { return true }
        let lanes = upper.lanes | lower.lanes
        return upper.distinctive && lower.distinctive && min(upper.count, lower.count) >= 24
            && min(upper.lanes.nonzeroBitCount, lower.lanes.nonzeroBitCount) >= 2
            && (lanes & 0x00ff).nonzeroBitCount >= 2 && (lanes & 0xff00).nonzeroBitCount >= 2
            && (lanes.nonzeroBitCount >= 12 && (upper.lanes & lower.lanes).nonzeroBitCount >= 6
                || coherentMotion(from: still, dy: dy, rows: rows, ignoring: bands))
    }

    /// 分段比连续拼接更保守。要求重叠区的大部分正文笔画都按同一个位移移动。
    func coherentMotion(from ref: ScrollLandmarks, dy: Int, rows: Range<Int>, ignoring bands: UInt16) -> Bool {
        coverage(at: dy, from: ref, body: rows, ignoring: bands).coherent
    }

    /// 至少半屏重叠。整段和中央都存在大量相反笔画时才算反证。空白和零星变化不作数。
    func contradicts(_ ref: ScrollLandmarks, dy: Int, body: Range<Int>, ignoring bands: UInt16) -> Bool {
        guard abs(dy) <= body.count / 2 else { return false }
        let c = coverage(at: dy, from: ref, body: body, ignoring: bands)
        return c.contrary >= max(64, c.agree * 5) && c.centerContrary >= max(32, c.centerAgree * 5)
    }
}
