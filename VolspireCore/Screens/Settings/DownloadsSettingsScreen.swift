//
//  DownloadsSettingsScreen.swift
//  Volspire
//
//  Settings → Downloads: whether downloads may use cellular data (off by
//  default — they wait for Wi-Fi), how much space they take, and removing
//  them all. Downloading itself happens from a track's "…" menu or the
//  Saved tracks / playlist header.
//

import DesignSystem
import SharedUtilities
import SwiftUI

struct DownloadsSettingsScreen: View {
    @Environment(DownloadStore.self) private var downloads

    var body: some View {
        @Bindable var downloads = downloads
        SettingsSectionPage(title: "Offline Play") {
            SettingsGroup(title: "Saving") {
                SettingsRow(
                    icon: .download,
                    title: "Save over cellular",
                    caption: "Off: waits for Wi-Fi"
                ) {
                    Toggle("", isOn: $downloads.allowsCellular)
                        .labelsHidden()
                        .toggleStyle(.ink)
                }
            }

            SettingsGroup(title: "Storage") {
                SettingsRow(
                    icon: .download,
                    title: "On this device",
                    caption: storageCaption
                ) { EmptyView() }
                if !downloads.entries.isEmpty {
                    SettingsDivider()
                    Button {
                        ConfirmCenter.shared.present(DestructiveConfirm(
                            icon: .trash2,
                            title: "Remove all offline tracks?",
                            message: "They won't play offline any more. Your saved tracks and playlists stay.",
                            actionLabel: "Remove All"
                        ) {
                            downloads.removeAll()
                            ToastCenter.shared.show("Offline tracks removed")
                        })
                    } label: {
                        SettingsRow(icon: .trash2, tone: .danger, title: "Remove all offline tracks") { EmptyView() }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var storageCaption: String {
        let count = downloads.doneEntries.count
        guard count > 0 else { return "Nothing saved for offline yet" }
        return "\(count) track\(count == 1 ? "" : "s") · \(Int(downloads.totalBytes).byteLabel)"
    }
}
