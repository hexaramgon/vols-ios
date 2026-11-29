//
//  CommentComposerBar.swift
//  Volspire
//
//  The comment input at the bottom of the player: a rounded card with the text
//  field and a timestamp row (pin the current playback position to the comment),
//  on an opaque bar so the comments can't bleed through when it lifts over them.
//

import DesignSystem
import Kingfisher
import Player
import Services
import SwiftUI
import UIKit

struct CommentComposerBar: View {
    @Bindable var model: NowPlayingCommentsModel
    var composerNamespace: Namespace.ID?
    /// Follow the app's light / dark theme (the file player) instead of the
    /// track player's always-dark look.
    var followsTheme = false

    @Environment(\.colorScheme) private var appScheme
    /// The composer's ink: white on the dark player, the theme's text colour
    /// when following the theme.
    private var ink: Color { followsTheme ? .vText : .white }
    private var scheme: ColorScheme { followsTheme ? appScheme : .dark }

    @Environment(PlayerController.self) private var controller
    @FocusState private var isFocused: Bool

    @State private var keyboardTopY: CGFloat = .greatestFiniteMagnitude
    /// The card's opaque backdrop. It stays while the card rides the keyboard
    /// back down and only fades once it has landed — dropping it with focus
    /// left the see-through card sliding over the comment rows and the
    /// controls on its way down (the jumble at the bottom).
    @State private var backdropShown = false
    @State private var barMaxY: CGFloat = 0
    @State private var barMinY: CGFloat = 0

    private var currentFileId: String? { controller.currentFileId }
    private var currentTrackId: String? {
        currentFileId == nil ? controller.state.currentMediaID?.value : nil
    }

    /// How far the card rides up: its CONTENT (above the bottom inset) ends
    /// 16pt over the keyboard. Measured from the content, with an inset that
    /// never changes — the inset used to shrink as the keyboard showed, which
    /// re-measured the card mid-rise and moved the target: the card (and the
    /// file player's waveform following it) went up, then back down.
    private var keyboardOverlap: CGFloat {
        let contentBottom = barMaxY - bottomInset
        guard keyboardTopY < contentBottom else { return 0 }
        return contentBottom - keyboardTopY + 16
    }

    /// The card's visible top while it rides the keyboard; none when it's down.
    private var liftedTopY: CGFloat {
        keyboardOverlap > 0 ? barMinY - keyboardOverlap : .greatestFiniteMagnitude
    }

    /// Expands into the full card (timestamp row + send) only while focused;
    /// dismissing the keyboard collapses it back to the slim one-line pill.
    private var expanded: Bool { isFocused }

    /// Bottom inset for the card: clears the home indicator. Constant — with
    /// the keyboard up it just sits behind the keyboard (see `keyboardOverlap`).
    private var bottomInset: CGFloat {
        max(ViewConst.safeAreaInsets.bottom, 14)
    }

    // MARK: Timestamp state

    /// The dropped start a range can still end from (nil once it has an end).
    private var openRangeStart: Double? {
        model.commentTimestampEnd == nil ? model.commentTimestamp : nil
    }

    private var placeholder: String {
        if let username = model.replyingTo?.user.username { return "Reply to @\(username)…" }
        return "Add a comment…"
    }

    /// Comment cap — the server's (track and workspace-file comments).
    static let commentLimit = InputLimits.comment

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let err = model.sendError {
                Text(err)
                    .font(.appCaption)
                    .foregroundStyle(Color.vError)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
            }

            if expanded, let replyingTo = model.replyingTo {
                replyBanner(replyingTo)
                    // Fades in only once the card has ridden up with the
                    // keyboard (~0.28s) — shown at once, it travelled with the
                    // card and read as flying in from the top. Leaves at once.
                    .transition(.asymmetric(
                        insertion: .opacity.animation(.easeOut(duration: 0.15).delay(0.3)),
                        removal: .opacity.animation(.easeOut(duration: 0.08))
                    ))
            }

            HStack(alignment: .center, spacing: 10) {
                avatar(model.currentUser?.profileImageUrl, name: model.currentUser?.username, size: 28)

                TextField(placeholder, text: $model.commentText, axis: .vertical)
                    .font(.appBody)
                    // Grow up to 6 lines while typing; collapse to a single
                    // truncated line once dismissed so the pill preview stays slim.
                    .lineLimit(expanded ? 1 ... 6 : 1 ... 1)
                    .foregroundStyle(ink)
                    .tint(ink)
                    .focused($isFocused)
                    .submitLabel(.send)

                // Collapsed pill with text: keep a send button so you can post
                // without re-opening the keyboard (expanded puts send in the row below).
                if !expanded && (model.canSend || model.isSending) {
                    sendButton
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)

            // Timestamp + send row only once expanded (typing). It leaves at
            // once: fading out it stayed behind as a ghost while the card
            // rode the keyboard down.
            if expanded {
                Group {
                Divider()
                    .overlay(ink.opacity(0.1))
                    .padding(.horizontal, 14)

                HStack(spacing: 8) {
                    if model.commentTimestamp == nil {
                        // Clock: drop the start at the current position.
                        Button { dropTimestamp() } label: {
                            LucideIcon(.clock, .xl)
                                .foregroundStyle(ink)
                        }
                        .buttonStyle(.plain)
                    } else {
                        // Start dropped → show it, plus Stop (make range) and Clear.
                        timestampChip
                        // Shown like the time and Clear — no gate, no animation of
                        // its own (it ends the range once the playhead has moved on).
                        if openRangeStart != nil {
                            chipButton(systemImage: "stop.fill", label: "Stop") { stopRange() }
                        }
                        chipButton(systemImage: "xmark", label: "Clear") { clearTimestamp() }
                    }

                    Spacer(minLength: 0)
                    NearLimitCounter(count: model.commentText.limitCount, limit: Self.commentLimit)
                        .environment(\.colorScheme, scheme)
                    if model.canSend || model.isSending {
                        sendButton
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                }
                .transition(.asymmetric(insertion: .opacity, removal: .identity))
            }
        }
        .background(
            RoundedRectangle(cornerRadius: expanded ? 22 : 24, style: .continuous)
                // The shared input fill (vField → vFieldFocus while open); no ring.
                .fill(expanded ? Color.vFieldFocus : Color.vField)
        )
        .matchedComposer(composerNamespace)
        // Wider than the rest of the player content so the input reads as its own bar.
        .padding(.horizontal, 12)
        .padding(.top, 12)
        .padding(.bottom, bottomInset)
        .frame(maxWidth: .infinity)
        .environment(\.colorScheme, scheme)
        // Opaque bar only when expanded (lifted over the comments); the collapsed
        // pill sits below the comments and needs no backing.
        .background(alignment: .top) {
            if backdropShown { barBackground.transition(.opacity) }
        }
        .offset(y: -keyboardOverlap)
        .background(
            GeometryReader { geo in
                Color.clear
                    .onAppear {
                        barMaxY = geo.frame(in: .global).maxY
                        barMinY = geo.frame(in: .global).minY
                    }
                    .onChange(of: geo.frame(in: .global).maxY) { _, value in barMaxY = value }
                    .onChange(of: geo.frame(in: .global).minY) { _, value in barMinY = value }
            }
        )
        .animation(.smooth(duration: 0.28), value: expanded)
        // The keyboard's own spring: the bar rides it exactly (an easeOut
        // fell behind — the keyboard covered the bar, then it popped up).
        .animation(.keyboard, value: keyboardTopY)
        // Send button scale-fades in when there's something to post (matches chat).
        .animation(.spring(response: 0.32, dampingFraction: 0.72), value: model.canSend)
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { notif in
            if let frame = notif.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect {
                keyboardTopY = frame.minY
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            keyboardTopY = .greatestFiniteMagnitude
        }
        // Where the lifted card's top sits (the list insets to it).
        .onChange(of: liftedTopY) { _, y in model.composerTopY = y }
        // Every "Reply" tap focuses the input — including again on the same
        // comment after the keyboard was dismissed.
        .onChange(of: model.replyRequest) { _, _ in
            if model.replyingTo != nil { isFocused = true }
        }
        // Return posts the comment instead of inserting a newline paragraph. A
        // vertical-axis TextField turns the keyboard return into a "\n"; catch that
        // trailing newline, strip it, and send. (`.onSubmit` never fires for a
        // multi-line field, so this is the reliable way.)
        .onChange(of: model.commentText) { _, newValue in
            // The server's comment cap (post_comment / add_file_comment).
            if newValue.limitCount > Self.commentLimit {
                model.commentText = newValue.capped(at: Self.commentLimit)
                return
            }
            guard newValue.hasSuffix("\n") else { return }
            model.commentText = String(newValue.dropLast())
            model.send(trackId: currentTrackId, fileId: currentFileId)
        }
        // Share focus with the comments panel so a tap there dismisses the keyboard
        // instead of opening a profile. (`@FocusState` updates after the tap, so it
        // stays true through the dismissing tap — no race like keyboard notifications.)
        .onChange(of: isFocused) { _, focused in
            model.composerFocused = focused
            if focused {
                backdropShown = true
            } else {
                Task {
                    try? await Task.sleep(for: .milliseconds(380))
                    guard !isFocused else { return }
                    withAnimation(.easeOut(duration: 0.15)) { backdropShown = false }
                }
            }
            // A new comment is timed by default: starting one drops the stamp
            // at the current position (Clear removes it). Set plainly — the
            // focus change rides the keyboard animation, never withAnimation it.
            if focused, model.commentTimestamp == nil, model.replyingTo == nil,
               model.commentText.isEmpty {
                model.commentTimestamp = controller.currentTime
            }
        }
    }

    /// "Replying to @user" banner with a cancel button.
    private func replyBanner(_ comment: ApiTrackComment) -> some View {
        HStack(spacing: 6) {
            Text("Replying to @\(comment.user.username ?? "user")")
                .font(.appCaption)
                .foregroundStyle(ink.opacity(0.55))
            Spacer(minLength: 0)
            Button { model.replyingTo = nil } label: {
                // The Lucide ×, a size up from the old 10pt glyph, with a
                // proper tap target.
                LucideIcon(.x, .md)
                    .foregroundStyle(ink.opacity(0.6))
                    .frame(width: 28, height: 28)
                    .minimumHitArea(for: 28)
            }
            .buttonStyle(.plain)
            .padding(.vertical, -8)
            .accessibilityLabel("Cancel reply")
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 2)
    }

    // MARK: Pieces

    /// Drops the start at the playhead — the exact moment (stored to the
    /// millisecond), so it lines up with the waveform where it was pressed.
    private func dropTimestamp() {
        let now = controller.currentTime
        withAnimation(.smooth(duration: 0.2)) { model.commentTimestamp = now }
    }

    /// Ends the range at the playhead — the exact moment Stop is pressed
    /// (only once the playhead is past start).
    private func stopRange() {
        let now = controller.currentTime
        guard let start = model.commentTimestamp, now > start else { return }
        withAnimation(.smooth(duration: 0.2)) { model.commentTimestampEnd = now }
    }

    private func clearTimestamp() {
        withAnimation(.smooth(duration: 0.2)) {
            model.commentTimestamp = nil
            model.commentTimestampEnd = nil
        }
    }

    /// Read-only chip showing the dropped start (or start → end range).
    private var timestampChip: some View {
        HStack(spacing: 4) {
            LucideIcon(.clock, .xs).foregroundStyle(ink.opacity(0.55))
            Text((model.commentTimestamp ?? 0).asTimeString(style: .positional)).monospacedDigit()
            if let end = model.commentTimestampEnd {
                Text("→").foregroundStyle(ink.opacity(0.45))
                Text(end.asTimeString(style: .positional)).monospacedDigit()
            }
        }
        .font(.appCaptionMedium)
        .foregroundStyle(ink)
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(ink.opacity(0.12), in: Capsule())
    }

    /// A small labelled pill button (Stop / Clear) beside the timestamp chip.
    private func chipButton(systemImage: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.system(size: 11, weight: .semibold))
                Text(label)
            }
            .font(.appCaptionMedium)
            .foregroundStyle(ink.opacity(0.7))
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(ink.opacity(0.08), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    /// The shared send button (same as the chat input), scale-fading in when
    /// there's something to post.
    private var sendButton: some View {
        SendButton(busy: model.isSending) { model.send(trackId: currentTrackId, fileId: currentFileId) }
        .padding(.leading, 2)
        .transition(.scale.combined(with: .opacity))
    }

    @ViewBuilder
    private func avatar(_ urlString: String?, name: String?, size: CGFloat) -> some View {
        AvatarView(urlString: urlString, name: name, size: size)
    }

    /// Frosted, darkened bar that extends far down so the gap to the keyboard stays
    /// covered after the lift offset.
    @ViewBuilder
    private var barBackground: some View {
        if followsTheme {
            // The themed page's own colour, solid — no material under it (as
            // it faded out, the material showed through as a light flash).
            Rectangle()
                .fill(Color.vBase)
                .frame(height: 800)
                .allowsHitTesting(false)
        } else {
            Rectangle()
                .fill(.regularMaterial)
                .frame(height: 800)
                .overlay(Color.black.opacity(0.2))
                .allowsHitTesting(false)
        }
    }
}

extension View {
    /// Comments-button ⇄ input-card morph (shared id "commentComposer"). Applied
    /// only when a namespace is provided (skipped in previews).
    @ViewBuilder
    func matchedComposer(_ namespace: Namespace.ID?) -> some View {
        if let namespace {
            matchedGeometryEffect(id: "commentComposer", in: namespace)
        } else {
            self
        }
    }
}

