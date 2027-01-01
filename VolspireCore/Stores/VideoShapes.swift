//
//  VideoShapes.swift
//  Volspire
//
//  Each video track's real shape (width ÷ height), which its preview card is
//  laid out to (PreviewGrid). The feed and profile rows carry it for videos
//  uploaded with it (`note`); for the rest it's read from the file's header
//  once and remembered on this phone.
//

import AVFoundation
import Foundation
import Services

@MainActor
final class VideoShapes {
    static let shared = VideoShapes()

    /// What a video is taken for when its shape can't be read (most are this).
    static let usual: CGFloat = 9.0 / 16.0

    private static let file = URL.cachesDirectory.appending(path: "video-shapes.json")
    /// How many files are opened at once.
    private static let width = 8

    /// By the file's place in storage (its links change, that doesn't).
    private var known: [String: Double]
    private var reading: [String: Task<Void, Never>] = [:]

    private init() {
        known = (try? JSONDecoder().decode([String: Double].self, from: Data(contentsOf: Self.file))) ?? [:]
    }

    /// The video's width ÷ height; nil if it hasn't been read.
    func shape(of url: URL?) -> CGFloat? {
        url.flatMap { known[$0.path] }.map { CGFloat($0) }
    }

    /// The shape that came with a track's row.
    func note(_ shape: Double?, for url: URL?) {
        guard let shape, (0.05 ... 20).contains(shape), let path = url?.path, known[path] != shape else { return }
        known[path] = shape
    }

    func unread(_ urls: [URL]) -> [URL] { urls.filter { known[$0.path] == nil } }

    /// Reads the shapes it doesn't have (sign the page's media first:
    /// StorageService.signTrackMedia). Returns once it has them all, or at
    /// `limit`: the slow ones finish anyway and are there next time.
    func read(_ urls: [URL], limit: Duration) async {
        let missing = unread(urls)
        guard !missing.isEmpty else { return }
        let new = missing.filter { reading[$0.path] == nil }
        if !new.isEmpty {
            let batch = Task { await self.readFiles(new) }
            for url in new { reading[url.path] = batch }
        }
        let batches = Set(missing.compactMap { reading[$0.path] })
        let wait = Wait()
        await withCheckedContinuation { done in
            wait.done = done
            Task { for batch in batches { await batch.value }; wait.finish() }
            Task { try? await Task.sleep(for: limit); wait.finish() }
        }
    }

    /// Resumes once, whichever comes first.
    private final class Wait {
        var done: CheckedContinuation<Void, Never>?
        func finish() { done?.resume(); done = nil }
    }

    private func readFiles(_ urls: [URL]) async {
        await withTaskGroup(of: (String, Double?).self) { group in
            var queue = urls.makeIterator()
            func startNext() {
                guard let url = queue.next() else { return }
                group.addTask { (url.path, await Self.readShape(url)) }
            }
            for _ in 0 ..< Self.width { startNext() }
            while let (path, shape) = await group.next() {
                if let shape { known[path] = shape }
                startNext()
            }
        }
        for url in urls { reading[url.path] = nil }
        if let data = try? JSONEncoder().encode(known) { try? data.write(to: Self.file, options: .atomic) }
    }

    private nonisolated static func readShape(_ url: URL) async -> Double? {
        guard let playable = await StorageService().playableURL(url) else { return nil }
        return await shape(ofFile: playable)
    }

    /// As it's shown: a portrait clip filmed on a landscape sensor is portrait.
    nonisolated static func shape(ofFile file: URL) async -> Double? {
        guard let track = try? await AVURLAsset(url: file).loadTracks(withMediaType: .video).first,
              let (size, transform) = try? await track.load(.naturalSize, .preferredTransform) else { return nil }
        let shown = CGRect(origin: .zero, size: size).applying(transform).size
        guard shown.width > 0, shown.height > 0 else { return nil }
        return Double(shown.width / shown.height)
    }
}
