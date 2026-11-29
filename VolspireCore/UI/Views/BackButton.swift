//
//  BackButton.swift
//  Volspire
//
//  The shared pushed-screen back button — the Lucide chevron in a Liquid
//  Glass circle (iOS 26). Defaults to dismissing; pass a closure for custom
//  back behaviour (e.g. onboarding step-back).
//

import DesignSystem
import SwiftUI

struct BackButton: View {
    @Environment(\.dismiss) private var dismiss
    var action: (() -> Void)? = nil

    /// The iOS 26 bar back button: the chevron in a Liquid Glass circle
    /// (`GlassBackButton`), like every custom nav bar in the app.
    var body: some View {
        GlassBackButton { (action ?? { dismiss() })() }
            .accessibilityLabel("Back")
    }
}
