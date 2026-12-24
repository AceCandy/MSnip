import CoreGraphics
import Foundation

/// 空选区与无法读取选区的含义不同。只有后者可以尝试剪贴板。
public enum SelectionReading: Equatable, Sendable {
    case text(String, range: NSRange? = nil, bounds: CGRect? = nil)
    case empty, unavailable, blocked
}

public enum SelectionBubbleStep: Equatable, Sendable {
    case show, retry, fallback, stop
}

extension SelectionGestureFilter {
    /// 去掉终端字符网格在每行末尾补齐的水平空白，保留行首缩进与原换行符，与终端 `⌘C` 行为一致。
    public static func trimmingTrailingLineSpaces(in raw: String) -> String {
        let u = raw.utf8
        guard !u.isEmpty else { return raw }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(u.count)
        var i = u.startIndex
        while i < u.endIndex {
            var lineEnd = i
            while lineEnd < u.endIndex && u[lineEnd] != 0x0A && u[lineEnd] != 0x0D {
                lineEnd = u.index(after: lineEnd)
            }
            var trimmedEnd = lineEnd
            while trimmedEnd > i {
                let prev = u.index(before: trimmedEnd)
                let b = u[prev]
                if b == 0x20 || b == 0x09 { trimmedEnd = prev } else { break }
            }
            bytes.append(contentsOf: u[i..<trimmedEnd])
            if lineEnd < u.endIndex {
                bytes.append(u[lineEnd])
                i = u.index(after: lineEnd)
            } else {
                break
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    public static func canRestoreParagraphs(in text: String) -> Bool {
        (2...16_384).contains(text.utf16.count)
    }

    /// 只在网页返回的每段文字都与选区逐个 UTF-16 码元吻合时补换行。
    /// 返回 nil 让调用方保留整份原文，不能把校验过的半截当作选区。
    public static func restoringParagraphs(in text: String, next: () -> String?) -> String? {
        guard canRestoreParagraphs(in: text) else { return nil }
        let source = text as NSString
        // Safari 已用制表符分隔同行表格单元格，不能再把每个单元格拆成一行。
        func separated(_ ch: Character?) -> Bool { ch?.isNewline == true || ch == "\t" }
        var offset = 0
        var result = ""
        for _ in 0..<64 {
            guard let part = next(), !part.isEmpty else { return nil }
            let count = (part as NSString).length
            guard count <= source.length - offset,
                  source.compare(part, options: .literal, range: NSRange(location: offset, length: count)) == .orderedSame
            else { return nil }
            if offset > 0, !separated(result.last), !separated(part.first) {
                result.append("\n")
            }
            result.append(part)
            offset += count
            if offset == source.length {
                return (result as NSString).length > offset ? result : nil
            }
        }
        return nil
    }

    public static func bubbleStep(
        before: SelectionReading, after: SelectionReading, clickCount: Int, differentElement: Bool, final: Bool
    ) -> SelectionBubbleStep {
        guard before != .blocked else { return .stop }
        switch after {
        case .blocked: return .stop
        case .empty: return final ? .stop : .retry
        case .unavailable: return final ? .fallback : .retry
        case .text(let text, let range, let bounds):
            guard isValidBubbleSelection(text) else { return .stop }
            guard clickCount < 2, !differentElement,
                  case .text(let old, let oldRange, let oldBounds) = before, old == text else { return .show }
            if let range, let oldRange {
                if range != oldRange { return .show }
            } else if didWindowGeometryChange(before: oldBounds, after: bounds) {
                return .show
            }
            // 松手首帧应用可能还没有更新选区。重试仍是原处的原文时，复制也只会得到旧选区。
            return final ? .stop : .retry
        }
    }
}

/// 划词工具条的垂直弹出位置偏好（默认上方；下方优先避开 PopClip 与编辑器顶栏）
public enum SelectionBubblePlacementMode: String, CaseIterable, Codable, Equatable, Sendable {
    case above
    case below

    public var title: String {
        switch self {
        case .above: return L("上方")
        case .below: return L("下方")
        }
    }
}

/// 坐标均为 AppKit 全局屏幕点（左下角原点）。位置（上方/下方）与形态（完整条/收起小图标）正交组合。
public enum SelectionBubblePlacement {
    public static func frame(
        near cursor: CGPoint,
        screenVisibleFrame vf: CGRect,
        bubbleSize size: CGSize = CGSize(width: 24, height: 24),
        margin: CGFloat = 8,
        selection: CGRect? = nil,
        mode: SelectionBubblePlacementMode = .above,
        compact: Bool = false
    ) -> CGRect {
        let screen = vf.insetBy(dx: margin, dy: margin)
        let wide = !compact && size.width > 40
        var x = wide ? cursor.x - size.width * 0.5 : cursor.x + 8
        if !wide && x + size.width > screen.maxX { x = cursor.x - 8 - size.width }

        var y: CGFloat
        if mode == .above {
            y = cursor.y + (wide ? 10 : 6)
            if y + size.height > screen.maxY { y = cursor.y - (wide ? 12 : 8) - size.height }
        } else {
            y = cursor.y - (wide ? 12 : 8) - size.height
            if y < screen.minY { y = cursor.y + (wide ? 10 : 6) }
        }

        if let selection, !selection.isEmpty, !selection.isInfinite,
           selection.insetBy(dx: -20, dy: -20).contains(cursor) {
            let preferBelow = (mode == .below) || (selection.height > 32 && cursor.y < selection.midY)
            if compact && selection.height > 32 {
                // 多行选区收起为小图标时紧贴松手光标一侧，不跳去段落另一端
                let belowCursor = cursor.y - 8 - size.height
                let aboveCursor = cursor.y + 6
                if preferBelow {
                    y = belowCursor >= screen.minY ? belowCursor : min(screen.maxY - size.height, aboveCursor)
                } else {
                    y = aboveCursor + size.height <= screen.maxY ? aboveCursor : max(screen.minY, belowCursor)
                }
            } else {
                let above = max(cursor.y, selection.maxY) + 6
                let below = min(cursor.y, selection.minY) - size.height - 6
                if preferBelow {
                    if below >= screen.minY {
                        y = below
                    } else if above + size.height <= screen.maxY {
                        y = above
                    } else if !compact {
                        placeBeside(selection, cursor: cursor, size: size, screen: screen, x: &x)
                    }
                } else if above + size.height <= screen.maxY {
                    y = above
                } else if below >= screen.minY {
                    y = below
                } else if !compact {
                    placeBeside(selection, cursor: cursor, size: size, screen: screen, x: &x)
                }
            }
        }
        x = max(screen.minX, min(x, screen.maxX - size.width))
        y = max(screen.minY, min(y, screen.maxY - size.height))
        return CGRect(x: round(x), y: round(y), width: size.width, height: size.height)
    }

    private static func placeBeside(_ selection: CGRect, cursor: CGPoint, size: CGSize, screen: CGRect, x: inout CGFloat) {
        let right = selection.maxX + 6
        let left = selection.minX - size.width - 6
        if right + size.width <= screen.maxX && (cursor.x >= selection.midX || left < screen.minX) {
            x = right
        } else if left >= screen.minX {
            x = left
        }
    }

    /// 小图标展开时的重排策略：将收起态展示的首图标（最匹配的上下文动作或顺位第一）留在中央，
    /// 其余动作按优先级由近及远交替铺向左右两侧；上下文注入动作保持连续聚集在中央，不拆分分隔线。
    public static func centeredExpansionOrder(
        for actions: [SelectionResolvedAction]
    ) -> (actions: [SelectionResolvedAction], primaryIndex: Int) {
        let count = actions.count
        guard count > 1 else { return (actions, 0) }
        var out: [SelectionResolvedAction] = []
        out.reserveCapacity(count)
        let leftCount = (count - 1) / 2
        var i = leftCount * 2
        while i >= 2 { out.append(actions[i]); i -= 2 }
        out.append(actions[0])
        var j = 1
        while j < count { out.append(actions[j]); j += 2 }
        return (out, leftCount)
    }

    /// 小图标悬停展开为完整动作条时的落点：将居中主图标（`anchorOffsetX`，默认条宽中点）精准对齐原小标中心，
    /// 向左右两边展开；贴近屏幕左右边时自动内收并始终覆盖原小标以防鼠标脱焦。
    public static func expandedFrame(
        fromDot dotFrame: CGRect,
        barSize: CGSize,
        anchorOffsetX: CGFloat? = nil,
        screenVisibleFrame vf: CGRect,
        margin: CGFloat = 8
    ) -> CGRect {
        let screen = vf.insetBy(dx: margin, dy: margin)
        let anchorX = anchorOffsetX ?? (barSize.width * 0.5)
        let x = max(screen.minX, min(dotFrame.midX - anchorX, screen.maxX - barSize.width))
        let y = max(screen.minY, min(dotFrame.midY - barSize.height * 0.5, screen.maxY - barSize.height))
        return CGRect(x: round(x), y: round(y), width: barSize.width, height: barSize.height)
    }
}
