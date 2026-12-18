import CoreGraphics
import Foundation

/// 全局复用色彩空间，避免高频渲染/采样路径重复查找 sRGB 并减少跨文件静态初始化开销
public enum ColorSpaces {
    public static let sRGB: CGColorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    public static func rgbOrSRGB(of image: CGImage) -> CGColorSpace {
        if let cs = image.colorSpace, cs.model == .rgb { return cs }
        return sRGB
    }
}

/// 八向缩放控制柄（用于选区与矩形/椭圆类标注对象）
public enum ResizeHandle: CaseIterable, Sendable {
    case topLeft, top, topRight
    case right, bottomRight, bottom
    case bottomLeft, left

    /// 计算包围盒上对应控制柄的中心坐标（左上角为原点的坐标系）；指定 `cornerRadius > 0` 时四角控制柄自动贴合圆角 45° 弧线
    public func point(in rect: CGRect, cornerRadius: CGFloat = 0) -> CGPoint {
        let r = cornerRadius > 0.5 ? min(cornerRadius, min(rect.width, rect.height) * 0.5) : 0
        let inset = r > 0.5 ? r * (1.0 - sqrt(0.5)) : 0
        switch self {
        case .topLeft:     return CGPoint(x: rect.minX + inset, y: rect.minY + inset)
        case .top:         return CGPoint(x: rect.midX, y: rect.minY)
        case .topRight:    return CGPoint(x: rect.maxX - inset, y: rect.minY + inset)
        case .right:       return CGPoint(x: rect.maxX, y: rect.midY)
        case .bottomRight: return CGPoint(x: rect.maxX - inset, y: rect.maxY - inset)
        case .bottom:      return CGPoint(x: rect.midX, y: rect.maxY)
        case .bottomLeft:  return CGPoint(x: rect.minX + inset, y: rect.maxY - inset)
        case .left:        return CGPoint(x: rect.minX, y: rect.midY)
        }
    }

    /// 根据拖拽增量更新矩形，自动处理反向翻转并支持最小尺寸与 Shift 等比缩放约束
    public func resizedRect(
        from initial: CGRect,
        delta: CGPoint,
        minSize: CGFloat = 4,
        preserveAspect: Bool = false
    ) -> CGRect {
        if preserveAspect, initial.width >= 1, initial.height >= 1 {
            let ratio = initial.width / initial.height
            switch self {
            case .topLeft, .topRight, .bottomRight, .bottomLeft:
                let anchorX = (self == .topLeft || self == .bottomLeft) ? initial.maxX : initial.minX
                let anchorY = (self == .topLeft || self == .topRight) ? initial.maxY : initial.minY
                let dirX: CGFloat = (self == .topLeft || self == .bottomLeft) ? -1 : 1
                let dirY: CGFloat = (self == .topLeft || self == .topRight) ? -1 : 1
                let rawW = max(minSize, initial.width + delta.x * dirX)
                let rawH = max(minSize, initial.height + delta.y * dirY)
                let scale = max(rawW / initial.width, rawH / initial.height)
                let w = max(minSize, initial.width * scale)
                let h = max(minSize, w / ratio)
                let x = (dirX < 0) ? (anchorX - w) : anchorX
                let y = (dirY < 0) ? (anchorY - h) : anchorY
                return CGRect(x: x, y: y, width: w, height: h)
            default: break
            }
        }
        var left = initial.minX
        var right = initial.maxX
        var top = initial.minY
        var bottom = initial.maxY

        switch self {
        case .topLeft:
            left += delta.x; top += delta.y
        case .top:
            top += delta.y
        case .topRight:
            right += delta.x; top += delta.y
        case .right:
            right += delta.x
        case .bottomRight:
            right += delta.x; bottom += delta.y
        case .bottom:
            bottom += delta.y
        case .bottomLeft:
            left += delta.x; bottom += delta.y
        case .left:
            left += delta.x
        }

        let x0 = min(left, right)
        let x1 = max(left, right)
        let y0 = min(top, bottom)
        let y1 = max(top, bottom)
        return CGRect(
            x: x0,
            y: y0,
            width: max(minSize, x1 - x0),
            height: max(minSize, y1 - y0)
        )
    }
}

/// 纯几何工具函数集（无平台窗口依赖）
public enum Geometry {
    /// 由任意对角两点构造标准化非负宽高矩形
    public static func normalizedRect(from a: CGPoint, to b: CGPoint) -> CGRect {
        CGRect(
            x: min(a.x, b.x),
            y: min(a.y, b.y),
            width: abs(b.x - a.x),
            height: abs(b.y - a.y)
        )
    }

    /// Shift 键等比正方形/正圆终点约束（以 `start` 为锚点）
    public static func squareConstrainedEnd(from start: CGPoint, to current: CGPoint) -> CGPoint {
        let dx = current.x - start.x
        let dy = current.y - start.y
        let side = max(abs(dx), abs(dy))
        let sx: CGFloat = dx >= 0 ? 1 : -1
        let sy: CGFloat = dy >= 0 ? 1 : -1
        return CGPoint(x: start.x + sx * side, y: start.y + sy * side)
    }

    /// Shift 键 45° 倍数方向吸附（用于直线与箭头）
    public static func angleSnappedEnd(from start: CGPoint, to current: CGPoint) -> CGPoint {
        let dx = current.x - start.x
        let dy = current.y - start.y
        let len = hypot(dx, dy)
        guard len > 0.001 else { return current }
        let angle = atan2(dy, dx)
        let step = CGFloat.pi / 4.0
        let snapped = round(angle / step) * step
        return CGPoint(
            x: start.x + cos(snapped) * len,
            y: start.y + sin(snapped) * len
        )
    }

    /// 将矩形钳制在边界矩形内部（尽量保持宽高不变）
    public static func clampRect(_ rect: CGRect, within bounds: CGRect) -> CGRect {
        var r = rect
        r.size.width = min(r.width, bounds.width)
        r.size.height = min(r.height, bounds.height)
        r.origin.x = min(max(r.origin.x, bounds.minX), bounds.maxX - r.width)
        r.origin.y = min(max(r.origin.y, bounds.minY), bounds.maxY - r.height)
        return r
    }

    /// 内容按比例缩放后居中放进容器时所占的区域，用相对容器的单位坐标（0–1）表示。
    /// `allowUpscale = false` 时内容最多按原尺寸显示（对应 NSImageView 的 scaleProportionallyDown）；
    /// 任一尺寸为 0 时返回整块。居中摆放上下（左右）对称，所以结果与坐标原点在上还是在下无关。
    public static func aspectFitUnitRect(content: CGSize, container: CGSize, allowUpscale: Bool = true) -> CGRect {
        let full = CGRect(x: 0, y: 0, width: 1, height: 1)
        guard content.width > 0, content.height > 0, container.width > 0, container.height > 0 else { return full }
        var scale = min(container.width / content.width, container.height / content.height)
        if !allowUpscale { scale = min(scale, 1) }
        let w = min(1, content.width * scale / container.width)
        let h = min(1, content.height * scale / container.height)
        return CGRect(x: (1 - w) / 2, y: (1 - h) / 2, width: w, height: h)
    }

    /// 命中检测：判断点 `p` 是否落在给定矩形（含圆角弧线位置）的八向控制柄上
    public static func hitHandle(at p: CGPoint, in rect: CGRect, tolerance: CGFloat = 7, cornerRadius: CGFloat = 0) -> ResizeHandle? {
        for handle in ResizeHandle.allCases {
            let c = handle.point(in: rect, cornerRadius: cornerRadius)
            if hypot(p.x - c.x, p.y - c.y) <= tolerance {
                return handle
            }
        }
        return nil
    }

    /// 点 `p` 到线段 `a -> b` 的最短欧氏距离
    public static func distanceToSegment(point p: CGPoint, a: CGPoint, b: CGPoint) -> CGFloat {
        let vx = b.x - a.x
        let vy = b.y - a.y
        let lenSq = vx * vx + vy * vy
        guard lenSq > 1e-6 else {
            return hypot(p.x - a.x, p.y - a.y)
        }
        let t = max(0, min(1, ((p.x - a.x) * vx + (p.y - a.y) * vy) / lenSq))
        let projX = a.x + t * vx
        let projY = a.y + t * vy
        return hypot(p.x - projX, p.y - projY)
    }

    /// 点到折线点列的最短距离
    public static func distanceToPolyline(point p: CGPoint, points: [CGPoint]) -> CGFloat {
        guard let first = points.first else { return .infinity }
        if points.count == 1 {
            return hypot(p.x - first.x, p.y - first.y)
        }
        var best = CGFloat.infinity
        for i in 0..<(points.count - 1) {
            best = min(best, distanceToSegment(point: p, a: points[i], b: points[i + 1]))
        }
        return best
    }

    /// 椭圆轮廓或内部命中检测
    public static func hitEllipse(point p: CGPoint, in rect: CGRect, filled: Bool, tolerance: CGFloat) -> Bool {
        let rx = rect.width * 0.5
        let ry = rect.height * 0.5
        guard rx > 1, ry > 1 else { return false }
        let dx = p.x - rect.midX
        let dy = p.y - rect.midY
        if filled {
            let norm = (dx * dx) / ((rx + tolerance) * (rx + tolerance))
                + (dy * dy) / ((ry + tolerance) * (ry + tolerance))
            return norm <= 1.0
        }
        let outerRx = rx + tolerance
        let outerRy = ry + tolerance
        let innerRx = max(0.1, rx - tolerance)
        let innerRy = max(0.1, ry - tolerance)
        let outerVal = (dx * dx) / (outerRx * outerRx) + (dy * dy) / (outerRy * outerRy)
        let innerVal = (dx * dx) / (innerRx * innerRx) + (dy * dy) / (innerRy * innerRy)
        return outerVal <= 1.0 && innerVal >= 1.0
    }

    /// 计算箭头头部三角形顶点与缩短后的箭杆终点（防止粗线穿出箭尖）
    public static func arrowGeometry(
        from: CGPoint,
        to: CGPoint,
        lineWidth: CGFloat
    ) -> (shaftEnd: CGPoint, headPoints: [CGPoint])? {
        let dx = to.x - from.x
        let dy = to.y - from.y
        let totalLen = hypot(dx, dy)
        guard totalLen >= 1.0 else { return nil }

        let ux = dx / totalLen
        let uy = dy / totalLen
        let headLen = min(totalLen, max(12.0, lineWidth * 4.2))
        let halfWing = headLen * 0.46

        let base = CGPoint(x: to.x - ux * headLen, y: to.y - uy * headLen)
        let px = -uy
        let py = ux
        let leftWing = CGPoint(x: base.x + px * halfWing, y: base.y + py * halfWing)
        let rightWing = CGPoint(x: base.x - px * halfWing, y: base.y - py * halfWing)
        // 箭杆深入箭头底边内部 1.5pt 消除接缝，且绝不穿透箭尖
        let shaftDepth = min(headLen * 0.5, max(1.0, lineWidth * 0.4))
        let shaftEnd = CGPoint(x: base.x + ux * shaftDepth, y: base.y + uy * shaftDepth)
        return (shaftEnd, [to, leftWing, rightWing])
    }

    /// 计算选区尺寸/切层提示胶囊的最佳原点（左上角坐标系）：
    /// 1. 优先放在选区外侧四边（上左 → 上右 → 下左 → 下右 → 右上 → 右下 → 左上 → 左下），
    ///    贴顶小矩形自动落到下方或侧边，绝不盖住小矩形内部内容；
    /// 2. 避开已显示的悬浮工具栏 / 侧边按钮及刘海屏顶部安全区；
    /// 3. 仅当四边外部全部放不下（接近全屏的大选区）时才退回选区内部四角。
    public static func hudPillOrigin(
        pillSize: CGSize,
        anchor: CGRect,
        containerBounds: CGRect,
        avoidRects: [CGRect] = [],
        topMargin: CGFloat = 8,
        margin: CGFloat = 8,
        gap: CGFloat = 7
    ) -> CGPoint {
        let w = pillSize.width, h = pillSize.height
        let minTop = max(margin, topMargin)
        let maxX = max(margin, containerBounds.width - w - margin)
        let maxY = max(minTop, containerBounds.height - h - margin)
        let clampX: (CGFloat) -> CGFloat = { round(min(max(margin, $0), maxX)) }
        let clampY: (CGFloat) -> CGFloat = { round(min(max(minTop, $0), maxY)) }

        var candidates: [CGPoint] = []
        candidates.reserveCapacity(8)
        let topY = round(anchor.minY - gap - h)
        if topY >= minTop {
            let lx = clampX(anchor.minX), rx = clampX(anchor.maxX - w)
            candidates.append(CGPoint(x: lx, y: topY))
            if abs(rx - lx) >= 4 { candidates.append(CGPoint(x: rx, y: topY)) }
        }
        let botY = round(anchor.maxY + gap)
        if botY + h <= containerBounds.height - margin {
            let lx = clampX(anchor.minX), rx = clampX(anchor.maxX - w)
            candidates.append(CGPoint(x: lx, y: botY))
            if abs(rx - lx) >= 4 { candidates.append(CGPoint(x: rx, y: botY)) }
        }
        let rightX = round(anchor.maxX + gap)
        if rightX + w <= containerBounds.width - margin {
            let ty = clampY(anchor.minY), by = clampY(anchor.maxY - h)
            candidates.append(CGPoint(x: rightX, y: ty))
            if abs(by - ty) >= 4 { candidates.append(CGPoint(x: rightX, y: by)) }
        }
        let leftX = round(anchor.minX - gap - w)
        if leftX >= margin {
            let ty = clampY(anchor.minY), by = clampY(anchor.maxY - h)
            candidates.append(CGPoint(x: leftX, y: ty))
            if abs(by - ty) >= 4 { candidates.append(CGPoint(x: leftX, y: by)) }
        }
        // 仅当四边外部全放不下（接近全屏）时才退回选区内部四角
        if candidates.isEmpty {
            let inL = clampX(anchor.minX + margin), inR = clampX(anchor.maxX - w - margin)
            let inT = clampY(anchor.minY + margin), inB = clampY(anchor.maxY - h - margin)
            candidates = [CGPoint(x: inL, y: inT), CGPoint(x: inR, y: inT), CGPoint(x: inL, y: inB), CGPoint(x: inR, y: inB)]
        }

        var best = candidates[0]
        var bestOverlap: CGFloat = .greatestFiniteMagnitude
        for pt in candidates {
            let rect = CGRect(origin: pt, size: pillSize)
            var overlap: CGFloat = 0
            for av in avoidRects {
                let inter = rect.intersection(av.insetBy(dx: -4, dy: -4))
                if !inter.isNull { overlap += inter.width * inter.height }
            }
            if overlap == 0 { return pt }
            if overlap < bestOverlap { bestOverlap = overlap; best = pt }
        }
        return best
    }
}

// MARK: - 像素级智能卡尺测量

/// 像素卡尺四向自动测距结果（物理像素坐标，左上角原点）
public struct PixelCaliperResult: Equatable, Sendable {
    public let originX: Int
    public let originY: Int
    /// 左/右/上/下四个方向上距离最近色差边界的内侧终点像素坐标（含自身）
    public let leftPx: Int
    public let rightPx: Int
    public let topPx: Int
    public let bottomPx: Int
    public let hitLeft: Bool
    public let hitRight: Bool
    public let hitTop: Bool
    public let hitBottom: Bool

    /// 水平内侧净宽（像素）
    public var widthPx: Int { max(1, rightPx - leftPx + 1) }
    /// 垂直内侧净高（像素）
    public var heightPx: Int { max(1, bottomPx - topPx + 1) }

    /// 当前卡尺测得的完整物理像素矩形
    public var pixelRect: CGRect {
        CGRect(x: leftPx, y: topPx, width: widthPx, height: heightPx)
    }
}

/// 零依赖纯原生四向像素卡尺测距算法（类似 Shottr：从光标中心向四向发射射线，遇色差边界即停）
public enum PixelCaliper {
    /// 从物理像素 `(px, py)` 向左、右、上、下扫描，返回精确到 1px 的净间距测量结果
    public static func measure(
        atX px: Int,
        y py: Int,
        in sampler: PixelSampler,
        originThreshold: Int = 26,
        stepThreshold: Int = 22
    ) -> PixelCaliperResult? {
        let w = sampler.width
        let h = sampler.height
        guard w >= 2, h >= 2 else { return nil }
        let cx = min(max(0, px), w - 1)
        let cy = min(max(0, py), h - 1)
        let (r0, g0, b0) = sampler.sampleRGB(px: cx, py: cy)

        func cast(dx: Int, dy: Int) -> (endCoord: Int, hitEdge: Bool) {
            var x = cx
            var y = cy
            var prevR = r0
            var prevG = g0
            var prevB = b0

            while true {
                let nx = x + dx
                let ny = y + dy
                if nx < 0 || nx >= w || ny < 0 || ny >= h {
                    return (dx != 0 ? x : y, false)
                }
                let (r, g, b) = sampler.sampleRGB(px: nx, py: ny)
                let diffOrigin = abs(r - r0) + abs(g - g0) + abs(b - b0)
                let diffStep = abs(r - prevR) + abs(g - prevG) + abs(b - prevB)
                if diffOrigin >= originThreshold || diffStep >= stepThreshold {
                    return (dx != 0 ? x : y, true)
                }
                x = nx
                y = ny
                prevR = r
                prevG = g
                prevB = b
            }
        }

        let left = cast(dx: -1, dy: 0)
        let right = cast(dx: 1, dy: 0)
        let top = cast(dx: 0, dy: -1)
        let bottom = cast(dx: 0, dy: 1)

        return PixelCaliperResult(
            originX: cx,
            originY: cy,
            leftPx: left.endCoord,
            rightPx: right.endCoord,
            topPx: top.endCoord,
            bottomPx: bottom.endCoord,
            hitLeft: left.hitEdge,
            hitRight: right.hitEdge,
            hitTop: top.hitEdge,
            hitBottom: bottom.hitEdge
        )
    }
}

// MARK: - 高 DPI 像素安全采样器

/// 安全高性能底图像素采样器：
/// - 标准 8-bit 32bpp RGB 位图走零拷贝 `CFData` 指针直读（带严格长度边界保护）；
/// - 8-bit 灰度、24-bit 无透明通道、16-bit/浮点 HDR 或索引色位图自动一次性栅格化为紧凑 8-bit RGBA 缓冲，彻底杜绝越界崩溃与通道错位。
public final class PixelSampler: @unchecked Sendable {
    public let cgImage: CGImage
    public let samplingColorSpace: CGColorSpace
    public let width: Int
    public let height: Int
    private let bytesPerRow: Int
    private let bytesPerPixel: Int
    private let rIdx: Int
    private let gIdx: Int
    private let bIdx: Int
    private let data: CFData?
    private let ownedPtr: UnsafeMutablePointer<UInt8>?
    private let ptr: UnsafePointer<UInt8>?
    private let byteLength: Int

    deinit { ownedPtr?.deallocate() }

    public init(cgImage: CGImage) {
        self.cgImage = cgImage
        let w = cgImage.width, h = cgImage.height
        self.width = w
        self.height = h

        let info = cgImage.bitmapInfo
        let byteOrder = info.rawValue & CGBitmapInfo.byteOrderMask.rawValue
        let isFloat = info.contains(.floatComponents)
        let canDirectRead = w > 0 && h > 0
            && cgImage.bitsPerComponent == 8
            && cgImage.bitsPerPixel == 32
            && !isFloat
            && cgImage.colorSpace?.model == .rgb
            && cgImage.bytesPerRow >= w * 4

        if canDirectRead,
           let cfData = cgImage.dataProvider?.data,
           CFDataGetLength(cfData) >= (h - 1) * cgImage.bytesPerRow + w * 4 {
            let directCS = (cgImage.colorSpace?.model == .rgb && cgImage.colorSpace?.supportsOutput == true)
                ? cgImage.colorSpace! : ColorSpaces.sRGB
            self.samplingColorSpace = directCS
            self.bytesPerRow = cgImage.bytesPerRow
            self.bytesPerPixel = 4
            let isLittle32 = (byteOrder == CGBitmapInfo.byteOrder32Little.rawValue)
            let alpha = CGImageAlphaInfo(rawValue: info.rawValue & CGBitmapInfo.alphaInfoMask.rawValue)
            let alphaFirst = (alpha == .premultipliedFirst || alpha == .first || alpha == .noneSkipFirst)
            if isLittle32 {
                if alphaFirst { self.bIdx = 0; self.gIdx = 1; self.rIdx = 2 }
                else          { self.bIdx = 1; self.gIdx = 2; self.rIdx = 3 }
            } else {
                if alphaFirst { self.rIdx = 1; self.gIdx = 2; self.bIdx = 3 }
                else          { self.rIdx = 0; self.gIdx = 1; self.bIdx = 2 }
            }
            self.data = cfData
            self.ownedPtr = nil
            self.ptr = CFDataGetBytePtr(cfData)
            self.byteLength = CFDataGetLength(cfData)
            return
        }

        // 非 32bpp 8-bit RGB（如扫描灰度图、24-bit JPEG、16-bit/HDR PNG）：安全转栅格为标准 8-bit sRGB RGBA
        let cs = ColorSpaces.sRGB
        self.samplingColorSpace = cs
        self.data = nil
        self.bytesPerPixel = 4
        self.rIdx = 0; self.gIdx = 1; self.bIdx = 2
        guard w > 0, h > 0 else {
            self.bytesPerRow = 0; self.ownedPtr = nil; self.ptr = nil; self.byteLength = 0
            return
        }
        let bpr = w * 4
        let totalBytes = h * bpr
        let rawPtr = UnsafeMutablePointer<UInt8>.allocate(capacity: totalBytes)
        rawPtr.initialize(repeating: 128, count: totalBytes)
        if let ctx = CGContext(
            data: rawPtr, width: w, height: h, bitsPerComponent: 8, bytesPerRow: bpr,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) {
            ctx.interpolationQuality = .none
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        self.bytesPerRow = bpr
        self.byteLength = totalBytes
        self.ownedPtr = rawPtr
        self.ptr = UnsafePointer(rawPtr)
    }

    /// 零分配安全读取物理像素 `(px, py)`（左上角为原点）的 RGB 分量 (0...255)
    // 让优化器按调用点决定是否内联，避免在每个取色位置重复展开边界检查。
    public func sampleRGB(px: Int, py: Int) -> (Int, Int, Int) {
        guard let ptr, width > 0, height > 0 else { return (128, 128, 128) }
        let cx = min(max(0, px), width - 1)
        let cy = min(max(0, py), height - 1)
        let offset = cy * bytesPerRow + cx * bytesPerPixel
        guard offset >= 0, offset + 3 < byteLength else { return (128, 128, 128) }
        return (Int(ptr[offset + rIdx]), Int(ptr[offset + gIdx]), Int(ptr[offset + bIdx]))
    }

    /// 按物理像素坐标 `(px, py)`（左上角为原点）读取与缓冲字节完全匹配色域的 `CGColor`
    public func sampleColor(px: Int, py: Int) -> CGColor {
        let (r, g, b) = sampleRGB(px: px, py: py)
        if let c = CGColor(colorSpace: samplingColorSpace, components: [CGFloat(r) / 255.0, CGFloat(g) / 255.0, CGFloat(b) / 255.0, 1.0]) {
            return c
        }
        return CGColor(srgbRed: CGFloat(r) / 255.0, green: CGFloat(g) / 255.0, blue: CGFloat(b) / 255.0, alpha: 1.0)
    }
}

/// 多屏结果窗 / 浮窗的落位几何计算：始终落在目标活跃屏幕上；
/// 仅当记忆位置本就在该屏幕内时恢复原坐标，跨屏后保留用户习惯尺寸并居中到当前屏幕。
public enum WindowPlacementGeometry {
    public static func resolveFrame(
        saved: CGRect?,
        defaultSize: CGSize,
        minSize: CGSize,
        targetVisibleFrame vf: CGRect
    ) -> CGRect {
        if let saved, saved.width >= minSize.width, saved.height >= minSize.height {
            let w = min(saved.width, vf.width)
            let h = min(saved.height, vf.height)
            let inter = vf.intersection(saved)
            let onTarget = !inter.isNull && inter.width >= min(120, w * 0.5) && inter.height >= min(80, h * 0.5)
            if onTarget {
                let x = min(max(vf.minX, saved.origin.x), vf.maxX - w)
                let y = min(max(vf.minY, saved.origin.y), vf.maxY - h)
                return CGRect(x: x, y: y, width: w, height: h).integral
            }
            return CGRect(x: round(vf.midX - w * 0.5), y: round(vf.midY - h * 0.5), width: w, height: h).integral
        }
        let w = min(defaultSize.width, vf.width)
        let h = min(defaultSize.height, vf.height)
        return CGRect(x: round(vf.midX - w * 0.5), y: round(vf.midY - h * 0.5), width: w, height: h).integral
    }

    /// 窗口已打开但停在另一块屏幕上时，返回移至当前目标屏居中的新矩形（保留尺寸）；已在该屏则返回 nil
    public static func repositionVisibleFrame(_ current: CGRect, onto vf: CGRect) -> CGRect? {
        let inter = vf.intersection(current)
        if !inter.isNull && inter.width >= min(120, current.width * 0.5) && inter.height >= min(80, current.height * 0.5) {
            return nil
        }
        let w = min(current.width, vf.width)
        let h = min(current.height, vf.height)
        return CGRect(x: round(vf.midX - w * 0.5), y: round(vf.midY - h * 0.5), width: w, height: h).integral
    }

    /// 弹性高度浮窗的「固定位置」落位：同屏有记忆时锁住顶边 (`maxY`) 与左缘，避免短词/长段切换时上下漂移；
    /// 首次打开或跨屏时保留习惯宽度并在目标屏视觉偏中央落位（向下延展后仍居中）。
    public static func resolveTopAnchoredFrame(
        saved: CGRect?,
        defaultSize: CGSize,
        minSize: CGSize,
        targetVisibleFrame vf: CGRect
    ) -> CGRect {
        let maxW = max(minSize.width, vf.width - 24)
        let maxH = max(minSize.height, vf.height - 24)
        let h = min(max(minSize.height, defaultSize.height), maxH)
        if let saved, saved.width >= minSize.width, saved.height >= minSize.height {
            let w = min(max(minSize.width, saved.width), maxW)
            let inter = vf.intersection(saved)
            let onTarget = !inter.isNull && inter.width >= min(120, saved.width * 0.5) && inter.height >= min(80, saved.height * 0.5)
            if onTarget {
                let x = min(max(vf.minX + 12, saved.origin.x), max(vf.minX + 12, vf.maxX - w - 12))
                let minTopY = vf.minY + h + 12
                let maxTopY = max(minTopY, vf.maxY - 12)
                let topY = min(max(minTopY, saved.maxY), maxTopY)
                return CGRect(x: x, y: topY - h, width: w, height: h).integral
            }
            return centeredTopBiasedFrame(width: w, height: h, in: vf)
        }
        let w = min(max(minSize.width, defaultSize.width), maxW)
        return centeredTopBiasedFrame(width: w, height: h, in: vf)
    }

    /// 弹性高度浮窗的「跟随鼠标」落位：贴近锚点右下弹出并夹紧在目标屏安全边距内。
    public static func resolveCursorAnchoredFrame(
        near point: CGPoint,
        savedWidth: CGFloat?,
        defaultSize: CGSize,
        minSize: CGSize,
        targetVisibleFrame vf: CGRect
    ) -> CGRect {
        let maxW = max(minSize.width, vf.width - 24)
        let maxH = max(minSize.height, vf.height - 24)
        let w = min(max(minSize.width, savedWidth ?? defaultSize.width), maxW)
        let h = min(max(minSize.height, defaultSize.height), maxH)
        let x = min(max(vf.minX + 12, point.x + 14), max(vf.minX + 12, vf.maxX - w - 12))
        let y = min(max(vf.minY + 12, point.y - h - 14), max(vf.minY + 12, vf.maxY - h - 12))
        return CGRect(x: round(x), y: round(y), width: round(w), height: round(h))
    }

    private static func centeredTopBiasedFrame(width w: CGFloat, height h: CGFloat, in vf: CGRect) -> CGRect {
        let x = round(vf.midX - w * 0.5)
        let opticalLift = min(56, vf.height * 0.06)
        let rawY = round(vf.midY - h * 0.5 + opticalLift)
        let minY = vf.minY + 12
        let maxY = max(minY, vf.maxY - h - 12)
        return CGRect(x: min(max(vf.minX + 12, x), max(vf.minX + 12, vf.maxX - w - 12)),
                      y: min(max(minY, rawY), maxY),
                      width: w, height: h).integral
    }
}

/// 截图覆盖层「快捷键提示卡」自适应避让布局（flipped 屏幕坐标系，纯几何可单测）：
/// - 枚举屏幕四角（左下 → 左上 → 右上 → 右下）及选区外侧暗区空档（左 → 右 → 上 → 下）；
/// - 严格避开全部悬浮控件（工具栏、二级栏、侧边胶囊、水印/圆角面板、保存菜单、尺寸胶囊、二维码条），绝不压在「复制」等按钮下方；
/// - 先排除会遮住光标的位置，再优先选外侧暗区，最后贴靠选区四角内收 12pt。没有空位时隐藏。
public enum OverlayShortcutTipsLayout {
    public static func bestOrigin(
        cardSize: CGSize, safeBounds: CGRect, innerSafeBounds: CGRect? = nil,
        selection: CGRect?, hardObstacles: [CGRect], cursorPoint: CGPoint?, previousOrigin: CGPoint?
    ) -> CGPoint? {
        placement(cardSize: cardSize, safeBounds: safeBounds, innerSafeBounds: innerSafeBounds,
                  selection: selection, hardObstacles: hardObstacles,
                  cursorPoint: cursorPoint, previousOrigin: previousOrigin).origin
    }

    /// 一次返回提示卡落点和需要监听光标进出的区域，暂时隐藏时仍可监听离开事件。
    public static func placement(
        cardSize: CGSize,
        safeBounds: CGRect,
        innerSafeBounds: CGRect? = nil,
        selection: CGRect?,
        hardObstacles: [CGRect],
        cursorPoint: CGPoint?,
        previousOrigin: CGPoint?
    ) -> (origin: CGPoint?, triggerZones: [CGRect]) {
        guard cardSize.width > 0, cardSize.height > 0,
              safeBounds.width >= cardSize.width,
              safeBounds.height >= cardSize.height else { return (nil, []) }

        let minX = safeBounds.minX
        let maxX = safeBounds.maxX - cardSize.width
        let minY = safeBounds.minY
        let maxY = safeBounds.maxY - cardSize.height
        func clamped(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: round(min(max(x, minX), maxX)), y: round(min(max(y, minY), maxY)))
        }

        // 外侧候选位（先屏幕四角，再选区外侧暗区空档，自动去重）
        var outsideCandidates: [CGPoint] = []
        func appendUnique(_ pt: CGPoint, to list: inout [CGPoint]) {
            if !list.contains(where: { abs($0.x - pt.x) <= 2 && abs($0.y - pt.y) <= 2 }) {
                list.append(pt)
            }
        }
        appendUnique(clamped(minX, maxY), to: &outsideCandidates) // 左下（默认静息位）
        appendUnique(clamped(minX, minY), to: &outsideCandidates) // 左上
        appendUnique(clamped(maxX, minY), to: &outsideCandidates) // 右上
        appendUnique(clamped(maxX, maxY), to: &outsideCandidates) // 右下

        if let sel = selection {
            let gap: CGFloat = 14
            if sel.minX - cardSize.width >= minX {
                appendUnique(clamped(minX, sel.maxY - cardSize.height), to: &outsideCandidates)
                appendUnique(clamped(minX, sel.midY - cardSize.height * 0.5), to: &outsideCandidates)
            }
            if sel.maxX + cardSize.width <= safeBounds.maxX {
                appendUnique(clamped(maxX, sel.minY), to: &outsideCandidates)
                appendUnique(clamped(maxX, sel.midY - cardSize.height * 0.5), to: &outsideCandidates)
            }
            if sel.minY - cardSize.height >= minY {
                let topY = sel.minY - gap - cardSize.height
                appendUnique(clamped(sel.minX, topY), to: &outsideCandidates)
                appendUnique(clamped(maxX, topY), to: &outsideCandidates)
            }
            if sel.maxY + cardSize.height <= safeBounds.maxY {
                let botY = sel.maxY + gap
                appendUnique(clamped(minX, botY), to: &outsideCandidates)
                appendUnique(clamped(sel.minX, botY), to: &outsideCandidates)
                appendUnique(clamped(maxX, botY), to: &outsideCandidates)
            }
        }

        // 选区内部回落候选位（仅当四周暗区放不下且选区本身足够宽敞时启用）：四角统一内收 12pt，与框内工具栏底边/右边对齐
        var innerCandidates: [CGPoint] = []
        if let sel = selection,
           sel.width >= cardSize.width + 48,
           sel.height >= cardSize.height + 48 {
            let inner = innerSafeBounds ?? safeBounds
            let iMinX = inner.minX
            let iMaxX = inner.maxX - cardSize.width
            let iMinY = inner.minY
            let iMaxY = inner.maxY - cardSize.height
            if iMaxX >= iMinX, iMaxY >= iMinY {
                let inset: CGFloat = 12
                func clampedInner(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                    CGPoint(x: round(min(max(x, iMinX), iMaxX)), y: round(min(max(y, iMinY), iMaxY)))
                }
                appendUnique(clampedInner(sel.minX + inset, sel.maxY - cardSize.height - inset), to: &innerCandidates)
                appendUnique(clampedInner(sel.minX + inset, sel.minY + inset), to: &innerCandidates)
                appendUnique(clampedInner(sel.maxX - cardSize.width - inset, sel.minY + inset), to: &innerCandidates)
                appendUnique(clampedInner(sel.maxX - cardSize.width - inset, sel.maxY - cardSize.height - inset), to: &innerCandidates)
            }
        }

        let paddedHard = hardObstacles
            .filter { !$0.isEmpty && !$0.isNull }
            .map { $0.insetBy(dx: -8, dy: -8) }
        // 选区外框与 8 向手柄向外探出 ~5pt：外侧优先留 14pt 留白（tier 0）> 6pt 避手柄（tier 1）> 选区四角 12pt 内对齐回落（tier 2）
        let hardSelection = selection?.insetBy(dx: -6, dy: -6)
        let softSelection = selection?.insetBy(dx: -14, dy: -14)
        func cursorZone(at origin: CGPoint) -> CGRect {
            let pad: CGFloat = selection == nil ? 24 : 10
            return CGRect(origin: origin, size: cardSize).insetBy(dx: -pad, dy: -pad)
        }

        func overlapArea(_ a: CGRect, _ b: CGRect) -> CGFloat {
            let inter = a.intersection(b)
            return (inter.isNull || inter.width <= 0.5 || inter.height <= 0.5) ? 0 : inter.width * inter.height
        }

        struct Eval {
            let origin: CGPoint
            let idx: Int
            let tier: Int
            let overlap: CGFloat
        }

        func hitsHardObstacle(_ r: CGRect) -> Bool {
            paddedHard.contains { overlapArea(r, $0) > 0 }
        }

        func isBetter(_ a: Eval, than b: Eval) -> Bool {
            if a.tier != b.tier { return a.tier < b.tier }
            if abs(a.overlap - b.overlap) > 1 { return a.overlap < b.overlap }
            return a.idx < b.idx
        }

        var best: Eval?
        var prevEval: Eval?
        var zones: [CGRect] = []

        func consider(_ ev: Eval) {
            if let cursorPoint {
                let zone = cursorZone(at: ev.origin)
                if zone.contains(cursorPoint) {
                    zones.append(zone)
                    return
                }
            }
            if let prev = previousOrigin, abs(ev.origin.x - prev.x) <= 1, abs(ev.origin.y - prev.y) <= 1 {
                if let existing = prevEval {
                    if isBetter(ev, than: existing) { prevEval = ev }
                } else {
                    prevEval = ev
                }
            }
            if let cur = best {
                if isBetter(ev, than: cur) { best = ev }
            } else {
                best = ev
            }
        }

        for (i, pt) in outsideCandidates.enumerated() {
            let r = CGRect(origin: pt, size: cardSize)
            if hitsHardObstacle(r) { continue }
            if let hs = hardSelection, overlapArea(r, hs) > 0 { continue }
            let softSelArea = softSelection.map { overlapArea(r, $0) } ?? 0
            let tier = (softSelArea == 0) ? 0 : 1
            consider(Eval(origin: pt, idx: i, tier: tier, overlap: softSelArea))
        }

        for (i, pt) in innerCandidates.enumerated() {
            let r = CGRect(origin: pt, size: cardSize)
            if hitsHardObstacle(r) { continue }
            consider(Eval(origin: pt, idx: i, tier: 2, overlap: 0))
        }

        guard var chosen = best else { return (nil, zones) }

        // 选区锁定时：若当前位仍处同等层级、零障碍且未碰光标，保持原位防跳动
        if selection != nil, let prev = prevEval, prev.tier <= chosen.tier {
            chosen = prev
        }
        zones.append(cursorZone(at: chosen.origin))
        return (chosen.origin, zones)
    }
}
