//
//  PublicLinkCard.swift
//  Volspire
//
//  A folder's live public link, as a card under the folder's details (from
//  web `PublicLinkCard`, folder-view.tsx): a globe on the accent — a live
//  link is a "connected" state (a lock when it has a password) — "Public
//  link", "· Password required" if set, then Manage for the owner
//  (opens FolderShareLinkSheet, which has Copy) or Copy for everyone else.
//

import DesignSystem
import Services
import SharedUtilities
import SwiftUI

struct PublicLinkCard: View {
    let link: ApiFolderShareLink
    /// Owner only: Manage opens the link's settings sheet.
    let canManage: Bool
    let onManage: () -> Void

    @State private var copied = false
    @State private var resetCopied: Task<Void, Never>?

    var body: some View {
        HStack(spacing: 12) {
            LucideIcon(link.hasPassword ? .lock : .globe, .md)
                .foregroundStyle(Color.vOnColor)
                .frame(width: 36, height: 36)
                .background(Color.vAccent, in: Circle())

            // Short: "Public link · Password required" (the sheet explains it).
            Text("Public link\(Text(link.hasPassword ? " · Password required" : "").foregroundStyle(Color.vText3))")
                .foregroundStyle(Color.vText)
                .font(.appFootnoteMedium)
                .lineLimit(1)
                .minimumScaleFactor(0.9)
                .frame(maxWidth: .infinity, alignment: .leading)

            if canManage {
                // The owner's one action: the link's settings (Copy lives
                // in there too).
                Button(action: onManage) {
                    CapsuleButtonLabel(title: "Manage", style: .secondary, height: 32)
                }
                .buttonStyle(.plain)
                .fixedSize()
                .accessibilityHint("Link settings")
            } else {
                // Members who can't manage it can still copy it.
                Button(action: copy) {
                    // Both labels stacked, so the button is always
                    // "Copied"-wide and the flip doesn't squeeze the title.
                    ZStack {
                        copyLabel(.copy, "Copy").opacity(copied ? 0 : 1)
                        copyLabel(.check, "Copied").opacity(copied ? 1 : 0)
                    }
                }
                .buttonStyle(.plain)
                .fixedSize()
                .accessibilityLabel(copied ? "Link copied" : "Copy link")
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .padding(.vertical, 10)
        .background(Color.vCard, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        .onDisappear { resetCopied?.cancel() }
    }

    private func copyLabel(_ icon: LucideIcon.Name, _ title: String) -> some View {
        CapsuleButtonLabel(icon: icon, title: title, style: .secondary, expands: true, height: 32)
    }

    private func copy() {
        guard let url = link.shareURL else { return }
        UIPasteboard.general.url = url
        Haptics.success()
        withAnimation(.easeOut(duration: 0.15)) { copied = true }
        resetCopied?.cancel()
        resetCopied = Task {
            try? await Task.sleep(for: .seconds(1.8))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.15)) { copied = false }
        }
    }
}
