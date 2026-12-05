//
//  OfflineAvailability.swift
//  Volspire
//
//  Offline mode's visible half. With no connection, a track row whose audio
//  isn't on this device fades to 40% — it can't play. The tap still goes
//  through: the player answers it with "Not available offline"
//  (`MediaPlayer.onUnavailableOffline`), and the row's "…" menu keeps working.
//  Online, nothing changes.
//
//  `OfflineAnnouncer` says when the connection drops or comes back, as a toast
//  in the usual spot — no banner pinned over the page's header.
//

import DesignSystem
import Player
import SharedUtilities
import SwiftUI

extension View {
    /// Fades this track row while offline unless `audioURL` is on the device.
    /// Pass nil for something that can never play offline (folder files).
    func offlineAvailability(_ audioURL: URL?) -> some View {
        modifier(OfflineAvailabilityModifier(audioURL: audioURL))
    }
}

private struct OfflineAvailabilityModifier: ViewModifier {
    let audioURL: URL?
    @State private var network = NetworkMonitor.shared
    @Environment(Dependencies.self) private var dependencies

    func body(content: Content) -> some View {
        // The player's own answer — the same one Next / Previous skip by, so a
        // faded row and a skipped track can never disagree. Online: never asked.
        let unavailable = !network.isOnline
            && !(audioURL.map(dependencies.mediaPlayer.canPlayNow) ?? false)
        content
            .opacity(unavailable ? 0.4 : 1)
            .animation(.easeInOut(duration: 0.25), value: unavailable)
            .accessibilityHint(unavailable ? Text("Not available offline") : Text(""))
    }
}

/// Mounted once at the root: a toast when the connection drops or returns.
struct OfflineAnnouncer: ViewModifier {
    @State private var network = NetworkMonitor.shared

    func body(content: Content) -> some View {
        content.onChange(of: network.isOnline) { _, online in
            ToastCenter.shared.show(
                online ? "Back online" : "You're offline · Only songs on this device will play",
                style: online ? .success : .error
            )
        }
    }
}

// MARK: - Downloaded badge

extension View {
    /// A small ink disc with a download arrow on the artwork's corner once
    /// `trackId` is saved for offline. An overlay, so the row never moves;
    /// apply it after the artwork's own overlays so the playing shade never
    /// dims it.
    func downloadBadge(_ trackId: String?) -> some View {
        modifier(DownloadBadgeModifier(trackId: trackId))
    }
}

private struct DownloadBadgeModifier: ViewModifier {
    let trackId: String?
    @Environment(DownloadStore.self) private var downloads: DownloadStore?

    func body(content: Content) -> some View {
        let downloaded = trackId.map { downloads?.isDownloaded(trackId: $0) ?? false } ?? false
        content.overlay(alignment: .bottomTrailing) {
            if downloaded {
                LucideIcon(.download, size: 9)
                    .foregroundStyle(Color.vOnInverse)
                    .frame(width: 16, height: 16)
                    .background(Color.vInverse, in: Circle())
                    .offset(x: 4, y: 4)
                    .transition(.scale.combined(with: .opacity))
                    .accessibilityLabel("Available offline")
            }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.7), value: downloaded)
    }
}
