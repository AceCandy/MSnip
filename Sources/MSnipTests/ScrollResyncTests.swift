import CoreGraphics
import Foundation
import MSnipCore

/// 渲染包含「左侧 22% 静态目录栏」与「大片段落留白」的奇数宽高视口帧，检验抗侧边栏干扰、防留白误锁与跨屏自愈能力
private func renderSidebarScrollFrame(w: Int, h: Int, scrollY: Int) -> CGImage {
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(
        data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
        space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    ctx.translateBy(x: 0, y: CGFloat(h))
    ctx.scaleBy(x: 1, y: -1)

    let sidebarW = w * 22 / 100
    // 左侧固定目录栏（不随 scrollY 变化）
    ctx.setFillColor(CGColor(srgbRed: 0.12, green: 0.13, blue: 0.16, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: sidebarW, height: h))
    for i in 0..<8 {
        ctx.setFillColor(CGColor(srgbRed: 0.35, green: 0.55, blue: 0.85, alpha: 1))
        ctx.fill(CGRect(x: 8, y: 16 + i * 26, width: max(8, sidebarW - 16), height: 8))
    }

    // 右侧正文：混合纯白段落留白与唯一纹理行
    ctx.setFillColor(CGColor(srgbRed: 0.98, green: 0.98, blue: 0.99, alpha: 1))
    ctx.fill(CGRect(x: sidebarW, y: 0, width: w - sidebarW, height: h))
    for vy in 0..<h {
        let docY = scrollY + vy
        // 每 90px 留出 32px 纯白段落空白，验证不会被误判为固定顶栏/底栏
        if (docY % 90) < 32 { continue }
        let r = CGFloat((docY * 11 + 17) % 180 + 30) / 255.0
        let g = CGFloat((docY * 23 + 53) % 170 + 30) / 255.0
        let b = CGFloat((docY * 37 + 91) % 170 + 30) / 255.0
        let bx = sidebarW + 14 + ((docY / 4) * 31) % max(20, w - sidebarW - 110)
        ctx.setFillColor(CGColor(srgbRed: r, green: g, blue: b, alpha: 1))
        ctx.fill(CGRect(x: bx, y: vy, width: 78, height: 1))
    }
    return ctx.makeImage()!
}

func testScrollStitcherSidebarFastJumpAndRecovery() {
    // 故意采用奇数宽高 (301 × 241)，验证 1:1 物理像素无损拼接
    let w = 301, h = 241
    let stitcher = ScrollStitcher()
    check(stitcher.ingest(frame: renderSidebarScrollFrame(w: w, h: h, scrollY: 0)) == .initialized(widthPx: w, heightPx: h),
          "奇数尺寸长截图首帧初始化应精确保留原尺寸")

    // 大跨度快滚 (+160px，占视口高度 66%) 且含左侧静态侧边栏与空白段落间距
    let stepFast = stitcher.ingest(frame: renderSidebarScrollFrame(w: w, h: h, scrollY: 160))
    check(stepFast == .appended(addedPx: 160, totalHeightPx: h + 160),
          "含静态侧边栏与留白的 66% 大跨度快滚应零误判拼接，实际: \(stepFast)")
    check(stitcher.lockedTopFixed == 0 && stitcher.lockedBottomFixed == 0,
          "纯白段落间距绝不应被误锁为 Sticky 固定栏，实际 top=\(stitcher.lockedTopFixed), bot=\(stitcher.lockedBottomFixed)")

    // 模拟用户按 PageDown 跨整屏跳到 900px（完全无重叠 -> 首次告警）
    let jump = stitcher.ingest(frame: renderSidebarScrollFrame(w: w, h: h, scrollY: 900))
    check(jump == .mismatchLostOverlap, "跨整屏跳跃首次应温和提示 mismatchLostOverlap")

    let before = stitcher.renderFinalImage()
    let missed = stitcher.ingest(frame: renderSidebarScrollFrame(w: w, h: h, scrollY: 948))
    check(missed == .mismatchLostOverlap && equalPixels(before, stitcher.renderFinalImage()),
          "两张失步帧彼此有重叠时，仍应保留断点前的长图")
    let back = stitcher.ingest(frame: renderSidebarScrollFrame(w: w, h: h, scrollY: 208))
    check(back == .appended(addedPx: 48, totalHeightPx: h + 208), "回到有重叠的位置应按实测位移续接，实际 \(back)")
    check(stitcher.undoLastAppend() && equalPixels(before, stitcher.renderFinalImage()), "撤回应回到恢复前最后一次确认的图像")

    checkDeepBackscrollThroughRepeatingRows("固定侧栏及段落留白", height: h) { offset in
        renderSidebarScrollFrame(w: w, h: h, scrollY: offset)
    }
}
