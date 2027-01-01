import SwiftUI

/// 流式布局：每个子视图按自身内容宽度排列，放不下时换行。
/// 用于观看历史选集网格，避免固定等宽列把集名 / 状态文字截断。
public struct WatchFlowLayout: Layout {
    public var spacing: CGFloat
    public var minItemWidth: CGFloat

    public init(spacing: CGFloat = 8, minItemWidth: CGFloat = 160) {
        self.spacing = spacing
        self.minItemWidth = minItemWidth
    }

    private func measure(_ subviews: Subviews, maxWidth: CGFloat) -> (sizes: [CGSize], rows: [[Int]]) {
        var sizes: [CGSize] = []
        for subview in subviews {
            let ideal = subview.sizeThatFits(.unspecified)
            let width = min(max(ideal.width, minItemWidth), max(maxWidth, minItemWidth))
            let height = subview.sizeThatFits(ProposedViewSize(width: width, height: nil)).height
            sizes.append(CGSize(width: width, height: height))
        }

        var rows: [[Int]] = []
        var current: [Int] = []
        var used: CGFloat = 0
        for (index, size) in sizes.enumerated() {
            let needed = current.isEmpty ? size.width : used + spacing + size.width
            if !current.isEmpty && needed > maxWidth {
                rows.append(current)
                current = [index]
                used = size.width
            } else {
                current.append(index)
                used = needed
            }
        }
        if !current.isEmpty { rows.append(current) }
        return (sizes, rows)
    }

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let proposedWidth = proposal.width ?? .greatestFiniteMagnitude
        let (sizes, rows) = measure(subviews, maxWidth: proposedWidth)
        var height: CGFloat = 0
        var widest: CGFloat = 0
        for (rowIndex, row) in rows.enumerated() {
            if rowIndex > 0 { height += spacing }
            height += row.map { sizes[$0].height }.max() ?? 0
            let rowWidth = row.reduce(CGFloat(0)) { $0 + sizes[$1].width } + spacing * CGFloat(max(row.count - 1, 0))
            widest = max(widest, rowWidth)
        }
        let width = proposal.width ?? widest
        return CGSize(width: width, height: height)
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let (sizes, rows) = measure(subviews, maxWidth: bounds.width)
        var y = bounds.minY
        for row in rows {
            let rowHeight = row.map { sizes[$0].height }.max() ?? 0
            var x = bounds.minX
            for index in row {
                let size = sizes[index]
                subviews[index].place(
                    at: CGPoint(x: x, y: y + (rowHeight - size.height) / 2),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(width: size.width, height: size.height)
                )
                x += size.width + spacing
            }
            y += rowHeight + spacing
        }
    }
}
