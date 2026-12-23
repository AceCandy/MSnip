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

    /// 右下小标悬停展开为完整动作条时的落点：垂直居中对齐原小标，默认向右展开，右侧不足时向左展开并始终覆盖原小标以防鼠标脱焦。
    public static func expandedFrame(
        fromDot dotFrame: CGRect,
        barSize: CGSize,
        screenVisibleFrame vf: CGRect,
        margin: CGFloat = 8
    ) -> CGRect {
        let screen = vf.insetBy(dx: margin, dy: margin)
        var x = dotFrame.minX
        if x + barSize.width > screen.maxX {
            x = dotFrame.maxX - barSize.width
        }
        x = max(screen.minX, min(x, screen.maxX - barSize.width))
        var y = dotFrame.midY - barSize.height * 0.5
        y = max(screen.minY, min(y, screen.maxY - barSize.height))
        return CGRect(x: round(x), y: round(y), width: barSize.width, height: barSize.height)
    }
}
