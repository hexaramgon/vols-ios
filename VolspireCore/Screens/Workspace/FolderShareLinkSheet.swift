//
//  FolderShareLinkSheet.swift
//  Volspire
//
//  A folder's public share link ("anyone with the link can view"), from the
//  folder's "…" menu or its header pill. Two states:
//  - No link: what sharing means (view-only, no account needed, private
//    tracks stay hidden), the options (downloads, expiry, password), then
//    Create — behind a confirm, since it makes the folder viewable outside
//    the app.
//  - Link on: the link with Copy and its current settings (a short list),
//    the Password section (add / change / remove on the LIVE link — the one
//    place a live link's password is managed), then the downloads / expiry
//    options for the NEXT link, and Turn off link / Make new link (which
//    mints a link with those options, KEEPING the current password, and
//    kills the old one). Nothing changes without its confirm.
//  The password is never shown back — the owner sees only "Password on".
//  Changing or removing it signs out everyone who unlocked the link.
//  Laid out like the New Folder / New Playlist forms: labelled sections,
//  field-styled cards, the Cancel + action footer.
//  The server owns the token (create/update/revoke_folder_share_link);
//  visitors open it on the web (app/api/shared-folder/[token]), which checks
//  the password and serves short-lived signed links.
//

import DesignSystem
import Services
import SharedUtilities
import SwiftUI

struct FolderShareLinkSheet: View {
    let folderId: String
    let folderName: String
    /// The link as the folder screen knows it (nil = none / not loaded).
    let initialLink: ApiFolderShareLink?
    /// Every change to the link — the folder header's "Public link" pill.
    let onChange: (ApiFolderShareLink?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var link: ApiFolderShareLink?
    @State private var loaded = false
    /// Couldn't find out whether the folder has a link: nothing is offered
    /// until that's known (Create would replace a link you can't see).
    @State private var loadFailed = false
    @State private var busy = false
    @State private var allowDownloads = false
    @State private var expiry: Expiry? = .never
    @State private var confirm: DestructiveConfirm?
    /// The first link's password (Create). Once a link exists the Password
    /// section owns it, and Make new link keeps it.
    @State private var requirePassword = false
    @State private var newLinkPassword = ""
    /// Adding / changing the LIVE link's password.
    @State private var editingPassword = false
    @State private var livePassword = ""
    private let service = SupabaseService()

    init(folderId: String, folderName: String, initialLink: ApiFolderShareLink?,
         onChange: @escaping (ApiFolderShareLink?) -> Void) {
        self.folderId = folderId
        self.folderName = folderName
        self.initialLink = initialLink
        self.onChange = onChange
        _link = State(initialValue: initialLink)
        _loaded = State(initialValue: initialLink != nil)
        _allowDownloads = State(initialValue: initialLink?.allowDownloads ?? false)
        _expiry = State(initialValue: .never)
    }

    private var newLinkProblem: String? {
        link == nil && requirePassword ? FolderSharePassword.problem(newLinkPassword) : nil
    }

    /// How long a link lasts. A link's expiry counts from when it's set, so a
    /// running link with an expiry shows no pill selected until one is picked.
    enum Expiry: CaseIterable, Identifiable {
        case never, week, month
        var id: Self { self }
        var label: String {
            switch self {
            case .never: "Never"
            case .week: "7 days"
            case .month: "30 days"
            }
        }
        var days: Int? {
            switch self {
            case .never: nil
            case .week: 7
            case .month: 30
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SheetHeader(icon: .link, title: link == nil ? "Share a public link" : "Public link",
                        subtitle: folderName) { dismiss() }

            Group {
                if loadFailed {
                    LoadErrorView(title: "Couldn't load the link") { Task { await load() } }
                        .frame(maxWidth: .infinity, minHeight: 160)
                } else if !loaded {
                    ProgressView().tint(Color.vText3)
                        .frame(maxWidth: .infinity, minHeight: 160)
                } else {
                    form
                }
            }
            // The form sheets' body inset (New Folder / New Playlist).
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 16)
            .animation(.easeInOut(duration: 0.2), value: link)
            .keyboardSafeForm()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // It has password fields, so it's a keyboard sheet: full height from
        // the start, like New Folder. A content-sized detent got resized by
        // the keyboard (and re-measured, re-sized again), so the sheet kept
        // flipping between its glass partial height and the opaque full one.
        .presentationDetents([.large])
        .sheetBackground()
        .confirmModal($confirm)
        .task { await load() }
    }

    /// The New Folder form's anatomy: labelled sections in field-styled
    /// cards, then the footer pair. No link: Cancel / Create link. Link on:
    /// Turn off link / Make new link — the options are always the NEXT
    /// link's, so there's no separate "save" (one action, one confirm).
    private var form: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let link {
                Group {
                    linkSection(link)
                    if !link.expired { passwordSection(link) }
                }
                .transition(.cleanSwap)
            } else {
                aboutSection.transition(.cleanSwap)
            }

            optionsSection

            if link != nil {
                CancelSendButtons(
                    sendTitle: "Make new link",
                    cancelTitle: "Turn off link",
                    cancelDestructive: true,
                    canSend: newLinkProblem == nil,
                    isSending: busy,
                    onCancel: confirmTurnOff,
                    onSend: confirmNewLink
                )
                .padding(.top, 4)
            } else {
                CancelSendButtons(
                    sendTitle: "Create link",
                    canSend: newLinkProblem == nil,
                    isSending: busy,
                    onCancel: { dismiss() },
                    onSend: confirmCreate
                )
                .padding(.top, 4)
            }
        }
    }

    // MARK: - Sections

    /// No link yet: what sharing means.
    private var aboutSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SheetFieldLabel("Who can see it")
            VStack(alignment: .leading, spacing: 12) {
                point(.eye, "Anyone with the link can view this folder. No account needed.")
                point(.playFill, "They can play tracks and open files, but can't upload, comment or see members.")
                point(.lock, "Private tracks stay hidden. Public and unlisted tracks are included.")
                point(.keyRound, "Add a password and they'll need it too. They stay signed in to the folder for 12 hours.")
            }
            .padding(14)
            .background(Color.vField, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
        }
    }

    private func point(_ icon: LucideIcon.Name, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            LucideIcon(icon, .sm)
                .foregroundStyle(Color.vText2)
                .frame(width: 20, height: 20)
            Text(text)
                .font(.appSubheadline)
                .foregroundStyle(Color.vText2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    /// Link on: the URL in a field-styled row with Copy / Share on its
    /// right, and its current settings underneath.
    private func linkSection(_ link: ApiFolderShareLink) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SheetFieldLabel("Current link")
            HStack(spacing: 4) {
                Text(link.shareURL?.absoluteString ?? "")
                    .font(.geist(15))
                    .foregroundStyle(link.expired ? Color.vText3 : Color.vText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                fieldIconButton(.copy, label: "Copy link") { copy(link) }
            }
            .padding(.leading, 16)
            .padding(.trailing, 6)
            .padding(.vertical, 6)
            .background(Color.vField, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
            .disabled(link.expired)
            linkStatus(link)
                .padding(.top, 4)
        }
    }

    /// The current link's settings as a short list (the "Who can see it"
    /// points' style): who can open it, downloads, expiry.
    @ViewBuilder
    private func linkStatus(_ link: ApiFolderShareLink) -> some View {
        if link.expired {
            Text("This link has expired. Make a new link to share again.")
                .font(.appFootnote)
                .foregroundStyle(Color.vError)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            let expires = MessageTime.parse(link.expiresAt)
                .map { "Expires \($0.formatted(.dateTime.month(.abbreviated).day()))" } ?? "Never expires"
            VStack(alignment: .leading, spacing: 10) {
                point(.eye, link.hasPassword ? "Anyone with the link and password can view" : "Anyone with the link can view")
                point(.download, link.allowDownloads ? "Downloads on" : "Downloads off")
                point(.clock, expires)
            }
            .padding(.horizontal, 4)
        }
    }

    /// The live link's password: its state with Add / Change / Remove, or
    /// the new password with Cancel / Save while editing.
    private func passwordSection(_ link: ApiFolderShareLink) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SheetFieldLabel("Password")
            VStack(alignment: .leading, spacing: 0) {
                if editingPassword {
                    VStack(spacing: 0) {
                    SharePasswordField(placeholder: link.hasPassword ? "New password" : "Password",
                                       text: $livePassword, autoFocus: true)
                    SettingsDivider()
                    HStack(spacing: 8) {
                        passwordHint(FolderSharePassword.problem(livePassword), livePassword)
                        Spacer(minLength: 8)
                        Button {
                            editingPassword = false
                            livePassword = ""
                        } label: {
                            CapsuleButtonLabel(title: "Cancel", style: .secondary, height: 32)
                        }
                        .buttonStyle(.plain)
                        .fixedSize()
                        Button { confirmSetPassword(link) } label: {
                            CapsuleButtonLabel(title: "Save", style: .primary, height: 32)
                        }
                        .buttonStyle(.plain)
                        .fixedSize()
                        .disabled(FolderSharePassword.problem(livePassword) != nil)
                        .opacity(FolderSharePassword.problem(livePassword) != nil ? 0.3 : 1)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    }
                    .transition(.cleanSwap)
                } else {
                    HStack(spacing: 12) {
                        optionLabel(link.hasPassword ? .lock : .lockOpen,
                                    link.hasPassword ? "Required" : "No password")
                        Spacer(minLength: 8)
                        if link.hasPassword {
                            Button(action: confirmRemovePassword) {
                                CapsuleButtonLabel(icon: .lockOpen, title: "Remove", style: .danger, height: 32)
                            }
                            .buttonStyle(.plain)
                            .fixedSize()
                        }
                        Button { editingPassword = true } label: {
                            CapsuleButtonLabel(icon: .keyRound, title: link.hasPassword ? "Change" : "Add password",
                                               style: .secondary, height: 32)
                        }
                        .buttonStyle(.plain)
                        .fixedSize()
                    }
                    .padding(.horizontal, 16)
                    .frame(height: Self.optionRowHeight)
                    .transition(.cleanSwap)
                }
            }
            .background(Color.vField, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
            // The card resizes around the swap (Android's animateContentSize);
            // nothing shows outside it mid-way.
            .clipShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
            .disabled(busy)
            .animation(.easeInOut(duration: 0.2), value: editingPassword)
        }
    }

    /// The rule under a password field. Too short isn't an error while typing
    /// (Save stays disabled); only a password over the limit shows red, laid
    /// over the rule so the card's height never changes as you type.
    private func passwordHint(_ problem: String?, _ text: String) -> some View {
        let error = text.unicodeScalars.count >= FolderSharePassword.minLength ? problem : nil
        return Text(FolderSharePassword.hint)
            .font(.appCaption)
            .foregroundStyle(Color.vText3)
            .fixedSize(horizontal: false, vertical: true)
            .opacity(error == nil ? 1 : 0)
            .overlay(alignment: .topLeading) {
                if let error {
                    Text(error)
                        .font(.appCaption)
                        .foregroundStyle(Color.vError)
                }
            }
    }

    private func fieldIconButton(_ icon: LucideIcon.Name, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            LucideIcon(icon, .md)
                .foregroundStyle(Color.vText2)
                .frame(width: 36, height: 36)
                .minimumHitArea(for: 36)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    /// Downloads + expiry for the link Create / Make new link will mint.
    private var optionsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            SheetFieldLabel(link == nil ? "Options" : "New link options")
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    optionLabel(.download, "Allow downloads")
                    Spacer(minLength: 8)
                    // Empty label, like Settings — the ink style draws the
                    // label beside the switch, so a titled Toggle doubled it.
                    Toggle("", isOn: $allowDownloads)
                        .labelsHidden()
                        .toggleStyle(.ink)
                        .accessibilityLabel("Allow downloads")
                }
                .padding(.horizontal, 16)
                .frame(height: Self.optionRowHeight)

                SettingsDivider()

                // Label on its own line, the choices full width under it —
                // side by side squeezed "Expires" into two lines.
                VStack(alignment: .leading, spacing: 12) {
                    optionLabel(.clock, "Expires")
                    UploadSegmentedSwitch(
                        segments: Expiry.allCases.map { UploadSegment(value: $0, title: $0.label) },
                        selected: expiry ?? .never,
                        labelFont: .appSubheadline
                    ) { expiry = $0 }
                }
                .padding(16)

                if link == nil {
                SettingsDivider()

                HStack(spacing: 12) {
                    optionLabel(.lock, "Require password")
                    Spacer(minLength: 8)
                    Toggle("", isOn: $requirePassword)
                        .labelsHidden()
                        .toggleStyle(.ink)
                        .accessibilityLabel("Require password")
                }
                .padding(.horizontal, 16)
                .frame(height: Self.optionRowHeight)

                if requirePassword {
                    VStack(spacing: 0) {
                        SettingsDivider()
                        SharePasswordField(placeholder: "Password for the link", text: $newLinkPassword)
                    }
                    .transition(.cleanSwap)
                }
                }
            }
            .background(Color.vField, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
            .clipShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
            .disabled(busy)
            .animation(.easeInOut(duration: 0.2), value: requirePassword)

            if link == nil && requirePassword {
                passwordHint(newLinkProblem, newLinkPassword)
                    .padding(.horizontal, 4)
                    .transition(.cleanSwap)
            }
        }
    }

    /// The downloads row: a touch roomier than a settings row.
    private static let optionRowHeight: CGFloat = 58

    private func optionLabel(_ icon: LucideIcon.Name, _ title: String) -> some View {
        HStack(spacing: 12) {
            LucideIcon(icon, .lg).foregroundStyle(Color.vText2)
            // Regular weight — the medium read as bold here.
            Text(title).font(.geist(14)).foregroundStyle(Color.vText)
                .lineLimit(1)
        }
        // The row's pills never squeeze the label into a wrap.
        .fixedSize()
    }

    // MARK: - Confirms

    private func confirmCreate() {
        confirm = DestructiveConfirm(
            icon: .link,
            title: "Make this folder viewable by anyone with the link?",
            message: "Files and tracks in “\(folderName)” will be visible to anyone you share it with. \(optionsSummary) You can turn the link off at any time.",
            actionLabel: "Create link",
            destructive: false
        ) { await create() }
    }

    private func confirmNewLink() {
        confirm = DestructiveConfirm(
            icon: .refreshCw,
            title: "Make a new link?",
            message: "The current link stops working, and anyone who has it will need the new one.\(link?.hasPassword == true ? " The password stays the same." : "") \(optionsSummary)",
            actionLabel: "Make new link",
            destructive: false
        ) { await create() }
    }

    private func confirmSetPassword(_ link: ApiFolderShareLink) {
        let password = livePassword
        confirm = DestructiveConfirm(
            icon: .keyRound,
            title: link.hasPassword ? "Change the password?" : "Add a password?",
            message: link.hasPassword
                ? "Everyone who opened the link will need the new password. The link itself stays the same."
                : "Anyone opening the link will need the password, including people who already have it. The link itself stays the same.",
            actionLabel: link.hasPassword ? "Change password" : "Add password",
            destructive: false
        ) { await updatePassword(password) }
    }

    private func confirmRemovePassword() {
        confirm = DestructiveConfirm(
            icon: .lockOpen,
            title: "Remove the password?",
            message: "Anyone with the link will be able to open the folder without a password.",
            actionLabel: "Remove"
        ) { await updatePassword(nil) }
    }

    private func confirmTurnOff() {
        confirm = DestructiveConfirm(
            icon: .link,
            title: "Turn off the public link?",
            message: "Anyone using this link will lose access right away.",
            actionLabel: "Turn off"
        ) { await revoke() }
    }

    /// What the next link will be, for the confirms.
    private var optionsSummary: String {
        let downloads = allowDownloads ? "Downloads on" : "Downloads off"
        let expires = (expiry ?? .never) == .never ? "never expires" : "expires in \((expiry ?? .never).label)"
        return "The link: \(downloads.lowercased()), \(expires)\((link?.hasPassword ?? requirePassword) ? ", password required" : "")."
    }

    // MARK: - Actions

    private func load() async {
        loadFailed = false
        do {
            if let fresh = try await service.getFolderShareLink(folderId: folderId) {
                apply(fresh)
            } else {
                link = nil
                onChange(nil)
            }
            loaded = true
        } catch {
            debugLog("[FolderShareLink] load failed: \(error)")
            // The link the folder screen passed in stays usable.
            loadFailed = !loaded
        }
    }

    private func create() async {
        busy = true
        defer { busy = false }
        let password = link == nil && requirePassword ? newLinkPassword : nil
        do {
            let fresh = try await service.createFolderShareLink(
                folderId: folderId, allowDownloads: allowDownloads, expiresInDays: (expiry ?? .never).days,
                // First link: the password typed here. Otherwise keep the current
                // link's, including one made elsewhere since this sheet loaded
                // (with no current link there's nothing to keep).
                password: password,
                keepPassword: password == nil
            )
            newLinkPassword = ""
            requirePassword = false
            apply(fresh)
            Haptics.success()
            if let url = fresh.shareURL {
                UIPasteboard.general.url = url
                ToastCenter.shared.show("Link created and copied")
            }
        } catch {
            debugLog("[FolderShareLink] create failed: \(error)")
            ToastCenter.shared.show(Self.isInvalidPassword(error)
                ? "Couldn't create the link. \(FolderSharePassword.hint)"
                : "Couldn't create the link. Try again.", style: .error)
        }
    }

    /// Sets / changes (`password`) or removes (nil) the live link's password.
    private func updatePassword(_ password: String?) async {
        busy = true
        defer { busy = false }
        do {
            let fresh = try await service.updateFolderShareLink(
                folderId: folderId, password: password, clearPassword: password == nil
            )
            link = fresh
            onChange(fresh)
            editingPassword = false
            livePassword = ""
            Haptics.success()
            ToastCenter.shared.show(password == nil ? "Password removed" : "Password saved")
        } catch {
            debugLog("[FolderShareLink] password update failed: \(error)")
            ToastCenter.shared.show(Self.isInvalidPassword(error)
                ? FolderSharePassword.hint
                : (password == nil ? "Couldn't remove the password. Try again." : "Couldn't set the password. Try again."),
                style: .error)
        }
    }

    /// The RPC raised `invalid_password` (the server is the real gate).
    private static func isInvalidPassword(_ error: Error) -> Bool {
        String(describing: error).contains("invalid_password")
    }

    private func revoke() async {
        busy = true
        defer { busy = false }
        do {
            try await service.revokeFolderShareLink(folderId: folderId)
            link = nil
            onChange(nil)
            ToastCenter.shared.show("Public link turned off")
        } catch {
            debugLog("[FolderShareLink] revoke failed: \(error)")
            ToastCenter.shared.show("Couldn't turn off the link. Try again.", style: .error)
        }
    }

    /// Takes the server's link and resets the draft to match it.
    private func apply(_ fresh: ApiFolderShareLink) {
        link = fresh
        allowDownloads = fresh.allowDownloads
        // The options are the NEXT link's; they start at Never (the live
        // link's real expiry shows in its status line).
        expiry = .never
        onChange(fresh)
    }

    private func copy(_ link: ApiFolderShareLink) {
        guard let url = link.shareURL else { return }
        UIPasteboard.general.url = url
        Haptics.success()
        ToastCenter.shared.show("Link copied")
    }

}

/// A password row inside the sheet's field card: lock, secure field, reveal
/// toggle (the auth screens' AuthSecureRow anatomy, without their focus ring —
/// it sits inside a card here). New-password content type so password
/// managers offer to generate one rather than fill the owner's own.
private struct SharePasswordField: View {
    let placeholder: String
    @Binding var text: String
    var autoFocus = false

    @State private var revealed = false
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 12) {
            LucideIcon(.keyRound, .lg)
                .foregroundStyle(focused ? Color.vText : Color.vText2)
            Group {
                if revealed {
                    TextField("", text: $text, prompt: Text(placeholder).foregroundStyle(Color.vText3))
                } else {
                    SecureField("", text: $text, prompt: Text(placeholder).foregroundStyle(Color.vText3))
                }
            }
            .font(.appBody)
            .foregroundStyle(Color.vText)
            .tint(Color.vText)
            .textContentType(.newPassword)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .focused($focused)
            .accessibilityLabel(placeholder)

            Button {
                revealed.toggle()
            } label: {
                LucideIcon(revealed ? .eyeOff : .eye, .lg)
                    .foregroundStyle(Color.vText3)
                    .frame(width: 32, height: 32)
                    .minimumHitArea(for: 32)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(revealed ? "Hide password" : "Show password")
        }
        .padding(.leading, 16)
        .padding(.trailing, 10)
        .frame(height: 54)
        .task {
            guard autoFocus else { return }
            try? await Task.sleep(for: .milliseconds(300))
            focused = true
        }
    }
}

private extension AnyTransition {
    /// Android's feel (animateContentSize): the old content leaves at once,
    /// the card resizes, then the new content fades in — the two states are
    /// never on screen on top of each other mid-way.
    static var cleanSwap: AnyTransition {
        .asymmetric(
            insertion: .opacity.animation(.easeOut(duration: 0.16).delay(0.08)),
            removal: .opacity.animation(.easeOut(duration: 0.06))
        )
    }
}
