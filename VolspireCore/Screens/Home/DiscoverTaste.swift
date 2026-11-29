//
//  DiscoverTaste.swift
//  Volspire
//
//  "Discover your taste" — the Collab tab's section under Popular Today. A
//  slot machine for tracks: Spin runs a reel of covers that slows and lands
//  on one, which plays. Swipe right (or ♥) if it's your vibe, left (or ✕)
//  if not; every verdict teaches a small taste model (genre, artist, track
//  type) and the next spin lands closer — early spins explore, later ones
//  exploit (Akinator-style narrowing). The meter fills as it dials in, with
//  the genres it has learned as chips.
//
//  Prototype: the model lives in memory for the session (nothing is sent to
//  the server), and the pool is every track the Home feed has loaded.
//

import DesignSystem
import Kingfisher
import SwiftUI

// MARK: - Taste model

/// Learns from likes / passes and picks the next track: a weighted score per
/// track (genre, artist, type) plus random exploration that shrinks as more
/// verdicts come in, so the picks converge on what you liked.
@Observable @MainActor
final class TasteModel {
    private(set) var genreWeights: [String: Double] = [:]
    private(set) var artistWeights: [String: Double] = [:]
    private(set) var typeWeights: [String: Double] = [:]
    private(set) var verdicts = 0
    private(set) var likes = 0
    private var seen: Set<String> = []

    /// Verdicts until the meter reads "dialed in".
    static let target = 8

    var progress: Double { min(1, Double(verdicts) / Double(Self.target)) }

    /// How much randomness the next pick gets: wide open at first, narrow
    /// once it has learned.
    private var exploration: Double { max(0.25, 2.0 - Double(verdicts) * 0.22) }

    /// The genres you've liked most, strongest first.
    var likedGenres: [String] {
        genreWeights.filter { $0.value > 0 }.sorted { $0.value > $1.value }.prefix(3).map(\.key)
    }

    var stage: String {
        switch verdicts {
        case 0: "Spin to start. Swipe right on what you like."
        case 1 ..< 3: "Getting a read on you…"
        case 3 ..< 6: "Narrowing it down…"
        case 6 ..< Self.target: "Almost dialed in…"
        default: likes == 0 ? "Tough crowd. Keep spinning." : "Dialed in. These should hit."
        }
    }

    func record(_ track: HomeTrack, liked: Bool) {
        let delta = liked ? 1.0 : -0.8
        if let g = track.genre?.lowercased(), !g.isEmpty { genreWeights[g, default: 0] += delta }
        if let a = track.artistId?.lowercased() { artistWeights[a, default: 0] += delta * 0.6 }
        typeWeights[track.typeLabel, default: 0] += delta * 0.35
        verdicts += 1
        if liked { likes += 1 }
    }

    func reset() {
        genreWeights = [:]; artistWeights = [:]; typeWeights = [:]
        verdicts = 0; likes = 0; seen = []
    }

    /// The next track: highest score + exploration noise among the unseen
    /// (the pool recycles once everything's been heard).
    func pick(from pool: [HomeTrack]) -> HomeTrack? {
        var candidates = pool.filter { !seen.contains($0.id) }
        if candidates.isEmpty { seen = []; candidates = pool }
        guard !candidates.isEmpty else { return nil }
        let best = candidates.max { score($0) < score($1) }
        if let best { seen.insert(best.id) }
        return best
    }

    /// Every track ordered closest-first to `anchor` and what you've liked
    /// (same genre / artist / type as the anchor, plus the learned weights) —
    /// "More like this". No randomness.
    func ranked(_ pool: [HomeTrack], around anchor: HomeTrack) -> [HomeTrack] {
        func closeness(_ t: HomeTrack) -> Double {
            var s = 0.0
            if let g = t.genre?.lowercased(), g == anchor.genre?.lowercased() { s += 3 }
            if let a = t.artistId, a == anchor.artistId { s += 2 }
            if t.typeLabel == anchor.typeLabel { s += 1 }
            if let g = t.genre?.lowercased() { s += genreWeights[g] ?? 0 }
            if let a = t.artistId?.lowercased() { s += artistWeights[a] ?? 0 }
            return s + (typeWeights[t.typeLabel] ?? 0)
        }
        return pool.filter { $0.id != anchor.id }.sorted { closeness($0) > closeness($1) }
    }

    private func score(_ t: HomeTrack) -> Double {
        var s = 0.0
        if let g = t.genre?.lowercased() { s += genreWeights[g] ?? 0 }
        if let a = t.artistId?.lowercased() { s += artistWeights[a] ?? 0 }
        s += typeWeights[t.typeLabel] ?? 0
        return s + Double.random(in: 0 ... exploration)
    }
}

// MARK: - Section

struct DiscoverTasteSection: View {
    /// Every track to draw from.
    let pool: [HomeTrack]
    let playback: HomePlayback
    /// "More like this": the landed track + every track, closest first.
    var onMoreLikeThis: (HomeTrack, [HomeTrack]) -> Void = { _, _ in }

    @State private var model = TasteModel()
    @State private var current: HomeTrack?
    @State private var spinning = false
    /// The reel's strip of covers while it spins, and where it sits (in
    /// tiles) — animated in ONE smooth ease-out to the landing tile.
    @State private var reel: [HomeTrack] = []
    @State private var reelPosition: CGFloat = 0
    @State private var dragX: CGFloat = 0

    private static let coverSize: CGFloat = 200
    private static let reelTile: CGFloat = 150
    private static let reelGap: CGFloat = 14
    private static let spinDuration: Double = 2.4
    private static let swipeThreshold: CGFloat = 100

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Discover your taste")
                    .font(.appFont.sectionTitle)
                    .foregroundStyle(Color.vText)
                Text(model.stage)
                    .font(.appFootnote)
                    .foregroundStyle(Color.vText3)
                    .contentTransition(.opacity)
                    .animation(.easeInOut(duration: 0.2), value: model.stage)
            }

            VStack(spacing: 16) {
                stage
                controls
                meter
            }
            .padding(16)
            .frame(maxWidth: .infinity)
            .background(Color.vCardSolid, in: RoundedRectangle(cornerRadius: Radius.panel, style: .continuous))
        }
        .padding(.horizontal, 16)
    }

    // MARK: Stage — the reel / the landed card

    @ViewBuilder
    private var stage: some View {
        if spinning {
            reelView
                .transition(.opacity)
        } else if let current {
            landed(current)
        } else {
            idle
        }
    }

    /// The landed track: the big cover (swipe / tap to play), its title and
    /// "More like this".
    private func landed(_ t: HomeTrack) -> some View {
        VStack(spacing: 12) {
            cover(t)
                .overlay { verdictStamp }
                .offset(x: dragX)
                .rotationEffect(.degrees(Double(dragX / 18)))
                .gesture(swipe)
                .onTapGesture { playback.toggle(t, [t]) }
                .id(t.id)
                // Grows out of the reel's centre tile (150 → 200).
                .transition(.scale(scale: Self.reelTile / Self.coverSize).combined(with: .opacity))
            VStack(spacing: 3) {
                Text(t.title)
                    .font(.appCalloutSemibold)
                    .foregroundStyle(Color.vText)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text("@\(t.artist)")
                    if let g = t.genre, !g.isEmpty { Text("· \(g)") }
                }
                .font(.appFootnote)
                .foregroundStyle(Color.vText3)
                .lineLimit(1)
            }
            .padding(.horizontal, 8)

            Button {
                onMoreLikeThis(t, model.ranked(pool, around: t))
            } label: {
                CapsuleButtonLabel(icon: .sparkles, title: "More like this", style: .secondary,
                                   trailingIcon: .chevronRight, height: 32)
            }
            .buttonStyle(.plain)
        }
    }

    /// The spinning reel: a strip of covers gliding sideways in one smooth
    /// ease-out, settling with the pick in the centre. The edges fade out so
    /// it reads as a wheel, not a list.
    private var reelView: some View {
        VStack(spacing: 12) {
            GeometryReader { geo in
                let step = Self.reelTile + Self.reelGap
                HStack(spacing: Self.reelGap) {
                    ForEach(Array(reel.enumerated()), id: \.offset) { _, t in
                        ArtworkView(t.coverURL.map { .webImage($0) } ?? .album, cornerRadius: Radius.panel)
                            .frame(width: Self.reelTile, height: Self.reelTile)
                            .coverShadow()
                    }
                }
                .offset(x: geo.size.width / 2 - Self.reelTile / 2 - reelPosition * step)
                .frame(height: geo.size.height, alignment: .leading)
            }
            .frame(height: Self.coverSize)
            .mask {
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0),
                        .init(color: .black, location: 0.22),
                        .init(color: .black, location: 0.78),
                        .init(color: .clear, location: 1),
                    ],
                    startPoint: .leading, endPoint: .trailing
                )
            }
            .padding(.horizontal, -16)   // run to the card's edges

            // The landed card's title + "More like this" height, so the
            // page below doesn't move when the pick lands.
            Text("Finding your next track…")
                .font(.appFootnote)
                .foregroundStyle(Color.vText3)
                .frame(height: 84, alignment: .top)
                .padding(.top, 10)
        }
        .allowsHitTesting(false)
    }

    private func cover(_ t: HomeTrack) -> some View {
        ArtworkView(t.coverURL.map { .webImage($0) } ?? .album, cornerRadius: Radius.panel)
            .frame(width: Self.coverSize, height: Self.coverSize)
            .overlay(alignment: .bottomTrailing) {
                LucideIcon(playback.showsPause(t) ? .pauseFill : .playFill, .md)
                    .foregroundStyle(Color.vOnInverse)
                    .frame(width: 40, height: 40)
                    .background(Color.vInverse, in: Circle())
                    .padding(10)
            }
            .coverShadow()
    }

    /// Three fanned covers and a Spin prompt before the first spin.
    private var idle: some View {
        VStack(spacing: 14) {
            ZStack {
                ForEach(Array(pool.prefix(3).enumerated()), id: \.element.id) { i, t in
                    ArtworkView(t.coverURL.map { .webImage($0) } ?? .album, cornerRadius: Radius.tile)
                        .frame(width: 96, height: 96)
                        .rotationEffect(.degrees(Double(i - 1) * 12))
                        .offset(x: CGFloat(i - 1) * 54, y: i == 1 ? -6 : 6)
                        .zIndex(i == 1 ? 1 : 0)
                        .coverShadow()
                }
            }
            .frame(height: 130)
            Text("A slot machine for songs. Spin, listen, swipe — it learns what you're into.")
                .font(.appSubheadline)
                .foregroundStyle(Color.vText2)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 12)
        }
    }

    /// A heart / ✕ fading in (and growing) as the card is dragged right /
    /// left — no words.
    private var verdictStamp: some View {
        let like = Double(max(0, dragX) / Self.swipeThreshold)
        let pass = Double(max(0, -dragX) / Self.swipeThreshold)
        return ZStack {
            stamp(.heartFill, color: .vSaved).opacity(like).scaleEffect(0.7 + 0.3 * min(1, like))
            stamp(.x, color: .vText).opacity(pass).scaleEffect(0.7 + 0.3 * min(1, pass))
        }
        .allowsHitTesting(false)
    }

    private func stamp(_ icon: LucideIcon.Name, color: Color) -> some View {
        LucideIcon(icon, size: 30)
            .foregroundStyle(color)
            .frame(width: 68, height: 68)
            .glassEffect(.regular, in: Circle())
    }

    private var swipe: some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { dragX = $0.translation.width }
            .onEnded { value in
                let x = value.translation.width + value.predictedEndTranslation.width * 0.2
                if x > Self.swipeThreshold { judge(liked: true) }
                else if x < -Self.swipeThreshold { judge(liked: false) }
                else { withAnimation(.spring(duration: 0.3)) { dragX = 0 } }
            }
    }

    // MARK: Controls

    private var controls: some View {
        HStack(spacing: 16) {
            if current != nil {
                verdictButton(.x, label: "Not for me", tint: Color.vText) { judge(liked: false) }
            }
            Button {
                Haptics.impact()
                spin()
            } label: {
                CapsuleButtonLabel(icon: .shuffle, title: current == nil ? "Spin" : "Spin again",
                                   style: .primary, height: 44, font: .appCalloutSemibold, spacing: 8)
                    .frame(minWidth: 140)
            }
            .buttonStyle(.plain)
            .disabled(spinning || pool.isEmpty)
            .opacity(spinning ? 0.6 : 1)
            if current != nil {
                verdictButton(.heartFill, label: "I like this", tint: .vSaved) { judge(liked: true) }
            }
        }
        .animation(.smooth(duration: 0.25), value: current == nil)
    }

    private func verdictButton(_ icon: LucideIcon.Name, label: String, tint: Color,
                               action: @escaping () -> Void) -> some View {
        Button {
            Haptics.impact()
            action()
        } label: {
            LucideIcon(icon, .lg)
                .foregroundStyle(tint)
                .frame(width: 52, height: 52)
                .background(Color.vControl, in: Circle())
        }
        .buttonStyle(.plain)
        .disabled(spinning)
        .accessibilityLabel(label)
    }

    // MARK: Meter

    private var meter: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Taste meter")
                    .font(.appCaptionMedium)
                    .foregroundStyle(Color.vText2)
                Spacer()
                if model.verdicts > 0 {
                    Button("Reset") {
                        withAnimation(.smooth) { model.reset(); current = nil }
                    }
                    .font(.appCaptionMedium)
                    .foregroundStyle(Color.vText3)
                    .buttonStyle(.plain)
                }
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.vControl)
                    Capsule()
                        .fill(LinearGradient(colors: [Color.vAccent.opacity(0.6), Color.vAccent],
                                             startPoint: .leading, endPoint: .trailing))
                        .frame(width: max(8, geo.size.width * model.progress))
                }
            }
            .frame(height: 8)
            .animation(.spring(duration: 0.5), value: model.progress)

            if !model.likedGenres.isEmpty {
                HStack(spacing: 6) {
                    Text("Into:")
                        .font(.appCaption)
                        .foregroundStyle(Color.vText3)
                    ForEach(model.likedGenres, id: \.self) { g in
                        Text(g.capitalized)
                            .font(.appCaption2Medium)
                            .foregroundStyle(Color.vTextRow)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.vControl, in: Capsule())
                    }
                }
                .transition(.opacity)
            }
        }
        .animation(.smooth(duration: 0.25), value: model.likedGenres)
    }

    // MARK: Actions

    /// Builds a strip — the current track (so the reel starts where you
    /// are), a run of random covers, the pick, a few after it — and glides
    /// it to the pick in one ease-out. Then the pick grows into the big card
    /// and plays.
    private func spin() {
        guard !spinning, let target = model.pick(from: pool) else { return }
        var strip = current.map { [$0] } ?? []
        strip += (0 ..< 20).compactMap { _ in pool.randomElement() }
        let landing = strip.count
        strip.append(target)
        strip += (0 ..< 3).compactMap { _ in pool.randomElement() }
        // Warm the covers so the strip isn't blank tiles mid-spin.
        ImagePrefetcher(urls: strip.compactMap(\.coverURL)).start()

        dragX = 0
        reel = strip
        reelPosition = 0
        withAnimation(.easeInOut(duration: 0.2)) { spinning = true }
        Task {
            try? await Task.sleep(for: .milliseconds(60))
            // Fast start, long smooth settle.
            withAnimation(.timingCurve(0.15, 0.65, 0.1, 1, duration: Self.spinDuration)) {
                reelPosition = CGFloat(landing)
            }
            try? await Task.sleep(for: .seconds(Self.spinDuration + 0.05))
            withAnimation(.spring(duration: 0.45, bounce: 0.25)) {
                current = target
                spinning = false
            }
            playback.toggle(target, [target])
        }
    }

    /// A verdict: teach the model, fling the card off, spin the next.
    private func judge(liked: Bool) {
        guard let current, !spinning else { return }
        model.record(current, liked: liked)
        withAnimation(.easeIn(duration: 0.2)) { dragX = liked ? 500 : -500 }
        Task {
            try? await Task.sleep(for: .seconds(0.2))
            dragX = 0
            spin()
        }
    }
}
