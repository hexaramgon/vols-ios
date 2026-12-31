//
//  PlayerButtons.swift
//  Volspire
//
//

import DesignSystem
import SwiftUI

struct PlayerButtons: View {
    @Environment(PlayerController.self) var model

    // The web player's transport (track-detail-bottom-bar.tsx): stroke
    // shuffle/repeat, filled skips, an outline play/pause glyph in a white
    // circle — sized up a touch from the web's 20/24 for the phone player.
    private let toggleSize: CGFloat = 26
    private let skipSize: CGFloat = 32
    private let playGlyphSize: CGFloat = 28
    private let playCircle: CGFloat = 64
    /// Shuffle / repeat sit in a frame as wide as the old 26pt glyphs, so the
    /// repeat button stays centred on the right-hand icon column.
    private let toggleColumn: CGFloat = 26
    /// The web's resting tier for every side control: white at 64%, applied
    /// to the finished glyph (element opacity) so a filled skip's rim and
    /// body don't composite into an outline.
    private let restingOpacity = 0.64

    var body: some View {
        let switchDisabled = !model.commandProfile.isSwitchTrackEnabled

        // The swipe-only player (FeatureFlags.swipeOnlyPlayer): the
        // workspace file player's order — play in the middle, the seeks
        // beside it, the skips outermost.
        if FeatureFlags.swipeOnlyPlayer {
            HStack(spacing: 0) {
                skipButton(back: true, disabled: switchDisabled)
                Spacer(minLength: 0)
                jumpButton(-10)
                Spacer(minLength: 0)
                PlayPauseCircleButton(diameter: playCircle, glyphSize: playGlyphSize,
                                      fill: .white, glyph: .black)
                Spacer(minLength: 0)
                jumpButton(10)
                Spacer(minLength: 0)
                skipButton(back: false, disabled: switchDisabled)
            }
            .buttonStyle(.plain)
        } else {
            // shuffle · skip-back · white play circle · skip-forward · repeat —
            // spread evenly across the width.
            HStack(spacing: 0) {
                Button { Haptics.impact(); model.toggleShuffle() } label: {
                    toggleGlyph(.shuffle, on: model.isShuffleOn)
                }

                Spacer(minLength: 0)

                skipButton(back: true, disabled: switchDisabled)

                Spacer(minLength: 0)

                // Play/Pause — white circle with the outline glyph in black (the
                // web's centre button). While the track is loading, the button is
                // disabled + dimmed.
                PlayPauseCircleButton(diameter: playCircle, glyphSize: playGlyphSize,
                                      fill: .white, glyph: .black)

                Spacer(minLength: 0)

                skipButton(back: false, disabled: switchDisabled)

                Spacer(minLength: 0)

                // Off → repeat all → repeat one (the ¹ glyph), like Spotify /
                // Apple Music.
                Button { Haptics.impact(); model.cycleRepeat() } label: {
                    toggleGlyph(model.repeatMode == .one ? .repeat1 : .`repeat`, on: model.repeatMode != .off)
                }
                .accessibilityLabel(repeatLabel)
            }
            .buttonStyle(.plain)
        }
    }

    private func skipButton(back: Bool, disabled: Bool) -> some View {
        Button { back ? model.onBackward() : model.onForward() } label: {
            skipGlyph(back ? .skipBack : .skipForward, disabled: disabled)
        }
        .disabled(disabled)
        .accessibilityLabel(back ? "Previous" : "Next")
    }

    private var repeatLabel: String {
        switch model.repeatMode {
        case .off: "Repeat off"
        case .all: "Repeat all"
        case .one: "Repeat one"
        }
    }

    /// Back / forward `seconds` (±10) in the track, kept inside it. Same
    /// resting white as the other side controls.
    private func jumpButton(_ seconds: TimeInterval) -> some View {
        Button {
            Haptics.impact()
            let end = model.progress?.duration ?? .infinity
            model.seek(to: min(max(model.currentTime + seconds, 0), max(end - 0.5, 0)))
        } label: {
            Image(systemName: seconds < 0 ? "gobackward.10" : "goforward.10")
                .font(.system(size: 24, weight: .medium))
                .foregroundStyle(.white)
                .opacity(restingOpacity)
                .frame(width: 48, height: 48)
                .contentShape(.rect)
        }
        .disabled(model.progress == nil)
        .accessibilityLabel(seconds < 0 ? "Back 10 seconds" : "Forward 10 seconds")
    }

    /// Shuffle / repeat: resting white at 64%, the light accent at full when on.
    private func toggleGlyph(_ icon: LucideIcon.Name, on: Bool) -> some View {
        LucideIcon(icon, size: toggleSize)
            .foregroundStyle(on ? Color.vAccentLight : Color.white)
            .opacity(on ? 1 : restingOpacity)
            .frame(width: toggleColumn, height: toggleColumn)
            .contentShape(.rect)
            // Declared-instant tint — owning the toggle's animation means no
            // ambient transaction can leak in, while layout changes
            // (resize/move when minimizing) still animate.
            .animation(nil, value: on)
    }

    /// Filled skip glyph: 64% at rest, the web's 25% when there's nothing to skip to.
    private func skipGlyph(_ icon: LucideIcon.Name, disabled: Bool) -> some View {
        LucideIcon(icon, size: skipSize)
            .foregroundStyle(.white)
            .opacity(disabled ? 0.25 : restingOpacity)
            .padding(8)
            .contentShape(.rect)
    }
}


/// The player's play / pause: a solid circle with the outline glyph,
/// a soft shadow for depth, the play glyph nudged right optically, an
/// instant swap, and dimmed + disabled while the track loads. Shared by the
/// track player (white / black) and the workspace file player (themed ink),
/// so the two can't drift apart.
struct PlayPauseCircleButton: View {
    @Environment(PlayerController.self) private var model
    var diameter: CGFloat = 64
    var glyphSize: CGFloat = 28
    var fill: Color = .white
    var glyph: Color = .black
    /// The file player's look: solid glyphs, no shadow (same behaviour).
    var filledGlyph = false
    var shadow = true

    var body: some View {
        Button { model.onPlayPause() } label: {
            ZStack {
                Circle()
                    .fill(fill)
                    .frame(width: diameter, height: diameter)
                    // Deliberately NOT `playerOverlayShadow()`: that's tuned
                    // for thin glyphs, and its tight near-black layer would
                    // draw a hard rim around a solid disc. This one reads as
                    // depth (the web's shadow-lg).
                    .shadow(color: .black.opacity(shadow ? 0.25 : 0), radius: 8, y: 4)
                LucideIcon(icon, size: glyphSize)
                    .foregroundStyle(glyph)
                    .offset(x: model.state.isPlaying || filledGlyph ? 0 : 2) // the web's ml-0.5 optical nudge
                    .contentTransition(.identity)
                    .animation(nil, value: model.state.isPlaying) // swap instantly, no animation
            }
            .opacity(model.isLoadingTrack ? 0.4 : 1)
        }
        // No dim/recolor while held — the circle should stay put.
        .buttonStyle(NoHighlightButtonStyle())
        .disabled(model.isLoadingTrack)
        .accessibilityLabel(model.state.isPlaying ? "Pause" : "Play")
    }

    private var icon: LucideIcon.Name {
        if filledGlyph { return model.state.isPlaying ? .pauseFill : .playFill }
        return model.state.isPlaying ? .pause : .play
    }
}

/// A button style that never changes appearance on press (no dim, no recolor,
/// no scale) — used for the play/pause circle so it stays static while held.
private struct NoHighlightButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}

#Preview {
    @Previewable @State var playerController = PlayerController()
    ZStack(alignment: .top) {
        PreviewBackground()
        VStack {
            Text("Header")
                .blendMode(.overlay)
            PlayerButtons()
            Text("Footer")
                .blendMode(.overlay)
        }
        .foregroundStyle(Color(Palette.PlayerCard.opaque))
    }
    .environment(playerController)
}

