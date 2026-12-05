//
//  ReadAheadPolicy.swift
//  Volspire
//
//  How far ahead of the playing track the player downloads, by the kind of
//  network it's on. The engine plays complete local files (not a stream), so
//  read-ahead means whole upcoming tracks on disk before they're needed.
//

import Foundation
import SharedUtilities

enum ReadAheadPolicy {
    /// Upcoming tracks to keep downloaded:
    /// - Wi-Fi / unmetered: 5 — a run of quick skips or feed swipes never waits.
    /// - Cellular / hotspot: 2 — the next skip and a double swipe, nothing more.
    /// - Low Data Mode: 1.
    static var trackCount: Int {
        let status = NetworkMonitor.snapshot
        guard status.isOnline else { return 2 }
        if status.isConstrained { return 1 }
        if status.isExpensive { return 2 }
        return 5
    }

    /// Videos are large (often 50MB+): only the nearest ones are read ahead
    /// (and only on unmetered networks — see `URLAudioPlayer.prefetch`).
    static let videoCount = 2

    /// Downloads running at once. More would split the bandwidth the NEXT
    /// track needs most across tracks that are further away.
    static let maxConcurrent = 2

    /// Starts watching the network (so the first read-ahead already knows it).
    /// The app's one monitor (`NetworkMonitor`) — offline mode reads it too.
    @MainActor static func start() { NetworkMonitor.start() }
}
