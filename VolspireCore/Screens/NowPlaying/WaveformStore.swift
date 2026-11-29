//
//  WaveformStore.swift
//  Volspire
//
//  Peaks for a workspace file's waveform (the file player): downloads the
//  audio once, reads it in chunks with AVAudioFile (never the whole file in
//  memory — stems can be hundreds of MB), and keeps the result in memory and
//  on disk, keyed by file. Resolution is per SECOND of audio (not a fixed
//  bar count), so the zoomed waveform has real detail at any length.
//

import AVFoundation
import Foundation

struct WaveformPeaks: Codable, Sendable, Equatable {
    /// Mean loudness per bar, 0…1 (loudest bar = 1).
    let bars: [Float]
    /// Audio seconds each bar covers.
    let secondsPerBar: Double

    var duration: Double { Double(bars.count) * secondsPerBar }

    /// The same waveform squeezed to `count` bars (the whole-file overview).
    func downsampled(to count: Int) -> [Float] {
        guard bars.count > count, count > 0 else { return bars }
        let step = Double(bars.count) / Double(count)
        return (0 ..< count).map { i in
            let lo = Int(Double(i) * step), hi = max(lo + 1, Int(Double(i + 1) * step))
            return bars[lo ..< min(hi, bars.count)].max() ?? 0
        }
    }
}

actor WaveformStore {
    static let shared = WaveformStore()

    /// Detail of the zoomed waveform.
    static let barsPerSecond: Double = 5
    /// Very long files get coarser bars rather than an endless array.
    static let maxBars = 6_000

    private var memory: [String: WaveformPeaks] = [:]
    private var inFlight: [String: Task<WaveformPeaks, Error>] = [:]

    private let directory: URL = {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appending(path: "waveforms", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    /// Peaks for the file `key` (a workspace file id). Reads `localFile`
    /// when the player already has the audio on disk; otherwise downloads
    /// `remote`. `name` (the file's name) supplies the decoder's extension.
    func peaks(key: String, localFile: URL?, remote: URL?, name: String) async throws -> WaveformPeaks {
        if let cached = cached(key: key) { return cached }
        let diskURL = diskURL(key)
        if let task = inFlight[key] { return try await task.value }

        let task = Task.detached(priority: .userInitiated) { () throws -> WaveformPeaks in
            if let localFile {
                return try Self.peaks(of: localFile)
            }
            guard let remote else { throw URLError(.badURL) }
            return try await Self.compute(url: remote, ext: Self.decodeExtension(url: remote, name: name))
        }
        inFlight[key] = task
        defer { inFlight[key] = nil }
        let peaks = try await task.value
        guard !peaks.bars.isEmpty else { return peaks }
        memory[key] = peaks
        if let data = try? JSONEncoder().encode(peaks) { try? data.write(to: diskURL) }
        return peaks
    }

    /// Already computed (in memory, or on disk from an earlier visit) — no
    /// download needed, so a skip can draw the new file's waveform at once.
    func cached(key: String) -> WaveformPeaks? {
        if let hit = memory[key] { return hit }
        guard let data = try? Data(contentsOf: diskURL(key)),
              let hit = try? JSONDecoder().decode(WaveformPeaks.self, from: data) else { return nil }
        memory[key] = hit
        return hit
    }

    /// Drops `key`'s bars (memory and disk) so the next read recomputes them.
    func forget(key: String) {
        memory[key] = nil
        try? FileManager.default.removeItem(at: diskURL(key))
    }

    private func diskURL(_ key: String) -> URL { directory.appending(path: "\(key)-v2.json") }

    private static func decodeExtension(url: URL, name: String) -> String {
        let fromName = (name as NSString).pathExtension.lowercased()
        if !fromName.isEmpty { return fromName }
        let fromURL = url.pathExtension.lowercased()
        return fromURL.isEmpty ? "audio" : fromURL
    }

    private static func compute(url: URL, ext: String) async throws -> WaveformPeaks {
        let (downloaded, _) = try await URLSession.shared.download(from: url)
        // AVAudioFile picks the decoder from the extension.
        let local = FileManager.default.temporaryDirectory
            .appending(path: "\(UUID().uuidString).\(ext)")
        try FileManager.default.moveItem(at: downloaded, to: local)
        defer { try? FileManager.default.removeItem(at: local) }
        try Task.checkCancellation()
        return try peaks(of: local)
    }

    private static func peaks(of url: URL) throws -> WaveformPeaks {
        let file = try AVAudioFile(forReading: url)
        let total = file.length
        let rate = file.processingFormat.sampleRate
        guard total > 0, rate > 0 else { return WaveformPeaks(bars: [], secondsPerBar: 1) }
        let seconds = Double(total) / rate
        let bins = max(1, min(maxBars, Int((seconds * barsPerSecond).rounded(.up))))
        let framesPerBin = Double(total) / Double(bins)

        let chunk: AVAudioFrameCount = 65_536
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: chunk) else {
            return WaveformPeaks(bars: [], secondsPerBar: 1)
        }
        // Every 4th sample is plenty for a picture of the loudness.
        let stride = 4
        var sums = [Float](repeating: 0, count: bins)
        var counts = [Int](repeating: 0, count: bins)
        var position: AVAudioFramePosition = 0

        while position < total {
            try file.read(into: buffer, frameCount: chunk)
            let n = Int(buffer.frameLength)
            guard n > 0, let channel = buffer.floatChannelData?[0] else { break }
            var i = 0
            while i < n {
                let bin = min(bins - 1, Int(Double(position + AVAudioFramePosition(i)) / framesPerBin))
                sums[bin] += abs(channel[i])
                counts[bin] += 1
                i += stride
            }
            position += AVAudioFramePosition(n)
            try Task.checkCancellation()
        }

        let means = zip(sums, counts).map { $1 > 0 ? $0 / Float($1) : 0 }
        // Normalise to a high percentile, not the single loudest bar, so one
        // spike doesn't flatten the rest of the picture.
        let sorted = means.sorted()
        let reference = max(sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.98))], 0.0001)
        return WaveformPeaks(bars: means.map { min(1, $0 / reference) },
                             secondsPerBar: seconds / Double(bins))
    }
}
