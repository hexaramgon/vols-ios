//
//  PlayerController.swift
//  Volspire
//

import Combine
import DesignSystem
import AVFoundation
import Kingfisher
import MediaLibrary
import Player
import Services
import SwiftUI
import UIKit
import Visualizer
import SharedUtilities

@Observable @MainActor
final class PlayerController {
    struct Display: Hashable {
        let artwork: Artwork
        /// Album artwork for contexts that should not show video (e.g. info strip thumbnail).
        let albumArtwork: Artwork
        let title: String
        let subtitle: String
        /// True when the track is a video (known from metadata) even before its
        /// AVPlayer is ready — lets the UI show a loading state instead of briefly
        /// flashing the album cover while the video player spins up.
        var isVideoTrack: Bool = false
    }

    var display: Display = .placeholder

    /// Rotation-corrected pixel size of the currently playing video (nil for audio
    /// or before it loads). Drives the full-bleed portrait-video layout in the
    /// expanded player.
    var videoAspect: CGSize?
    /// The track `videoAspect` was measured for. The aspect is deliberately
    /// left stale across a track change (clearing it bounced the layout), so
    /// this says whether it describes the CURRENT clip yet.
    private var videoAspectURL: URL?
    /// The current video's item is ready AND playing — per item, so it resets
    /// the instant a new track's player item arrives.
    private var videoPlaying = false
    /// The video can go on screen: playing, and its own aspect is known. With
    /// the previous clip's aspect a new video showed in the wrong layout for a
    /// beat (portrait full-bleed ↔ landscape box), visibly jumping in.
    var videoReady: Bool {
        videoPlaying && videoAspectURL != nil && videoAspectURL == nowPlayingMeta?.audioURL
    }
    private var videoReadyObservation: AnyCancellable?

    /// A track's background colours (the wash + the 4×4 mesh).
    struct Palette {
        let colors: [Color]
        let mesh: [Color]
    }
    /// Extracted ahead for the feed's neighbours, keyed by media URL — so a
    /// swiped-in page shows the new track's REAL background (identical to
    /// the player's once it lands: nothing changes after the swipe).
    private(set) var palettes: [URL: Palette] = [:]
    @ObservationIgnored private var paletteLoads: Set<URL> = []
    @ObservationIgnored private var paletteOrder: [URL] = []

    /// `id`'s background colours, once extracted.
    func palette(for id: MediaID) -> Palette? {
        player?.mediaState?.metaOfMedia(withID: id)?.audioURL.flatMap { palettes[$0] }
    }

    /// Cached, or extracted now (and cached).
    private func palette(for meta: MediaMeta) async -> Palette {
        if let url = meta.audioURL, let cached = palettes[url] { return cached }
        let palette = Palette(colors: await meta.colors, mesh: await meta.meshColors)
        if let url = meta.audioURL { store(palette, for: url) }
        return palette
    }

    private func store(_ palette: Palette, for url: URL) {
        // Its wash picture, ready before any page draws it.
        MeshWashCache.prepare(palette.mesh)
        // Oldest out, one at a time. Emptying the whole cache at the limit
        // also dropped the playing track's and its neighbours' colours — the
        // next swipe then drew the blurred-cover stand-in.
        if palettes[url] == nil {
            paletteOrder.append(url)
            while paletteOrder.count > 16 { palettes[paletteOrder.removeFirst()] = nil }
        }
        palettes[url] = palette
    }

    /// One track's colours (no-op if cached / in flight), extracted off the
    /// main thread at low priority.
    private func loadPalette(_ id: MediaID) async {
        guard let meta = meta(for: id), let url = meta.audioURL,
              palettes[url] == nil, !paletteLoads.contains(url) else { return }
        paletteLoads.insert(url)
        defer { paletteLoads.remove(url) }
        let span = PerfProbe.shared.begin("palette.neighbor", meta.title) // PERF-PROBE (temporary)
        defer { PerfProbe.shared.end(span) }
        let palette = await Task.detached(priority: .utility) {
            Palette(colors: await meta.colors, mesh: await meta.meshColors)
        }.value
        store(palette, for: url)
    }

    /// The track whose colours the background shows (crossfade finished).
    private(set) var paletteURL: URL?

    /// The player background is fully showing `id`'s colours.
    func paletteReady(for id: MediaID) -> Bool {
        guard let url = player?.mediaState?.metaOfMedia(withID: id)?.audioURL else { return true }
        return url == paletteURL
    }

    /// Settings → "Covers only": never show videos, only covers.
    var coversOnly: Bool { UserDefaults.standard.bool(forKey: SettingsKeys.coversOnly) }

    /// `url` plays as video now — a video track, unless it's playing from a
    /// copy saved as audio only (offline). See `MediaPlayer.playsVideo`.
    func playsVideo(_ url: URL) -> Bool {
        player?.playsVideo(url) ?? MediaPlayer.isVideoURL(url)
    }

    /// `id` is a video track whose video WILL be shown (not "Covers only").
    func showsVideo(for id: MediaID) -> Bool {
        guard !coversOnly, let url = player?.mediaState?.metaOfMedia(withID: id)?.audioURL else { return false }
        return playsVideo(url)
    }

    /// The first frame of `id`'s video, once loaded (nil for audio tracks,
    /// and with "Covers only" on).
    func videoPoster(for id: MediaID) -> VideoPoster? {
        guard !coversOnly, let url = player?.mediaState?.metaOfMedia(withID: id)?.audioURL else { return nil }
        return videoPosters[url]
    }

    /// A video track's first frame, so the full-screen feed can slide the
    /// NEXT video in as a full page (like the playing one) instead of a small
    /// cover square — and hold that frame until the real video is drawing.
    struct VideoPoster {
        let image: UIImage
        var isPortrait: Bool { image.size.height > image.size.width * 1.05 }
    }
    /// Keyed by the track's media URL.
    private(set) var videoPosters: [URL: VideoPoster] = [:]
    @ObservationIgnored private var posterLoads: Set<URL> = []
    @ObservationIgnored private var posterOrder: [URL] = []
    /// The neighbours' read-ahead (first frames, colours), started once the
    /// track has settled; replaced on every change.
    @ObservationIgnored private var neighborWarmup: Task<Void, Never>?

    var state: MediaPlayerState = .paused(media: .none)
    /// True while the current track is loading/buffering (no audio yet) — the UI
    /// shows a spinner in place of the play/pause glyph.
    var isBuffering = false
    var commandProfile: CommandProfile = .init(isSwitchTrackEnabled: false)
    /// Dominant artwork colours for the background wash (empty → brand wash).
    var colors: [Color] = []
    /// The cover shrunk to a 4×4 grid (row-major) — the background mesh's
    /// colours. Empty → the plain gradient wash.
    var meshColors: [Color] = []
    var progress: PlaybackProgress?
    /// Playback ticks (10 a second) are kept off the screen for `seconds`,
    /// then the newest one lands. For short animations of the whole player
    /// (the full-screen toggle): every tick that redrew the scrubber
    /// mid-animation made that frame jump a step ahead and the next one
    /// repeat it — a stutter every 6th frame, on every toggle. The scrubber
    /// pauses for the hold and glides to the right spot after.
    func holdProgress(for seconds: Double) {
        progressHoldUntil = CACurrentMediaTime() + seconds
        progressHoldTask?.cancel()
        progressHoldTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard let self, !Task.isCancelled else { return }
            if let held = self.heldProgress, !self.isScrubbing { self.progress = held }
            self.heldProgress = nil
        }
    }

    @ObservationIgnored fileprivate var progressHoldUntil: CFTimeInterval = 0
    @ObservationIgnored fileprivate var heldProgress: PlaybackProgress?
    @ObservationIgnored fileprivate var progressHoldTask: Task<Void, Never>?
    var isScrubbing: Bool = false
    var nowPlayingMeta: MediaMeta?
    var audioEffects: AudioEffects = .default
    /// Saved between sessions and never reset on track change, unlike
    /// `audioEffects`: it's a listening preference, not a per-track edit.
    private(set) var equalizer = PlayerController.savedEqualizer()
    /// The repeat button's mode (off → all → one). Mirrored to the player,
    /// which owns the auto-advance.
    var repeatMode: RepeatMode = .off
    /// Shuffle toggle — mirrored FROM the player (which owns the queue reorder),
    /// so shuffle-all entry points like a playlist's Shuffle button light it up too.
    var isShuffleOn = false
    /// The live play queue in play order — mirrored FROM the player (which
    /// owns it), so the queue sheet follows shuffle and new queues.
    var queue: [MediaID] = []
    /// Shows the queue sheet from the expanded player.
    var showingQueue = false
    /// When false (default), audio edits reset on track change; when true they
    /// carry to every track. Mirrors the web's "Carry to next track".
    var persistAudioEdits: Bool = false
    var showingEffectsSheet: Bool = false
    var trackDetail: ApiTrackDetail?

    /// The DISPLAYED track is marked AI-generated (`tracks.is_ai`). Set in the
    /// same step as `display` (from `aiByTrackId`, filled by the neighbours'
    /// detail read-ahead), so the title's "AI-generated" label arrives WITH
    /// the title on a skip. Keying it off `trackDetail` flashed it: that's
    /// cleared on every change and refetched async, so the label dropped
    /// out and faded back in even between two AI tracks.
    private(set) var displayIsAI = false
    /// Which track `display` shows (lowercased id) — late detail updates
    /// `displayIsAI` only for it.
    @ObservationIgnored private var displayedTrackId: String?
    /// `tracks.is_ai` per track id (lowercased), from every detail fetched —
    /// the current track's and the read-ahead's.
    @ObservationIgnored private var aiByTrackId: [String: Bool] = [:]

    /// Records a fetched detail's AI flag; updates the label if it's for the
    /// displayed track (a track whose detail wasn't read ahead).
    private func noteAI(_ detail: ApiTrackDetail) {
        let id = detail.trackId.lowercased()
        let isAI = detail.isAi == true
        aiByTrackId[id] = isAI
        if id == displayedTrackId, displayIsAI != isAI { displayIsAI = isAI }
    }
    /// Saved state reads the shared LibraryStore — the single bookmark truth —
    /// so a save/unsave made on any list is reflected here instantly (and vice
    /// versa). Workspace files aren't tracks and are never "saved".
    /// (Like state and the like/save display counts were removed with the like
    /// button — nothing rendered them; the RPCs remain in SupabaseService.)
    var isSaved: Bool {
        guard currentFileId == nil, let id = state.currentMediaID?.value else { return false }
        return library?.isSaved(id) ?? false
    }
    /// Set this to trigger navigation to an artist's profile (collapses the player).
    var pendingProfileNavigation: String?

    /// Profile behind the artist line, whichever kind of item is playing: a track's
    /// credited artist, or a workspace file's uploader (files have no `trackDetail`,
    /// so their tap used to do nothing at all).
    var currentArtistUserId: String? {
        if let fileArtist = fileArtistIdByMediaId[state.currentMediaID?.value ?? ""] { return fileArtist }
        return trackDetail?.artist?.userId
    }
    /// Non-nil when the current item is a workspace file (not a track) — drives the
    /// comments panel to load file comments instead of track comments. Derived from
    /// `fileIdByMediaId` as the queue advances.
    var currentFileId: String?
    /// Set to request the player auto-expand (e.g. tapping a workspace file).
    var pendingExpand = false
    /// Set to request the expanded player collapse (the file player's chevron).
    var pendingCollapse = false
    /// The open player covers the whole screen (fully open, not being pulled
    /// down) — the app under it stops rendering then (see OverlaidRootView).
    var coversScreen = false

    /// The on-disk copy of the playing item's audio (see MediaPlayer.localFile).
    func localAudioFile(for url: URL) -> URL? { player?.localFile(for: url) }

    /// The audio link of workspace file `fileId` — looked up from the queue
    /// itself, never `nowPlayingMeta` (that lags a beat behind a skip, and
    /// pairing the new file with the old link once drew — and saved — the
    /// previous file's waveform as this one's).
    func audioURL(forFileId fileId: String) -> URL? {
        guard let mediaId = fileIdByMediaId.first(where: { $0.value == fileId })?.key else { return nil }
        return player?.mediaState?.metaOfMedia(withID: MediaID(mediaId))?.audioURL
    }

    /// A fetchable link for `url` (signs placeholder links like playback does).
    func fetchableURL(for url: URL) async -> URL? {
        if let resolve = player?.resolveMediaURL { return await resolve(url) }
        return url
    }
    /// Track-About payload for the centered glass modal. Set by the info strip;
    /// RENDERED BY OverlaidRootView as an in-hierarchy overlay — a material
    /// inside a fullScreenCover can't blur through the presentation boundary,
    /// so presenting it would lose the glass look.
    struct AboutModalPayload: Equatable {
        let artwork: Artwork
        let title: String
        let description: String?
        let tags: [String]
        /// Track length, captured when the card opens — reading the live
        /// progress here re-rendered the card on every playback tick.
        var duration: Double? = nil
    }

    var aboutModal: AboutModalPayload?

    /// media-id → file-id for the current workspace queue. Only file items appear;
    /// track-reference items are absent so they read as normal tracks.
    private var fileIdByMediaId: [String: String] = [:]
    /// Uploader per workspace-file media id — a file has no `trackDetail`, so this
    /// is the only route from the playing item to a profile.
    private var fileArtistIdByMediaId: [String: String] = [:]

    /// One item in a workspace play queue.
    struct WorkspacePlayItem: Sendable {
        let mediaId: String
        let fileId: String?    // nil for a real track (track-reference file)
        let title: String
        let artist: String
        let audioURL: URL
        let coverURL: URL?
        /// Who to open when the artist line is tapped. A file has no track detail
        /// to read an artist off, so its uploader comes along with the queue item.
        var artistUserId: String?
    }

    /// Feeds the expanded player's visualizer. Installed on the player's
    /// post-effects node when the player is attached; passive until then.
    let visualizerTap = VisualizerAudioTap()

    /// Fullscreen visualizer in the expanded player, rendered full-bleed
    /// behind the controls like portrait video. Toggled by the sparkles
    /// button on the artwork slot.
    var showVisualizer = false

    /// Visualizer applies to real audio tracks only — video already owns the
    /// full-bleed layer, and workspace files aren't tracks.
    var visualizerAvailable: Bool {
        guard FeatureFlags.visualizer, currentFileId == nil, !display.isVideoTrack else { return false }
        if case .videoPlayer = display.artwork { return false }
        return true
    }

    weak var player: MediaPlayer? {
        didSet {
            observeMediaPlayerState()
            player?.applyEqualizer(equalizer)
            // Tap only when the feature is on — otherwise "off" still pays for
            // sample conversion on every audio buffer.
            if let player, FeatureFlags.visualizer {
                visualizerTap.install(on: player.visualizerAudioNode)
            } else {
                visualizerTap.remove()
            }
        }
    }

    weak var mediaState: MediaState?

    /// The shared library store (set by `Dependencies`) — saved state and the
    /// save mutation route through it so every surface stays in sync.
    weak var library: LibraryStore?

    /// Set by `Dependencies` so discrete player actions (like/save) can be logged.
    var analytics: AnalyticsService?

    private var cancellables = Set<AnyCancellable>()
    /// Workspace items already given one fresh-link retry since they last
    /// played (see `handlePlaybackFailure`).
    private var linkRetriedMediaIDs: Set<MediaID> = []
    private let supabaseService = SupabaseService()
    private var lastFetchedTrackId: String?

    /// True when a track is loaded — i.e. the mini player is visible above the
    /// tab bar. THE mini-player predicate (don't re-roll `display.title.isEmpty`).
    var hasMedia: Bool { !display.title.isEmpty }

    /// The mini player's occupied height above the tab bar (0 when hidden).
    var miniPlayerAllowance: CGFloat { hasMedia ? ViewConst.compactNowPlayingHeight + 16 : 0 }

    /// MEASURED height of the custom floating tab bar — written by RootTabView's
    /// onGeometryChange (it varies with Dynamic Type). Default matches the
    /// design-size bar so first layout is right.
    var tabBarHeight: CGFloat = 52

    /// The tab-root scroll clearance WITHOUT the mini player: home safe area +
    /// the floating tab bar. The static form (design-size bar) exists for the
    /// rare view with no controller in scope.
    static var baseBottomInset: CGFloat { ViewConst.safeAreaInsets.bottom + 52 }

    /// Bottom content inset for scrolls that sit under the floating tab bar,
    /// growing when the mini player is showing — shared by every tab-root and
    /// pushed list screen (was copy-pasted 15×). Uses the MEASURED bar height,
    /// so large Dynamic Type can't underlap content.
    var contentBottomInset: CGFloat { ViewConst.safeAreaInsets.bottom + tabBarHeight + miniPlayerAllowance }

    /// True when the current video is clearly portrait (taller than wide) — drives
    /// the full-bleed TikTok/Reels-style backdrop in the expanded player.
    var isPortraitVideo: Bool {
        guard let a = videoAspect, a.width > 0, a.height > 0 else { return false }
        return a.height > a.width * 1.05
    }

    /// The raw AVPlayer backing the current video, for a full-screen backdrop layer.
    var videoAVPlayer: AVPlayer? {
        if case let .videoPlayer(player) = display.artwork { return player }
        return nil
    }

    var playPauseButton: ButtonType {
        switch state {
        case .playing: .pause
        case .paused: .play
        }
    }

    /// True while the current track is loading and can't be controlled yet — the
    /// play/pause button is disabled + dimmed during this window.
    var isLoadingTrack: Bool { isBuffering && state.isPlaying }

    var backwardButton: ButtonType { .backward }
    var forwardButton: ButtonType { .forward }

    func onPlayPause() {
        player?.togglePlayPause()
    }

    /// Plays a workspace folder's files as a queue (so Next/Previous move through
    /// the folder), starting at `mediaId`. File items load file comments instead of
    /// track ones; otherwise they use the same player as tracks (artwork panel,
    /// swipe to comments) minus the info strip.
    func playWorkspace(_ items: [WorkspacePlayItem], startAt mediaId: String) {
        guard !items.isEmpty else { return }
        var map: [String: String] = [:]
        var artistMap: [String: String] = [:]
        for item in items where item.fileId != nil {
            map[item.mediaId] = item.fileId
            artistMap[item.mediaId] = item.artistUserId
        }
        fileIdByMediaId = map
        fileArtistIdByMediaId = artistMap
        currentFileId = map[mediaId]
        Task {
            for item in items {
                await mediaState?.addTrack(
                    Media(
                        id: MediaID(item.mediaId),
                        meta: MediaMeta(artwork: item.coverURL, title: item.title, artist: item.artist, artistId: item.artistUserId, audioURL: item.audioURL)
                    )
                )
            }
            player?.play(MediaID(mediaId), of: items.map { MediaID($0.mediaId) })
        }
    }

    /// Plays a single track outside any list context (e.g. a shared-track card in a
    /// DM). Registers it, then plays a one-item queue as a normal (non-workspace)
    /// track.
    func playSingle(_ media: Media) {
        guard media.meta.audioURL != nil else { return }
        fileIdByMediaId = [:]
        fileArtistIdByMediaId = [:]
        currentFileId = nil
        Task {
            await mediaState?.addTrack(media)
            player?.play(media.id, of: [media.id])
        }
    }

    func onForward() {
        player?.forward()
    }

    /// `alwaysPrevious`: go to the previous item even when more than 3s in
    /// (instead of restarting the current one).
    func onBackward(alwaysPrevious: Bool = false) {
        player?.backward(alwaysPrevious: alwaysPrevious)
    }

    /// Straight to the previous track (no restart-if-3s-in) — the full-screen
    /// video swipe.
    func onPreviousTrack() {
        player?.backward(alwaysPrevious: true)
    }

    /// The repeat button: cycles off → all → one → off.
    func cycleRepeat() {
        repeatMode = repeatMode.next
        player?.repeatMode = repeatMode
    }

    /// Toggle queue shuffle (the shuffle button). State flows back via the
    /// player's `shuffleEnabled` publisher.
    func toggleShuffle() {
        player?.setShuffle(!isShuffleOn)
    }

    /// Sign-out teardown: what was playing, plus the user's own settings.
    func resetForSignOut() {
        clearPlayback()
        persistAudioEdits = false
        applyEqualizer(.flat)
    }

    /// Drops everything tied to what was playing — the player itself is
    /// cleared by `MediaPlayer.reset()`, whose publishers then reset the
    /// mirrored display/progress/state here. The user's equalizer stays.
    func clearPlayback() {
        trackDetail = nil
        lastFetchedTrackId = nil
        fileIdByMediaId = [:]
        fileArtistIdByMediaId = [:]
        linkRetriedMediaIDs = []
        currentFileId = nil
        repeatMode = .off
        audioEffects = .default
        showVisualizer = false
        showingQueue = false
        pendingProfileNavigation = nil
        pendingExpand = false
    }

    /// The playhead right now, to the millisecond — for marking a moment
    /// (a comment's start / end). `progress` lags it by up to a tick.
    var currentTime: TimeInterval {
        player?.currentTime ?? progress?.elapsedTime ?? 0
    }

    func seek(to time: TimeInterval) {
        // Optimistically reflect the new position so the scrubber doesn't snap back
        // to the stale elapsed time for a moment before the player's next progress
        // tick (every 0.5s) lands — that was the "rubber band" on release.
        if let duration = progress?.duration {
            progress = PlaybackProgress(elapsedTime: time, duration: duration)
        }
        player?.seek(to: time)
    }

    func applyEffects(_ effects: AudioEffects) {
        audioEffects = effects
        player?.applyEffects(effects)
    }

    func applyEqualizer(_ settings: AudioEqualizer) {
        equalizer = settings
        player?.applyEqualizer(settings)
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: Self.equalizerKey)
        }
    }

    /// Gains + frequencies as JSON. (The old 3-band gains lived under
    /// "player.equalizerGains" — never shipped, so not migrated.)
    private static let equalizerKey = "player.equalizer"

    private static func savedEqualizer() -> AudioEqualizer {
        guard let data = UserDefaults.standard.data(forKey: equalizerKey),
              let saved = try? JSONDecoder().decode(AudioEqualizer.self, from: data)
        else { return .flat }
        return saved
    }

    /// Saves/unsaves the current track through the shared LibraryStore (which
    /// flips the bookmark optimistically and rolls back on failure).
    func toggleSave() async {
        guard currentFileId == nil, let trackId = state.currentMediaID?.value, let library else { return }
        let next = !isSaved
        analytics?.log(next ? .trackSaved : .trackUnsaved, trackId: trackId)
        await library.setSaved(next, trackId: trackId)
    }
}

private extension PlayerController {
    /// A track couldn't play. Workspace files stream from signed links that
    /// expire after an hour (a folder opened earlier still holds the old one):
    /// fetch a fresh link and retry once before telling the user. Track media
    /// is signed fresh at every load (`MediaPlayer.resolveMediaURL`), so
    /// anything else goes straight to the toast.
    func handlePlaybackFailure(_ id: MediaID) {
        guard fileIdByMediaId[id.value] != nil,
              !linkRetriedMediaIDs.contains(id),
              let meta = mediaState?.metaOfMedia(withID: id),
              let staleURL = meta.audioURL
        else {
            ToastCenter.shared.show("Couldn't play this track.", style: .error)
            return
        }
        linkRetriedMediaIDs.insert(id)
        Task {
            guard let fresh = await StorageService().signUrl(bucket: .files, pathOrUrl: staleURL.absoluteString),
                  let freshURL = URL(string: fresh), freshURL != staleURL,
                  // Still the item the user is on.
                  state.currentMediaID == id
            else {
                ToastCenter.shared.show("Couldn't play this track.", style: .error)
                return
            }
            await mediaState?.addTrack(Media(id: id, meta: MediaMeta(
                artwork: meta.artwork, title: meta.title, subtitle: meta.subtitle,
                description: meta.description, artist: meta.artist, artistId: meta.artistId,
                audioURL: freshURL, duration: meta.duration, timestamp: meta.timestamp
            )))
            player?.skip(to: id)
        }
    }

    private func observeMediaPlayerState() {
        guard let player else { return }
        // Inline audio starting pauses the main player (ExclusiveAudio).
        ExclusiveAudio.shared.pauseMainPlayer = { [weak self] in
            guard let self, self.state.isPlaying else { return }
            self.onPlayPause()
        }
        cancellables.removeAll()
        player.$state
            .sink { [weak self] state in
                guard let self else { return }
                // One sound at a time: starting the main player stops any
                // inline clip / voice note / sample preview (ExclusiveAudio).
                if state.isPlaying, !self.state.isPlaying { ExclusiveAudio.shared.mainPlayerStarted() }
                // PERF-PROBE (temporary)
                if state.currentMediaID != self.state.currentMediaID {
                    let meta = state.currentMediaID.flatMap { self.meta(for: $0) }
                    PerfProbe.shared.mark("track.change", "\(meta?.title ?? "?") video=\(meta?.audioURL.map(MediaPlayer.isVideoURL) ?? false)")
                }
                self.state = state
                // Whether the current queue item is a workspace file (vs a track).
                self.currentFileId = self.fileIdByMediaId[state.currentMediaID?.value ?? ""]
                self.fetchTrackDetailIfNeeded()
                self.preloadNeighbors()
            }
            .store(in: &cancellables)

        player.$commandProfile
            .sink { [weak self] commandProfile in
                if let commandProfile {
                    self?.commandProfile = commandProfile
                }
            }
            .store(in: &cancellables)

        player.$avPlayer
            .sink { [weak self] avPlayer in self?.observeVideoReadiness(avPlayer) }
            .store(in: &cancellables)

        // "Covers only" flipped in Settings: redraw the playing track now
        // (cover ⇄ video), not at the next track.
        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .map { _ in UserDefaults.standard.bool(forKey: SettingsKeys.coversOnly) }
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak player] _ in
                guard let self, let player else { return }
                Task { await self.updateDisplay(withMeta: player.nowPlayingMeta, avPlayer: player.avPlayer) }
                self.preloadNeighbors()
            }
            .store(in: &cancellables)

        player.$nowPlayingMeta
            .combineLatest(player.$avPlayer)
            .sink { [weak self] meta, avPlayer in
                guard let self else { return }
                Task {
                    await self.updateDisplay(withMeta: meta, avPlayer: avPlayer)
                }
            }.store(in: &cancellables)

        player.$progress
            .sink { [weak self] prog in
                guard let self else { return }
                // Audio is actually flowing — a later failure of this item
                // earns a fresh link retry again.
                if let prog, prog.duration > 0, let id = self.state.currentMediaID {
                    self.linkRetriedMediaIDs.remove(id)
                }
                guard !self.isScrubbing else { return }
                // Held (see `holdProgress`): keep the newest tick for later.
                if CACurrentMediaTime() < self.progressHoldUntil {
                    self.heldProgress = prog
                    return
                }
                self.progress = prog
            }
            .store(in: &cancellables)

        player.$isBuffering
            .sink { [weak self] buffering in self?.isBuffering = buffering }
            .store(in: &cancellables)

        player.$shuffleEnabled
            .sink { [weak self] enabled in self?.isShuffleOn = enabled }
            .store(in: &cancellables)

        player.$items
            .sink { [weak self] items in self?.queue = items }
            .store(in: &cancellables)

        player.$failedMediaID
            .compactMap { $0 }
            .sink { [weak self] id in self?.handlePlaybackFailure(id) }
            .store(in: &cancellables)
    }

    /// Follows the video player's CURRENT item: false the moment it swaps,
    /// true once that item is ready AND actually playing — "ready" alone
    /// arrives a beat before the first frame draws, which showed a black box
    /// between the cover and the video.
    func observeVideoReadiness(_ avPlayer: AVPlayer?) {
        videoPlaying = false
        guard let avPlayer else {
            videoReadyObservation = nil
            return
        }
        let playing = avPlayer.publisher(for: \.timeControlStatus).map { $0 == .playing }
        // Per item: starts false, turns true once ready + playing (+ a beat
        // for the first frame), then stays true for that item — a pause or a
        // rebuffer must not swap the video back to the cover.
        videoReadyObservation = avPlayer.publisher(for: \.currentItem)
            .map { item -> AnyPublisher<Bool, Never> in
                guard let item else { return Just(false).eraseToAnyPublisher() }
                return item.publisher(for: \.status)
                    .map { $0 == .readyToPlay }
                    .combineLatest(playing)
                    .map { $0 && $1 }
                    .scan(false) { shown, now in shown || now }
                    .removeDuplicates()
                    .map { ready -> AnyPublisher<Bool, Never> in
                        ready
                            ? Just(true).delay(for: .milliseconds(150), scheduler: DispatchQueue.main).eraseToAnyPublisher()
                            : Just(false).eraseToAnyPublisher()
                    }
                    .switchToLatest()
                    .eraseToAnyPublisher()
            }
            .switchToLatest()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] ready in
                if ready { PerfProbe.shared.mark("video.ready") } // PERF-PROBE (temporary)
                self?.videoPlaying = ready
            }
    }

    func updateDisplay(withMeta meta: MediaMeta?, avPlayer: AVPlayer?) async {
        nowPlayingMeta = meta
        if let meta {
            // "Covers only": a video track is displayed exactly like audio.
            let isVideo = !coversOnly && (meta.audioURL.map(playsVideo) ?? false)

            let albumArtwork: Artwork = .placeholder(meta.artwork, name: meta.title)
            let artwork: Artwork
            if isVideo, let avPlayer {
                artwork = .videoPlayer(avPlayer)
            } else {
                artwork = albumArtwork
            }

            // The player publishes the meta with its state already on this
            // track, so its id is the displayed one.
            let shownId = player?.state.currentMediaID?.value
            let trackKey = shownId.flatMap { fileIdByMediaId[$0] == nil ? $0.lowercased() : nil }
            display = .init(
                artwork: artwork,
                albumArtwork: albumArtwork,
                title: meta.title,
                subtitle: meta.artist ?? "",
                isVideoTrack: isVideo
            )
            // Same step as `display`: the label rides the title's transition.
            displayedTrackId = trackKey
            displayIsAI = trackKey.flatMap { aiByTrackId[$0] } ?? false

            // Load the video's real (rotation-corrected) aspect so the expanded
            // player can go full-bleed for portrait clips.
            if isVideo {
                // It's a video track: KEEP the current full-screen state and resolve
                // the new size in the background. Never clear here — the player item
                // and its size aren't ready yet while buffering, and clearing would
                // bounce the panel up and back down. Retry until the size resolves
                // (re-fetching currentItem each time, since it's nil mid-load),
                // re-checking the track token so a since-changed track is ignored.
                let token = meta.audioURL
                if let player = avPlayer {
                    Task { [weak self] in
                        for _ in 0 ..< 20 {
                            if let item = player.currentItem,
                               let aspect = await Self.loadVideoAspect(item) {
                                guard let self, self.nowPlayingMeta?.audioURL == token else { return }
                                self.videoAspect = aspect
                                self.videoAspectURL = token
                                return
                            }
                            try? await Task.sleep(for: .milliseconds(350))
                            guard let self, self.nowPlayingMeta?.audioURL == token else { return }
                        }
                        // Never resolved: show the video anyway (in whatever
                        // layout the last aspect gives) rather than hide it.
                        guard let self, self.nowPlayingMeta?.audioURL == token else { return }
                        self.videoAspectURL = token
                    }
                }
            } else {
                // Confirmed a non-video track → not full screen.
                videoAspect = nil
                videoAspectURL = nil
            }

            // Read-ahead tracks already have theirs (see `loadPalette`).
            let paletteSpan = PerfProbe.shared.begin("palette.current", meta.title) // PERF-PROBE (temporary)
            let palette = await palette(for: meta)
            PerfProbe.shared.end(paletteSpan)
            let newColors = palette.colors
            let newMesh = palette.mesh
            // A newer track may have landed while the palette was extracted.
            guard nowPlayingMeta?.audioURL == meta.audioURL else { return }
            colors = newColors
            meshColors = newMesh
            // "Ready" once the background has finished its 0.5s crossfade to
            // these colours — a swipe's page lifts only then, never onto the
            // previous track's mesh or a half-blend.
            let url = meta.audioURL
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(550))
                guard let self, self.nowPlayingMeta?.audioURL == url else { return }
                self.paletteURL = url
            }
        } else {
            display = .placeholder
            displayedTrackId = nil
            displayIsAI = false
            nowPlayingMeta = nil
            // Don't clear videoAspect here — meta goes momentarily nil between
            // tracks, and clearing would bounce a full-screen video's panel up. The
            // next track's `updateDisplay` sets it correctly (or clears it if the
            // next track is confirmed non-video).
            colors = [] // no artwork → the background's brand-wash fallback
            meshColors = []
        }
    }

    /// Reads a video's natural size and applies its preferred transform, so a
    /// portrait clip recorded on a landscape sensor reports as portrait. Stays
    /// MainActor-isolated (the `await`s free the actor during the metadata I/O) so
    /// the non-Sendable `AVPlayerItem` never crosses an isolation boundary.
    static func loadVideoAspect(_ item: AVPlayerItem) async -> CGSize? {
        let asset = item.asset
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let size = try? await track.load(.naturalSize),
              let transform = try? await track.load(.preferredTransform)
        else { return nil }
        let resolved = size.applying(transform)
        let w = abs(resolved.width), h = abs(resolved.height)
        guard w > 0, h > 0 else { return nil }
        return CGSize(width: w, height: h)
    }

    // MARK: Feed neighbours

    /// TikTok-style read-ahead for the feed: the covers of the previous and
    /// next two items, and the next two tracks' details (the RPC is cached,
    /// so landing on them reads from memory). Audio for the next two is
    /// prefetched by the player itself.
    /// Grabs the first frame of each video among `ids` (once per URL).
    private func loadVideoPosters(_ ids: [MediaID]) {
        for id in ids {
            Task { [weak self] in await self?.loadVideoPoster(id) }
        }
    }

    /// One video's first frame (no-op if cached / in flight / not a video).
    private func loadVideoPoster(_ id: MediaID) async {
        guard !coversOnly, let url = meta(for: id)?.audioURL, playsVideo(url),
              videoPosters[url] == nil, !posterLoads.contains(url) else { return }
        posterLoads.insert(url)
        defer { posterLoads.remove(url) }
        let span = PerfProbe.shared.begin("poster", meta(for: id)?.title ?? "?") // PERF-PROBE (temporary)
        defer { PerfProbe.shared.end(span) }
        // 1. Saved from an earlier visit (survives relaunches): instant.
        let key = "video-poster|" + url.absoluteString
        if let saved = await Self.savedPoster(key) {
            storePoster(saved, for: url)
            return
        }
        // 2. The video file itself if it's already on disk (played or read
        //    ahead) — no network. 3. Otherwise the remote file: queue URLs
        //    are `volspire-media://`, signed like playback does.
        let source: URL?
        if let local = player?.cachedFile(for: url) {
            source = local
        } else if let resolve = player?.resolveMediaURL {
            source = await resolve(url)
        } else {
            source = url
        }
        guard let source, let image = await Self.firstFrame(of: source) else { return }
        storePoster(image, for: url)
        // Kept on disk as a JPEG, so the next visit skips the decode (and,
        // for a remote video, the download of its first chunk).
        if let data = image.jpegData(compressionQuality: 0.82) {
            try? await KingfisherManager.shared.cache.storeToDisk(data, forKey: key)
        }
    }

    private func storePoster(_ image: UIImage, for url: URL) {
        // Oldest out, one at a time (a screen-sized frame each). Emptying the
        // lot at the limit also dropped the neighbours' frames — the next
        // swipe to a video then showed black until its frame reloaded.
        if videoPosters[url] == nil {
            posterOrder.append(url)
            while posterOrder.count > 8 { videoPosters[posterOrder.removeFirst()] = nil }
        }
        videoPosters[url] = VideoPoster(image: image)
    }

    /// A first frame saved by `loadVideoPoster`, read from disk only (kept
    /// out of the image memory cache — `videoPosters` is the memory copy).
    private static func savedPoster(_ key: String) async -> UIImage? {
        await withCheckedContinuation { continuation in
            KingfisherManager.shared.cache.retrieveImageInDiskCache(forKey: key) { result in
                continuation.resume(returning: (try? result.get()) ?? nil)
            }
        }
    }

    /// The frame playback starts on (t = 0), rotation-corrected, at screen size.
    static func firstFrame(of url: URL) async -> UIImage? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        let px = UIScreen.size.height * UIScreen.displayScale
        generator.maximumSize = CGSize(width: px, height: px)
        guard let cgImage = try? await generator.image(at: .zero).image else { return nil }
        return UIImage(cgImage: cgImage)
    }

    private func preloadNeighbors() {
        guard let player, let current = state.currentMediaID else { return }
        // Neighbours of OUR `state`: this runs inside the player's `$state`
        // sink, which fires BEFORE the player's own `state` updates — its
        // `neighborID(_:)` / `neighborMeta(_:)` still answer for the previous
        // track (the next cover was never prefetched: a placeholder on skip).
        let neighbor = { (offset: Int) in player.neighborID(of: current, offset) }
        // The playing track's own first frame: right away.
        loadVideoPosters([current])
        // The neighbours' colours and first frames go one at a time at low
        // priority (never all at once: several remote video decodes together
        // compete with whatever is animating). Nearest first; two ahead, so a
        // second swipe straight after the first still lands on a picture.
        let neighbors = [1, -1, 2].compactMap(neighbor)
        // Colours first and right away, two tracks ahead: they're cheap
        // (~45 ms each, off the main thread), and a second swipe straight
        // after the first lands on a page that needs them — without them it
        // drew the blurred-cover stand-in, then switched to the wash.
        let paletteAhead = [1, 2, -1].compactMap(neighbor)
        neighborWarmup?.cancel()
        neighborWarmup = Task(priority: .utility) { [weak self] in
            for id in paletteAhead {
                guard !Task.isCancelled, let self else { return }
                await self.loadPalette(id)
            }
            PerfProbe.shared.mark("neighbors.warmup") // PERF-PROBE (temporary)
            for id in neighbors {
                guard !Task.isCancelled, let self else { return }
                await self.loadVideoPoster(id)
            }
        }
        let covers = [1, 2, -1].compactMap(neighbor).compactMap { meta(for: $0)?.artwork }
        ArtworkView.prefetch(covers, side: RegularNowPlaying.coverSide)
        let ids = [1, 2].compactMap(neighbor).map(\.value)
            .filter { fileIdByMediaId[$0] == nil && $0 != state.currentMediaID?.value }
        guard !ids.isEmpty else { return }
        Task { [weak self, supabaseService] in
            for id in ids {
                // Also learns each one's AI flag, so the label is ready on landing.
                if let detail = try? await supabaseService.getTrackMetadata(trackId: id) {
                    self?.noteAI(detail)
                }
            }
        }
    }

    func fetchTrackDetailIfNeeded() {
        guard let trackId = state.currentMediaID?.value else { return }
        // Reset per-item UI state + audio effects ONLY on a genuine change of what's
        // playing — a self-healing re-fetch of the SAME track must NOT wipe the
        // user's speed/pitch. Runs for workspace files too: it used to sit below
        // the file early-return, so a track's speed carried into a folder file.
        if lastFetchedTrackId?.caseInsensitiveCompare(trackId) != .orderedSame {
            lastFetchedTrackId = trackId
            trackDetail = nil
            // New item starts at 1× unless "carry edits" is on.
            if !persistAudioEdits, audioEffects != .default {
                applyEffects(.default)
            }
        }
        // A workspace file isn't a track — no track detail / like / save to fetch.
        if currentFileId != nil {
            trackDetail = nil
            return
        }
        // Already have THIS track's detail? Nothing to do. Case-insensitive because a
        // MediaID.value and the RPC's `track_id` can differ in case across queue sources
        // ([[user-id-casing]]). Keying off the loaded detail (not `lastFetchedTrackId`)
        // is what self-heals: landing on a track whose fetch was dropped/superseded
        // during rapid skipping still (re)fetches instead of early-returning.
        if let loaded = trackDetail?.trackId,
           loaded.caseInsensitiveCompare(trackId) == .orderedSame { return }
        // Independent RPCs, fetched in parallel — serialized, every track skip
        // paid two round-trips before the like/save glyphs settled.
        Task {
            // Saved state — separate RPC, mirrors the web's get_track_interaction_status.
            if let status = try? await supabaseService.getTrackInteractionStatus(trackId: trackId) {
                guard state.currentMediaID?.value.caseInsensitiveCompare(trackId) == .orderedSame else { return }
                // Saved truth lives in the shared store; feed it the server's
                // answer (it ignores ids with an optimistic write in flight).
                library?.reconcileSaved(trackId: trackId, isSaved: status.isSaved)
            }
        }
        Task {
            do {
                let detail = try await supabaseService.getTrackMetadata(trackId: trackId)
                noteAI(detail)
                // Write only if this track is STILL the one playing — guard against the
                // CURRENT media id (what `detailLoaded` compares), not the last-requested
                // one, so a superseded fetch can't leave the strip stuck shimmering.
                guard state.currentMediaID?.value.caseInsensitiveCompare(trackId) == .orderedSame else { return }
                trackDetail = detail
            } catch {
                debugLog("[PlayerController] getTrackMetadata failed: \(error)")
            }
        }
    }
}

extension MediaMeta {
    /// Dominant artwork colours — EMPTY when there's no artwork (or extraction
    /// fails), so the player background falls back to the brand wash instead of
    /// tinting grey. (Both consumers are NowPlayingBackground instances.)
    var colors: [Color] {
        get async {
            guard let artwork else { return [] }
            // .fair (10k px), not .high (100k px): the histogram feeds a blurred
            // background wash, where the two are indistinguishable — .high cost
            // ~20MB of transient allocation per track skip.
            return await artwork
                .image?
                .dominantColorFrequencies(with: .fair)?
                .map { Color(uiColor: $0.color) } ?? []
        }
    }
}

extension MediaMeta {
    /// The cover averaged down to 4×4 pixels, row-major from the top-left —
    /// one colour per mesh point, so the background echoes the cover's layout
    /// as well as its palette. Done once per track (a 16-pixel draw); empty
    /// when there's no artwork.
    var meshColors: [Color] {
        get async {
            guard let artwork, let cg = await artwork.image?.cgImage else { return [] }
            let side = 4
            var pixels = [UInt8](repeating: 0, count: side * side * 4)
            let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
                guard let ctx = CGContext(
                    data: buffer.baseAddress, width: side, height: side,
                    bitsPerComponent: 8, bytesPerRow: side * 4,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
                ) else { return false }
                ctx.interpolationQuality = .high
                ctx.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
                return true
            }
            guard drawn else { return [] }
            return (0..<(side * side)).map { i in
                Color(red: Double(pixels[i * 4]) / 255,
                      green: Double(pixels[i * 4 + 1]) / 255,
                      blue: Double(pixels[i * 4 + 2]) / 255)
            }
        }
    }
}

extension PlayerController {
    /// Any queue item's metadata — what the feed's pages draw.
    func meta(for id: MediaID) -> MediaMeta? {
        player?.mediaState?.metaOfMedia(withID: id)
    }

    /// The queue item `offset` steps from `id` (the feed's centre page).
    func neighborID(of id: MediaID, _ offset: Int) -> MediaID? {
        player?.neighborID(of: id, offset)
    }

    /// Plays exactly the track the feed landed on.
    func skip(to id: MediaID) {
        player?.skip(to: id)
    }
}

// MARK: - Queue editing

extension PlayerController {
    /// "Play next" / "Add to queue" from a track's options. Starts playback
    /// when nothing is loaded.
    func enqueue(_ media: Media, _ placement: MediaPlayer.QueuePlacement) {
        guard let player, media.meta.audioURL != nil else {
            ToastCenter.shared.show("Couldn't add this track.", style: .error)
            return
        }
        let wasEmpty = queue.isEmpty
        Task {
            await player.enqueue(media, placement)
            guard !wasEmpty else { return }
            ToastCenter.shared.show(placement == .next ? "Playing next" : "Added to queue")
        }
    }

    func moveQueueItems(fromOffsets source: IndexSet, toOffset destination: Int) {
        player?.moveQueueItems(fromOffsets: source, toOffset: destination)
    }

    func removeFromQueue(_ id: MediaID) {
        player?.removeFromQueue(id)
    }

    /// Drops every queued track by a (just-blocked) artist. Matches the
    /// artist id when the item carries one, else the username (release and
    /// playlist rows only come with a username).
    func removeQueuedTracks(byArtist userId: String, username: String) {
        guard let player else { return }
        let uid = userId.lowercased(), name = username.lowercased()
        let theirs = player.items.filter { id in
            guard let meta = meta(for: id) else { return false }
            if let artistId = meta.artistId { return artistId.lowercased() == uid }
            return !name.isEmpty && meta.artist?.lowercased() == name
        }
        for id in theirs { player.removeFromQueue(id) }
    }

    func clearUpNext() {
        player?.clearUpNext()
    }
}

extension PlayerController.Display {
    static var placeholder: Self {
        .init(
            artwork: .placeholder(),
            albumArtwork: .placeholder(),
            title: "",
            subtitle: ""
        )
    }
}
