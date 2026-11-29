//
//  SheetBackground.swift
//  Volspire
//
//  The single source of truth for slide-up sheet CHROME. Every sheet uses
//  `.sheetBackground()` so they match — change the look here to restyle them all.
//  The panel itself is the system iOS 26 Liquid Glass sheet (no
//  `presentationBackground` override); this applies the standard set the
//  sheets used to repeat by hand: drag indicator and the app-wide
//  tap-to-dismiss-keyboard behaviour. Sheets THEME with the app (light/dark);
//  only sheets presented over the always-dark Now Playing pass `alwaysDark`.
//

import SwiftUI

public extension View {
    /// The app-standard slide-up sheet chrome: the system Liquid Glass sheet
    /// (glass at partial heights, opaque once dragged to full), a visible
    /// drag indicator (pass `dragIndicator: false` for sheets that hide
    /// it), and tap-to-dismiss-keyboard. `alwaysDark: true` pins the sheet to
    /// the dark scheme — for sheets presented from the full-screen player.
    ///
    /// `alwaysDark` sets the PRESENTATION's scheme too (`preferredColorScheme`
    /// inside a sheet scopes to that sheet, not the app): the environment
    /// override alone only reached the SwiftUI content, so the UIKit sheet
    /// container — grabber, glass backing — rendered light first and stayed
    /// a different shade around the grabber.
    func sheetBackground(dragIndicator: Bool = true, alwaysDark: Bool = false) -> some View {
        tapToDismissKeyboard()
            .presentationDragIndicator(dragIndicator ? .visible : .hidden)
            .alwaysDark(alwaysDark)
            .preferredColorScheme(alwaysDark ? .dark : nil)
    }

    /// Pins this SUBTREE to the dark scheme (`.environment(\.colorScheme, .dark)`)
    /// — for content that stays dark in light mode (Now Playing, the profile
    /// banner hero, image cropper, video). Never use `.preferredColorScheme`
    /// for this on in-place content: from a non-presented view it propagates
    /// up to the window and forces the whole app. (Inside a sheet it scopes to
    /// that sheet — `sheetBackground(alwaysDark:)` relies on that.)
    @ViewBuilder
    func alwaysDark(_ enabled: Bool = true) -> some View {
        if enabled {
            environment(\.colorScheme, .dark)
        } else {
            self
        }
    }
}
