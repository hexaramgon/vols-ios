//
//  ExclusiveAudio.swift
//  Volspire
//
//  ONE sound at a time, app-wide. The app has two kinds of audio: the main
//  player (PlayerController — tracks, the mini player) and small inline
//  players with their own AVPlayer (chat voice notes, listing clips, pack
//  sample previews, the upload preview). Before this, each screen had to
//  remember to pause the main player itself, and nothing stopped the main
//  player starting over a clip — so they overlapped.
//
//  The rule lives here, not at call sites:
//  - An inline player calls `begin(token:pause:)` as it starts: the main
//    player and any other inline audio pause.
//  - The main player calls `mainPlayerStarted()` whenever it starts
//    playing: any inline audio pauses.
//  - An inline player calls `end(token:)` when it pauses / stops / goes away.
//

import Foundation

@MainActor
final class ExclusiveAudio {
    static let shared = ExclusiveAudio()

    /// Pauses the main player if it's playing (set by PlayerController).
    var pauseMainPlayer: (() -> Void)?

    private var activeToken: UUID?
    private var pauseActive: (() -> Void)?

    /// An inline player is starting: everything else goes quiet.
    func begin(token: UUID, pause: @escaping () -> Void) {
        if activeToken != token { pauseActive?() }
        activeToken = token
        pauseActive = pause
        pauseMainPlayer?()
    }

    /// An inline player paused, finished or went away.
    func end(token: UUID) {
        if activeToken == token { activeToken = nil; pauseActive = nil }
    }

    /// The main player started: stop whatever inline audio is playing.
    func mainPlayerStarted() {
        pauseActive?()
        activeToken = nil
        pauseActive = nil
    }
}

/// An inline player's observers, kept in a view's @State. Their blocks hold the
/// view, so they must be let go of on teardown — and a @State value set while a
/// whole form or stack of pages is going away is dropped, which kept the closed
/// view and its player alive. A class isn't affected.
final class InlinePlayerObservers {
    var time: Any?
    var end: (any NSObjectProtocol)?
}
