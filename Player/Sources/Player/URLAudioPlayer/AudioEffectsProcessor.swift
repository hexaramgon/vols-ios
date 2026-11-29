//
//  AudioEffectsProcessor.swift
//  Player
//
//  Reproduces the web app's `playbackRate` + `preservesPitch` behavior using
//  two nodes so each mode uses the right algorithm:
//   • preserve pitch ON  → TimePitch (phase-vocoder time-stretch, pitch held)
//   • preserve pitch OFF → VariSpeed (resampling, pitch follows speed)
//  Routing the varispeed case through resampling — instead of a simultaneous
//  time-stretch + pitch-shift on TimePitch — avoids the phasey/"echoey"
//  artifacts that stacking both phase-vocoder operations produces.
//

import AudioKit
import AVFoundation
import Foundation

@MainActor
final class AudioEffectsProcessor {
    private(set) var currentEffects: AudioEffects = .default

    init() {}

    /// Apply effects across the VariSpeed + TimePitch pair. Only one node is
    /// ever non-neutral; the unused node is reset to 1.0 first so speed is never
    /// momentarily applied twice while switching modes.
    ///
    /// The units keep their settings across pause, seek and engine stop, so
    /// this only needs calling when the effects change — and it only writes
    /// values that differ.
    ///
    /// TimePitch is set on its AVAudioUnitTimePitch directly, never through
    /// AudioKit's `TimePitch.rate`: that setter also calls `AudioUnitReset`
    /// from the main thread, racing the render thread inside the unit. A reset
    /// landing mid-render corrupts the time-stretcher's buffers and it emits a
    /// burst of NaN samples; the EQ's filters (recursive, they feed their own
    /// output back) latch the NaN for good, and every sample after it is
    /// silent — play / pause tapped quickly (each resume re-applied the
    /// effects) left the track "playing" in silence until it was reloaded.
    func apply(_ effects: AudioEffects, variSpeed: VariSpeed, timePitch: TimePitch) {
        currentEffects = effects
        let rate = AUValue(effects.speed)
        let stretcher = timePitch.avAudioNode as? AVAudioUnitTimePitch

        func set(variSpeedRate: AUValue, timePitchRate: AUValue) {
            if variSpeed.rate != variSpeedRate { variSpeed.rate = variSpeedRate }
            guard let stretcher else { return }
            if stretcher.pitch != 0 { stretcher.pitch = 0 }
            if stretcher.rate != timePitchRate { stretcher.rate = timePitchRate }
        }

        if effects.preservePitch {
            // Tempo only — bypass resampling, stretch with the phase vocoder.
            set(variSpeedRate: 1, timePitchRate: rate)
        } else {
            // Varispeed — bypass the phase vocoder, resample cleanly.
            set(variSpeedRate: rate, timePitchRate: 1)
        }
    }

    /// Effective playback rate (speed), used to keep the muted video layer in sync.
    var playbackRate: Float {
        currentEffects.speed
    }
}
