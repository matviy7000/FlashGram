import GGCore
import SwiftUI

/// The stack of a page. On a phone it is a column. On a Mac it fills the window whatever its size: cards that follow one
/// another stand side by side where there is room for two or three, and everything else keeps the whole width.
struct F1PageStack<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        if GGCore.isMac, #available(iOS 16.0, *) {
            F1Columns(spacing: 14) { content }
        } else {
            LazyVStack(alignment: .leading, spacing: 14) { content }
        }
    }
}

/// The rows of a long list, in columns that read downwards where there is room for them.
struct F1RowColumns<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        if GGCore.isMac, #available(iOS 16.0, *) {
            F1Columns(spacing: 12, gap: 40, isList: true) { content }
        } else {
            content
        }
    }
}

extension View {
    /// A card of `F1PageStack`. Not needed for an `F1Card` itself, only for a button around one.
    @ViewBuilder func f1Card() -> some View {
        if #available(iOS 16.0, *) { self.layoutValue(key: F1CardKey.self, value: true) } else { self }
    }
}

@available(iOS 16.0, *)
private struct F1CardKey: LayoutValueKey {
    static let defaultValue = false
}

/// How wide a column has to be, and which place in it an item gets; without SwiftUI, so that it can be reasoned about.
enum F1ColumnPlan {
    static let narrowest: CGFloat = 520
    static let most = 3

    static func columns(width: CGFloat, gap: CGFloat, items: Int) -> Int {
        return max(1, min(most, items, Int((width + gap) / (narrowest + gap))))
    }

    /// The column of each item: the shortest so far for cards; for a list, the first ones fill the first column.
    static func assign(heights: [CGFloat], columns: Int, spacing: CGFloat, isList: Bool) -> [Int] {
        if isList {
            let rows = max(1, (heights.count + columns - 1) / columns)
            return heights.indices.map { $0 / rows }
        }
        var ends = [CGFloat](repeating: 0, count: columns)
        return heights.map { height in
            let column = ends.indices.min { ends[$0] < ends[$1] } ?? 0
            ends[column] += height + spacing
            return column
        }
    }
}

@available(iOS 16.0, *)
private struct F1Columns: Layout {
    let spacing: CGFloat
    var gap: CGFloat = 14
    var isList = false

    struct Plan {
        var width: CGFloat = -1
        var frames: [CGRect] = []
        var height: CGFloat = 0
    }

    func makeCache(subviews: Subviews) -> Plan { return Plan() }
    func updateCache(_ cache: inout Plan, subviews: Subviews) { cache = Plan() }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Plan) -> CGSize {
        let width = proposal.width.map { $0.isFinite ? $0 : 850 } ?? 850
        self.plan(width: width, subviews: subviews, cache: &cache)
        return CGSize(width: width, height: cache.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Plan) {
        self.plan(width: bounds.width, subviews: subviews, cache: &cache)
        for (index, frame) in cache.frames.enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), anchor: .topLeading, proposal: ProposedViewSize(width: frame.width, height: nil))
        }
    }

    private func plan(width: CGFloat, subviews: Subviews, cache: inout Plan) {
        guard cache.width != width || cache.frames.count != subviews.count else { return }
        var frames: [CGRect] = [], y: CGFloat = 0, index = 0
        frames.reserveCapacity(subviews.count)
        while index < subviews.count {
            var end = index + 1
            if self.isList || subviews[index][F1CardKey.self] {
                while end < subviews.count, self.isList || subviews[end][F1CardKey.self] { end += 1 }
            }
            let count = F1ColumnPlan.columns(width: width, gap: self.gap, items: end - index)
            let side = (width - self.gap * CGFloat(count - 1)) / CGFloat(count)
            let sizes = (index ..< end).map { subviews[$0].sizeThatFits(ProposedViewSize(width: side, height: nil)) }
            let columns = F1ColumnPlan.assign(heights: sizes.map(\.height), columns: count, spacing: self.spacing, isList: self.isList)
            var ends = [CGFloat](repeating: y, count: count)
            for (size, column) in zip(sizes, columns) {
                frames.append(CGRect(x: CGFloat(column) * (side + self.gap), y: ends[column], width: side, height: size.height))
                ends[column] += size.height + self.spacing
            }
            y = ends.max() ?? y
            index = end
        }
        cache = Plan(width: width, frames: frames, height: max(0, y - self.spacing))
    }
}
