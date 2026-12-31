//
//  AppleMusicButtonStyle.swift
//  Volspire
//
//

import SwiftUI

public struct AppleMusicButtonStyle: ButtonStyle {
    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(height: 48)
            .frame(maxWidth: .infinity)
            .background(Color(.palette.buttonBackground))
            .foregroundStyle(Color.vAccentText)
            .clipShape(.capsule)
            .opacity(configuration.isPressed ? 0.65 : 1)
    }
}

#Preview {
    Button {}
    label: {
        Label("Play", systemImage: "play.fill")
    }
    .padding(.horizontal, 80)
    .buttonStyle(AppleMusicButtonStyle())
}
