//
//  FloatingActionButton.swift
//  Volspire
//
//  A circular bottom-right floating action button. Pinned with a consistent
//  inset above the tab bar + mini-player so it stays in the exact same spot
//  across screens (e.g. the Workspace folder list and a folder's contents).
//

import DesignSystem
import SwiftUI

struct FloatingActionButton: View {
    let icon: LucideIcon.Name
    var isBusy: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Group {
                if isBusy {
                    ProgressView().tint(Color.vOnInverse)
                } else {
                    LucideIcon(icon, .xl)
                        .foregroundStyle(Color.vOnInverse)
                }
            }
            // Ink-tinted Liquid Glass circle + paper glyph (PrimaryButton's
            // colours, iOS 26 material); glass brings its own depth, no shadow.
            .frame(width: 56, height: 56)
            .contentShape(Circle())
            .glassEffect(.regular.tint(Color.vInverse).interactive(), in: Circle())
        }
        .buttonStyle(.plain)
        .disabled(isBusy)
        // Small lift off the bottom safe area. Because the button is overlaid on
        // the tab's NavigationStack, that safe area already includes the tab bar
        // and the mini-player — so it sits low and rises automatically when the
        // mini-player appears, no manual offset needed.
        .padding(.trailing, 20)
        .padding(.bottom, 18)
    }
}
