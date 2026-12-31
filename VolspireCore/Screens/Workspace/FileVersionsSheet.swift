//
//  FileVersionsSheet.swift
//  Volspire
//
//  A workspace file's version history (web: components/modals/
//  file-versions-modal.tsx). Newest first: who uploaded each version, when,
//  its note and comment count. Save any version through the share sheet;
//  Restore copies an old one back on top (history only grows); Delete removes
//  one and the comments left on it. Uploading a new version lives here too,
//  so the 10-version cap is explained where it bites.
//

import DesignSystem
import Services
import SwiftUI
import UniformTypeIdentifiers

struct FileVersionsSheet: View {
    @Bindable var viewModel: FolderContentsViewModel
    let fileId: String
    let onClose: () -> Void

    @State private var showPicker = false
    /// The row whose actions are showing (one at a time).
    @State private var expandedId: String?
    @State private var pending: FolderContentsViewModel.PendingVersion?

    /// The live row, so the header follows a new upload.
    private var file: ApiFolderFile? { viewModel.file(withId: fileId) }
    private var count: Int { viewModel.versions.isEmpty ? (file?.versionCount ?? 1) : viewModel.versions.count }
    private var atLimit: Bool { FileVersionRules.isAtLimit(count) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SheetHeader(icon: .layers, title: "Version history", subtitle: file.map { FileNameRules.displayName($0.name) }, onClose: onClose)

            // Audio only: a new version is picked from audio files.
            if viewModel.canUpload, file.map(viewModel.isAudio) ?? false {
                uploadArea
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
                    .padding(.bottom, 4)
            }

            if viewModel.versionsLoading {
                ProgressView()
                    .tint(Color.vText2)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 32)
            } else {
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(viewModel.versions) { version in
                            row(version)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 8)
                }
                .scrollIndicators(.hidden)
            }
        }
        .task { await viewModel.loadVersions(fileId: fileId) }
        .fileImporter(isPresented: $showPicker, allowedContentTypes: [.audio], allowsMultipleSelection: false) { result in
            guard case let .success(urls) = result, let url = urls.first, let file else { return }
            Task { pending = await viewModel.preparePickedVersion(url: url, for: file) }
        }
        // Picked → "What changed?" → upload, over the history.
        .sheet(item: $pending) { item in
            NewVersionSheet(viewModel: viewModel, pending: item) { pending = nil }
        }
        .presentationDetents([.medium, .large])
        .sheetBackground()
    }

    @ViewBuilder
    private var uploadArea: some View {
        if atLimit {
            Text("This file has \(FileVersionRules.limit) versions, the most it can keep. Delete an old version below to upload a new one.")
                .font(.appFootnote)
                .foregroundStyle(Color.vWarning)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                PrimaryButton("Upload new version", icon: .upload, busy: viewModel.versionBusy == "upload",
                              enabled: viewModel.versionBusy == nil) {
                    showPicker = true
                }
                let left = FileVersionRules.slotsLeft(count)
                if left <= 2 {
                    Text(left == 1 ? "1 version slot left — a file keeps up to \(FileVersionRules.limit)."
                                   : "\(left) version slots left — a file keeps up to \(FileVersionRules.limit).")
                        .font(.appFootnote)
                        .foregroundStyle(Color.vWarning)
                }
            }
        }
    }

    /// A version: its number as a tile, who and when, the note. Tap to open
    /// its actions as full-size pills (phone-sized targets, and the text keeps
    /// the row's width instead of sharing it with a row of icons).
    private func row(_ version: ApiFileVersion) -> some View {
        let expanded = expandedId == version.versionId
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                Text(FileVersionRules.label(version.versionNo))
                    .font(.appCallout)
                    .foregroundStyle(version.isCurrent ? Color.vOnColor : Color.vText)
                    .frame(width: 44, height: 44)
                    .background(version.isCurrent ? Color.vAccent : Color.vControl,
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(version.uploader.username.map { "@\($0)" } ?? "Someone")
                            .font(.appFont.fileTitle)
                            .foregroundStyle(Color.vText)
                            .lineLimit(1)
                        if version.isCurrent {
                            Text("Current")
                                .font(.appCaption.weight(.semibold))
                                .foregroundStyle(Color.vAccentText)
                        }
                    }
                    Text(meta(version))
                        .font(.appFont.fileSubtitle)
                        .foregroundStyle(Color.vText3)
                        .lineLimit(expanded ? nil : 1)
                    if let note = version.note, !note.isEmpty {
                        Text(note)
                            .font(.appSubheadline)
                            .foregroundStyle(Color.vText2)
                            .lineLimit(expanded ? nil : 2)
                            .padding(.top, 2)
                    }
                    if expanded, let file,
                       FileNameRules.displayName(version.name) != FileNameRules.displayName(file.name) {
                        Text(FileNameRules.displayName(version.name))
                            .font(.appFont.fileSubtitle)
                            .foregroundStyle(Color.vText3)
                            .padding(.top, 2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                LucideIcon(.chevronDown, .md)
                    .foregroundStyle(Color.vText3)
                    .rotationEffect(.degrees(expanded ? 180 : 0))
                    .frame(width: 24, height: 44)
            }

            if expanded { actions(version) }
        }
        .padding(12)
        .background(expanded ? Color.vField : Color.clear,
                    in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        .contentShape(.rect)
        .onTapGesture {
            withAnimation(.easeInOut(duration: 0.2)) { expandedId = expanded ? nil : version.versionId }
        }
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(expanded ? "Hides the actions" : "Shows save, restore and delete")
    }

    /// "2h ago · 4.1 MB · 3 comments · Restored from v1".
    private func meta(_ version: ApiFileVersion) -> String {
        var parts: [String] = [viewModel.relativeTime(from: version.createdAt)]
        if let size = version.fileSize?.byteLabel { parts.append(size) }
        if version.commentCount > 0 {
            parts.append(version.commentCount == 1 ? "1 comment" : "\(version.commentCount) comments")
        }
        if let from = version.restoredFromVersionNo { parts.append("Restored from \(FileVersionRules.label(from))") }
        return parts.joined(separator: " · ")
    }

    /// The open row's actions: equal-width pills.
    @ViewBuilder
    private func actions(_ version: ApiFileVersion) -> some View {
        let busy = viewModel.versionBusy != nil
        let label = FileVersionRules.label(version.versionNo)
        HStack(spacing: 8) {
            actionPill(.download, "Save", disabled: false) {
                Task {
                    // No link (offline / failed): say so — sharing the bare
                    // file name looked like it worked.
                    guard let url = await viewModel.versionURL(version) else {
                        ToastCenter.shared.show("Couldn't get this version. Check your connection.", style: .error)
                        return
                    }
                    UIApplication.presentActivitySheet([url])
                }
            }
            .accessibilityLabel("Save \(label)")
            if viewModel.canUpload, !version.isCurrent {
                actionPill(.refreshCw, "Restore", busy: viewModel.versionBusy == version.versionId,
                           disabled: busy || atLimit) {
                    Task { await viewModel.restoreVersion(version) }
                }
                .accessibilityLabel("Restore \(label)")
            }
            if let file, viewModel.canDeleteVersion(version, of: file) {
                actionPill(.trash2, "Delete", style: .danger, disabled: busy) {
                    ConfirmCenter.shared.present(DestructiveConfirm(
                        title: "Delete \(label)?",
                        message: version.commentCount > 0
                            ? "Its \(version.commentCount == 1 ? "comment is" : "\(version.commentCount) comments are") deleted with it. This can't be undone."
                            : "It's deleted for everyone in this folder. This can't be undone.",
                        actionLabel: "Delete"
                    ) {
                        await viewModel.deleteVersion(version)
                    })
                }
                .accessibilityLabel("Delete \(label)")
            }
        }
        .transition(.opacity)
    }

    private func actionPill(
        _ icon: LucideIcon.Name, _ title: String, style: CapsuleButtonLabel.Style = .secondary,
        busy: Bool = false, disabled: Bool, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            CapsuleButtonLabel(icon: icon, title: title, style: style, expands: true)
                .opacity(busy ? 0 : 1)
                .overlay { if busy { ProgressView().tint(Color.vText2) } }
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled && !busy ? 0.4 : 1)
    }
}
