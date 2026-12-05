//
//  NewVersionSheet.swift
//  Volspire
//
//  The step between picking a file and uploading it as the next version of a
//  workspace file (web: components/modals/new-version-modal.tsx): the picked
//  file, and "What changed?" — the note collaborators see in the version
//  history. Both ways in (the row's "Upload new version" and the history
//  sheet's button) land here, so there's one place to say what changed.
//

import DesignSystem
import Services
import SwiftUI

struct NewVersionSheet: View {
    @Bindable var viewModel: FolderContentsViewModel
    let pending: FolderContentsViewModel.PendingVersion
    let onClose: () -> Void

    @State private var note = ""

    private var busy: Bool { viewModel.versionBusy == "upload" }
    /// The live row, so the number follows the file if it changes meanwhile.
    private var file: ApiFolderFile? { viewModel.file(withId: pending.fileId) }
    private var nextLabel: String { FileVersionRules.label((file?.versionNo ?? 1) + 1) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SheetHeader(icon: .upload, title: "Upload \(nextLabel)",
                        subtitle: file.map { FileNameRules.displayName($0.name) }, onClose: onClose)

            VStack(alignment: .leading, spacing: 16) {
                pickedFile

                VStack(alignment: .leading, spacing: 8) {
                    SheetFieldLabel("What changed?", optional: true)
                    SheetTextField(prompt: "e.g. louder kick, new outro", text: $note,
                                   axis: .vertical, lines: 3, maxLength: FileVersionRules.noteMax,
                                   autoFocus: true)
                        .overlay(alignment: .bottomTrailing) {
                            // Near the cap only — a counter from the first key is noise.
                            if note.limitCount >= FileVersionRules.noteMax - 40 {
                                Text("\(note.limitCount)/\(FileVersionRules.noteMax)")
                                    .font(.appCaption)
                                    .foregroundStyle(Color.vText3)
                                    .monospacedDigit()
                                    .padding(10)
                            }
                        }
                    Text("Everyone in the folder sees this in the version history.")
                        .font(.appCaption)
                        .foregroundStyle(Color.vText3)
                        .padding(.horizontal, 4)
                }

                CancelSendButtons(
                    sendTitle: "Upload \(nextLabel)",
                    canSend: true,
                    isSending: busy,
                    onCancel: onClose,
                    onSend: {
                        Task { if await viewModel.uploadVersion(pending, note: note) { onClose() } }
                    }
                )
                .padding(.top, 4)
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 16)
            .keyboardSafeForm()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // A keyboard sheet: full height from the start (see ItemFormSheet).
        .presentationDetents([.large])
        .sheetBackground()
        .interactiveDismissDisabled(busy)
    }

    /// What was picked: name and size, in a field-styled card.
    private var pickedFile: some View {
        HStack(spacing: 12) {
            LucideIcon(.fileAudio, .md)
                .foregroundStyle(Color.vText2)
                .frame(width: 40, height: 40)
                .background(Color.vControl, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(pending.fileName)
                    .font(.appFont.fileTitle)
                    .foregroundStyle(Color.vText)
                    .lineLimit(1)
                if let size = pending.size {
                    Text(size.byteLabel)
                        .font(.appFont.fileSubtitle)
                        .foregroundStyle(Color.vText3)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(Color.vField, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
    }
}
