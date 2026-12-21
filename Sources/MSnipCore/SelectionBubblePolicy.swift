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

/// 坐标均为 AppKit 全局屏幕点（左下角原点）。有可靠字框时贴近松手的一端，避免挡住多行选区。
public enum SelectionBubblePlacement {
    public static func frame(
        near cursor: CGPoint,
        screenVisibleFrame vf: CGRect,
        bubbleSize size: CGSize = CGSize(width: 24, height: 24),
        margin: CGFloat = 8,
        selection: CGRect? = nil
    ) -> CGRect {
        let screen = vf.insetBy(dx: margin, dy: margin)
        let wide = size.width > 40
        var x = wide ? cursor.x - size.width * 0.5 : cursor.x + 8
        if !wide && x + size.width > screen.maxX { x = cursor.x - 8 - size.width }
        var y = cursor.y + (wide ? 10 : 6)
        if y + size.height > screen.maxY { y = cursor.y - (wide ? 12 : 8) - size.height }

        if let selection, !selection.isEmpty, !selection.isInfinite,
           selection.insetBy(dx: -20, dy: -20).contains(cursor) {
            let above = max(cursor.y, selection.maxY) + 6
            let below = min(cursor.y, selection.minY) - size.height - 6
            let preferBelow = selection.height > 32 && cursor.y < selection.midY
            if above + size.height <= screen.maxY && (!preferBelow || below < screen.minY) {
                y = above
            } else if below >= screen.minY {
                y = below
            } else {
                let right = selection.maxX + 6
                let left = selection.minX - size.width - 6
                if right + size.width <= screen.maxX && (cursor.x >= selection.midX || left < screen.minX) {
                    x = right
                } else if left >= screen.minX {
                    x = left
                }
            }
        }
        x = max(screen.minX, min(x, screen.maxX - size.width))
        y = max(screen.minY, min(y, screen.maxY - size.height))
        return CGRect(x: round(x), y: round(y), width: size.width, height: size.height)
    }
}
