//
//  SpinningArtistAvatar.swift
//  Volspire
//
//  The playing track's artist at the right of the info strip, turning like a
//  record while it plays. It stops where it is on pause and carries on from
//  there. Tapping it opens their profile.
//

import DesignSystem
import Services
import SwiftUI

struct SpinningArtistAvatar: View {
    static let size: CGFloat = 28
    /// The row's height: the two-line description's, so the avatar stays put
    /// whatever the text's length.
    static let slotHeight: CGFloat = 36

    @Environment(PlayerController.self) private var controller
    /// The last artist shown: held while the next track's detail loads, so a
    /// skip between one artist's tracks never blinks it.
    @State private var shown: NowPlayingInfoStrip.CreditPerson?

    /// True once the fetched detail belongs to the playing track.
    private var detailLoaded: Bool {
        guard let loaded = controller.trackDetail?.trackId,
              let current = controller.state.currentMediaID?.value else { return false }
        return loaded.caseInsensitiveCompare(current) == .orderedSame
    }

    var body: some View {
        let loaded = detailLoaded
        let artist = loaded ? controller.creditPeople.first { $0.role == "Artist" } : shown
        RecordSpin(spinning: controller.state.isPlaying && !controller.isBuffering && controller.currentFileId == nil) {
            if let artist {
                AvatarView(urlString: artist.avatarUrl, name: artist.username, size: Self.size)
            }
        }
        // The slot is there with or without an artist, so nothing moves.
        .frame(width: Self.size, height: Self.slotHeight)
        // A full-size touch target around the small avatar.
        .contentShape(Rectangle().inset(by: -8))
        .animation(.easeInOut(duration: 0.3)) { $0.opacity(artist == nil ? 0 : 1) }
        // A gesture, not a Button: a Button would keep a hold here from
        // reaching the player's own (the "…" options).
        .onTapGesture {
            // Collapses the player onto their profile.
            if loaded, let id = artist?.userId { controller.pendingProfileNavigation = id }
        }
        .allowsHitTesting(artist != nil)
        .accessibilityElement()
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(artist.map { "View @\($0.username)" } ?? "")
        .accessibilityHidden(artist == nil)
        .onChange(of: loaded, initial: true) { _, isLoaded in
            if isLoaded { shown = artist }
        }
    }
}

/// Turns its content steadily while `spinning`. The angle comes from the clock
/// (a repeating animation would snap back to upright on pause).
private struct RecordSpin<Content: View>: View {
    let spinning: Bool
    @ViewBuilder let content: Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Degrees turned before the current run.
    @State private var turned = 0.0
    /// When the current run started. nil = stopped.
    @State private var startedAt: Date?

    /// One turn every 8 seconds: slow enough to still make out a face.
    private static var degreesPerSecond: Double { 45 }

    var body: some View {
        TimelineView(.animation(paused: startedAt == nil)) { context in
            content.rotationEffect(.degrees(angle(at: context.date)))
        }
        .onChange(of: spinning && !reduceMotion, initial: true) { _, runs in
            let now = Date()
            turned = angle(at: now)
            startedAt = runs ? now : nil
        }
    }

    private func angle(at date: Date) -> Double {
        let run = startedAt.map { max(0, date.timeIntervalSince($0)) } ?? 0
        return (turned + run * Self.degreesPerSecond).truncatingRemainder(dividingBy: 360)
    }
}
