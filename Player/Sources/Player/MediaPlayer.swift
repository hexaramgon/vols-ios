//
//  MediaPlayer.swift
//  Volspire
//

import AVFoundation
import Combine
import MediaLibrary
import SharedUtilities
import UIKit

public enum MediaPlayerState: Equatable, Hashable {
    case playing(media: MediaID)
    case paused(media: MediaID?)
}

@MainActor
public final class MediaPlayer {
    public weak var mediaState: MediaState?
    /// The live play queue, in play order (shuffled when shuffle is on).
    /// Published so the app's queue sheet follows reorders and new queues.
    @Published public private(set) var items: [MediaID] = []

    @Published public private(set) var progress: PlaybackProgress?
    @Published public private(set) var state: MediaPlayerState
    /// True while the current track is loading/buffering and no audio is playing
    /// yet — distinct from `state` (which reflects the intended play/pause).
    @Published public private(set) var isBuffering = false
    @Published public private(set) var commandProfile: CommandProfile?
    @Published public private(set) var nowPlayingMeta: MediaMeta?
    @Published public private(set) var avPlayer: AVPlayer?
    @Published public var audioEffects: AudioEffects = .default
    /// Set when a track couldn't be played (download / decode / engine
    /// failure) — the player is paused on it by then. Emits on every failure,
    /// so the app can surface each one.
    @Published public private(set) var failedMediaID: MediaID?
    /// The repeat button's mode (the Spotify / Apple Music cycle): `.off` plays
    /// the queue through and stops after the last track, `.all` wraps back to
    /// the first, `.one` loops the current track when it ends. Next / Previous
    /// still move between tracks in every mode.
    public var repeatMode: RepeatMode = .off
    /// The playing track starts over when it ends instead of moving on —
    /// set while the full-screen feed is open (a feed page loops until it's
    /// swiped away). Only counts with the app in front: in the background or
    /// on the lock screen the queue plays through as usual. Independent of
    /// `repeatMode`, which it leaves alone.
    public var loopsCurrentTrack = false
    /// Whether a track that ends moves on to the next one (Settings →
    /// Playback). Asked as each track ends; repeat-all always moves on.
    public var autoplaysNext: @MainActor () -> Bool = { true }
    /// Shuffle mode. On: `items` becomes a shuffled reordering of the queue with
    /// the current track pinned first; off restores the order the queue was
    /// started with. Persists across queue swaps — a queue started while shuffle
    /// is on gets shuffled too.
    @Published public private(set) var shuffleEnabled = false
    /// The queue in the order it was handed to `play(_:of:)`, so turning shuffle
    /// off can restore it.
    private var originalItems: [MediaID] = []

    private var audioSession: AudioSession
    private var systemMediaInterface: SystemMediaInterface
    private var urlPlayer: URLAudioPlayer

    /// Turns a queued media URL into a fetchable one right before it's
    /// downloaded (play + read-ahead) — the app signs private track media
    /// here. Queue identity (MediaMeta.audioURL) stays the unsigned URL.
    public var resolveMediaURL: (@MainActor (URL) async -> URL?)? {
        get { urlPlayer.resolveRemoteURL }
        set { urlPlayer.resolveRemoteURL = newValue }
    }

    /// Offline downloads: the app's own file for a queued URL, played before
    /// the played-audio cache or the network (see `URLAudioPlayer`).
    public var localFileProvider: (@MainActor (URL) -> URL?)? {
        get { urlPlayer.localFileProvider }
        set { urlPlayer.localFileProvider = newValue }
    }

    /// Whether `url` plays as video NOW: a video track — unless it's playing
    /// from a copy saved as its audio only (offline), which shows the cover.
    /// The app's display checks use this, so they agree with the engine.
    public func playsVideo(_ url: URL) -> Bool {
        guard Self.isVideoURL(url) else { return false }
        if let local = localFileProvider?(url), !Self.isVideoURL(local) { return false }
        return true
    }

    /// Offline: a track was picked that has no copy on this device. The app
    /// says "Not available offline" (nothing starts, nothing changes).
    public var onUnavailableOffline: (@MainActor (MediaID) -> Void)?

    /// Whether `url` can start right now: online, or a copy is already on this
    /// device (playing now, played before, or read ahead). Offline mode greys
    /// out the rest.
    public func canPlayNow(_ url: URL) -> Bool {
        NetworkMonitor.snapshot.isOnline || urlPlayer.hasLocalCopy(url)
    }

    /// Post-effects audio node the visualizer taps — see `URLAudioPlayer`.
    public var visualizerAudioNode: AVAudioNode { urlPlayer.visualizerAudioNode }

    /// The downloaded file the player is playing for `url`, if that's the
    /// current item and it's on disk (lets a waveform read it without a
    /// second download).
    public func localFile(for url: URL) -> URL? { urlPlayer.localFile(for: url) }
    private var interruptedMediaID: MediaID?
    /// Where playback was when the interruption hit — restored on resume.
    private var interruptedElapsedTime: TimeInterval = 0
    /// A position to restore after a track had to be RELOADED (interruption
    /// teardown, engine loss): applied on the first progress tick once the
    /// duration is known, and only if the track is still the current one.
    private var pendingResumeSeek: (mediaID: MediaID, time: TimeInterval)?
    /// Decoded now-playing artwork, resolved once per track rather than on every
    /// system-info push (the per-tick re-decode was a real CPU cost).
    private var cachedArtwork: UIImage?
    private var cachedArtworkID: MediaID?
    /// Remote tracks download async, so `duration` isn't known at the play push.
    /// We push once when it first becomes known, then let the OS interpolate.
    private var pushedDurationForCurrentTrack = false

    public init() {
        audioSession = AudioSession()
        systemMediaInterface = SystemMediaInterface()
        urlPlayer = URLAudioPlayer()
        state = .paused(media: .none)
        commandProfile = CommandProfile(isSwitchTrackEnabled: false)
        systemMediaInterface.setRemoteCommandProfile(commandProfile!)
        audioSession.delegate = self
        systemMediaInterface.delegate = self
        urlPlayer.delegate = self
    }

    // MARK: - Public Playback Controls

    /// The local copy of a track's media, if it's already on disk (played or
    /// read ahead) — e.g. to grab a video's first frame without the network.
    public func cachedFile(for url: URL) -> URL? {
        AudioFileCache.file(for: url)
    }

    /// Whether a URL plays as video. Drives BOTH the engine's video mode and the
    /// app's display mode — one list, so they can't disagree.
    public static func isVideoURL(_ url: URL) -> Bool {
        URLAudioPlayer.videoExtensions.contains(url.pathExtension.lowercased())
    }

    /// Queue-and-play: registers every item in the shared MediaState FIRST —
    /// `play(_:of:)` rejects ids that aren't registered — deduping by id and
    /// dropping items with no audio. The one home of that invariant (it was
    /// re-implemented, with the same warning comment, in seven view models).
    public func play(_ id: MediaID, queue: [Media]) async {
        var seen = Set<MediaID>()
        let playable = queue.filter { $0.meta.audioURL != nil && seen.insert($0.id).inserted }
        if let mediaState {
            for item in playable { await mediaState.addTrack(item) }
        }
        play(id, of: playable.map(\.id))
    }

    public func togglePlayPause() {
        if state.isPlaying {
            pause()
        } else {
            resume()
        }
    }

    public func play(_ mediaID: MediaID, of items: [MediaID]) {
        guard items.contains(mediaID) else {
            debugLog("MediaPlayer Error: there is no mediaID \(mediaID) in items.")
            return
        }
        // Offline and not on the device: say so instead of a load that fails.
        guard canPlay(mediaID) else {
            onUnavailableOffline?(mediaID)
            return
        }
        originalItems = items
        self.items = shuffleEnabled ? Self.shuffledOrder(items, pinnedFirst: mediaID) : items
        guard let index = self.items.firstIndex(of: mediaID) else { return }
        playItem(at: index)
    }

    /// Turns shuffle on/off, reordering the live queue in place. The current
    /// track keeps playing: on shuffle it's pinned to the front with the rest
    /// shuffled behind it; off restores the original queue order at whatever
    /// position the track sits there.
    public func setShuffle(_ enabled: Bool) {
        guard enabled != shuffleEnabled else { return }
        shuffleEnabled = enabled
        guard !items.isEmpty else { return }
        if enabled {
            if let current = state.currentMediaID {
                items = Self.shuffledOrder(items, pinnedFirst: current)
            } else {
                items.shuffle()
            }
        } else if !originalItems.isEmpty {
            items = originalItems
        }
        // The upcoming track changed: re-point the gapless read-ahead and re-push
        // the lock-screen queue position.
        if let current = state.currentMediaID, let index = items.firstIndex(of: current) {
            prefetchNextTrack(after: index)
            updateSystemNowPlaying()
        }
    }

    public func forward() {
        // A single-track queue wraps to itself: restart instead of a dead button
        // (e.g. playing the only track on someone's profile).
        if items.count == 1 {
            loopToStart()
            return
        }
        guard items.count > 1,
              let mediaID = state.currentMediaID,
              let index = items.firstIndex(of: mediaID)
        else {
            return
        }
        // Offline: the next track that's on the device (wrapping, like online).
        guard let nextIndex = playableIndex(from: index, step: 1, wraps: true) else {
            onUnavailableOffline?(mediaID)
            return
        }
        playItem(at: nextIndex)
    }

    /// The playhead right now (see `URLAudioPlayer.currentPosition`) —
    /// `progress` only updates 10 times a second.
    public var currentTime: TimeInterval { urlPlayer.currentPosition }

    public func seek(to time: TimeInterval) {
        // Nothing loaded (the queue finished and parked on its first item):
        // there's no file to seek in yet, so remember the spot and start
        // there when Play reloads it — it used to restart from 0:00.
        if urlPlayer.currentURL == nil, let mediaID = state.currentMediaID {
            pendingResumeSeek = (mediaID, time)
            return
        }
        urlPlayer.seek(to: time)
        updateSystemNowPlaying()
    }

    /// Restart the current track from the top for a repeat-one loop or a single-track
    /// queue wrap. Same as `seek(to: 0)` but force-re-anchors the lock-screen scrubber:
    /// when the loop fires at the track's natural end, a plain push of elapsed 0 is
    /// ignored and the scrubber sticks at the end while audio restarts (see
    /// `SystemMediaInterface.setNowPlayingInfoReanchoring`).
    private func loopToStart() {
        urlPlayer.seek(to: 0)
        updateSystemNowPlaying(reanchor: true)
    }

    public func applyEffects(_ effects: AudioEffects) {
        audioEffects = effects
        urlPlayer.applyEffects(effects)
        // Push the new rate so the system scrubber keeps interpolating correctly
        // (e.g. after changing speed to 1.5×).
        updateSystemNowPlaying()
    }

    public func applyEqualizer(_ equalizer: AudioEqualizer) {
        urlPlayer.applyEqualizer(equalizer)
    }

    /// Full teardown for sign-out: stops the audio engine (dropping the
    /// prefetched next track), clears the queue and every piece of published
    /// state, wipes the lock-screen entry, and deactivates the audio session.
    /// Deletes every played/read-ahead track kept on disk. Sign-out only —
    /// track media can be private to the account that played it.
    public static func clearPlayedAudioCache() {
        AudioFileCache.clear()
    }

    public func reset() {
        urlPlayer.stop()
        items = []
        originalItems = []
        shuffleEnabled = false
        repeatMode = .off
        state = .paused(media: .none)
        progress = nil
        isBuffering = false
        nowPlayingMeta = nil
        avPlayer = nil
        cachedArtwork = nil
        cachedArtworkID = nil
        pushedDurationForCurrentTrack = false
        interruptedMediaID = nil
        interruptedElapsedTime = 0
        pendingResumeSeek = nil
        // The engine too, not just the setting: the next track would otherwise
        // keep the old speed while the player says 1×.
        audioEffects = .default
        urlPlayer.applyEffects(.default)
        updateCommandProfile()
        systemMediaInterface.clearNowPlayingInfo()
        audioSession.setActive(false)
    }

    /// Previous: restarts the current track when more than 3s in, otherwise
    /// steps back. `alwaysPrevious` skips the restart rule (the full-screen
    /// video's swipe-down, which always means "the track before this one").
    public func backward(alwaysPrevious: Bool = false) {
        // Single-track queue: previous always means "start over".
        if items.count == 1 {
            loopToStart()
            return
        }
        // If more than 3 seconds in, restart the current track. Route through
        // `seek` (not `urlPlayer` directly) so the lock-screen scrubber is pushed
        // back to 0 too — otherwise it keeps showing the old position.
        if !alwaysPrevious, urlPlayer.elapsedTime > 3 {
            seek(to: 0)
            return
        }
        guard items.count > 1,
              let mediaID = state.currentMediaID,
              let index = items.firstIndex(of: mediaID)
        else {
            return
        }
        guard let previousIndex = playableIndex(from: index, step: -1, wraps: true) else {
            onUnavailableOffline?(mediaID)
            return
        }
        playItem(at: previousIndex)
    }
}

private extension MediaPlayer {
    func resume() {
        guard let mediaID = state.currentMediaID else {
            if let first = items.first {
                play(first, of: items)
            }
            return
        }

        if urlPlayer.currentURL != nil {
            audioSession.setActive(true)
            // State first: a resume that can't start reports back through the
            // delegate, which sets it to paused.
            state = .playing(media: mediaID)
            urlPlayer.resume()
            updateCommandProfile()
            updateSystemNowPlaying()
        } else {
            if let index = items.firstIndex(of: mediaID) {
                // The engine lost the file (interruption teardown) — reload,
                // then restore the position we were at instead of starting over.
                if let elapsed = progress?.elapsedTime, elapsed > 1 {
                    pendingResumeSeek = (mediaID, elapsed)
                }
                playItem(at: index)
            }
        }
    }

    func pause() {
        guard case let .playing(mediaID) = state else { return }
        urlPlayer.pause()
        state = .paused(media: mediaID)
        updateSystemNowPlaying()
    }

    func playItem(at index: Int) {
        guard let mediaID = items[safe: index] else {
            debugLog("MediaPlayer Error: Invalid index \(index)")
            return
        }

        if case let .playing(currentID) = state, currentID == mediaID {
            return
        }

        // NOTE: do NOT call `urlPlayer.stop()` here. That's a full teardown that
        // stops the audio engine and discards the prefetched next track — which
        // reintroduces the download/buffer gap that flips the lock screen to paused
        // on skip. `play(url:)` below already stops the current track while keeping
        // the engine + read-ahead alive (gapless switch).
        //
        // Reset the published progress now so the in-app scrubber snaps back to 0
        // (the URL player won't push a tick until the new track starts).
        progress = nil
        audioSession.setActive(true)

        if let meta = mediaState?.metaOfMedia(withID: mediaID),
           let audioURL = meta.audioURL
        {
            urlPlayer.play(url: audioURL)
        } else {
            // Deleted / unavailable (its metadata is gone). Never claim it's
            // playing — that left the previous track audible under the new
            // id. Drop it and move on; nothing left to play stops the player.
            debugLog("MediaPlayer: No audio URL found for \(mediaID) — skipping")
            items.remove(at: index)
            originalItems.removeAll { $0 == mediaID }
            if items.indices.contains(index) {
                playItem(at: index)
            } else {
                reset()
            }
            return
        }

        state = .playing(media: mediaID)
        updateMeta()
        updateCommandProfile()
        prefetchNextTrack(after: index)
    }

    func canPlay(_ id: MediaID) -> Bool {
        // No metadata: playItem drops it (deleted / unavailable) — not an offline question.
        guard let url = mediaState?.metaOfMedia(withID: id)?.audioURL else { return true }
        return canPlayNow(url)
    }

    /// The first queue index `step` away from `index` (then further in that
    /// direction) that can play now. Online that's always the neighbour;
    /// offline it skips what isn't on the device. Nil when nothing can.
    func playableIndex(from index: Int, step: Int, wraps: Bool) -> Int? {
        var i = index
        for _ in 0..<max(items.count - 1, 0) {
            i += step
            if !items.indices.contains(i) {
                guard wraps else { return nil }
                i = step > 0 ? 0 : items.count - 1
            }
            if i == index { return nil }
            if canPlay(items[i]) { return i }
        }
        return nil
    }

    /// A shuffled queue order with `pinned` first — so enabling shuffle (or
    /// starting a queue with shuffle on) never interrupts the chosen track.
    static func shuffledOrder(_ items: [MediaID], pinnedFirst pinned: MediaID) -> [MediaID] {
        [pinned] + items.filter { $0 != pinned }.shuffled()
    }

    /// Download the next few tracks ahead of time (how many depends on the
    /// network — `ReadAheadPolicy`) so skipping, or a run of quick swipes in
    /// the full-screen feed, has no download gap — the lock screen never
    /// flips to paused on skip. Nearest first, a couple at a time. Read-ahead
    /// for anything outside that window is dropped, so swiping never piles up
    /// downloads.
    func prefetchNextTrack(after index: Int) {
        guard items.count > 1 else { return }
        var ahead: [URL] = []
        for step in 1...min(ReadAheadPolicy.trackCount, items.count - 1) {
            let i = (index + step) % items.count
            guard i != index,
                  let id = items[safe: i],
                  let url = mediaState?.metaOfMedia(withID: id)?.audioURL,
                  !ahead.contains(url)
            else { continue }
            // Only the nearest videos: they're far larger than audio.
            if step > ReadAheadPolicy.videoCount, MediaPlayer.isVideoURL(url) { continue }
            ahead.append(url)
        }
        urlPlayer.readAhead(ahead)
    }

    func updateCommandProfile() {
        let profile = CommandProfile(
            // Enabled for a single-track queue too — forward/backward restart
            // the track (see forward()/backward()) instead of going dead.
            isSwitchTrackEnabled: !items.isEmpty
        )
        // Only reconfigure when the profile actually changed. Re-registering
        // every MPRemoteCommandCenter handler on each resume/track switch can
        // wedge the system now-playing session — the lock screen then keeps
        // showing metadata but stops honoring play-state/rate updates.
        guard profile != commandProfile else { return }
        systemMediaInterface.setRemoteCommandProfile(profile)
        commandProfile = profile
    }

    func updateMeta() {
        guard let mediaID = state.currentMediaID,
              let meta = mediaState?.metaOfMedia(withID: mediaID)
        else { return }
        nowPlayingMeta = meta

        // Resolve the cover once per track (the expensive part) instead of on
        // every push; refresh the now-playing info when it lands.
        if cachedArtworkID != mediaID {
            cachedArtworkID = mediaID
            cachedArtwork = nil
            pushedDurationForCurrentTrack = false
            Task { [weak self] in
                let image = await meta.artwork?.image
                guard let self, self.cachedArtworkID == mediaID else { return }
                self.cachedArtwork = image
                self.updateSystemNowPlaying()
            }
        }
        updateSystemNowPlaying()
    }

    /// Pushes the system now-playing info. Cheap and synchronous: it reuses the
    /// cached artwork and sets the real elapsed time + playback rate so the OS
    /// interpolates the scrubber between pushes. Call this only when something
    /// actually changes (track, play/pause, seek, speed) — NOT on every progress
    /// tick.
    /// `reanchor: true` forces the lock-screen scrubber to snap to the pushed elapsed
    /// time — needed only when the SAME track loops on repeat, where a plain push is
    /// ignored and the scrubber sticks at the end (see `setNowPlayingInfoReanchoring`).
    func updateSystemNowPlaying(reanchor: Bool = false) {
        guard let mediaID = state.currentMediaID,
              let mediaIndex = items.firstIndex(of: mediaID),
              let nowPlayingMeta
        else { return }

        // Always publish elapsed + duration so a track change resets the lock-screen
        // scrubber to 0 (a nil here would leave the OS interpolating from the previous
        // track). The real duration is re-pushed once known via `pushedDurationForCurrentTrack`.
        let prog = NowPlayingInfo.Progress(
            elapsedTime: urlPlayer.elapsedTime,
            duration: urlPlayer.duration
        )
        if urlPlayer.duration > 0 { pushedDurationForCurrentTrack = true }
        let info = NowPlayingInfo(
            meta: nowPlayingMeta,
            artwork: cachedArtwork ?? UIImage(),
            isPlaying: state.isPlaying,
            playbackRate: Double(audioEffects.speed),
            queue: .init(index: mediaIndex, count: items.count),
            progress: prog
        )
        if reanchor {
            systemMediaInterface.setNowPlayingInfoReanchoring(info)
        } else {
            systemMediaInterface.setNowPlayingInfo(info)
        }
    }
}

public extension MediaPlayerState {
    var currentMediaID: MediaID? {
        switch self {
        case let .paused(mediaID): mediaID
        case let .playing(mediaID): mediaID
        }
    }

    var isPlaying: Bool {
        if case .playing = self {
            return true
        }
        return false
    }
}

// MARK: - AudioSessionDelegate

extension MediaPlayer: AudioSessionDelegate {
    func audioSessionInterruptionBegan() {
        // Apple's guidance: by the time `.began` arrives the system has ALREADY
        // interrupted our session — do not deactivate it again; just bring our
        // own state in line. (We reactivate on resume.)
        urlPlayer.invalidateSoftPause()
        guard case let .playing(mediaID) = state else { return }
        interruptedMediaID = mediaID
        interruptedElapsedTime = urlPlayer.elapsedTime
        pause()
    }

    func audioSessionOutputLost() {
        urlPlayer.invalidateSoftPause()
        pause()
    }

    /// A reconfigured engine has stopped. Restart through pause → resume,
    /// whose resume path restarts the engine and, if the scheduled audio was
    /// dropped, reloads and seeks back. Deferred a beat: an unplug sends
    /// this alongside the route change — that one pauses, and then there's
    /// nothing to restart (no burst out of the speaker).
    func audioEngineConfigurationChanged() {
        // A reconfigured engine has lost its prepared state, paused or not.
        urlPlayer.invalidateSoftPause()
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard let self, case .playing = self.state else { return }
            self.pause()
            self.resume()
        }
    }

    /// The engine died with the media server — show paused; Play restarts it.
    func audioSessionMediaServicesReset() {
        urlPlayer.invalidateSoftPause()
        pause()
    }

    func audioSessionInterruptionEnded(shouldResume: Bool) {
        audioSession.setActive(true)
        guard let mediaToResume = interruptedMediaID else { return }
        interruptedMediaID = nil
        guard shouldResume else { return }
        if state.currentMediaID == mediaToResume, urlPlayer.currentURL != nil {
            // The track is still loaded, paused right where the interruption
            // hit — continue in place. (Reloading via playItem restarted it
            // from 0:00 every time another app briefly took the audio.)
            resume()
        } else if let index = items.firstIndex(of: mediaToResume) {
            // The player genuinely lost the track — reload, then restore the
            // interrupted position once it's ready.
            pendingResumeSeek = (mediaToResume, interruptedElapsedTime)
            playItem(at: index)
        }
    }
}

// MARK: - SystemMediaInterfaceDelegate

extension MediaPlayer: SystemMediaInterfaceDelegate {
    func systemMediaInterface(_: SystemMediaInterface, didReceiveRemoteCommand command: RemoteCommand) {
        switch command {
        case .play:
            resume()
        case .stop, .pause:
            pause()
        case .togglePausePlay:
            togglePlayPause()
        case .nextTrack:
            forward()
        case .previousTrack:
            backward()
        case .changePlaybackPosition:
            break // handled via didReceiveSeekTo
        }
    }

    func systemMediaInterface(_: SystemMediaInterface, didReceiveSeekTo positionTime: TimeInterval) {
        seek(to: positionTime)
    }
}

// MARK: - URLAudioPlayerDelegate

extension MediaPlayer: URLAudioPlayerDelegate {
    func urlAudioPlayer(_: URLAudioPlayer, didUpdateProgress prog: PlaybackProgress) {
        // Only update the app's own progress here. The system now-playing info is
        // NOT re-pushed every tick — the OS interpolates the scrubber from the
        // elapsed time + rate we set on state changes. The one exception: push
        // once when a remote track's duration first becomes known.
        progress = prog
        // Restore the pre-interruption position after a forced reload, once the
        // track is actually ready (seeking before the file loads is a no-op).
        if let pending = pendingResumeSeek {
            if state.currentMediaID != pending.mediaID {
                pendingResumeSeek = nil // user moved on — stale
            } else if prog.duration > 0 {
                pendingResumeSeek = nil
                if pending.time > 1, pending.time < prog.duration - 1 {
                    seek(to: pending.time)
                }
            }
        }
        if !pushedDurationForCurrentTrack, prog.duration > 0 {
            updateSystemNowPlaying()
        }
    }

    func urlAudioPlayer(_: URLAudioPlayer, didSetupVideoPlayer player: AVPlayer?) {
        avPlayer = player
    }

    func urlAudioPlayer(_: URLAudioPlayer, didChangeBuffering isBuffering: Bool) {
        self.isBuffering = isBuffering
        // Re-assert the lock-screen snapshot once audio actually flows after a
        // switch: if any earlier push was dropped mid-flight (rapid skipping),
        // this self-heals the play state + elapsed instead of staying stuck.
        if !isBuffering {
            updateSystemNowPlaying()
        }
    }

    func urlAudioPlayerCouldNotResume(_: URLAudioPlayer) {
        // The audio engine wouldn't start (another app holds the audio, or a
        // route change is mid-flight). The track and its position are kept,
        // so the next Play tries again.
        guard let mediaID = state.currentMediaID else { return }
        state = .paused(media: mediaID)
        updateSystemNowPlaying()
    }

    func urlAudioPlayerDidFail(_: URLAudioPlayer) {
        guard let mediaID = state.currentMediaID else { return }
        // Full teardown so the next Play reloads from scratch (resume() takes
        // its reload path once the URL player has no current URL).
        urlPlayer.stop()
        progress = nil
        isBuffering = false
        state = .paused(media: mediaID)
        updateSystemNowPlaying()
        failedMediaID = mediaID
    }

    func urlAudioPlayerDidFinishPlaying(_: URLAudioPlayer) {
        guard let mediaID = state.currentMediaID else { return }
        // Repeat-one loops the track; repeat-all on a one-track queue is the
        // same thing. `loopToStart` reloads, replays and re-arms the finish
        // handler (playItem no-ops on the current track, so it can't replay).
        // Whether the app's in front is asked here, as the track ends: locking
        // the phone can flick the scene back to active on its way out, and a
        // view may never get the update that would take that back — the track
        // then repeated on the lock screen.
        let feedLoops = loopsCurrentTrack && UIApplication.shared.applicationState == .active
        if feedLoops || repeatMode == .one || (repeatMode == .all && items.count == 1) {
            loopToStart()
            return
        }
        let movesOn = repeatMode == .all || autoplaysNext()
        if movesOn, let index = items.firstIndex(of: mediaID),
           // Offline, tracks that aren't on the device are skipped.
           let next = playableIndex(from: index, step: 1, wraps: repeatMode == .all) {
            playItem(at: next)
            return
        }
        // Repeat off and the queue is done: back to the top, paused — the first
        // track at 0:00 with the whole queue up next again, so Play starts the
        // playlist over (Apple Music). It used to stay on the finished last
        // track with nothing queued. A single-track queue restarts that track.
        // Autoplay off: stays on this track, at its start.
        urlPlayer.stop()
        progress = nil
        state = .paused(media: movesOn ? items.first ?? mediaID : mediaID)
        updateMeta()
        updateCommandProfile()
        updateSystemNowPlaying()
    }
}

// MARK: - Queue neighbours

public extension MediaPlayer {
    /// The queue item `offset` steps from the current one (+1 next, -1
    /// previous), wrapping like forward()/backward(). A single-track queue
    /// replays the current item, so that's the neighbour.
    func neighborID(_ offset: Int) -> MediaID? {
        state.currentMediaID.flatMap { neighborID(of: $0, offset) }
    }

    /// The queue item `offset` steps from `id` (any item, not just the
    /// current one — the feed can be a swipe ahead of playback).
    func neighborID(of id: MediaID, _ offset: Int) -> MediaID? {
        guard let index = items.firstIndex(of: id) else { return nil }
        if items.count == 1 { return id }
        let n = items.count
        return items[safe: ((index + offset) % n + n) % n]
    }

    /// Plays a specific queue item (the feed lands on exactly the track it
    /// showed, even when it's a swipe ahead of playback).
    func skip(to id: MediaID) {
        guard let index = items.firstIndex(of: id) else { return }
        guard canPlay(id) else {
            onUnavailableOffline?(id)
            return
        }
        playItem(at: index)
    }

    /// Metadata for `neighborID(offset)` — what the feed shows before a swipe lands.
    func neighborMeta(_ offset: Int) -> MediaMeta? {
        neighborID(offset).flatMap { mediaState?.metaOfMedia(withID: $0) }
    }
}

// MARK: - Queue editing

public extension MediaPlayer {
    enum QueuePlacement: Sendable {
        /// Right after the current track.
        case next
        /// At the end of the queue.
        case last
    }

    /// Adds `media` to the live queue ("Play next" / "Add to queue"). With
    /// nothing loaded it just starts playing. An item already in the queue
    /// MOVES (queue ids are unique — every lookup is by id); the playing
    /// track itself is left alone.
    func enqueue(_ media: Media, _ placement: QueuePlacement) async {
        guard media.meta.audioURL != nil else { return }
        await mediaState?.addTrack(media)
        let id = media.id
        guard let current = state.currentMediaID, items.contains(current) else {
            play(id, of: [id])
            return
        }
        guard id != current else { return }
        var next = items.filter { $0 != id }
        originalItems.removeAll { $0 == id }
        switch placement {
        case .next:
            let at = (next.firstIndex(of: current) ?? next.count - 1) + 1
            next.insert(id, at: at)
            // Shuffle off restores `originalItems`: keep the track right
            // after the current one there too.
            let originalAt = originalItems.firstIndex(of: current).map { $0 + 1 } ?? originalItems.count
            originalItems.insert(id, at: originalAt)
        case .last:
            next.append(id)
            originalItems.append(id)
        }
        items = next
        queueDidChange()
    }

    /// Reorders the queue (drag in the queue sheet). Offsets are positions in
    /// `items`, with `Array.move(fromOffsets:toOffset:)` semantics.
    func moveQueueItems(fromOffsets source: IndexSet, toOffset destination: Int) {
        let moving = source.compactMap { items[safe: $0] }
        guard !moving.isEmpty else { return }
        var next = items
        for index in source.sorted(by: >) where next.indices.contains(index) {
            next.remove(at: index)
        }
        let insertAt = min(destination - source.filter { $0 < destination }.count, next.count)
        next.insert(contentsOf: moving, at: max(0, insertAt))
        items = next
        // Unshuffled, the user's order IS the queue order. Shuffled, the
        // pre-shuffle order stays what turning shuffle off goes back to.
        if !shuffleEnabled { originalItems = next }
        queueDidChange()
    }

    /// Removes a track from the queue. The playing track can't be removed.
    func removeFromQueue(_ id: MediaID) {
        guard id != state.currentMediaID else { return }
        items.removeAll { $0 == id }
        originalItems.removeAll { $0 == id }
        queueDidChange()
    }

    /// Drops everything after the current track.
    func clearUpNext() {
        guard let current = state.currentMediaID,
              let index = items.firstIndex(of: current) else { return }
        let dropped = Set(items[(index + 1)...])
        guard !dropped.isEmpty else { return }
        items.removeSubrange((index + 1)...)
        originalItems.removeAll { dropped.contains($0) }
        queueDidChange()
    }
}

private extension MediaPlayer {
    /// The queue changed under the current track: re-point the read-ahead,
    /// the next/previous availability and the lock-screen queue position.
    func queueDidChange() {
        guard let current = state.currentMediaID,
              let index = items.firstIndex(of: current) else { return }
        prefetchNextTrack(after: index)
        updateCommandProfile()
        updateSystemNowPlaying()
    }
}

/// The repeat button's three states, in tap order.
public enum RepeatMode: Sendable {
    case off, all, one

    /// The next state in the button's cycle: off → all → one → off.
    public var next: RepeatMode {
        switch self {
        case .off: .all
        case .all: .one
        case .one: .off
        }
    }
}
