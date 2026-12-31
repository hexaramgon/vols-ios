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

    @State private var model = LoopingPreviewModel()
    /// Previews play only while the app's in front: another app or the lock
    /// screen stops them (with their sound); coming back picks them up again.
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        // A grid has a card per track but plays one at a time: the player and
        // its layer exist only for the card that's playing.
        Color.clear
            .overlay {
                if hasVideo, let player = model.player {
                    PreviewVideoLayer(player: player) { model.frameReady() }
                        .opacity(model.showing ? 1 : 0)
                        .animation(.easeOut(duration: 0.3), value: model.showing)
                }
            }
            .allowsHitTesting(false)
            .onChange(of: active, initial: true) { _, _ in update() }
            .onChange(of: sound) { _, _ in update() }
            .onChange(of: playing) { _, _ in update() }
            .onChange(of: scenePhase) { _, _ in update() }
            .onDisappear { model.teardown() }
            .accessibilityHidden(true)
    }

    private func update() {
        if active, scenePhase == .active {
            model.play(url, hasVideo: hasVideo, sound: sound, playing: playing)
        } else {
            model.teardown()
        }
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
    @ObservationIgnored private var loaded = false
    @ObservationIgnored private var soundOn = false
    @ObservationIgnored private var wantsPlay = true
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
            if playing { player?.play() } else { player?.pause() }
            return
        }
        load(url)
    }

    func teardown() {
        loadTask?.cancel()
        loadTask = nil
        itemObservations = []
        player?.pause()
        looper?.disableLooping()
        looper = nil
        player?.removeAllItems()
        // Only on a change: every write redraws the card.
        if player != nil { player = nil }
        loaded = false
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
            looper = AVPlayerLooper(player: player, templateItem: item)
            // The looper's copies get their tracks once ready — apply the
            // audio state to each then (and to every later copy).
            itemObservations = (looper?.loopingPlayerItems ?? []).map { looped in
                looped.observe(\.status, options: [.initial, .new]) { [weak self] it, _ in
                    guard it.status == .readyToPlay else { return }
                    Task { @MainActor [weak self] in self?.applyAudio() }
                }
            }
            applyAudio()
            if wantsPlay { player.play() } else { player.pause() }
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
/// Scrolling: cards take turns in reading order (left, right, next row), each
/// for the same stretch of scroll — half a row (`scrollTurn`).
///
/// Still: when the page isn't moving, the turn passes to the next card on
/// screen every `dwell` seconds, wrapping round. Not while the sound is on:
/// what you're listening to doesn't switch away.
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
    private(set) var soundOn = false
    /// Whether sound should be on by itself right now — set by the grid.
    @ObservationIgnored var startsWithSound: () -> Bool = { false }

    /// How long each card has the turn when the page is still.
    static let dwell: TimeInterval = 10
    /// How much of a cover has to be in view for it to play. On most iPhones a
    /// cover is whole for its entire turn; on short screens (or over the mini
    /// player) this lets it keep its full turn with an edge tucked under.
    private static let minVisible: CGFloat = 0.75

    /// Each card's place in reading order.
    @ObservationIgnored private var rank: [String: Int] = [:]
    /// The grid's top on screen (global) — set by PreviewColumns.
    @ObservationIgnored var gridTop: CGFloat? {
        didSet { if gridTop != oldValue { update() } }
    }

    /// The chrome over the bottom of the screen (tab bar + mini player) —
    /// set by the grid from `PlayerController.contentBottomInset`.
    @ObservationIgnored var bottomInset: CGFloat = 0 {
        didSet { if bottomInset != oldValue { update() } }
    }

    /// Card top to the next row's card top, measured (captions grow with the
    /// text size; every card's is the same height).
    @ObservationIgnored private var rowStep: CGFloat = PreviewGrid.estimatedRowStep

    /// Each eligible card's cover (global). Written every scroll frame, so
    /// not observed — only `activeId` changing re-renders.
    @ObservationIgnored private var spots: [String: CGRect] = [:]
    /// What scrolling alone would pick; a new value hands the turn back to
    /// scrolling.
    @ObservationIgnored private var scrollPick: String?
    /// Set by the still-page rotation; cleared when scrolling picks anew.
    @ObservationIgnored private var rotated: String?
    @ObservationIgnored private var activeSince = Date.now

    /// The part of the screen previews play in: under the top bar, above the
    /// tab bar / mini player.
    private static func stage(bottomInset: CGFloat) -> ClosedRange<CGFloat> {
        let top = ViewConst.safeAreaInsets.top + 52
        let bottom = UIScreen.size.height - max(bottomInset, ViewConst.safeAreaInsets.bottom)
        return top ... max(top, bottom)
    }

    /// The line turns follow: the middle of the stage, so a row plays from as
    /// soon to as late as it's in view.
    private static func focus(bottomInset: CGFloat) -> CGFloat {
        let stage = stage(bottomInset: bottomInset)
        return (stage.lowerBound + stage.upperBound) / 2
    }

    /// How much has to sit under the grid so its last card gets its turn too
    /// (TikTok's grid never ends; ours does): the last row's middle has to
    /// scroll half a turn above the focus line. Fill it with real content (the
    /// profile's closing card), not blank.
    /// `bottomInset`: the chrome already cleared (tab bar, mini player).
    static func endRoom(bottomInset: CGFloat) -> CGFloat {
        let below = UIScreen.size.height - bottomInset - focus(bottomInset: bottomInset)
        return max(24, below + PreviewGrid.estimatedRowStep / 4
            - PreviewGrid.coverHeight / 2 - PreviewGrid.captionHeight)
    }

    /// The grid's cards in reading order, whenever they change.
    func setOrder(_ ids: [String]) {
        rank = Dictionary(ids.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        update()
    }

    /// `frame`: the card's frame, caption included (global); nil = out of the
    /// running.
    func report(_ id: String, frame: CGRect?) {
        spots[id] = frame.map { CGRect(x: $0.minX, y: $0.minY, width: $0.width, height: PreviewGrid.coverHeight) }
        if let frame { rowStep = frame.height + PreviewGrid.rowSpacing }
        update()
    }

    private func update() {
        let pick = scrollTurn()
        if pick != scrollPick {
            scrollPick = pick
            rotated = nil
            if pick != nil { refreshSound() }
        }
        // A rotated-to card that left the screen gives the turn back.
        if let r = rotated, visible[r] == nil { rotated = nil }
        let next = rotated ?? scrollPick
        if next != activeId { activeId = next }
    }

    /// Runs the still-page rotation while the grid is on screen (`.task`).
    /// `autoplays` off: nothing is playing, so nothing takes turns.
    func run(autoplays: Bool) async {
        guard autoplays else { return }
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(500))
            guard !soundOn, Date.now.timeIntervalSince(activeSince) >= Self.dwell else { continue }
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

    /// The cards in the running: enough of the cover on the stage.
    private var visible: [String: CGRect] {
        let stage = Self.stage(bottomInset: bottomInset)
        return spots.filter { _, frame in
            let shown = min(frame.maxY, stage.upperBound) - max(frame.minY, stage.lowerBound)
            return shown >= frame.height * Self.minVisible
        }
    }

    /// Whose turn it is, from scroll position alone.
    ///
    /// Rows are one height, so a row has the turn while its covers' middle is
    /// within half a row of the focus line: its left card for the first half of that
    /// stretch, its right card for the second. Each card's turn is therefore
    /// exactly half a row of scrolling. If that card can't play (it's
    /// the main player's track), the nearest one that can takes it.
    private func scrollTurn() -> String? {
        guard let gridTop else { return nil }
        let past = Self.focus(bottomInset: bottomInset) - PreviewGrid.coverHeight / 2 - gridTop
        let turn = Int((past / (rowStep / 2)).rounded(.down)) + 1
        return visible.keys
            .compactMap { id in rank[id].map { (id: id, rank: $0) } }
            .min { (abs($0.rank - turn), $0.rank) < (abs($1.rank - turn), $1.rank) }?.id
    }

    /// The next card on screen in reading order, wrapping.
    private func advance() {
        let order = visible.keys.sorted { rank[$0] ?? .max < rank[$1] ?? .max }
        guard order.count > 1 else { return }
        let i = activeId.flatMap { order.firstIndex(of: $0) } ?? -1
        rotated = order[(i + 1) % order.count]
        activeId = rotated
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
/// profile's Selected work): two columns of matching 4:5 covers with their
/// words underneath (PreviewCardCaption), one card previewing at a time.
enum PreviewGrid {
    /// A cover's width ÷ height.
    static let aspect: CGFloat = 4.0 / 5.0
    /// Screen edge ↔ card, and between the columns.
    static let gutter: CGFloat = 12
    /// Between a card's caption and the next card down.
    static let rowSpacing: CGFloat = 18
    static let cornerRadius: CGFloat = Radius.panel

    /// A cover's height on this screen (two columns between gutters).
    @MainActor static var coverHeight: CGFloat { (UIScreen.size.width - 3 * gutter) / 2 / aspect }
    /// The caption under it, gap included, about.
    static let captionHeight: CGFloat = 44
    /// A row's height until the cards have been measured.
    @MainActor static var estimatedRowStep: CGFloat { coverHeight + captionHeight + rowSpacing }
}

/// The preview grids' two lazy columns (PreviewGrid), filled left, right, next
/// row. `card` gets each item's index in `items`.
struct PreviewColumns<Item, Card: View>: View {
    let items: [Item]
    let id: (Item) -> String
    /// Gets the reading order whenever the cards change.
    var coordinator: PreviewCoordinator?
    @ViewBuilder let card: (Int, Item) -> Card

    private struct Entry: Identifiable { let id: String; let index: Int }

    var body: some View {
        HStack(alignment: .top, spacing: PreviewGrid.gutter) {
            ForEach(0 ..< 2, id: \.self) { column in
                LazyVStack(spacing: PreviewGrid.rowSpacing) {
                    ForEach(stride(from: column, to: items.count, by: 2).map { Entry(id: id(items[$0]), index: $0) }) { e in
                        card(e.index, items[e.index])
                    }
                }
                .frame(maxWidth: .infinity, alignment: .top)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { coordinator?.gridTop = $0 }
        .onChange(of: items.map(id), initial: true) { _, ids in coordinator?.setOrder(ids) }
    }
}
