//
//  AutoplayPreview.swift
//  Volspire
//
//  An inline, looping preview of a track (the portfolio grid's TikTok-style
//  autoplay). Plays while `active`; `sound` decides whether it's heard.
//  Lets its player go when it stops being active or leaves the screen.
//
//  Muted, it's silent by construction: the whole file is loaded once, with
//  its audio track DISABLED. The app's session is non-mixing `.playback`, so
//  a merely muted player rendering audio could still take the session and
//  cut off another app's music just by scrolling past; with the audio track
//  off there's nothing to take. Turning `sound` on enables that track on the
//  same item (no reload — the picture doesn't blink) and unmutes; the caller
//  pauses the main player first (PreviewCoordinator).
//
//  An audio-only track has nothing to show muted, so it loads only once
//  `sound` is on. Video: the cover shows until the first frame is drawn;
//  the video fades in over it.
//

import AVFoundation
import DesignSystem
import Kingfisher
import Player
import Services
import SharedUtilities
import SwiftUI

/// Whether previews may play by themselves right now: Settings → Playback,
/// the network, and iOS's own Auto-Play Video Previews. Off, a card's speaker
/// still plays it.
@MainActor @propertyWrapper
struct PreviewAutoplay: DynamicProperty {
    @AppStorage(SettingsKeys.autoplayPreviews) private var enabled = true
    @AppStorage(SettingsKeys.previewsOnCellular) private var onCellular = true

    var wrappedValue: Bool {
        enabled && UIAccessibility.isVideoAutoplayEnabled
            && (onCellular || !NetworkMonitor.shared.status.isExpensive)
    }
}

/// Whether previews are heard without tapping a speaker (the Spotlight and
/// the preview grids).
@MainActor
enum PreviewSound {
    private static let mutedKey = "previewsMuted"

    /// You muted a preview with its speaker: they all stay muted until you
    /// unmute one.
    static var muted: Bool {
        get { UserDefaults.standard.bool(forKey: mutedKey) }
        set { UserDefaults.standard.set(newValue, forKey: mutedKey) }
    }

    /// On, unless you muted them, previews don't play by themselves, or
    /// something's already playing: a track here, or another app's music
    /// (starting ours would stop it).
    static func startsOn(autoplays: Bool, mainPlayer: MediaPlayer) -> Bool {
        autoplays && !muted && !mainPlayer.state.isPlaying
            && !AVAudioSession.sharedInstance().isOtherAudioPlaying
    }
}

struct AutoplayPreview: View {
    let url: URL
    let hasVideo: Bool
    let active: Bool
    let sound: Bool
    /// Loaded but held (false): paused on its current frame, keeping its
    /// place — Explore's Spotlight pauses mid-swipe instead of resetting.
    var playing = true
    /// Loaded ahead of its turn: paused on its first frame, unseen, so it's
    /// moving the moment its turn starts. (Loading only then took longer than
    /// most turns last while scrolling: the video never got to show.)
    var waiting = false
    /// It's loaded and can play: how long it is, in seconds.
    var onReady: (TimeInterval) -> Void = { _ in }

    @State private var model = LoopingPreviewModel()
    /// Previews play only while the app's in front: another app or the lock
    /// screen stops them (with their sound); coming back picks them up again.
    @Environment(\.scenePhase) private var scenePhase
    @Environment(PlayerController.self) private var playerController

    /// The open player hides the whole page. The page stays as it is under
    /// there (nothing disappears), so a preview has to ask.
    private var covered: Bool { playerController.coversScreen }

    var body: some View {
        // A grid has a card per track but plays one at a time: the player and
        // its layer exist only for the card that's playing.
        Color.clear
            .overlay {
                if hasVideo, let player = model.player {
                    PreviewVideoLayer(player: player) { model.frameReady() }
                        .opacity(model.showing && !waiting ? 1 : 0)
                        .animation(.easeOut(duration: 0.3), value: model.showing && !waiting)
                }
            }
            .allowsHitTesting(false)
            .onChange(of: active, initial: true) { _, _ in update() }
            .onChange(of: sound) { _, _ in update() }
            .onChange(of: playing) { _, _ in update() }
            .onChange(of: waiting) { _, _ in update() }
            .onChange(of: scenePhase) { _, _ in update() }
            .onChange(of: covered) { _, _ in update() }
            .onDisappear { model.teardown() }
            .accessibilityHidden(true)
    }

    private func update() {
        guard active || waiting, scenePhase == .active else {
            model.teardown()
            return
        }
        // Under the open player: held on its frame (it's there when the
        // player's pulled down), and nothing new starts loading.
        if covered, !model.loaded { return }
        model.onReady = onReady
        model.play(url, hasVideo: hasVideo, sound: sound, playing: playing && !waiting && !covered)
    }
}

@MainActor
@Observable
final class LoopingPreviewModel {
    /// Made when the preview first plays, let go by `teardown`.
    private(set) var player: AVQueuePlayer?
    /// True once a frame is actually on the layer (cover hidden under the
    /// video). Keyed to `isReadyForDisplay`, not playback starting — playing
    /// can begin a beat before the first frame, which flashed an empty /
    /// mis-framed layer over the cover.
    private(set) var showing = false

    func frameReady() {
        if loaded, !showing { showing = true }
    }

    @ObservationIgnored private var looper: AVPlayerLooper?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private(set) var loaded = false
    @ObservationIgnored private var soundOn = false
    @ObservationIgnored private var wantsPlay = true
    @ObservationIgnored var onReady: (TimeInterval) -> Void = { _ in }
    /// `onReady` has been told about this load (the looper has several copies).
    @ObservationIgnored private var toldReady = false
    @ObservationIgnored private var looperObservation: NSKeyValueObservation?
    @ObservationIgnored private var itemObservations: [NSKeyValueObservation] = []
    private func makePlayer() -> AVQueuePlayer {
        let player = AVQueuePlayer()
        player.isMuted = true
        player.preventsDisplaySleepDuringVideoPlayback = false
        return player
    }

    func play(_ url: URL, hasVideo: Bool, sound: Bool, playing: Bool = true) {
        // Audio-only and muted: nothing to show or hear.
        guard hasVideo || sound else { teardown(); return }
        soundOn = sound
        wantsPlay = playing
        if loaded {
            // Mute ↔ sound on the SAME item: the audio track switched on or
            // off in place — no reload, so the picture never blinks. Held:
            // paused where it is.
            applyAudio()
            applyBuffer()
            if playing { player?.play() } else { player?.pause() }
            return
        }
        load(url)
    }

    func teardown() {
        loadTask?.cancel()
        loadTask = nil
        looperObservation = nil
        itemObservations = []
        player?.pause()
        looper?.disableLooping()
        looper = nil
        player?.removeAllItems()
        // Only on a change: every write redraws the card.
        if player != nil { player = nil }
        loaded = false
        toldReady = false
        if showing { showing = false }
    }

    /// The whole file, looping. Its audio track stays DISABLED while muted:
    /// with no audio rendering, a preview can't take the (non-mixing)
    /// session and cut off another app's music just by scrolling past.
    private func load(_ url: URL) {
        loadTask?.cancel()
        loaded = true
        loadTask = Task { [weak self] in
            guard let playable = await StorageService().playableURL(url) else { return }
            guard let self, !Task.isCancelled else { return }
            let item = AVPlayerItem(asset: AVURLAsset(url: playable))
            let player = makePlayer()
            self.player = player
            let looper = AVPlayerLooper(player: player, templateItem: item)
            self.looper = looper
            // It makes its copies once it has read the file: none yet.
            looperObservation = looper.observe(\.status, options: [.initial, .new]) { [weak self] looper, _ in
                guard looper.status == .ready else { return }
                Task { @MainActor [weak self] in self?.watchCopies() }
            }
            applyAudio()
            if wantsPlay { player.play() } else { player.pause() }
        }
    }

    /// The looper's copies get their tracks once ready — apply the audio state
    /// to each then.
    private func watchCopies() {
        itemObservations = (looper?.loopingPlayerItems ?? []).map { looped in
            looped.observe(\.status, options: [.initial, .new]) { [weak self] it, _ in
                guard it.status == .readyToPlay else { return }
                let length = it.duration.seconds
                Task { @MainActor [weak self] in
                    self?.applyAudio()
                    self?.tellReady(length)
                }
            }
        }
        applyAudio()
        applyBuffer()
    }

    private func tellReady(_ length: TimeInterval) {
        guard loaded, !toldReady else { return }
        toldReady = true
        onReady(length)
    }

    /// Held, it fetches only its opening seconds: it may never get to play.
    private func applyBuffer() {
        for item in looper?.loopingPlayerItems ?? [] {
            item.preferredForwardBufferDuration = wantsPlay ? 0 : 3
        }
    }

    private func applyAudio() {
        for item in looper?.loopingPlayerItems ?? [] {
            for track in item.tracks where track.assetTrack?.mediaType == .audio {
                track.isEnabled = soundOn
            }
        }
        player?.isMuted = !soundOn
    }
}

/// The preview grids' one-at-a-time rule: every card gets the same turn.
///
/// Scrolling: cards take turns in reading order, each for the same stretch of
/// scroll, as long a one as the page allows (PreviewPlan). The next ones load
/// ahead (`upNext`), so a turn is spent playing, not loading.
///
/// Still: when the page isn't moving, a card plays once through, or for
/// `longestTurn` if it's longer, then the turn passes to the next card on
/// screen, wrapping round. Not while the sound is on: what you're listening to
/// doesn't switch away.
///
/// `soundOn` is the grid-wide speaker (carries to the next card as on
/// TikTok). On by itself when nothing else is playing (`PreviewSound`).
/// Turning it on pauses the main player; the main player starting turns it
/// off, until you scroll on with nothing playing.
@MainActor
@Observable
final class PreviewCoordinator {
    private(set) var activeId: String? {
        didSet { if activeId != oldValue { activeSince = .now } }
    }
    /// The cards to have loaded and waiting: the next three the way the page
    /// is moving (a video takes about two turns to load). Not the one just
    /// left: a second player paused with its sound still open made every
    /// change of turn drop frames.
    private(set) var upNext: Set<String> = []
    private(set) var soundOn = false
    /// Whether sound should be on by itself right now — set by the grid.
    @ObservationIgnored var startsWithSound: () -> Bool = { false }
    /// Whether the open player hides the grid right now — set by the grid.
    @ObservationIgnored var isCovered: () -> Bool = { false }

    /// The most a card gets when the page is still; a shorter preview gets its
    /// own length.
    private static let longestTurn: TimeInterval = 15
    /// How much of a cover is on screen for the whole of its turn.
    private static let minVisible: CGFloat = 0.75

    /// The grid's top on screen (global) — set by PreviewColumns.
    @ObservationIgnored var gridTop: CGFloat? {
        didSet {
            guard gridTop != oldValue else { return }
            settleDirection()
            update()
        }
    }

    /// The chrome over the bottom of the screen (tab bar + mini player) —
    /// set by the grid from `PlayerController.contentBottomInset`.
    @ObservationIgnored var bottomInset: CGFloat = 0 {
        didSet { if bottomInset != oldValue { retime(keeping: false) } }
    }

    /// The grid's cards in reading order, and where each one sits.
    @ObservationIgnored private var ids: [String] = []
    @ObservationIgnored private var rank: [String: Int] = [:]
    @ObservationIgnored private var plan = PreviewPlan(covers: [], caption: 0, spacing: 0)
    /// Another page of cards is on its way.
    @ObservationIgnored private var more = false
    /// Where the grid's top is on screen with the page scrolled all the way
    /// up (`upperBound`) and all the way down.
    @ObservationIgnored private var travel: ClosedRange<CGFloat>?
    /// PreviewPlan's boundaries: card i's turn is `turns[i] ..< turns[i + 1]`.
    @ObservationIgnored private var turns: [CGFloat] = []

    /// The cards that can play: laid out, and not the main player's track.
    @ObservationIgnored private var available: Set<String> = []
    @ObservationIgnored private var movingDown = true
    /// The furthest the page has got the way it's moving (a `gridTop`).
    @ObservationIgnored private var furthest: CGFloat?
    /// How far back from there counts as turning around. Less is a finger
    /// wobbling or the page settling, and each turn swaps the three waiting
    /// players for three others, loaded from scratch.
    private static let turnTravel: CGFloat = 24
    /// What scrolling alone would pick; a new value hands the turn back to
    /// scrolling.
    @ObservationIgnored private var scrollPick: String?
    /// Set by the still-page rotation; cleared when scrolling picks anew.
    @ObservationIgnored private var rotated: String?
    @ObservationIgnored private var activeSince = Date.now
    /// How long each loaded preview is, in seconds.
    @ObservationIgnored private var lengths: [String: TimeInterval] = [:]

    /// The part of the screen previews play in: under the top bar, above the
    /// tab bar / mini player.
    private static func stage(bottomInset: CGFloat) -> ClosedRange<CGFloat> {
        let top = ViewConst.safeAreaInsets.top + ViewConst.headerBandHeight
        let bottom = UIScreen.size.height - max(bottomInset, ViewConst.safeAreaInsets.bottom)
        return top ... max(top, bottom)
    }

    /// How much has to sit under a grid (PreviewPlan.endRoom), with
    /// `bottomInset` of the screen's bottom already cleared.
    static func endRoom(bottomInset: CGFloat) -> CGFloat {
        let stage = stage(bottomInset: bottomInset)
        return PreviewPlan.endRoom(stage: stage.upperBound - stage.lowerBound)
    }

    /// The grid's cards, whenever they or the page around them change.
    func layOut(_ ids: [String], _ plan: PreviewPlan, more: Bool, travel: ClosedRange<CGFloat>?) {
        // More cards on the end: the turns already taken stay as they were,
        // so nothing on screen changes hands by itself.
        let extends = self.ids.count <= ids.count && ids.starts(with: self.ids)
            && plan.cards.starts(with: self.plan.cards)
        self.ids = ids
        self.plan = plan
        self.more = more
        self.travel = travel
        rank = Dictionary(ids.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        retime(keeping: extends)
    }

    /// `available`: the card's laid out and isn't the main player's track.
    func report(_ id: String, available on: Bool) {
        guard available.contains(id) != on else { return }
        if on { available.insert(id) } else { available.remove(id) }
        update()
    }

    /// How far the page has scrolled the grid up past the top of the stage.
    private var scrolled: CGFloat? {
        gridTop.map { Self.stage(bottomInset: bottomInset).lowerBound - $0 }
    }

    /// Works the turns out again. `keeping`: up to the end of the current one,
    /// once you've scrolled to it (a page still settling starts over).
    private func retime(keeping: Bool) {
        let stage = Self.stage(bottomInset: bottomInset)
        let reach = travel.map { stage.lowerBound - $0.upperBound ... stage.lowerBound - $0.lowerBound }
            ?? -.infinity ... .infinity
        var kept: ArraySlice<CGFloat> = []
        if keeping, let y = scrolled, let first = turns.first, y >= first, y > reach.lowerBound + 1 {
            kept = turns.prefix(PreviewPlan.turn(at: y, in: turns) + 2)
        }
        turns = plan.turns(stage: stage.upperBound - stage.lowerBound, visible: Self.minVisible,
                           reach: reach, more: more, kept: kept)
        update()
    }

    /// Which way the page is moving (`gridTop` falls as it moves down).
    private func settleDirection() {
        guard let gridTop else { furthest = nil; return }
        guard let furthest else { self.furthest = gridTop; return }
        let back = movingDown ? gridTop - furthest : furthest - gridTop
        if back > Self.turnTravel { movingDown.toggle() }
        if back <= 0 || back > Self.turnTravel { self.furthest = gridTop }
    }

    private func update() {
        let turn = currentTurn
        let pick = turn.flatMap(scrollTurn)
        if pick != scrollPick {
            scrollPick = pick
            rotated = nil
            if pick != nil { refreshSound() }
        }
        // A rotated-to card that left the screen gives the turn back.
        if let r = rotated, !(available.contains(r) && shown(r) >= Self.minVisible) { rotated = nil }
        let next = rotated ?? scrollPick
        if next != activeId { activeId = next }
        lineUp()
    }

    /// Who loads next: the three after the one playing, or before the grid's
    /// reached, its first three.
    private func lineUp() {
        let at = activeId.flatMap { rank[$0] } ?? -1
        let ahead = movingDown || at < 0 ? [at + 1, at + 2, at + 3] : [at - 1, at - 2, at - 3]
        let waiting = Set(ahead.filter(ids.indices.contains).map { ids[$0] })
        if waiting != upNext { upNext = waiting }
        // Everyone else has been let go, and loads again for their next turn.
        lengths = lengths.filter { $0.key == activeId || waiting.contains($0.key) }
    }

    /// A card's preview has loaded. If its turn has already begun, it counts
    /// from here: until now there was nothing to see.
    func ready(_ id: String, length: TimeInterval) {
        lengths[id] = length
        if id == activeId { activeSince = .now }
    }

    /// How long the card that's playing has on a still page.
    private var turnLength: TimeInterval {
        guard let length = activeId.flatMap({ lengths[$0] }), length.isFinite, length > 0 else { return Self.longestTurn }
        return min(length, Self.longestTurn)
    }

    /// Runs the still-page rotation while the grid is on screen (`.task`).
    /// `autoplays` off: nothing is playing, so nothing takes turns.
    func run(autoplays: Bool) async {
        guard autoplays else { return }
        while !Task.isCancelled {
            // Up to the moment it ends, so a short one doesn't start over first.
            let left = turnLength - Date.now.timeIntervalSince(activeSince)
            try? await Task.sleep(for: .seconds(left > 0 ? min(left, 0.5) : 0.5))
            // Nobody's looking: the turn waits, and starts over after.
            if isCovered() { activeSince = .now; continue }
            guard !soundOn, Date.now.timeIntervalSince(activeSince) >= turnLength else { continue }
            advance()
        }
    }

    /// A new card's turn by scrolling, or back on the page: sound on if it
    /// should be. Not when the main player pauses: pausing means quiet.
    func refreshSound() {
        let on = (soundOn && !PreviewSound.muted) || startsWithSound()
        if on != soundOn { soundOn = on }
    }

    func setSound(_ on: Bool, mainPlayer: MediaPlayer) {
        PreviewSound.muted = !on
        // Pause the main player before the preview's audio starts.
        if on, mainPlayer.state.isPlaying { mainPlayer.togglePlayPause() }
        soundOn = on
        // A fresh full turn for what you've just unmuted / muted.
        activeSince = .now
    }

    /// The main player started: previews go quiet.
    func mainPlayerStarted() {
        if soundOn { soundOn = false }
    }

    // MARK: -

    /// How much of a card's cover is on the stage, 0 ... 1.
    private func shown(_ id: String) -> CGFloat {
        guard let gridTop, let i = rank[id], plan.cards.indices.contains(i) else { return 0 }
        let stage = Self.stage(bottomInset: bottomInset), card = plan.cards[i]
        let top = gridTop + card.top
        return max(0, min(top + card.cover, stage.upperBound) - max(top, stage.lowerBound)) / card.cover
    }

    /// Whose turn it is, from scroll position alone; nil before the first
    /// card has come up.
    private var currentTurn: Int? {
        guard let y = scrolled, let first = turns.first,
              y >= first || shown(ids[0]) >= Self.minVisible else { return nil }
        return PreviewPlan.turn(at: y, in: turns)
    }

    /// The card that plays on that turn: its own, or if it can't (it's the
    /// main player's track), the nearest one that can.
    private func scrollTurn(_ turn: Int) -> String? {
        available.filter { shown($0) >= 0.5 }
            .compactMap { id in rank[id].map { (id: id, rank: $0) } }
            .min { (abs($0.rank - turn), $0.rank) < (abs($1.rank - turn), $1.rank) }?.id
    }


    /// The next card on screen in reading order, wrapping.
    private func advance() {
        let order = available.filter { shown($0) >= Self.minVisible }.sorted { rank[$0] ?? .max < rank[$1] ?? .max }
        guard order.count > 1 else { return }
        let i = activeId.flatMap { order.firstIndex(of: $0) } ?? -1
        rotated = order[(i + 1) % order.count]
        activeId = rotated
        movingDown = true
        furthest = gridTop
        lineUp()
    }
}

/// The preview's video layer (aspect-fill), reporting when it first has a
/// frame to show (`AVPlayerLayer.isReadyForDisplay`).
private struct PreviewVideoLayer: UIViewRepresentable {
    let player: AVPlayer
    let onReady: () -> Void

    func makeUIView(context: Context) -> LayerView {
        let view = LayerView()
        view.playerLayer.videoGravity = .resizeAspectFill
        view.playerLayer.player = player
        view.onReady = onReady
        view.observe()
        return view
    }

    func updateUIView(_ uiView: LayerView, context: Context) {
        uiView.onReady = onReady
        if uiView.playerLayer.player !== player { uiView.playerLayer.player = player }
    }

    final class LayerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
        var onReady: (() -> Void)?
        private var readyObservation: NSKeyValueObservation?

        func observe() {
            readyObservation = playerLayer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] layer, _ in
                guard layer.isReadyForDisplay else { return }
                DispatchQueue.main.async { self?.onReady?() }
            }
        }
    }
}

/// A video's FIRST frame as a still (Explore's Spotlight shows it in place
/// of a cover). Pulled from the file once and cached for the session;
/// `placeholder` until it's ready.
struct VideoFirstFrame<Placeholder: View>: View {
    let url: URL
    @ViewBuilder let placeholder: () -> Placeholder

    @State private var image: UIImage?

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                placeholder()
            }
        }
        .task(id: url) {
            image = await VideoFirstFrameCache.shared.image(for: url)
        }
        .accessibilityHidden(true)
    }
}

@MainActor
final class VideoFirstFrameCache {
    static let shared = VideoFirstFrameCache()
    private let cache = NSCache<NSURL, UIImage>()
    private var inFlight: [URL: Task<UIImage?, Never>] = [:]

    func image(for url: URL) async -> UIImage? {
        if let hit = cache.object(forKey: url as NSURL) { return hit }
        if let running = inFlight[url] { return await running.value }
        let task = Task<UIImage?, Never> {
            guard let playable = await StorageService().playableURL(url) else { return nil }
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: playable))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 900, height: 900)
            // The very first frame, exactly.
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            guard let (cg, _) = try? await generator.image(at: .zero) else { return nil }
            return UIImage(cgImage: cg)
        }
        inFlight[url] = task
        let result = await task.value
        inFlight[url] = nil
        if let result { cache.setObject(result, forKey: url as NSURL) }
        return result
    }
}

/// The preview grids' layout (Explore's "Fresh from your community" and the
/// profile's Selected work): two columns, each cover the shape of its own
/// media, with its words underneath (PreviewCardCaption), one card previewing
/// at a time. The gaps are small so the media is big: a taller card also
/// means a longer turn.
enum PreviewGrid {
    /// The tallest and widest a cover goes (width ÷ height); media past
    /// either is cropped to it. Landscape is shown square: at its own shape
    /// it's the smallest card on the page.
    static let shapes: ClosedRange<CGFloat> = 9.0 / 16.0 ... 1
    /// Screen edge ↔ card, and between the columns.
    static let gutter: CGFloat = 4
    /// Between a card's caption and the next card down.
    static let rowSpacing: CGFloat = 18
    static let captionGap: CGFloat = 8
    static let cornerRadius: CGFloat = Radius.panel

    @MainActor static var columnWidth: CGFloat { (UIScreen.size.width - 3 * gutter) / 2 }

    /// A cover's height for media of this shape. Whole points, so a column's
    /// cards add up to exactly where PreviewPlan says they are.
    @MainActor static func coverHeight(_ shape: CGFloat) -> CGFloat {
        (columnWidth / min(max(shape, shapes.lowerBound), shapes.upperBound)).rounded()
    }
}

/// The preview grids' two lazy columns (PreviewGrid). `card` gets each item's
/// index in `items`, and draws its cover `PreviewGrid.coverHeight` tall.
struct PreviewColumns<Item, Card: View>: View {
    let items: [Item]
    let id: (Item) -> String
    /// The item's media's width ÷ height.
    let shape: (Item) -> CGFloat
    var cover: (Item) -> URL? = { _ in nil }
    /// Another page of items is on its way.
    var more = false
    /// Gets the layout whenever it changes.
    var coordinator: PreviewCoordinator?
    @ViewBuilder let card: (Int, Item) -> Card

    /// The words under a cover, measured (they grow with the text size; every
    /// card's are the same height).
    @State private var caption: CGFloat = 36
    /// The grid's top on the page (PreviewPage).
    @State private var pageTop: CGFloat?
    @Environment(\.previewPageTravel) private var pageTravel

    private struct Entry: Identifiable { let id: String; let index: Int }
    private struct Layout: Equatable {
        let ids: [String]
        let plan: PreviewPlan
        let more: Bool
        let travel: ClosedRange<CGFloat>?
    }

    var body: some View {
        let plan = PreviewPlan(covers: items.map { PreviewGrid.coverHeight(shape($0)) },
                               caption: PreviewGrid.captionGap + caption, spacing: PreviewGrid.rowSpacing)
        let travel = pageTop.flatMap { top in pageTravel.map { $0.lowerBound + top ... $0.upperBound + top } }
        HStack(alignment: .top, spacing: PreviewGrid.gutter) {
            ForEach(0 ..< 2, id: \.self) { column in
                LazyVStack(spacing: PreviewGrid.rowSpacing) {
                    ForEach(items.indices.filter { plan.cards[$0].column == column }
                        .map { Entry(id: id(items[$0]), index: $0) }) { e in
                        card(e.index, items[e.index])
                            .frame(height: plan.cards[e.index].cover + plan.caption, alignment: .top)
                            .onAppear { warmCovers(after: e.index) }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .top)
            }
        }
        // Said outright: left to itself, a lazy column guesses the height of
        // the cards it hasn't made yet, and laid the whole page out again
        // each time a new one proved it wrong.
        .frame(height: plan.height, alignment: .top)
        .background(alignment: .top) {
            PreviewCardCaption(title: " ", artist: " ", plays: 0)
                .hidden()
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { caption = $0 }
        }
        .onGeometryChange(for: PreviewGridPlace.self) {
            PreviewGridPlace(screen: $0.frame(in: .global).minY, page: $0.frame(in: .named(PreviewPage.space)).minY)
        } action: {
            if $0.page != pageTop { pageTop = $0.page }
            coordinator?.gridTop = $0.screen
        }
        .onChange(of: Layout(ids: items.map(id), plan: plan, more: more, travel: travel), initial: true) { _, new in
            coordinator?.layOut(new.ids, new.plan, more: new.more, travel: new.travel)
        }
        .onChange(of: items.first.map(id), initial: true) { _, _ in warmCovers(after: -1) }
    }

    /// The next few cards' covers, ready to draw before they come up: decoded
    /// as each card appeared, they dropped frames.
    private func warmCovers(after index: Int) {
        for item in items.dropFirst(index + 1).prefix(6) {
            guard let url = cover(item) else { continue }
            KFImage.prefetchDownsampled([url], side: PreviewGridCover.side(shape(item)), decoded: true)
        }
    }
}

/// A grid's top on screen, and on its page.
private struct PreviewGridPlace: Equatable { let screen, page: CGFloat }

// MARK: - The page a grid is on

extension EnvironmentValues {
    /// Where the page's top is on screen, scrolled all the way down ... up.
    @Entry fileprivate var previewPageTravel: ClosedRange<CGFloat>?
}

extension View {
    /// On the scroll view of a page with a preview grid: tells the grid how
    /// far the page scrolls, so turns are only given scrolling there is.
    func previewPage() -> some View { modifier(PreviewPage()) }
    /// On that scroll view's content.
    func previewPageContent() -> some View { coordinateSpace(.named(PreviewPage.space)) }
}

private struct PreviewPage: ViewModifier {
    nonisolated static let space = "previewPage"

    /// How far the page scrolls, end to end.
    @State private var length: CGFloat?
    /// The scroll view's top on screen: where the page's own top rests.
    @State private var top: CGFloat?

    func body(content: Content) -> some View {
        content
            .environment(\.previewPageTravel, travel)
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { top = $0 }
            // Its length only: nothing here changes as it scrolls.
            .onScrollGeometryChange(for: CGFloat.self) { geo in
                max(0, geo.contentSize.height + geo.contentInsets.top + geo.contentInsets.bottom - geo.visibleRect.height)
            } action: { _, new in length = new }
    }

    private var travel: ClosedRange<CGFloat>? {
        guard let length, let top else { return nil }
        return top - length ... top
    }
}
