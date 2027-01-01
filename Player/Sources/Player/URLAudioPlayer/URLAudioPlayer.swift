//
//  URLAudioPlayer.swift
//  Volspire
//
//  Dual-mode player:
//  • Audio files: AudioKit (AudioEngine → VariSpeed → TimePitch → EQ → Limiter → Mixer).
//  • Video files: Muted AVPlayer for video display + AudioKit for audio output.
//    This lets AudioKit effects (speed, pitch, EQ) apply to video audio too.
//    AVPlayer and AudioKit are kept in sync on play/pause/seek.
//

import AudioKit
import AVFoundation
import Combine
import MediaLibrary
import SharedUtilities
#if canImport(UIKit)
import UIKit
#endif

@MainActor
final class URLAudioPlayer {
    weak var delegate: URLAudioPlayerDelegate?

    // MARK: - AudioKit nodes (used for ALL playback audio)

    nonisolated(unsafe) private let engine = AudioEngine()
    nonisolated(unsafe) private let akPlayer = AudioPlayer()
    nonisolated(unsafe) private let variSpeed: VariSpeed
    nonisolated(unsafe) private let timePitch: TimePitch
    nonisolated(unsafe) private let equalizer: EqualizerNode
    nonisolated(unsafe) private let limiter: PeakLimiter
    nonisolated(unsafe) private let mixer: Mixer

    /// Post-effects output node for audio-reactive visuals (the visualizer's
    /// tap installs here). The mixer is created once and never replaced, so a
    /// tap survives engine stop/start cycles.
    var visualizerAudioNode: AVAudioNode { mixer.avAudioNode }

    // MARK: - AVPlayer (video display only — muted)

    private var videoPlayer: AVPlayer?
    private var videoPlayerItem: AVPlayerItem?

    // MARK: - Timers / tasks

    private var progressTimer: Timer?
    private var downloadTask: URLSessionDownloadTask?

    /// De-click on track switches: stopping the player mid-waveform is a hard
    /// discontinuity, audible as a click — especially on a prefetched skip, where
    /// the next track starts in the same instant. The outgoing track is faded out
    /// first (the next load waits for it), and the next one fades in.
    private var fadeOutTask: Task<Void, Never>?
    private var fadeInTask: Task<Void, Never>?
    /// A pause in progress: the audio is fading out, the player stops when
    /// it's silent (see `pauseAudio`).
    private var pauseFadeTask: Task<Void, Never>?
    /// A speed / pitch change in progress: the volume dips while the effect
    /// units switch (see `applyEffects`).
    private var effectsFadeTask: Task<Void, Never>?
    private var pendingEffects: AudioEffects?
    private static let fadeDuration: TimeInterval = 0.06
    /// De-click on seeks: the same hard cut happens when playing audio jumps
    /// to a new spot, so a playing seek dips the volume out, moves, and fades
    /// back in. Seeks landing during the dip just retarget it (rapid ±5 taps
    /// make one jump, not a stutter of cuts).
    private var seekFadeTask: Task<Void, Never>?
    private var seekFadeTarget: TimeInterval?
    /// A seek made while the current URL is still downloading / loading —
    /// applied as the start point once it's loaded. (The player still holds
    /// the PREVIOUS file then: seeking it restarted the old track's audio
    /// under the new track's title.)
    private var pendingStartTime: TimeInterval?
    /// Stall watch (see `recoverIfStalled`).
    private var stalledTicks = 0
    /// The last position reading that made sense, and when — see
    /// `plausible(_:)`. Nil right after a start / pause / switch.
    private var lastGoodReading: (time: TimeInterval, at: Date)?
    /// Where the current play segment started in the file (every play goes
    /// through `play(from:)` with a known spot). See `audioPosition`.
    private var segmentStart: TimeInterval = 0
    private var implausibleTicks = 0

    // Next-track prefetch: download the upcoming tracks while the current one
    // plays, so a skip has no download gap (and the lock screen never shows
    // "paused" mid-buffer). Spotify-style read-ahead; finished files go
    // straight into the played-audio cache (`AudioFileCache`) — or, for a link
    // the cache can't key (not `volspire-media`: workspace files, older http
    // audio), into `heldReadAhead` until it's played or dropped.
    private var heldReadAhead: [URL: URL] = [:]
    /// The read-ahead window, nearest track first (see `readAhead`).
    private var readAheadOrder: [URL] = []
    private var prefetchTasks: [URL: (id: UUID, task: URLSessionDownloadTask)] = [:]
    /// Read-ahead whose link is still being resolved (keeps it from starting twice).
    private var prefetchResolving: Set<URL> = []
    /// Read-ahead videos whose audio is being extracted (same guard).
    private var videoPrefetchExtracting: Set<URL> = []
    /// The current track, skipped to while it was still being read ahead: it
    /// plays when that lands (starting over threw away what it already had).
    private var awaitedPrefetch: URL?

    /// Exchanges a queued URL for a fetchable one just before downloading
    /// (set via `MediaPlayer.resolveMediaURL`). Downloads, the prefetch cache
    /// and `currentURL` all stay keyed by the original URL.
    var resolveRemoteURL: (@MainActor (URL) async -> URL?)?

    /// A file the app keeps for a queued URL (offline downloads) — played
    /// before the cache or the network. Never deleted or moved by the player.
    var localFileProvider: (@MainActor (URL) -> URL?)?

    // MARK: - State

    /// Exposed to MediaPlayer.isVideoURL so the app's display-mode check and the
    /// engine's video-mode check can never disagree on a format.
    static let videoExtensions: Set<String> = ["mov", "mp4", "m4v", "avi", "webm"]

    let effectsProcessor = AudioEffectsProcessor()
    private var tempFileURL: URL?
    private var extractedAudioURL: URL?
    private var loadedFileURL: URL?

    /// The local file being played for `url` (the remote / placeholder URL
    /// it was asked to play), once downloaded — nil for anything else.
    func localFile(for url: URL) -> URL? {
        guard currentURL == url, let loadedFileURL,
              FileManager.default.fileExists(atPath: loadedFileURL.path) else { return nil }
        return loadedFileURL
    }
    private var pausedAtTime: TimeInterval?
    /// The position was moved while paused: resume must start from
    /// `pausedAtTime`, not continue the paused frame.
    private var seekedWhilePaused = false
    /// Our own pause PAUSED the engine (not stopped it) and nothing has
    /// disturbed it since: its prepared resources — and the player node's
    /// scheduled audio — are intact, so Play just carries on from the
    /// paused frame. Anything that can stop the engine behind our back
    /// (interruption, reconfiguration, media reset, a teardown) clears it.
    private var engineSoftPaused = false
    /// After a pause, the engine's output keeps running a few seconds before
    /// it idles (see finishPause) — so a quick pause → play is instant.
    private var engineIdleTask: Task<Void, Never>?
    private static let engineIdleDelayNanos: UInt64 = 3_000_000_000
    private var isVideoMode = false
    private(set) var currentURL: URL?
    private(set) var duration: TimeInterval = 0
    private(set) var elapsedTime: TimeInterval = 0

    /// The intended playback state once the current URL finishes loading. Lets a
    /// pause issued mid-load actually stick instead of auto-playing when it loads.
    private var shouldPlayWhenReady = true
    /// True while the current URL is downloading/decoding and no audio is playing
    /// yet — the UI shows a loading state instead of an ambiguous play/pause.
    private(set) var isBuffering = false

    private func setBuffering(_ value: Bool) {
        guard isBuffering != value else { return }
        isBuffering = value
        delegate?.urlAudioPlayer(self, didChangeBuffering: value)
    }

    /// Tokens for the foreground/background observers (removed on deinit).
    nonisolated(unsafe) private var foregroundObserver: NSObjectProtocol?
    nonisolated(unsafe) private var backgroundObserver: NSObjectProtocol?

    // MARK: - Init

    init() {
        ReadAheadPolicy.start()
        // Graph: AudioPlayer → VariSpeed (resampling) → TimePitch (phase vocoder) → EQ
        // → Limiter → Mixer.
        // VariSpeed handles varispeed (pitch follows speed) cleanly; TimePitch handles
        // tempo-only changes when "preserve pitch" is on. Only one is active at a time.
        // EQ sits after both so its bands stay at fixed frequencies when varispeed
        // shifts the pitch. The limiter catches overlapping boosts. Both stay in the
        // path even when the EQ is flat — toggling their bypass mid-playback clicks.
        let vs = VariSpeed(akPlayer)
        let tp = TimePitch(vs)
        let eq = EqualizerNode(tp)
        let lim = PeakLimiter(eq)
        let mx = Mixer(lim)
        variSpeed = vs
        timePitch = tp
        equalizer = eq
        limiter = lim
        mixer = mx
        engine.output = mx

        #if canImport(UIKit)
        // Returning from the background: the muted video AVPlayer's rendering was
        // suspended while AudioKit kept the audio going, so they've drifted. Snap the
        // video back to the audio playhead so it isn't stuttery / out of sync.
        foregroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.resyncVideoToAudio() }
        }
        // Backgrounding (incl. screen lock): detach the muted video player's
        // item. It can't render back there anyway, and while it HAS an item
        // iOS ties the lock-screen Now Playing timebase to the AVPlayer — whose
        // suspended rate (0) freezes the scrubber while AudioKit audio keeps
        // playing. With no item attached, the system honours our own
        // elapsed/rate pushes. Reattached + resynced on foreground above.
        backgroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.detachVideoForBackground() }
        }
        #endif
    }

    deinit {
        if let foregroundObserver {
            NotificationCenter.default.removeObserver(foregroundObserver)
        }
        if let backgroundObserver {
            NotificationCenter.default.removeObserver(backgroundObserver)
        }
    }

    // MARK: - Public Interface

    func applyEffects(_ effects: AudioEffects) {
        // Nothing sounding (or nothing changing, or another fade owns the
        // volume): switch at once.
        guard effects != effectsProcessor.currentEffects,
              akPlayer.isPlaying, engine.avEngine.isRunning, mixer.volume > 0,
              fadeOutTask == nil, pauseFadeTask == nil, seekFadeTask == nil
        else {
            pendingEffects = nil
            applyEffectsNow(effects)
            return
        }
        // While it plays: dip the volume, switch in the silence, come back
        // up. A new speed (or the pitch toggle) makes the resampler / time-
        // stretcher jump mid-waveform, which the speaker plays as a click.
        pendingEffects = effects
        // A dip already under way picks up the newest setting.
        guard effectsFadeTask == nil else { return }
        effectsFadeTask = Task { [weak self] in
            guard let self else { return }
            await self.rampMixer(to: 0)
            try? await Task.sleep(nanoseconds: UInt64(Self.renderSettleTime * 1_000_000_000))
            guard !Task.isCancelled else { return }
            if let pending = self.pendingEffects {
                self.pendingEffects = nil
                self.applyEffectsNow(pending)
            }
            // Through the effect units' own start-up before the audio returns.
            let settle = self.effectChainLatency + Self.renderSettleTime
            try? await Task.sleep(nanoseconds: UInt64(settle * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self.effectsFadeTask = nil
            // Changed again while silent: apply that too, then come up.
            if let pending = self.pendingEffects {
                self.pendingEffects = nil
                self.applyEffectsNow(pending)
            }
            await self.rampMixer(to: 1)
        }
    }

    private func applyEffectsNow(_ effects: AudioEffects) {
        effectsProcessor.apply(effects, variSpeed: variSpeed, timePitch: timePitch)
        // If video mode, also sync AVPlayer rate to match speed
        if isVideoMode {
            syncVideoRate()
        }
    }

    /// Drops a speed-change dip in progress, applying its setting right away
    /// (whoever calls this takes over the volume).
    private func cancelEffectsFade() {
        effectsFadeTask?.cancel()
        effectsFadeTask = nil
        if let pending = pendingEffects {
            pendingEffects = nil
            applyEffectsNow(pending)
        }
    }

    func applyEqualizer(_ settings: AudioEqualizer) {
        equalizer.apply(settings)
    }

    func play(url: URL) {
        if currentURL == url, akPlayer.isPlaying { return }
        // Keep the engine running across the switch so the audio session never goes
        // idle while the next track downloads — otherwise iOS shows the lock-screen
        // controls as paused during the buffer.
        cleanup(stopEngine: false)
        currentURL = url
        AudioFileCache.pin((currentURL.map { [$0] } ?? []) + readAheadOrder)
        shouldPlayWhenReady = true
        setBuffering(true)
        isVideoMode = Self.videoExtensions.contains(url.pathExtension.lowercased())

        if url.isFileURL {
            if isVideoMode {
                setupVideoDisplay(fileURL: url)
                Task {
                    do {
                        let audioURL = try await self.extractAudioTrack(from: url)
                        guard self.currentURL == url else { return }
                        self.extractedAudioURL = audioURL
                        self.loadAndPlayAudio(fileURL: audioURL)
                    } catch {
                        guard self.currentURL == url else { return }
                        self.fail("Audio extraction failed – \(error)")
                    }
                }
            } else {
                loadAndPlayAudio(fileURL: url)
            }
        } else {
            downloadAndPlay(remoteURL: url)
        }
    }

    /// The upcoming tracks to have on disk, nearest first. Replaces the
    /// previous window: read-ahead for anything not in `urls` is dropped, and
    /// the rest download in order, `ReadAheadPolicy.maxConcurrent` at a time.
    func readAhead(_ urls: [URL]) {
        readAheadOrder = urls
        AudioFileCache.pin((currentURL.map { [$0] } ?? []) + readAheadOrder)
        retainPrefetch(Set(urls))
        pumpReadAhead()
    }

    /// Read-ahead downloads (or their link lookups / audio extractions) running.
    private var readAheadInFlight: Int {
        prefetchTasks.count + prefetchResolving.count + videoPrefetchExtracting.count
    }

    /// Starts the nearest tracks that still need downloading, up to the limit.
    /// Called again whenever one finishes.
    private func pumpReadAhead() {
        for url in readAheadOrder {
            guard readAheadInFlight < ReadAheadPolicy.maxConcurrent else { return }
            prefetch(url: url)
        }
    }

    /// Download an upcoming track to a local file ahead of time so playing it
    /// later is gapless (no download gap, no lock-screen pause on skip). No-op for
    /// local files, videos, or URLs already prefetched / in flight.
    private func prefetch(url: URL) {
        let isVideo = Self.videoExtensions.contains(url.pathExtension.lowercased())
        guard !url.isFileURL,
              // Downloaded for offline: already on the device.
              localFileProvider?(url) == nil,
              // A prefetched video goes straight into the played-audio cache,
              // so only cacheable (stable-URL) videos are read ahead.
              !isVideo || AudioFileCache.isCacheable(url),
              // Already on disk from an earlier play / read-ahead.
              (isVideo ? cachedVideo(for: url) == nil : AudioFileCache.file(for: url) == nil),
              heldReadAhead[url] == nil,
              prefetchTasks[url] == nil,
              !prefetchResolving.contains(url),
              !videoPrefetchExtracting.contains(url)
        else { return }

        prefetchResolving.insert(url)
        Task {
            let fetchURL = await self.fetchableURL(url)
            // Dropped from the read-ahead window while resolving.
            guard self.prefetchResolving.remove(url) != nil, let fetchURL else {
                self.playAwaited(url)
                self.pumpReadAhead()
                return
            }
            // Skipped to meanwhile: it's the current track's own download now.
            if self.awaitedPrefetch == url {
                self.awaitedPrefetch = nil
                self.startDownload(url, from: fetchURL)
                self.pumpReadAhead()
                return
            }
            self.startPrefetch(url, from: fetchURL, isVideo: isVideo)
        }
    }

    /// Video read-ahead runs only on unmetered networks: a video track can
    /// be 100MB+, so on cellular / Low Data Mode it still loads on demand.
    private static let videoPrefetchSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.allowsExpensiveNetworkAccess = false
        config.allowsConstrainedNetworkAccess = false
        return URLSession(configuration: config)
    }()

    private func startPrefetch(_ url: URL, from fetchURL: URL, isVideo: Bool) {
        let session = isVideo ? Self.videoPrefetchSession : URLSession.shared
        let generation = AudioFileCache.generation
        let id = UUID()
        let task = session.downloadTask(with: fetchURL) { [weak self] tmpURL, response, error in
            // Claimed synchronously here — see `claimDownload`.
            let outcome = Self.claimDownload(tmpURL, response: response, error: error, from: url, prefix: "prefetch-")
            Task { @MainActor [weak self] in
                // Dropped and then wanted again, it has a newer download: that
                // one has the slot (and any wait for this track).
                let isLatest = self?.prefetchTasks[url]?.id == id
                if isLatest { self?.prefetchTasks[url] = nil }
                // Signed out meanwhile (or the player's gone): nobody owns it.
                guard let self, AudioFileCache.generation == generation else {
                    if case let .file(local) = outcome { try? FileManager.default.removeItem(at: local) }
                    if isLatest { self?.playAwaited(url) }
                    return
                }
                // Whatever the outcome, the next one in line can start.
                defer { self.pumpReadAhead() }
                guard case let .file(local) = outcome else {
                    if isLatest { self.playAwaited(url) }
                    return
                }
                if self.awaitedPrefetch == url {
                    self.awaitedPrefetch = nil
                    await self.playDownloadedFile(local, for: url)
                } else if isVideo {
                    await self.cacheVideoReadAhead(local, for: url, generation: generation)
                    self.playAwaited(url)
                } else if AudioFileCache.isCacheable(url) {
                    // Straight into the played-audio cache (the skip plays it
                    // from there): a relaunch keeps it — offline mode can still
                    // play what was read ahead before the connection dropped.
                    self.releaseDownloadedFile(local, for: url)
                } else if self.readAheadOrder.contains(url) {
                    // A link the cache can't key: held until it's played.
                    self.heldReadAhead[url] = local
                } else {
                    try? FileManager.default.removeItem(at: local)
                }
            }
        }
        prefetchTasks[url] = (id, task)
        task.resume()
    }

    private func isReadingAhead(_ url: URL) -> Bool {
        prefetchTasks[url] != nil || prefetchResolving.contains(url) || videoPrefetchExtracting.contains(url)
    }

    /// The read-ahead the current track was waiting for is over, landed or
    /// failed: play it the usual way (from the cache, else a new download).
    private func playAwaited(_ url: URL) {
        guard awaitedPrefetch == url, currentURL == url else { return }
        awaitedPrefetch = nil
        downloadAndPlay(remoteURL: url)
    }

    /// A read-ahead video also needs its audio extracted before it can play
    /// (AudioKit can't open a video) — done now, so the skip is instant, and
    /// both files go into the played-audio cache.
    private func cacheVideoReadAhead(_ video: URL, for url: URL, generation: Int) async {
        videoPrefetchExtracting.insert(url)
        defer { videoPrefetchExtracting.remove(url) }
        guard let audio = try? await extractAudioTrack(from: video) else {
            try? FileManager.default.removeItem(at: video)
            return
        }
        // Signed out during the extraction — drop both, don't refill the cache.
        guard AudioFileCache.generation == generation else {
            try? FileManager.default.removeItem(at: video)
            try? FileManager.default.removeItem(at: audio)
            return
        }
        cacheVideo(video, audio: audio, for: url)
    }

    /// Both halves of a video into the cache — or neither (one alone can't play).
    private func cacheVideo(_ video: URL, audio: URL, for url: URL) {
        if AudioFileCache.adopt(video, for: url),
           AudioFileCache.adopt(audio, for: url, part: .extractedAudio) {
            return
        }
        try? FileManager.default.removeItem(at: video)
        try? FileManager.default.removeItem(at: audio)
    }

    /// Whether `url` can start with no network: downloaded for offline, held
    /// read-ahead, the loaded track, or in the played-audio cache (a video
    /// needs its extracted audio too).
    func hasLocalCopy(_ url: URL) -> Bool {
        if localFileProvider?(url) != nil { return true }
        if heldReadAhead[url] != nil { return true }
        // The track that's loaded now (a whole file — for a link the cache
        // can't key, it's only ever in `tempFileURL`).
        if url == currentURL, loadedFileURL != nil { return true }
        if MediaPlayer.isVideoURL(url) {
            return AudioFileCache.contains(url) && AudioFileCache.contains(url, part: .extractedAudio)
        }
        return AudioFileCache.contains(url)
    }

    /// A cached video track: its video (display) and extracted audio (playback).
    private func cachedVideo(for url: URL) -> (video: URL, audio: URL)? {
        guard let audio = AudioFileCache.file(for: url, part: .extractedAudio),
              let video = AudioFileCache.file(for: url) else { return nil }
        return (video, audio)
    }

    /// Drops read-ahead (in-flight or finished) for every URL not in `keep` —
    /// but never the one the current track is waiting for.
    func retainPrefetch(_ keep: Set<URL>) {
        let keep = awaitedPrefetch.map { keep.union([$0]) } ?? keep
        prefetchResolving.formIntersection(keep)
        for (url, prefetch) in prefetchTasks where !keep.contains(url) {
            prefetch.task.cancel()
            prefetchTasks[url] = nil
        }
        for (url, file) in heldReadAhead where !keep.contains(url) {
            try? FileManager.default.removeItem(at: file)
            heldReadAhead[url] = nil
        }
    }

    /// A fully downloaded file nobody plays from any more: into the played-
    /// audio cache (a later play skips the download), else deleted.
    private func releaseDownloadedFile(_ file: URL, for url: URL) {
        if !AudioFileCache.adopt(file, for: url) {
            try? FileManager.default.removeItem(at: file)
        }
    }

    func resume() {
        shouldPlayWhenReady = true
        // Still loading — playback will start automatically once it's ready.
        guard !isBuffering else { return }
        resumeAudio()
        if isVideoMode, akPlayer.isPlaying {
            // The picture paused where the audio did (finishPause): just play
            // it. A seek here re-decoded it, and the video visibly jumped on
            // every resume. (Scrubbing while paused already moves the picture
            // — seek(to:) — and coming back from the background resyncs it.)
            if let vp = videoPlayer, vp.currentItem != nil {
                vp.play()
                syncVideoRate()
            } else {
                // The resume point, not a fresh reading (see `jump`).
                syncVideoPlayback(at: elapsedTime)
            }
        }
    }

    func pause() {
        shouldPlayWhenReady = false
        // The picture stops with the sound — when the fade-out ends
        // (finishPause), not at the tap — so the two stay on the same frame
        // and Play just resumes both.
        pauseAudio()
    }

    func stop() {
        cleanup()
    }

    func seek(to time: TimeInterval) {
        seekAudio(to: time)
        if isVideoMode {
            let cmTime = CMTime(seconds: time, preferredTimescale: 600)
            if akPlayer.isPlaying {
                // Straight to the target: the audio only jumps there at the
                // bottom of its de-click dip (see `jump`, which then re-syncs
                // the picture exactly). Syncing to the audio HERE read its
                // pre-jump position and parked the video at the old spot.
                videoPlayer?.seek(to: cmTime, toleranceBefore: .zero, toleranceAfter: .zero)
            } else {
                // Paused: move the picture, keep it still (syncing reads the
                // audio's paused frame and presses play).
                videoPlayer?.seek(to: cmTime, toleranceBefore: .zero, toleranceAfter: .zero)
            }
        }
    }
}

// MARK: - Video Display (muted AVPlayer for video layer only)

private extension URLAudioPlayer {
    /// Create a muted AVPlayer so the UI can show the video layer.
    func setupVideoDisplay(fileURL: URL) {
        let asset = AVURLAsset(url: fileURL)
        let item = AVPlayerItem(asset: asset)
        videoPlayerItem = item

        let vp = AVPlayer(playerItem: item)
        vp.isMuted = true  // Audio comes from AudioKit
        videoPlayer = vp
        delegate?.urlAudioPlayer(self, didSetupVideoPlayer: vp)
    }

    /// Keep the muted video player in sync with AudioKit playback.
    func syncVideoPlayback(at time: TimeInterval? = nil) {
        guard let vp = videoPlayer else { return }
        let akTime = time ?? audioPosition
        let cmTime = CMTime(seconds: akTime, preferredTimescale: 600)
        vp.seek(to: cmTime, toleranceBefore: .zero, toleranceAfter: .zero)
        vp.play()
        syncVideoRate()
    }

    /// Match video playback rate to current effects speed.
    func syncVideoRate() {
        guard let vp = videoPlayer, vp.rate != 0 else { return }
        vp.rate = effectsProcessor.playbackRate
    }

    /// Backgrounding: pull the item out of the muted video player so it stops
    /// feeding the system Now Playing timebase (see the observer in `init` —
    /// a suspended AVPlayer's 0 rate froze the lock-screen scrubber).
    func detachVideoForBackground() {
        guard isVideoMode, let vp = videoPlayer, vp.currentItem != nil else { return }
        vp.pause()
        vp.replaceCurrentItem(with: nil)
    }

    /// Snap the muted video player back to the audio (AudioKit) playhead — used when
    /// returning from the background, where the video renderer was suspended while
    /// the audio kept advancing. Also reattaches the item dropped by
    /// `detachVideoForBackground`.
    func resyncVideoToAudio() {
        guard isVideoMode, let vp = videoPlayer else { return }
        if vp.currentItem == nil, let videoPlayerItem {
            vp.replaceCurrentItem(with: videoPlayerItem)
        }
        let cmTime = CMTime(seconds: audioPosition, preferredTimescale: 600)
        vp.seek(to: cmTime, toleranceBefore: .zero, toleranceAfter: .zero)
        if akPlayer.isPlaying {
            vp.play()
            syncVideoRate()
        } else {
            vp.pause()
        }
    }

    func cleanupVideo() {
        videoPlayer?.pause()
        videoPlayer?.replaceCurrentItem(with: nil)
        videoPlayerItem = nil
        videoPlayer = nil
        delegate?.urlAudioPlayer(self, didSetupVideoPlayer: nil)
    }

    /// Extract the audio track from a video container into a temp .m4a
    /// that AudioKit's AudioPlayer (AVAudioFile) can open.
    func extractAudioTrack(from videoURL: URL) async throws -> URL {
        let asset = AVURLAsset(url: videoURL)
        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("m4a")

        guard let session = AVAssetExportSession(
            asset: asset,
            presetName: AVAssetExportPresetAppleM4A
        ) else {
            throw NSError(
                domain: "URLAudioPlayer",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "Cannot create export session"]
            )
        }

        session.outputURL = outputURL
        session.outputFileType = .m4a

        await session.export()

        guard session.status == .completed else {
            throw session.error ?? NSError(
                domain: "URLAudioPlayer",
                code: -2,
                userInfo: [NSLocalizedDescriptionKey: "Audio extraction failed"]
            )
        }

        return outputURL
    }
}

// MARK: - Audio Playback (AudioKit)

private extension URLAudioPlayer {
    func downloadAndPlay(remoteURL: URL) {
        // Downloaded for offline: the app's own file, used in place for
        // audio (not owned here — tempFileURL stays nil, so it's never moved
        // or deleted). A video goes through the normal whole-file path on a
        // clone (instant on APFS), since that path extracts and then caches
        // or deletes its file.
        if let local = localFileProvider?(remoteURL) {
            // Audio — or a video track saved as its audio only (offline): no
            // video to show; the app shows the cover (`MediaPlayer.playsVideo`).
            if !isVideoMode || !Self.videoExtensions.contains(local.pathExtension.lowercased()) {
                isVideoMode = false
                loadAndPlayAudio(fileURL: local)
                return
            }
            let clone = FileManager.default.temporaryDirectory
                .appendingPathComponent("download-\(UUID().uuidString)")
                .appendingPathExtension(local.pathExtension)
            if (try? FileManager.default.copyItem(at: local, to: clone)) != nil {
                Task { await self.playDownloadedFile(clone, for: remoteURL) }
                return
            }
        }
        // Read ahead for a link the cache can't key: the held file, owned
        // now (cleaned up with the rest).
        if !isVideoMode, let held = heldReadAhead.removeValue(forKey: remoteURL) {
            tempFileURL = held
            loadAndPlayAudio(fileURL: held)
            return
        }
        // Read ahead or played before (a skip, Previous, replay, repeat-all,
        // a re-tap) → straight from the played-audio cache: no link signing,
        // no download. Not owned here (tempFileURL stays nil), so cleanup
        // leaves it in place.
        if !isVideoMode, let cached = AudioFileCache.file(for: remoteURL) {
            loadAndPlayAudio(fileURL: cached)
            return
        }
        // A video played or read ahead before: the cached video for display +
        // its already-extracted audio — no download, no extraction.
        if isVideoMode, let cached = cachedVideo(for: remoteURL) {
            setupVideoDisplay(fileURL: cached.video)
            loadAndPlayAudio(fileURL: cached.audio)
            return
        }
        downloadTask?.cancel()
        downloadTask = nil
        // Already being read ahead: that download carries on, first in line.
        if isReadingAhead(remoteURL) {
            awaitedPrefetch = remoteURL
            prefetchTasks[remoteURL]?.task.priority = URLSessionTask.highPriority
            return
        }
        Task {
            guard let fetchURL = await self.fetchableURL(remoteURL) else {
                guard self.currentURL == remoteURL else { return }
                self.fail("No playable link for \(remoteURL.lastPathComponent)")
                return
            }
            // Skipped past while the link was resolving.
            guard self.currentURL == remoteURL else { return }
            self.startDownload(remoteURL, from: fetchURL)
        }
    }

    /// The URL to actually fetch for `url` (see `resolveRemoteURL`).
    func fetchableURL(_ url: URL) async -> URL? {
        guard let resolveRemoteURL else { return url }
        return await resolveRemoteURL(url)
    }

    func startDownload(_ remoteURL: URL, from fetchURL: URL) {
        let task = URLSession.shared.downloadTask(with: fetchURL) { [weak self] tmpURL, response, error in
            // Claimed synchronously here — see `claimDownload`.
            let outcome = Self.claimDownload(tmpURL, response: response, error: error, from: remoteURL)
            Task { @MainActor [weak self] in
                guard let self, self.currentURL == remoteURL else {
                    // Skipped past while downloading — nobody owns the file.
                    if case let .file(local) = outcome { try? FileManager.default.removeItem(at: local) }
                    return
                }
                switch outcome {
                case .cancelled:
                    return
                case let .failed(reason):
                    self.fail(reason)
                case let .file(dest):
                    await self.playDownloadedFile(dest, for: remoteURL)
                }
            }
        }
        task.resume()
        downloadTask = task
    }

    /// A whole file the player owns (`tempFileURL`): audio plays as-is; a
    /// video shows while its extracted audio plays.
    func playDownloadedFile(_ dest: URL, for remoteURL: URL) async {
        tempFileURL = dest
        if isVideoMode {
            setupVideoDisplay(fileURL: dest)
            do {
                let audioURL = try await extractAudioTrack(from: dest)
                guard currentURL == remoteURL else { return }
                extractedAudioURL = audioURL
                loadAndPlayAudio(fileURL: audioURL)
            } catch {
                guard currentURL == remoteURL else { return }
                fail("Audio extraction failed – \(error)")
            }
        } else {
            loadAndPlayAudio(fileURL: dest)
        }
    }

    func loadAndPlayAudio(fileURL: URL) {
        // The outgoing track is still fading out — load once it's silent.
        if let fadeOutTask {
            let url = currentURL
            Task {
                await fadeOutTask.value
                guard self.currentURL == url else { return } // skipped again meanwhile
                self.loadAndPlayAudio(fileURL: fileURL)
            }
            return
        }
        do {
            try akPlayer.load(url: fileURL)
        } catch {
            fail("Failed to load – \(error)")
            return
        }

        loadedFileURL = fileURL
        // It decodes: into the played-audio cache now, not when the player
        // moves on — so a closed app doesn't lose it (offline mode plays it
        // after a relaunch). A same-volume move; the open file keeps playing.
        if !isVideoMode, fileURL == tempFileURL, let currentURL,
           AudioFileCache.adopt(fileURL, for: currentURL),
           let cached = AudioFileCache.file(for: currentURL) {
            tempFileURL = nil
            loadedFileURL = cached
        }
        pausedAtTime = nil
        seekedWhilePaused = false
        duration = akPlayer.duration
        // Seeked while it loaded: start there (unless that's past the end).
        var startAt: TimeInterval?
        if let pending = pendingStartTime, pending > 0, duration <= 0 || pending < duration - 0.25 {
            startAt = pending
        }
        pendingStartTime = nil

        // If the user paused while this was loading, stay paused (the file is
        // loaded, so a later resume plays it from the start — or from where
        // they seeked meanwhile). Otherwise play. Before the engine: started
        // here with nothing to play, it ran until something stopped it.
        guard shouldPlayWhenReady else {
            // Nothing of this file is scheduled: Play has to schedule it, not
            // carry on from a paused frame.
            engineSoftPaused = false
            if let startAt {
                pausedAtTime = startAt
                seekedWhilePaused = true
                elapsedTime = startAt
            }
            setBuffering(false)
            return
        }

        do {
            if !engine.avEngine.isRunning {
                try engine.start()
            }
        } catch {
            fail("Engine start failed – \(error)")
            return
        }

        // Loaded — no longer buffering.
        setBuffering(false)

        installCompletionHandler()

        akPlayer.play(from: startAt)
        segmentStart = startAt ?? 0
        if let startAt { elapsedTime = startAt }
        trustPosition(startAt ?? 0)
        fadeIn()

        // Start the muted video player in sync (at the start point — a seek
        // made while loading starts both there).
        if isVideoMode {
            syncVideoPlayback(at: startAt ?? 0)
        }

        startProgressUpdates()
    }

    func resumeAudio() {
        // Play pressed while a pause was still fading out: it never stopped,
        // so just bring the volume back up.
        if let pauseFadeTask {
            pauseFadeTask.cancel()
            self.pauseFadeTask = nil
            installCompletionHandler()
            pausedAtTime = nil
            fadeInTask?.cancel()
            fadeInTask = Task { [weak self] in await self?.rampMixer(to: 1) }
            startProgressUpdates()
            return
        }
        guard !akPlayer.isPlaying else { return }
        // Start silent and ramp up (below): audio that begins at full level
        // mid-waveform is a step the speaker plays as a click. (This also
        // covers a switch that faded the mixer out and was paused before the
        // next track started — the ramp always ends audible.)
        fadeInTask?.cancel()
        fadeInTask = nil
        // Paused moments ago: the output is still running — don't idle it.
        engineIdleTask?.cancel()
        engineIdleTask = nil
        mixer.volume = 0
        let engineWasRunning = engine.avEngine.isRunning
        let softPaused = engineSoftPaused && !engineWasRunning
        engineSoftPaused = false
        do {
            if !engineWasRunning {
                try engine.start()
            }
        } catch {
            debugLog("URLAudioPlayer: Engine start failed – \(error)")
        }
        // No output (a call holds the audio, a route is going away): starting
        // a node on a stopped engine throws an Objective-C exception Swift
        // can't catch. Stay paused at this spot; the next Play tries again.
        guard engine.avEngine.isRunning else {
            shouldPlayWhenReady = false
            delegate?.urlAudioPlayerCouldNotResume(self)
            return
        }

        // The plain resume: the paused node carries on from its paused frame
        // and fades straight in — nothing rescheduled (that clicked), no
        // silent lead-in (that skipped). Valid while the engine kept running
        // or was only paused by us (finishPause): either way the node's
        // schedule is intact. An engine that says it's running but renders
        // nothing takes the reload below, which revives it first.
        if engineWasRunning ? !outputStalled : softPaused, akPlayer.status == .paused, !seekedWhilePaused {
            akPlayer.resume()
            installCompletionHandler()
            seekedWhilePaused = false
            pausedAtTime = nil
            trustPosition(elapsedTime)
            fadeInTask = Task { [weak self] in await self?.rampMixer(to: 1) }
            startProgressUpdates()
            return
        }
        seekedWhilePaused = false

        // Otherwise (the engine was stopped behind our back, or you scrubbed
        // while paused): schedule the file again from where we were.
        if !akPlayer.isPlaying, let savedTime = pausedAtTime, let fileURL = loadedFileURL {
            akPlayer.completionHandler = nil
            do {
                if akPlayer.file == nil { try akPlayer.load(url: fileURL) }
                try restartPlayback(at: savedTime)
                installCompletionHandler()
            } catch {
                debugLog("URLAudioPlayer: Failed to reload on resume – \(error)")
                akPlayer.play()
                segmentStart = 0
                installCompletionHandler()
            }
        } else if !akPlayer.isPlaying {
            akPlayer.play()
            segmentStart = 0
            installCompletionHandler()
        }

        pausedAtTime = nil
        trustPosition(elapsedTime)

        // Up from silence once the engine is rendering again.
        fadeInTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.renderSettleTime * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await self?.rampMixer(to: 1)
        }

        startProgressUpdates()
    }

    func pauseAudio() {
        // Paused mid seek-dip: skip the jump, resume from where it was going.
        let interruptedSeek = cancelSeekFade()
        defer {
            if let interruptedSeek {
                pausedAtTime = interruptedSeek
                elapsedTime = interruptedSeek
                seekedWhilePaused = true
                emitProgress()
            }
        }
        // Exact paused frame (the last tick can be ~0.1s behind) — resume
        // lines the video up to it. (A system interruption stops the engine
        // BEFORE we're notified; `audioPosition` is the last tick then.)
        elapsedTime = audioPosition
        pausedAtTime = elapsedTime
        // The completion handler is disarmed because an engine teardown mid-pause can
        // fire it spuriously (phantom "track finished" → auto-skip); resume re-arms it.
        akPlayer.completionHandler = nil
        stopProgressUpdates()

        // Fade out first (~50 ms), then stop: cutting the audio dead
        // mid-waveform is a step the speaker plays as a click. Nothing to
        // fade if it isn't sounding (an interruption already stopped the
        // engine, or a track switch is fading it).
        fadeInTask?.cancel()
        fadeInTask = nil
        pauseFadeTask?.cancel()
        cancelEffectsFade()
        guard akPlayer.isPlaying, engine.avEngine.isRunning, mixer.volume > 0, fadeOutTask == nil else {
            pauseFadeTask = nil
            finishPause()
            return
        }
        pauseFadeTask = Task { [weak self] in
            guard let self else { return }
            await self.rampMixer(to: 0)
            // The last volume step only takes effect on the next render cycle.
            try? await Task.sleep(nanoseconds: UInt64(Self.renderSettleTime * 1_000_000_000))
            // Cancelled: play was pressed again, or the track is being
            // stopped / switched — whoever cancelled owns the player now.
            guard !Task.isCancelled else { return }
            self.pauseFadeTask = nil
            self.finishPause()
        }
    }

    /// The actual stop behind a pause, once the audio is silent.
    private func finishPause() {
        // Where it actually stopped (the fade-out ran on past the tap): the
        // spot Play carries on from, so the timeline reads true.
        let stoppedAt = audioPosition
        akPlayer.pause()
        if isVideoMode { videoPlayer?.pause() }
        if stoppedAt > 0, pausedAtTime != nil, !seekedWhilePaused {
            pausedAtTime = stoppedAt
            elapsedTime = stoppedAt
            emitProgress()
        }
        // Halt the engine's IO so the audio session goes IDLE and iOS shows the
        // lock-screen controls as PAUSED. A running engine keeps the session
        // "active/playing" — the exact reason track SWITCHES keep it running (via
        // a different path that doesn't call pauseAudio) to avoid a paused flash.
        //
        // PAUSE it, not stop: stop() released the engine's prepared resources
        // and could drop the node's scheduled audio, so every Play had to
        // restart the engine (often twice — the fresh output read as
        // "stalled"), reload the file and reschedule it before a sound came
        // out: the gap after every pause. A paused engine keeps all of that,
        // and resumeAudio just starts it and carries on from the paused frame.
        //
        // Not at once, though: restarting the output (worse over Bluetooth)
        // is what Play waited on — and it ran on the main thread, holding
        // the tap's feedback back with it. The output keeps running a few
        // seconds (silent: the node is paused), so a quick pause → play just
        // resumes the node; only a pause that lasts idles the engine, and the
        // lock screen shows paused from then.
        engineIdleTask?.cancel()
        engineIdleTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: Self.engineIdleDelayNanos)
            guard let self, !Task.isCancelled else { return }
            self.engineIdleTask = nil
            guard self.engine.avEngine.isRunning, !self.akPlayer.isPlaying else { return }
            self.engine.avEngine.pause()
            self.engineSoftPaused = true
        }
    }

    func seekAudio(to time: TimeInterval) {
        // This URL's file isn't loaded yet (downloading, or the outgoing
        // track still fading): hold the spot for when it is.
        if loadedFileURL == nil || fadeOutTask != nil {
            guard currentURL != nil else { return }
            pendingStartTime = max(0, time)
            elapsedTime = max(0, time)
            return
        }
        akPlayer.completionHandler = nil
        // A seek to (or past) the end is the track finishing. AudioKit would just
        // stop the player — no completion — leaving it "playing" at the end in
        // silence, and the queue never moved on.
        // Never 0, though: that's a restart. In a clip of 0.25s or less every
        // spot is "the end", and a looping one finished → restarted → finished
        // without end.
        if duration > 0, time > 0, time >= duration - 0.25 {
            _ = cancelSeekFade()
            stopPlayerNode()
            elapsedTime = duration
            stopProgressUpdates()
            emitProgress()
            delegate?.urlAudioPlayerDidFinishPlaying(self)
            return
        }
        // Paused: just move the resume point. Restarting playback here set the
        // node playing behind a stopped engine, so the next Play either
        // skipped its resume (already "playing") or carried on from the old
        // paused frame — the seek was lost.
        if pausedAtTime != nil, !akPlayer.isPlaying {
            pausedAtTime = time
            elapsedTime = time
            seekedWhilePaused = true
            emitProgress()
            return
        }
        // Playing: dip out, jump, fade back in (see `seekFadeTask`).
        if akPlayer.isPlaying, engine.avEngine.isRunning {
            seekFadeTarget = time
            elapsedTime = time
            // The old position would tick on through the dip — hold the
            // ticks till the jump lands (the jump restarts them).
            stopProgressUpdates()
            guard seekFadeTask == nil else { return }
            fadeInTask?.cancel()
            fadeInTask = nil
            seekFadeTask = Task { [weak self] in
                guard let self else { return }
                await self.rampMixer(to: 0)
                // Let the last volume step reach the output before cutting.
                try? await Task.sleep(nanoseconds: UInt64(Self.renderSettleTime * 1_000_000_000))
                guard !Task.isCancelled, let target = self.seekFadeTarget else { return }
                self.seekFadeTask = nil
                self.seekFadeTarget = nil
                self.jump(to: target)
                self.fadeIn()
            }
            return
        }
        jump(to: time)
    }

    /// Moves playback to `time` at once (the seek itself, no fades).
    func jump(to time: TimeInterval) {
        do {
            try restartPlayback(at: time)
            installCompletionHandler()
            elapsedTime = time
            trustPosition(time)
            // The picture follows the audio's new spot (the target itself —
            // the audio's own reading can be garbage for a moment after a
            // restart).
            if isVideoMode, akPlayer.isPlaying { syncVideoPlayback(at: time) }
            // A seek to the end stops the ticks (above); with repeat-one its
            // finish loops straight back here to 0 — restart them, or the
            // audio replays while the scrubber sits frozen at the end.
            if progressTimer == nil { startProgressUpdates() }
        } catch {
            debugLog("URLAudioPlayer: Seek failed – \(error)")
        }
    }

    /// Plays the loaded file from `time`. Not AudioKit's relative `seek(time:)`:
    /// it stops the node BEFORE flagging itself as seeking, so the node's stop
    /// callback marks the player stopped behind our back — the track's real end
    /// then never fires its completion (stuck "playing" at 0:00 left). Instead:
    /// a clean stop, then load(file:) — the edit-time reset `play(from:)` needs,
    /// reusing the open AVAudioFile (no disk reopen on every scrub / repeat-one
    /// loop) — then play(from:).
    func restartPlayback(at time: TimeInterval) throws {
        // Nothing of the current URL loaded: AudioKit may still hold the
        // previous track's file — never restart that.
        guard loadedFileURL != nil else { return }
        // Starting a player node on an engine whose output has stalled throws
        // an Objective-C exception ("player did not see an IO cycle") that
        // Swift can't catch — the app dies. Bring the output back first.
        try reviveEngineIfStalled()
        stopPlayerNode()
        if let file = akPlayer.file {
            try akPlayer.load(file: file)
        } else if let fileURL = loadedFileURL {
            try akPlayer.load(url: fileURL)
        } else {
            return
        }
        akPlayer.play(from: time > 0 ? time : nil)
        segmentStart = max(0, time)
    }

    /// The engine's output hasn't rendered for a while (or isn't running):
    /// audio has silently stopped flowing — the system dropped the IO (route
    /// change, interruption, an audio-server hiccup) without telling us.
    var outputStalled: Bool {
        guard engine.avEngine.isRunning,
              let last = engine.avEngine.outputNode.lastRenderTime, last.isHostTimeValid
        else { return true }
        let age = AVAudioTime.seconds(forHostTime: mach_absolute_time())
            - AVAudioTime.seconds(forHostTime: last.hostTime)
        return age > 0.25
    }

    /// Where playback is in the file: the segment's start plus how long the
    /// node has played it. Not AudioKit's `currentTime` — that subtracts a
    /// "time before play" it samples from the node, and after an engine
    /// restart it can sample garbage from the stopped node: the position then
    /// read as the file's END (clamped) for the whole segment, while the
    /// audio played on where it was — the scrubber / waveform sat at the end
    /// and the video went out of sync.
    ///
    /// The node has no clock while the output isn't rendering (interruption,
    /// reconfiguration, just restarted): the last known position stands. It
    /// used to count as "played 0s", which rewound to the segment's start.
    var audioPosition: TimeInterval {
        switch akPlayer.status {
        case .playing:
            guard !outputStalled, let played = akPlayer.playerTime else { return elapsedTime }
            let t = segmentStart + max(0, played)
            return duration > 0 ? min(t, duration) : t
        default:
            return elapsedTime
        }
    }

    /// Restarts a stalled engine so its output renders again.
    func reviveEngineIfStalled() throws {
        guard outputStalled else { return }
        engineSoftPaused = false
        debugLog("URLAudioPlayer: output stalled — restarting the engine")
        engine.stop()
        try engine.start()
    }

    /// Stops the AVAudioPlayerNode itself, not just AudioKit's status. When a
    /// track plays to its end AudioKit only flips its status to stopped, so its
    /// stop() is a no-op and the node is left "playing" a drained schedule —
    /// stopping the engine over that left the next Play silent (progress ticking,
    /// no audio). Status goes first, so the node's stop callback is ignored.
    func stopPlayerNode() {
        akPlayer.stop()
        akPlayer.playerNode.stop()
    }

    /// `stopEngine: false` keeps the audio engine running — used when switching
    /// tracks so the audio session never goes idle during the download gap (which
    /// makes iOS show the lock-screen controls as paused, Spotify-style buffering).
    func cleanupAudio(stopEngine: Bool = true) {
        stopProgressUpdates()
        _ = cancelSeekFade()
        // A pause still fading out: this stop / switch takes over from it.
        pauseFadeTask?.cancel()
        pauseFadeTask = nil
        cancelEffectsFade()

        akPlayer.completionHandler = nil
        fadeInTask?.cancel()
        fadeInTask = nil

        engineSoftPaused = false
        engineIdleTask?.cancel()
        engineIdleTask = nil
        if stopEngine {
            fadeOutTask?.cancel()
            fadeOutTask = nil
            stopPlayerNode()
            engine.stop()
            mixer.volume = 1
            return
        }

        // Track switch: fade the outgoing audio out before stopping it.
        // Already fading (rapid skips) → that fade stops it.
        guard fadeOutTask == nil else { return }
        guard akPlayer.isPlaying, engine.avEngine.isRunning, mixer.volume > 0 else {
            stopPlayerNode()
            return
        }
        fadeOutTask = Task { [weak self] in
            guard let self else { return }
            await self.rampMixer(to: 0)
            // The last volume step only takes effect on the next render cycle —
            // stopping right away discards the end of the fade (a hard cut).
            try? await Task.sleep(nanoseconds: UInt64(Self.renderSettleTime * 1_000_000_000))
            // Cancelled by a full stop, which already stopped the player and
            // may have started a newer fade — leave its state alone.
            guard !Task.isCancelled else { return }
            self.stopPlayerNode()
            self.fadeOutTask = nil
        }
    }

    /// Drops an in-flight seek dip (restoring the volume); returns where it
    /// was headed.
    func cancelSeekFade() -> TimeInterval? {
        guard let task = seekFadeTask else { return nil }
        task.cancel()
        seekFadeTask = nil
        let target = seekFadeTarget
        seekFadeTarget = nil
        mixer.volume = 1
        return target
    }

    /// Ramps the mixer up from silence for a newly started track.
    func fadeIn() {
        fadeInTask?.cancel()
        mixer.volume = 0
        // The effect chain (TimePitch especially) delays the new track's audio and
        // emits a short glitch as it starts up — stay silent through that window,
        // then ramp in as the real audio arrives.
        let delay = effectChainLatency + Self.renderSettleTime
        fadeInTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await self?.rampMixer(to: 1)
        }
    }

    /// Processing delay of the effect units between the player and the mixer.
    var effectChainLatency: TimeInterval {
        [variSpeed.avAudioNode, timePitch.avAudioNode, equalizer.avAudioNode, limiter.avAudioNode]
            .reduce(0) { $0 + $1.latency }
    }

    /// Roughly two render cycles: long enough for a volume change to be heard.
    static var renderSettleTime: TimeInterval {
        max(0.02, AVAudioSession.sharedInstance().ioBufferDuration * 2)
    }

    /// Fades the mixer volume to `target` over `fadeDuration`. A cancelled
    /// ramp leaves the volume wherever it got to (the canceller sets it).
    ///
    /// The volume only changes in steps, and every step is a tiny jump in
    /// the waveform — big ones click. So: small steps (every ~2ms, each set
    /// from the real time elapsed, so a late wake-up can't make a big jump)
    /// along a smooth curve.
    func rampMixer(to target: AUValue) async {
        let start = mixer.volume
        let began = CACurrentMediaTime()
        while true {
            try? await Task.sleep(nanoseconds: 2_000_000)
            if Task.isCancelled { return }
            let t = min(1, (CACurrentMediaTime() - began) / Self.fadeDuration)
            // Smoothstep: eases in and out, no corner at either end.
            let eased = AUValue(t * t * (3 - 2 * t))
            mixer.volume = start + (target - start) * eased
            if t >= 1 { return }
        }
    }
}

extension URLAudioPlayer {
    /// The playhead right now, read from the engine — not the last progress
    /// tick, which is up to 0.1s behind. For marking moments (a comment's
    /// start / end). A reading that strays from the ticked position (the
    /// node's clock just after a restart) falls back to the tick.
    var currentPosition: TimeInterval {
        guard akPlayer.isPlaying, !outputStalled else { return elapsedTime }
        let now = audioPosition
        return abs(now - elapsedTime) < 1 ? now : elapsedTime
    }
}

// MARK: - Private – Spectrum & Completion

private extension URLAudioPlayer {
    func installCompletionHandler() {
        akPlayer.completionHandler = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.delegate?.urlAudioPlayerDidFinishPlaying(self)
            }
        }
    }
}

// MARK: - Private – Progress

private extension URLAudioPlayer {
    func startProgressUpdates() {
        progressTimer?.invalidate()
        // Emit once immediately so the (already-known) duration lands right away —
        // the timer's first tick is a beat out, which made the duration appear late.
        emitProgress()
        // 10Hz: at 0.5s a tick moved the scrubber ~2% of the bar on a short
        // track — visible steps. Ticks are cheap (no system now-playing push).
        progressTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.emitProgress() }
        }
    }


    /// Playing, but the output hasn't rendered for half a second: restart the engine and carry on from there,
    /// instead of sitting "playing" in silence (and failing the next seek).
    private func recoverIfStalled(_ stalled: Bool) {
        guard stalled, seekFadeTask == nil, fadeOutTask == nil else { stalledTicks = 0; return }
        stalledTicks += 1
        guard stalledTicks >= 5 else { return }
        stalledTicks = 0
        debugLog("URLAudioPlayer: playback stalled at \(elapsedTime)s — recovering")
        let at = elapsedTime
        do {
            akPlayer.completionHandler = nil
            try restartPlayback(at: at)
            installCompletionHandler()
            trustPosition(at)
            if isVideoMode { syncVideoPlayback(at: at) }
            fadeIn()
        } catch {
            debugLog("URLAudioPlayer: stall recovery failed – \(error)")
        }
    }

    /// AudioKit derives the position from the node's sample clock and
    /// clamps it to the file — right after a restart (every seek) that clock
    /// can read garbage for a moment, which the clamp turns into exactly the
    /// END of the file: the scrubber jumped to the end while the audio played
    /// on where it was. A reading must land near the last good one plus the
    /// time since; a leap is believed only once it persists (~0.8s).
    private func plausible(_ reading: TimeInterval) -> Bool {
        let now = Date()
        guard let last = lastGoodReading else {
            lastGoodReading = (reading, now)
            return true
        }
        let expected = last.time + now.timeIntervalSince(last.at) * Double(max(variSpeed.rate, 0.25))
        if abs(reading - expected) <= 1.5 || implausibleTicks >= 8 {
            implausibleTicks = 0
            lastGoodReading = (reading, now)
            return true
        }
        implausibleTicks += 1
        debugLog("URLAudioPlayer: ignoring position \(reading)s (expected ~\(expected)s)")
        return false
    }

    /// Re-bases the plausibility check (a seek, start, resume or recovery
    /// legitimately moves the position).
    func trustPosition(_ time: TimeInterval?) {
        implausibleTicks = 0
        lastGoodReading = time.map { ($0, Date()) }
    }

    private func emitProgress() {
        // Only trust currentTime while the player is actually running — a tick
        // landing in the window between a system interruption stopping the
        // engine and the notification arriving would clobber the real position
        // with 0, and every resume path restores from this value.
        if akPlayer.isPlaying {
            let stalled = outputStalled
            let now = audioPosition
            // Readings from a stalled output (it snaps to 0) or past the end
            // (a node mid-restart) are nonsense — they threw the scrubber to
            // the start or the end. Keep the last good position.
            if !stalled, duration <= 0 || now <= duration + 0.5, plausible(now) { elapsedTime = now }
            recoverIfStalled(stalled)
        }
        delegate?.urlAudioPlayer(
            self,
            didUpdateProgress: .init(elapsedTime: elapsedTime, duration: duration)
        )
    }

    func stopProgressUpdates() {
        progressTimer?.invalidate()
        progressTimer = nil
    }
}

// MARK: - Private – Helpers

/// What became of a finished download task, decided inside URLSession's
/// completion closure (where the temp file still exists).
private enum DownloadOutcome: Sendable {
    case file(URL)
    case cancelled
    case failed(String)
}

private extension URLAudioPlayer {
    /// Validates a finished download and moves it somewhere we own. MUST run
    /// synchronously inside the completion closure: URLSession deletes `tmpURL`
    /// the moment that closure returns, so a move after a `Task` hop races the
    /// deletion. A non-2xx reply (expired signed URL, 404) is a failure, not a
    /// file — otherwise the server's error page gets saved as audio.
    nonisolated static func claimDownload(
        _ tmpURL: URL?,
        response: URLResponse?,
        error: Error?,
        from remoteURL: URL,
        prefix: String = ""
    ) -> DownloadOutcome {
        if let error {
            if (error as? URLError)?.code == .cancelled { return .cancelled }
            return .failed("Download failed – \(error)")
        }
        if let status = (response as? HTTPURLResponse)?.statusCode, !(200 ..< 300).contains(status) {
            return .failed("Download failed – HTTP \(status)")
        }
        guard let tmpURL else { return .failed("Download failed – no file") }
        let ext = remoteURL.pathExtension.isEmpty ? "mp3" : remoteURL.pathExtension
        let dest = FileManager.default.temporaryDirectory
            .appendingPathComponent(prefix + UUID().uuidString)
            .appendingPathExtension(ext)
        do {
            try FileManager.default.moveItem(at: tmpURL, to: dest)
            return .file(dest)
        } catch {
            return .failed("Failed to move temp file – \(error)")
        }
    }

    /// The current URL can't play. Clears buffering (so the UI stops spinning)
    /// and reports up; `MediaPlayer` tears down and pauses.
    func fail(_ reason: String) {
        debugLog("URLAudioPlayer: \(reason)")
        // A cached copy may be what failed (a read-ahead is cached before it's
        // ever decoded) — drop it, or every replay would hit it and fail again.
        if let currentURL { AudioFileCache.remove(currentURL) }
        setBuffering(false)
        delegate?.urlAudioPlayerDidFail(self)
    }

    func cleanup(stopEngine: Bool = true) {
        downloadTask?.cancel()
        downloadTask = nil
        awaitedPrefetch = nil
        // A skip (stopEngine == false) keeps the read-ahead; a full stop drops it.
        if stopEngine {
            // First, so a cancelled download finishing can't start the next one.
            readAheadOrder = []
            AudioFileCache.pin((currentURL.map { [$0] } ?? []) + readAheadOrder)
            prefetchTasks.values.forEach { $0.task.cancel() }
            prefetchTasks.removeAll()
            for file in heldReadAhead.values { try? FileManager.default.removeItem(at: file) }
            heldReadAhead.removeAll()
        }
        setBuffering(false)
        shouldPlayWhenReady = true

        cleanupAudio(stopEngine: stopEngine)
        if isVideoMode {
            cleanupVideo()
        }

        // Clean up temp files. A file that loaded fine goes into the played-
        // audio cache instead (a failed load isn't cached — it would fail the
        // same way forever): audio as-is; a video as video + extracted audio.
        // The display player was released above, so moving its file is safe.
        if let tempFileURL {
            if !isVideoMode, loadedFileURL == tempFileURL, let currentURL {
                releaseDownloadedFile(tempFileURL, for: currentURL)
            } else if isVideoMode, let extractedAudioURL, loadedFileURL == extractedAudioURL,
                      let currentURL, AudioFileCache.isCacheable(currentURL) {
                cacheVideo(tempFileURL, audio: extractedAudioURL, for: currentURL)
                self.extractedAudioURL = nil
            } else {
                try? FileManager.default.removeItem(at: tempFileURL)
            }
            self.tempFileURL = nil
        }
        if let extractedAudioURL {
            try? FileManager.default.removeItem(at: extractedAudioURL)
            self.extractedAudioURL = nil
        }

        currentURL = nil
        AudioFileCache.pin((currentURL.map { [$0] } ?? []) + readAheadOrder)
        loadedFileURL = nil
        pendingStartTime = nil
        trustPosition(nil)
        pausedAtTime = nil
        seekedWhilePaused = false
        isVideoMode = false
        duration = 0
        elapsedTime = 0
    }
}

// MARK: - Delegate

@MainActor
protocol URLAudioPlayerDelegate: AnyObject {
    func urlAudioPlayer(_ player: URLAudioPlayer, didUpdateProgress progress: PlaybackProgress)
    func urlAudioPlayer(_ player: URLAudioPlayer, didSetupVideoPlayer avPlayer: AVPlayer?)
    func urlAudioPlayer(_ player: URLAudioPlayer, didChangeBuffering isBuffering: Bool)
    func urlAudioPlayerDidFinishPlaying(_ player: URLAudioPlayer)
    /// The current URL couldn't be downloaded, decoded or started.
    func urlAudioPlayerDidFail(_ player: URLAudioPlayer)
    /// Play was pressed but the audio output couldn't start; still paused at
    /// the same spot, with the track loaded.
    func urlAudioPlayerCouldNotResume(_ player: URLAudioPlayer)
}

public struct PlaybackProgress: Equatable, Sendable {
    public let elapsedTime: TimeInterval
    public let duration: TimeInterval

    public init(elapsedTime: TimeInterval, duration: TimeInterval) {
        self.elapsedTime = elapsedTime
        self.duration = duration
    }
}

extension URLAudioPlayer {
    /// Something may have stopped the engine behind our back (an
    /// interruption, a reconfiguration, a media-server reset, a lost
    /// route): the next Play takes the full reload path instead of trusting
    /// the paused schedule.
    func invalidateSoftPause() {
        engineSoftPaused = false
    }
}
