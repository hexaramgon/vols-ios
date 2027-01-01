//
//  PreviewPlan.swift
//  Volspire
//
//  The preview grids' arithmetic (AutoplayPreview.swift draws and plays them):
//  where each card sits, and which stretch of scrolling is its turn. No views
//  and no state, so it can be checked on its own.
//
//  Layout: two columns, each card as tall as its media needs, the next card
//  always going in the shorter column. That keeps the cards' tops in reading
//  order, so the order they're listed in is the order they play in.
//
//  Turns: card i plays from `turns[i]` to `turns[i + 1]` (points scrolled).
//  Every card has to be on screen for the whole of its turn, which gives each
//  of those boundaries an earliest and a latest place. The turns are the
//  straightest line through all of them (a string pulled tight through the
//  gaps): exactly equal whenever that's possible, and when a run of tall or
//  short media makes it impossible, no other split gives the shortest turn
//  any more.
//

import CoreGraphics

struct PreviewPlan: Equatable {
    struct Card: Equatable {
        let column: Int
        /// The cover's top, from the top of the grid.
        let top: CGFloat
        /// The cover's height.
        let cover: CGFloat
    }

    /// In reading order.
    let cards: [Card]
    /// Where each column's next card would go.
    private let next: [CGFloat]
    /// Under each cover: its words, and the space before the next card.
    let caption: CGFloat
    let spacing: CGFloat

    /// The grid's height.
    var height: CGFloat { cards.isEmpty ? 0 : max(next[0], next[1]) - spacing }

    /// How much has to sit under the grid for its last cards to get their
    /// turns too (a short page has little else to scroll). Fill it with real
    /// content where there is some (the profile's closing card).
    static func endRoom(stage: CGFloat) -> CGFloat { stage * 0.375 }

    init(covers: [CGFloat], caption: CGFloat, spacing: CGFloat) {
        var next: [CGFloat] = [0, 0]
        cards = covers.map { cover in
            let column = next[1] < next[0] - 0.5 ? 1 : 0
            let card = Card(column: column, top: next[column], cover: cover)
            next[column] += cover + caption + spacing
            return card
        }
        self.next = next
        self.caption = caption
        self.spacing = spacing
    }

    /// The turns' boundaries, one more than there are cards.
    ///
    /// `stage`: the height previews play in. `visible`: how much of a cover
    /// has to be on it to play. `reach`: how far the page can scroll (the
    /// stage's top, from the top of the grid). `more`: another page of cards
    /// is on its way. `kept`: boundaries already scrolled past, which stay.
    func turns(stage: CGFloat, visible: CGFloat, reach: ClosedRange<CGFloat>, more: Bool = false,
               kept: ArraySlice<CGFloat> = []) -> [CGFloat] {
        let n = cards.count
        guard n > 0 else { return [] }
        // Earliest: the card that starts there has come up far enough.
        var lo = cards.map { $0.top + visible * $0.cover - stage }
        // Latest: the card that ends there hasn't gone too far under the top.
        var hi = cards.map { $0.top + (1 - visible) * $0.cover }
        if more {
            // The end of the page isn't the end of the grid: leave off in the
            // middle, where the next page's cards can carry on evenly.
            let typical = cards.reduce(0) { $0 + $1.cover } / CGFloat(n)
            let last = (min(next[0], next[1]) + visible * typical - stage + hi[n - 1]) / 2
            lo.append(last)
            hi.append(last)
        } else {
            let last = min(hi[n - 1], reach.upperBound)
            lo.append(last)
            hi.append(last)
        }
        hi = [lo[0]] + hi[0 ..< n - 1] + [hi[n]]
        for i in 0 ... n {
            lo[i] = min(max(lo[i], reach.lowerBound), more ? .infinity : reach.upperBound)
            hi[i] = min(max(hi[i], reach.lowerBound), more ? .infinity : reach.upperBound)
        }
        hi[0] = lo[0]
        for (i, b) in kept.prefix(n).enumerated() { lo[i] = b; hi[i] = b }
        // Boundaries never go back up.
        for i in 1 ... n { lo[i] = max(lo[i], lo[i - 1]) }
        for i in (0 ..< n).reversed() where i >= kept.count { hi[i] = min(hi[i], hi[i + 1]) }
        // No room for both (media nearly as tall as the stage): meet half way.
        for i in 0 ... n where lo[i] > hi[i] {
            let middle = (lo[i] + hi[i]) / 2
            lo[i] = middle
            hi[i] = middle
        }
        for i in 1 ... n { lo[i] = max(lo[i], lo[i - 1]); hi[i] = max(hi[i], hi[i - 1]) }
        return Self.straightest(lo, hi)
    }

    /// The straightest path from the first gap to the last through every
    /// `lo[i] ... hi[i]` between.
    static func straightest(_ lo: [CGFloat], _ hi: [CGFloat]) -> [CGFloat] {
        var path = lo
        var at = 0
        while at < lo.count - 1 {
            let y = path[at]
            var low = (slope: -CGFloat.infinity, index: at), high = (slope: CGFloat.infinity, index: at)
            var bend = lo.count - 1
            for i in at + 1 ..< lo.count {
                let run = CGFloat(i - at)
                let up = (lo[i] - y) / run, down = (hi[i] - y) / run
                // Past a gap no straight line reaches: turn at the edge that
                // held it back.
                if up > high.slope { bend = high.index; path[bend] = hi[bend]; break }
                if down < low.slope { bend = low.index; path[bend] = lo[bend]; break }
                if up >= low.slope { low = (up, i) }
                if down <= high.slope { high = (down, i) }
                if i == lo.count - 1 { path[i] = lo[i] }
            }
            let slope = (path[bend] - y) / CGFloat(bend - at)
            for i in at + 1 ..< max(bend, at + 1) { path[i] = y + slope * CGFloat(i - at) }
            at = bend
        }
        return path
    }

    /// Whose turn it is with the page scrolled to `y`.
    static func turn(at y: CGFloat, in turns: [CGFloat]) -> Int {
        // A page with nowhere to scroll: the first card.
        guard turns.count > 2, turns[turns.count - 1] > turns[0] else { return 0 }
        var a = 0, b = turns.count - 2
        while a < b {
            let middle = (a + b + 1) / 2
            if turns[middle] <= y { a = middle } else { b = middle - 1 }
        }
        return a
    }
}
