//
//  DownloadStore.swift
//  Volspire
//
//  Offline downloads: tracks kept on this device until removed, so they play
//  with no connection (the played-audio cache also plays offline, but it's an
//  LRU the app trims). Spotify-style:
//  - A track is downloaded from its "…" menu, or because a downloaded
//    collection holds it (Saved tracks, a playlist). Each entry records its
//    SOURCES ("track", "saved", "playlist:<id>"); its file is deleted only
//    when the last source goes — unsaving a track that's also in a
//    downloaded playlist keeps it.
//  - Files live in Application Support (not Caches: the OS mustn't purge
//    them), excluded from iCloud backup, named like `AudioFileCache` (SHA1 of
//    the stable `volspire-media` URL). The index is a JSON file beside them.
//  - Two downloads at a time; they wait for Wi-Fi unless "Download using
//    cellular" is on (Settings → Downloads). Each link is signed right
//    before its download starts. Unfinished downloads resume on next launch.
//  - The player plays a downloaded file first (`MediaPlayer.localFileProvider`),
//    and offline mode counts it as on the device.
//  - Sign-out deletes everything (track media can be private).
//

import AVFoundation
import CryptoKit
import Foundation
import Kingfisher
import MediaLibrary
import Observation
import Player
import Services
import SharedUtilities

@MainActor @Observable
final class DownloadStore {
    enum State: String, Codable, Sendable { case queued, downloading, done, failed }

    struct Entry: Codable, Identifiable, Sendable {
        /// The track id (its MediaID value).
        let id: String
        var title: String
        var artist: String?
        var artistId: String?
        var artwork: URL?
        /// The stable `volspire-media:///…` URL — the player's queue identity.
        var audioURL: URL
        var duration: TimeInterval?
        var sources: Set<String>
        var state: State
        var bytes: Int64 = 0
        var addedAt: Date
        /// A video track kept as its audio only (.m4a, a fraction of the
        /// video's size). Optional so older indexes still decode.
        var audioOnly: Bool?

        var media: Media {
            Media(id: MediaID(id), meta: MediaMeta(
                artwork: artwork, title: title, artist: artist, artistId: artistId,
                audioURL: audioURL, duration: duration
            ))
        }
    }

    static let trackSource = "track"
    static let savedSource = "saved"
    static func playlistSource(_ playlistId: String) -> String { "playlist:\(playlistId.lowercased())" }

    /// By track id.
    private(set) var entries: [String: Entry] = [:]
    /// Collections switched to "downloaded" (their tracks follow them).
    private(set) var collections: Set<String> = []
    /// Each saved collection's track order, so its page can be shown offline.
    private(set) var collectionOrder: [String: [String]] = [:]
    /// 0…1 for entries downloading now.
    private(set) var progress: [String: Double] = [:]

    var allowsCellular: Bool = UserDefaults.standard.bool(forKey: DownloadStore.cellularKey) {
        didSet {
            UserDefaults.standard.set(allowsCellular, forKey: Self.cellularKey)
            pump()
        }
    }

    private static let cellularKey = "volspire.downloads.cellular"
    private static let maxConcurrent = 2
    /// Tracks taking a download slot (signing their link, or downloading),
    /// each with its start's token: a finish only counts if it's still the
    /// current start (removed, or removed and re-added, meanwhile = stale).
    private var inFlight: [String: UUID] = [:]
    private var tasks: [String: URLSessionDownloadTask] = [:]
    private var progressObservers: [String: NSKeyValueObservation] = [:]
    /// Bumped by `resetForSignOut` — a download that started before must not land after.
    private var generation = 0

    nonisolated private static let directory: URL = FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("downloads", isDirectory: true)

    /// Creates the folder (again, after a wipe) and keeps it out of iCloud backups.
    nonisolated private static func prepareDirectory() {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var dir = directory
        try? dir.setResourceValues(values)
    }
    private static var indexFile: URL { directory.appendingPathComponent("index.json") }

    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForResource = 60 * 60
        return URLSession(configuration: config)
    }()

    init() {
        load()
        observeNetwork()
        pump()
        // The launch check is started by the app once signed in (AppView).
    }

    // MARK: - Queries

    var doneEntries: [Entry] {
        entries.values.filter { $0.state == .done }.sorted { $0.addedAt > $1.addedAt }
    }

    /// Downloaded tracks as playable media, newest first (Library → Downloads).
    var downloadedMedia: [Media] { doneEntries.map(\.media) }

    var totalBytes: Int64 { entries.values.reduce(0) { $0 + $1.bytes } }

    func state(of trackId: String) -> State? { entries[trackId]?.state }

    func isDownloaded(trackId: String) -> Bool { entries[trackId]?.state == .done }

    /// Downloaded or on its way (any source).
    func isRequested(trackId: String) -> Bool { entries[trackId] != nil }

    /// The downloaded file for a stable media URL — what the player plays first.
    /// A video track kept audio-only is used only offline: online it still
    /// streams, so its video shows.
    func localFile(for audioURL: URL) -> URL? {
        guard let entry = entries.values.first(where: { $0.audioURL == audioURL }), entry.state == .done else { return nil }
        if entry.audioOnly == true, NetworkMonitor.snapshot.isOnline { return nil }
        let file = Self.localFile(of: entry)
        return FileManager.default.fileExists(atPath: file.path) ? file : nil
    }

    func isCollectionDownloaded(_ source: String) -> Bool { collections.contains(source) }

    /// A saved collection's tracks that are on this device, in its order —
    /// what its page shows when it can't load (offline).
    func offlineMedia(for source: String) -> [Media] {
        guard collections.contains(source) else { return [] }
        let members = entries.values.filter { $0.sources.contains(source) && $0.state == .done }
        let byId = Dictionary(uniqueKeysWithValues: members.map { ($0.id, $0) })
        let order = collectionOrder[source] ?? []
        let ordered = order.compactMap { byId[$0] }
        let rest = members.filter { !order.contains($0.id) }.sorted { $0.addedAt < $1.addedAt }
        return (ordered + rest).map(\.media)
    }

    /// (downloaded, total) of a downloaded collection's tracks.
    func collectionProgress(_ source: String) -> (done: Int, total: Int) {
        let members = entries.values.filter { $0.sources.contains(source) }
        return (members.filter { $0.state == .done }.count, members.count)
    }

    /// Collections bigger than this ask before saving (size + free space).
    static let largeCollection = 50

    /// A rough size for `count` tracks: the average of what's saved so far,
    /// else ~7 MB a track.
    func estimatedBytes(count: Int) -> Int64 {
        let done = doneEntries.filter { $0.bytes > 0 }
        let average = done.isEmpty ? 7_000_000 : done.reduce(Int64(0)) { $0 + $1.bytes } / Int64(done.count)
        return average * Int64(count)
    }

    /// Space the system will give the app for files it needs.
    var freeBytes: Int64? {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        return (try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage
    }

    /// Why nothing's moving, for a row subtitle: nil when it can download now.
    var waitingReason: String? {
        let status = NetworkMonitor.shared.status
        if !status.isOnline { return "Waiting for a connection" }
        if status.isExpensive && !allowsCellular { return "Waiting for Wi-Fi" }
        return nil
    }

    // MARK: - Changes

    /// Download one track (its "…" menu).
    func download(_ media: Media) { add(media, source: Self.trackSource) }

    /// Remove a track's download entirely (every source).
    func removeDownload(trackId: String) {
        guard let entry = entries[trackId] else { return }
        // Collections stop counting it until they sync again.
        delete(entry)
        save()
        // Its slot (if it was downloading) goes to the next in line.
        pump()
    }

    /// Turn a collection's download on (with its current tracks) or off.
    func setCollection(_ source: String, tracks: [Media], downloaded: Bool) {
        if downloaded {
            collections.insert(source)
            syncMembers(source, tracks: tracks)
        } else {
            collections.remove(source)
            collectionOrder[source] = nil
            for entry in entries.values where entry.sources.contains(source) {
                removeSource(source, from: entry.id)
            }
        }
        save()
        pump()
    }

    /// A downloaded collection's tracks changed (opened, refreshed, edited):
    /// new tracks download, removed ones lose this source. An empty list is
    /// ignored — it's a load that hasn't answered, not a cleared playlist —
    /// unless the caller knows it's real (`allowEmpty`: every track unsaved).
    func syncCollection(_ source: String, tracks: [Media], allowEmpty: Bool = false) {
        guard collections.contains(source), allowEmpty || !tracks.isEmpty else { return }
        syncMembers(source, tracks: tracks)
        save()
        pump()
    }

    func removeAll() {
        for task in tasks.values { task.cancel() }
        tasks.removeAll()
        inFlight.removeAll()
        progressObservers.removeAll()
        progress.removeAll()
        entries.removeAll()
        collections.removeAll()
        collectionOrder.removeAll()
        try? FileManager.default.removeItem(at: Self.directory)
        Self.prepareDirectory()
        save()
    }

    /// Sign-out: nothing of this account's (possibly private) media survives.
    func resetForSignOut() {
        generation += 1
        removeAll()
    }

    // MARK: - Private

    private func syncMembers(_ source: String, tracks: [Media]) {
        collectionOrder[source] = tracks.map(\.id.value)
        let ids = Set(tracks.map(\.id.value))
        for entry in entries.values where entry.sources.contains(source) && !ids.contains(entry.id) {
            removeSource(source, from: entry.id)
        }
        for media in tracks { add(media, source: source, saveAndPump: false) }
    }

    private func add(_ media: Media, source: String, saveAndPump: Bool = true) {
        guard let audioURL = media.meta.audioURL else { return }
        let id = media.id.value
        if var entry = entries[id] {
            entry.sources.insert(source)
            // A failed one gets another go when asked again.
            if entry.state == .failed { entry.state = .queued }
            entries[id] = entry
        } else {
            entries[id] = Entry(
                id: id, title: media.meta.title, artist: media.meta.artist, artistId: media.meta.artistId,
                artwork: media.meta.artwork, audioURL: audioURL, duration: media.meta.duration,
                sources: [source], state: .queued, addedAt: Date()
            )
            // Its cover too, so the Downloads list looks right offline.
            if let artwork = media.meta.artwork { ImagePrefetcher(urls: [artwork]).start() }
        }
        if saveAndPump {
            save()
            pump()
        }
    }

    private func removeSource(_ source: String, from id: String) {
        guard var entry = entries[id] else { return }
        entry.sources.remove(source)
        if entry.sources.isEmpty {
            delete(entry)
        } else {
            entries[id] = entry
        }
    }

    private func delete(_ entry: Entry) {
        inFlight.removeValue(forKey: entry.id)
        tasks.removeValue(forKey: entry.id)?.cancel()
        progressObservers[entry.id] = nil
        progress[entry.id] = nil
        try? FileManager.default.removeItem(at: Self.file(for: entry.audioURL))
        try? FileManager.default.removeItem(at: Self.audioOnlyFile(for: entry.audioURL))
        entries[entry.id] = nil
    }

    /// Starts queued downloads while there's room and a network they may use.
    private func pump() {
        let status = NetworkMonitor.shared.status
        guard status.isOnline, allowsCellular || !status.isExpensive else { return }
        let queued = entries.values.filter { $0.state == .queued }.sorted { $0.addedAt < $1.addedAt }
        for entry in queued where inFlight.count < Self.maxConcurrent {
            start(entry)
        }
    }

    private func start(_ entry: Entry) {
        let id = entry.id
        let generation = generation
        entries[id]?.state = .downloading
        progress[id] = 0
        let token = UUID()
        inFlight[id] = token
        Task {
            let signed = await StorageService().playableURL(entry.audioURL)
            // Removed (or signed out) while the link was being signed.
            guard self.generation == generation, self.inFlight[id] == token else { return }
            guard let signed else {
                self.finish(id, result: .failure)
                return
            }
            let dest = Self.file(for: entry.audioURL)
            let task = self.session.downloadTask(with: signed) { tmp, response, error in
                // The temp file is gone once this returns: move it now.
                var moved = false
                if let tmp, error == nil, let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) {
                    let fm = FileManager.default
                    DownloadStore.prepareDirectory()
                    try? fm.removeItem(at: dest)
                    moved = (try? fm.moveItem(at: tmp, to: dest)) != nil
                }
                let size = (try? dest.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
                Task { @MainActor [weak self] in
                    // Stale — stopped, signed out, or stopped and re-added
                    // while it finished: it doesn't count, and its file goes
                    // unless a newer start of the same track now owns it.
                    guard let self, self.generation == generation, self.inFlight[id] == token else {
                        if moved, self?.isUnowned(id, generation: generation) ?? true {
                            try? FileManager.default.removeItem(at: dest)
                        }
                        return
                    }
                    if (error as? URLError)?.code == .cancelled { return }
                    guard moved else {
                        self.finish(id, result: .failure)
                        return
                    }
                    // A video track: keep only its audio (offline play shows
                    // the cover) — tens of MB become a few. If the audio
                    // can't be pulled out, the video is kept as it was.
                    if MediaPlayer.isVideoURL(entry.audioURL) {
                        let audio = Self.audioOnlyFile(for: entry.audioURL)
                        let extracted = await Self.extractAudio(from: dest, to: audio)
                        // Stopped while extracting: same rule as above.
                        guard self.generation == generation, self.inFlight[id] == token else {
                            if self.isUnowned(id, generation: generation) {
                                try? FileManager.default.removeItem(at: dest)
                                try? FileManager.default.removeItem(at: audio)
                            }
                            return
                        }
                        if extracted {
                            try? FileManager.default.removeItem(at: dest)
                            let audioSize = (try? audio.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
                            self.entries[id]?.audioOnly = true
                            self.finish(id, result: .success(audioSize))
                            return
                        }
                        try? FileManager.default.removeItem(at: audio)
                    }
                    self.finish(id, result: .success(size))
                }
            }
            self.tasks[id] = task
            self.progressObservers[id] = task.progress.observe(\.fractionCompleted) { progress, _ in
                let value = progress.fractionCompleted
                Task { @MainActor [weak self] in
                    if self?.tasks[id] != nil { self?.progress[id] = value }
                }
            }
            task.resume()
        }
    }

    private enum Result { case success(Int64), failure }

    /// A stale download's files belong to nobody: the track was removed (or
    /// everything was, at sign-out).
    private func isUnowned(_ id: String, generation: Int) -> Bool {
        self.generation != generation || entries[id] == nil
    }

    private func finish(_ id: String, result: Result) {
        inFlight.removeValue(forKey: id)
        tasks[id] = nil
        progressObservers[id] = nil
        progress[id] = nil
        // Removed while it downloaded: its file is unwanted.
        guard var entry = entries[id] else { return }
        switch result {
        case let .success(bytes):
            entry.state = .done
            entry.bytes = bytes
        case .failure:
            entry.state = .failed
        }
        entries[id] = entry
        save()
        pump()
    }

    /// Re-pumps whenever the connection (or its kind) changes.
    private func observeNetwork() {
        withObservationTracking {
            _ = NetworkMonitor.shared.status
        } onChange: {
            Task { @MainActor [weak self] in
                guard let self else { return }
                // Back online: give failed ones another go, and check what's
                // saved is still there.
                if NetworkMonitor.shared.isOnline {
                    for (id, entry) in self.entries where entry.state == .failed { self.entries[id]?.state = .queued }
                    Task { await self.revalidate() }
                }
                self.pump()
                self.observeNetwork()
            }
        }
    }

    // MARK: - Revalidation

    /// When the last check ran — it runs at launch and on reconnecting, at
    /// most every 10 minutes.
    private var lastRevalidated: Date?
    /// One check at a time (sign-in and a network change can both ask).
    private var revalidating = false

    /// Checks every saved track with the server (`get_tracks_by_ids` answers
    /// only for tracks this account may still play: not deleted, not made
    /// private, not by someone blocked). Missing ones are deleted from the
    /// device; a track whose media was replaced saves the new file; titles
    /// and covers follow edits. Nothing is removed unless the server answered.
    func revalidate() async {
        // Signed in only: signed out, the server leaves out the account's own
        // private tracks — they'd read as gone and be deleted.
        guard NetworkMonitor.shared.isOnline, !entries.isEmpty,
              SupabaseService().currentUserId != nil else { return }
        if let lastRevalidated, Date().timeIntervalSince(lastRevalidated) < 600 { return }
        guard !revalidating else { return }
        revalidating = true
        defer { revalidating = false }
        let generation = generation
        let ids = Array(entries.keys)
        var alive: [String: ApiSharedTrack] = [:]
        do {
            for start in stride(from: 0, to: ids.count, by: 200) {
                let chunk = Array(ids[start ..< min(start + 200, ids.count)])
                // An expired session that can't be renewed counts as signed out.
                try await SupabaseService().requireValidSession()
                for row in try await SupabaseService().getTracksByIds(chunk) {
                    alive[row.trackId.lowercased()] = row
                }
            }
        } catch {
            debugLog("[DownloadStore] revalidate failed: \(error)")
            return
        }
        // Signed out meanwhile: everything's already gone.
        guard self.generation == generation else { return }
        lastRevalidated = Date()
        let storage = StorageService()
        for id in ids {
            guard let entry = entries[id] else { continue }
            guard let row = alive[id.lowercased()] else {
                // Deleted, made private, or its artist blocked: off the device.
                delete(entry)
                continue
            }
            var updated = entry
            if let title = row.title, !title.isEmpty { updated.title = title }
            if let cover = storage.resolveTrackUrl(row.coverUrl).flatMap(URL.init(string:)) { updated.artwork = cover }
            if let media = storage.trackMediaURL(row.audioUrl), media != entry.audioURL {
                // The track's media was replaced: save the new file.
                inFlight.removeValue(forKey: id)
                tasks.removeValue(forKey: id)?.cancel()
                try? FileManager.default.removeItem(at: Self.file(for: entry.audioURL))
                try? FileManager.default.removeItem(at: Self.audioOnlyFile(for: entry.audioURL))
                updated.audioURL = media
                updated.audioOnly = nil
                updated.bytes = 0
                updated.state = .queued
            }
            entries[id] = updated
        }
        save()
        pump()
    }

    // MARK: - Files + index

    /// Where a video track's audio-only copy lives.
    nonisolated static func audioOnlyFile(for audioURL: URL) -> URL {
        file(for: audioURL).deletingPathExtension().appendingPathExtension("m4a")
    }

    nonisolated static func localFile(of entry: Entry) -> URL {
        entry.audioOnly == true ? audioOnlyFile(for: entry.audioURL) : file(for: entry.audioURL)
    }

    /// The audio track of a video, as .m4a. False if it has none / can't be read.
    nonisolated static func extractAudio(from video: URL, to output: URL) async -> Bool {
        try? FileManager.default.removeItem(at: output)
        let asset = AVURLAsset(url: video)
        guard (try? await asset.loadTracks(withMediaType: .audio).isEmpty) == false,
              let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A)
        else { return false }
        do {
            try await session.export(to: output, as: .m4a)
            return true
        } catch {
            return false
        }
    }

    nonisolated static func file(for audioURL: URL) -> URL {
        let digest = Insecure.SHA1.hash(data: Data(audioURL.absoluteString.utf8))
        let name = digest.map { String(format: "%02x", $0) }.joined()
        let ext = audioURL.pathExtension.isEmpty ? "mp3" : audioURL.pathExtension.lowercased()
        return directory.appendingPathComponent(name).appendingPathExtension(ext)
    }

    private struct Index: Codable {
        var entries: [Entry]
        var collections: [String]
        /// Optional so older indexes still decode.
        var order: [String: [String]]?
    }

    private func load() {
        guard let data = try? Data(contentsOf: Self.indexFile),
              let index = try? JSONDecoder().decode(Index.self, from: data) else { return }
        for var entry in index.entries {
            // Interrupted last time (or its file went missing): again.
            if entry.state == .downloading { entry.state = .queued }
            if entry.state == .done, !FileManager.default.fileExists(atPath: Self.localFile(of: entry).path) {
                entry.state = .queued
            }
            entries[entry.id] = entry
        }
        collections = Set(index.collections)
        collectionOrder = index.order ?? [:]
    }

    private func save() {
        let index = Index(entries: Array(entries.values), collections: Array(collections), order: collectionOrder)
        guard let data = try? JSONEncoder().encode(index) else { return }
        Self.prepareDirectory()
        try? data.write(to: Self.indexFile, options: .atomic)
    }
}
