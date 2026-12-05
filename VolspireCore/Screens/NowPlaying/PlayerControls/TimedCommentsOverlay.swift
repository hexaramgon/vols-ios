//
//  TimedCommentsOverlay.swift
//  Volspire
//
//  SoundCloud-style timed comments over the artwork: `LiveCommentToast` —
//  as playback reaches a comment, the commenter and their words float in at
//  the top of the cover for a few seconds; tapping it opens the comments.
//  (The markers on the scrubber were removed 2026-11-25.)
//

import DesignSystem
import Services
import SwiftUI

/// Timing rules for the live comments over the cover.
enum TimedComments {
    /// How long a comment stays "live" after its moment (ranges stay for
    /// their whole span, at least this long).
    static let liveSeconds: Double = 3.5

    /// At most this many comments stack over the cover at once.
    static let maxLive = 3

    /// Every comment live at `t` — the newest moment last — capped to the
    /// most recent `maxLive`, so a burst of comments at one spot stacks
    /// instead of replacing each other.
    static func liveComments(in comments: [ApiTrackComment], at t: Double) -> [ApiTrackComment] {
        let live = comments.filter { c in
            guard let start = c.timestampSeconds else { return false }
            let end = max(c.timestampEndSeconds ?? start, start + liveSeconds)
            return t >= start && t < end
        }
        return Array(live.suffix(maxLive))
    }
}


extension NowPlayingCommentsModel {
    /// Top-level timestamped comments for the playing item (`key` = its file
    /// or track id), in time order — empty until its own comments have loaded.
    func timedComments(for key: String?) -> [ApiTrackComment] {
        guard let loaded = loadedKey, let key,
              loaded.caseInsensitiveCompare(key) == .orderedSame else { return [] }
        return comments
            .filter { $0.parentId == nil && $0.timestampSeconds != nil }
            .filter { FileVersionRules.isCommentOnVersion($0.versionNo, current: currentVersionNo) }
            .sorted { ($0.timestampSeconds ?? 0) < ($1.timestampSeconds ?? 0) }
    }
}

// MARK: - Live comment toast

/// The comments playback is at, floating over the top of the artwork — up to
/// `TimedComments.maxLive` stacked when several land close together:
/// avatar, @name and up to two lines of each on a dark glassy pill. Reads the
/// live progress itself, so only this view re-renders per tick.
struct LiveCommentToast: View {
    @Environment(PlayerController.self) private var controller
    let model: NowPlayingCommentsModel
    var onOpenComments: () -> Void = {}

    private var live: [ApiTrackComment] {
        guard !controller.isScrubbing else { return [] }
        let key = controller.currentFileId ?? controller.state.currentMediaID?.value
        let comments = model.timedComments(for: key)
        guard !comments.isEmpty else { return [] }
        return TimedComments.liveComments(in: comments, at: controller.progress?.elapsedTime ?? 0)
    }

    var body: some View {
        let comments = live
        // Stacked top-down, newest at the bottom: each new one slides in
        // beneath the others; older ones step back a little.
        VStack(alignment: .trailing, spacing: 6) {
            ForEach(Array(comments.enumerated()), id: \.element.id) { i, comment in
                let depth = comments.count - 1 - i
                pill(comment)
                    .scaleEffect(1 - CGFloat(depth) * 0.04, anchor: .trailing)
                    .opacity(1 - Double(depth) * 0.18)
                    // Slides in from the right — from the comments panel,
                    // which lives just off-screen to the right — and back out.
                    .transition(.offset(x: 56).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .animation(.smooth(duration: 0.35), value: comments.map(\.id))
    }

    private func pill(_ comment: ApiTrackComment) -> some View {
        Button {
            model.highlightedCommentId = comment.id
            onOpenComments()
        } label: {
            HStack(alignment: .top, spacing: 8) {
                AvatarView(urlString: comment.user.profileImageUrl, name: comment.user.username, size: 24)
                VStack(alignment: .leading, spacing: 1) {
                    Text("@\(comment.user.username ?? "someone")")
                        .font(.appCaptionMedium)
                        .foregroundStyle(.white.opacity(0.7))
                    Text(comment.content)
                        .font(.appFootnote)
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
            }
            .padding(.leading, 8)
            .padding(.trailing, 14)
            .padding(.vertical, 8)
            .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
            .environment(\.colorScheme, .dark)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Comment by \(comment.user.username ?? "someone"): \(comment.content)")
    }
}
