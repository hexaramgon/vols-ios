//
//  FilePlayerView.swift
//  Volspire
//
//  The expanded player for a WORKSPACE FILE — its own design, not the track
//  player's: the app's themed page (light / dark like everything else), a
//  zoomed-in waveform that scrolls under a fixed centre playhead (SoundCloud
//  mobile), the comment you're hearing above it, and minimal controls.
//
//  • Drag the waveform sideways to scrub; tap it to play / pause.
//  • Commenters' faces ride on the bars at their moments.
//  • Writing a comment pins YOUR face to the moment you started it, and it
//    rides along with the bars as playback carries on. Drag the waveform to
//    move the comment to the moment under the playhead.
//

import DesignSystem
import Services
import SharedUtilities
import SwiftUI

struct FilePlayerView: View {
    @Environment(PlayerController.self) private var controller
    @Bindable var model: NowPlayingCommentsModel
    let drag: PlayerDragState
    let size: CGSize

    @State private var loadedPeaks: WaveformPeaks?
    /// The file `loadedPeaks` belong to. Only drawn while that's the file
    /// playing — on a skip the old file's bars never flash at the new time.
    @State private var peaksFileId: String?
    private var peaks: WaveformPeaks? { peaksFileId == fileId ? loadedPeaks : nil }
    /// Last trusted playback sample — the waveform interpolates from it every
    /// frame, so it glides instead of stepping at the 10Hz progress ticks.
    @State private var anchorTime: Double = 0
    @State private var anchorDate: Date = .now
    /// The file the anchor was taken on. A clock carried over from another
    /// file is never used (on a skip / queue end the change handlers can run
    /// in either order — the old file's time once landed on the new one).
    @State private var anchorFileId: String?
    /// The player's reported position has actually advanced since play /
    /// load / a seek. A freshly started (or just-moved) file fades in from
    /// silence and reports 0:00 for a beat — running the clock through that
    /// made the waveform (and the faces on it) step forward and snap back.
    @State private var audioMoving = false
    @State private var lastTickElapsed: Double?
    /// The playing audio's length (0 until known). Kept here rather than read
    /// from `controller.progress`: that changes 10 times a second, and reading
    /// it in this body redrew the whole page each time (see ProgressWatcher).
    @State private var audioDuration: Double = 0
    /// The time under the playhead when the current drag began / now.
    @State private var scrubStart: Double?
    @State private var scrubTime: Double?
    @State private var lastTickSecond: Int?
    /// One warmed-up generator for the scrub ticks. A fresh, unprepared one
    /// per tick spun up the haptics engine on the main thread each time —
    /// the waveform hitched behind the finger.
    @State private var scrubTicker = UISelectionFeedbackGenerator()
    /// The position just jumped to, and when — stale progress ticks from
    /// before the jump are ignored for a moment (see `reanchor`).
    @State private var seekTarget: Double?
    @State private var seekTargetAt: Date = .distantPast
    @State private var showComments = false
    /// The stage's bottom edge (unlifted) — for clearing the raised composer.
    @State private var stageBottomY: CGFloat = 0
    /// The comment bar's collapsed height (its slot in the layout).
    @State private var composerRestHeight: CGFloat = 84
    /// The view's real width (measured — the player's `size` can be the
    /// safe-area box, which left the stage off-centre).
    @State private var width: CGFloat = UIScreen.size.width

    // MARK: Layout constants

    private static let barPitch: CGFloat = 4        // bar + gap
    private static let barWidth: CGFloat = 2.5
    private static let waveHeight: CGFloat = 150
    private static let baseline: CGFloat = 0.64    // bars above, reflection below
    private static let faceSize: CGFloat = 26
    private var sidePadding: CGFloat { 24 }
    /// Room for two comment cards above the waveform.
    private static let feedHeight: CGFloat = 136
    /// How long a timestamped comment stays up once playback reaches it (a
    /// range stays for its whole span) — long enough to read.
    private static let feedSeconds: Double = 6

    // MARK: Derived state

    private var fileId: String? { controller.currentFileId }
    private var isPlaying: Bool { controller.state.isPlaying }
    /// Audio is actually coming out — not just "playing" while the file is
    /// still downloading / loading (the waveform ran ahead of silence then).
    private var audioRunning: Bool {
        isPlaying && !controller.isBuffering && audioDuration > 0 && audioMoving
    }
    private var duration: Double {
        audioDuration > 0 ? audioDuration : (peaks?.duration ?? 0)
    }
    private var pointsPerSecond: CGFloat {
        Self.barPitch / CGFloat(max(peaks?.secondsPerBar ?? 0.2, 0.01))
    }
    private var comments: [ApiTrackComment] { model.timedComments(for: fileId) }
    private var commentCount: Int {
        guard model.loadedKey == fileId else { return 0 }
        return model.comments.reduce(0) { $0 + 1 + ($1.replies?.count ?? 0) }
    }

    /// A new comment is being written: your face is on the playhead.
    private var placing: Bool {
        model.replyingTo == nil && model.commentTimestamp != nil
            && (model.composerFocused || !model.commentText.isEmpty)
    }

    /// The time under the playhead isn't moving by itself (paused, loading,
    /// or held by a finger), so nothing needs redrawing on a clock.
    private var clockStopped: Bool { !audioRunning || scrubStart != nil }

    /// The time under the playhead at `date`.
    private func time(at date: Date) -> Double {
        if let scrubTime { return scrubTime }
        guard anchorFileId == fileId else { return controller.progress?.elapsedTime ?? 0 }
        guard audioRunning, scrubStart == nil else { return anchorTime }
        let t = anchorTime + date.timeIntervalSince(anchorDate)
        return duration > 0 ? min(t, duration) : t
    }

    /// The keyboard is up for a comment or reply.
    private var composing: Bool { model.composerFocused || lift > 0 }

    /// Lift for the stage while the composer rides the keyboard.
    private var lift: CGFloat {
        guard model.composerTopY < .greatestFiniteMagnitude, stageBottomY > 0 else { return 0 }
        return max(0, stageBottomY - model.composerTopY + 16)
    }

    // MARK: Body

    var body: some View {
        VStack(spacing: 0) {
            // Writing a comment swaps the header for a clear way out.
            // One hands over to the other — the outgoing fades first, then
            // the incoming (a straight crossfade overlapped the two titles).
            ZStack {
                header
                    .opacity(composing ? 0 : 1)
                    .allowsHitTesting(!composing)
                    .animation(composing ? .easeOut(duration: 0.12)
                                         : .easeOut(duration: 0.18).delay(0.1), value: composing)
                composeBar
                    .opacity(composing ? 1 : 0)
                    .allowsHitTesting(composing)
                    .animation(composing ? .easeOut(duration: 0.18).delay(0.1)
                                         : .easeOut(duration: 0.12), value: composing)
            }
            .padding(.top, ViewConst.safeAreaInsets.top)

            Spacer(minLength: 12)

            VStack(spacing: 18) {
                commentFeed
                    .frame(height: Self.feedHeight, alignment: .bottom)
                    .opacity(placing ? 0 : 1)
                stage
                    // Read only while nothing is lifted: the lift moves the
                    // stage, and measuring it mid-lift under-shot the clearance.
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { y in
                        if model.composerTopY == .greatestFiniteMagnitude { stageBottomY = y }
                    }
                VStack(spacing: 12) {
                    timeReadout
                    commentsButton
                        .opacity(composing ? 0 : 1)
                        .allowsHitTesting(!composing)
                }
            }
            .offset(y: -lift)
            // Same spring as the keyboard and the comment bar: all three
            // move as one.
            .animation(.keyboard, value: lift)

            Spacer(minLength: 12)

            controls
                .padding(.horizontal, sidePadding)
                .padding(.bottom, 14)
                // Gone as soon as writing starts (the comment card grows over
                // this spot before the keyboard even arrives).
                .opacity(composing ? 0 : 1)
                .allowsHitTesting(!composing)
                .animation(.easeOut(duration: 0.12), value: composing)

            // The comment bar's resting slot. The bar itself is an overlay:
            // growing into the full card when focused (timestamp row) it
            // rises over the page instead of pushing it — on device the
            // keyboard comes a beat after focus, and that push read as the
            // page jumping up before the keyboard even showed.
            Color.clear.frame(height: composerRestHeight)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottom) {
            CommentComposerBar(model: model, followsTheme: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { h in
                    if !model.composerFocused, model.composerTopY == .greatestFiniteMagnitude {
                        composerRestHeight = h
                    }
                }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        // No background of its own: the player card is the themed page
        // (NowPlayingBackground, plain), so it grows / shrinks / rounds with it.
        // Keyed on the file AND its link: when the queue moves on, the id
        // changes a beat before the player's now-playing link does — loading
        // on the id alone waited on the previous file's download.
        .task(id: PeaksKey(fileId: fileId, url: fileId.flatMap { controller.audioURL(forFileId: $0) })) {
            await loadPeaks()
        }
        .background { ProgressWatcher(onDuration: durationChanged, onElapsed: elapsedChanged) }
        .task(id: fileId) {
            await model.loadComments(trackId: nil, fileId: fileId)
        }
        .task { await model.loadCurrentUser() }
        .onAppear { reanchor(force: true) }
        .onChange(of: fileId) { _, _ in
            audioMoving = false
            lastTickElapsed = nil
            reanchor(force: true)
        }
        // Stopped / loading / another file: wait for the audio to move again.
        .onChange(of: isPlaying) { _, playing in if !playing { audioMoving = false } }
        .onChange(of: controller.isBuffering) { _, buffering in if buffering { audioMoving = false } }
        .onChange(of: audioRunning) { wasRunning, _ in holdPosition(wasPlaying: wasRunning) }
        .onChange(of: model.replyRequest) { _, _ in
            // Reply tapped in the full list: close it and hand over to the
            // composer (focusing a field behind a sheet doesn't take).
            guard showComments else { return }
            showComments = false
            Task {
                try? await Task.sleep(for: .milliseconds(450))
                model.replyRequest += 1
            }
        }
        .sheet(isPresented: $showComments) { commentsSheet }
        // A profile opened from the comments list: the player collapses to
        // push it — put the sheet away with it (it lingered over the profile).
        .onChange(of: controller.pendingProfileNavigation) { _, userId in
            if userId != nil, showComments { showComments = false }
        }
        // The file wasn't on disk yet when the waveform first looked: try
        // again when playback (re)starts.
        .onChange(of: isPlaying) { _, playing in
            if playing, peaks == nil { Task { await loadPeaks() } }
        }
    }
}

// MARK: - Header

private extension FilePlayerView {
    var header: some View {
        VStack(spacing: 10) {
            // The drag handle: pull the page down (or tap it) to dismiss.
            Button { controller.pendingCollapse = true } label: {
                Capsule()
                    .fill(Color.vText.opacity(0.25))
                    .frame(width: 36, height: 5)
                    .frame(width: 80, height: 22)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close player")

            VStack(spacing: 3) {
                Text(controller.display.title)
                    .font(.appHeadline)
                    .foregroundStyle(Color.vText)
                    .lineLimit(1)
                Button {
                    if let id = controller.currentArtistUserId { controller.pendingProfileNavigation = id }
                } label: {
                    Text(subtitle)
                        .font(.appFootnote)
                        .foregroundStyle(Color.vText3)
                        .lineLimit(1)
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, ViewConst.screenPaddings)
    }

    /// Shown while writing: what you're doing, and a glass X (where the
    /// iOS 26 bars put close) that drops the comment and closes the keyboard.
    var composeBar: some View {
        HStack(spacing: 8) {
            // Balances the X so the title stays centred.
            Color.clear.frame(width: GlassChrome.buttonSize, height: GlassChrome.buttonSize)
            Spacer(minLength: 0)
            Text(composeTitle)
                .font(.appHeadline)
                .foregroundStyle(Color.vText)
                .monospacedDigit()
                .lineLimit(1)
            Spacer(minLength: 0)
            Button { cancelComment() } label: {
                GlassCircleButtonLabel {
                    LucideIcon(.x, size: GlassChrome.glyphSize)
                        .foregroundStyle(Color.vText)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Discard comment")
        }
        .padding(.horizontal, ViewConst.screenPaddings)
    }

    var composeTitle: String {
        if let name = model.replyingTo?.user.username { return "Reply to @\(name)" }
        if let start = model.commentTimestamp { return "Comment at \(start.asTimeString(style: .positional))" }
        return "New comment"
    }

    var subtitle: String {
        let who = controller.display.subtitle.isEmpty ? nil : "@\(controller.display.subtitle)"
        let ext = (controller.display.title as NSString).pathExtension.uppercased()
        return [who, ext.isEmpty ? nil : ext].compactMap { $0 }.joined(separator: " · ")
    }
}

// MARK: - Comments as you listen

private extension FilePlayerView {
    /// The timestamped comments playback has just reached, newest at the
    /// bottom (two at most): each slides up as its moment plays, carries its
    /// time, and steps away a few seconds later. Tap one to hear its moment.
    var commentFeed: some View {
        let comments = comments
        return TimelineView(.animation(minimumInterval: 0.25, paused: clockStopped)) { context in
            let shown = feed(comments, at: time(at: context.date))
            VStack(spacing: 8) {
                Spacer(minLength: 0)
                ForEach(shown) { c in
                    feedCard(c, newest: c.id == shown.last?.id)
                        .transition(.asymmetric(
                            insertion: .move(edge: .bottom).combined(with: .opacity),
                            removal: .opacity.combined(with: .scale(scale: 0.96, anchor: .top))
                        ))
                }
            }
            .padding(.horizontal, sidePadding)
            .animation(.spring(duration: 0.45, bounce: 0.2), value: shown.map(\.id))
        }
    }

    func feed(_ comments: [ApiTrackComment], at t: Double) -> [ApiTrackComment] {
        let live = comments.filter { c in
            guard let start = c.timestampSeconds else { return false }
            let end = max(c.timestampEndSeconds ?? start, start + Self.feedSeconds)
            return t >= start && t < end
        }
        return Array(live.suffix(2))
    }

    func feedCard(_ c: ApiTrackComment, newest: Bool) -> some View {
        Button {
            Haptics.impact()
            seek(to: c.timestampSeconds ?? 0)
        } label: {
            HStack(alignment: .top, spacing: 10) {
                AvatarView(urlString: c.user.profileImageUrl, name: c.user.username, size: 30)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text("@\(c.user.username ?? "someone")")
                            .font(.appCaptionBold)
                            .foregroundStyle(Color.vText2)
                            .lineLimit(1)
                        timeChip(c)
                        Spacer(minLength: 0)
                    }
                    Text(c.content)
                        .font(.appSubheadline)
                        .foregroundStyle(Color.vText)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.vSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            // The older card steps back as a newer one arrives.
            .opacity(newest ? 1 : 0.55)
            .scaleEffect(newest ? 1 : 0.97)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("@\(c.user.username ?? "someone") at \((c.timestampSeconds ?? 0).asTimeString(style: .positional)): \(c.content)")
    }

    func timeChip(_ c: ApiTrackComment) -> some View {
        let start = (c.timestampSeconds ?? 0).asTimeString(style: .positional)
        let label = c.timestampEndSeconds.map { "\(start) – \($0.asTimeString(style: .positional))" } ?? start
        return Text(label)
            .font(.appCaption2Semibold)
            .monospacedDigit()
            .foregroundStyle(Color.vAccentText)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color.vAccentText.opacity(0.14), in: Capsule())
    }
}

// MARK: - Zoomed waveform

private extension FilePlayerView {
    var stage: some View {
        // Picked out and sorted once here, not on every frame below.
        let comments = comments
        return TimelineView(.animation(minimumInterval: nil, paused: clockStopped)) { context in
            let t = time(at: context.date)
            ZStack {
                if placing { rangeBand(at: t) }
                bars(at: t)
                    // A new file's bars fade in over the placeholder line;
                    // the previous file's leave at once (see `peaks`).
                    .id(peaks == nil ? nil : peaksFileId)
                    .transition(.opacity)
                faces(comments, at: t)
                playhead
                if placing { myFace(at: t) }
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: Self.waveHeight)
        .contentShape(.rect)
        .gesture(scrubGesture)
        .animation(.spring(duration: 0.35, bounce: 0.3), value: placing)
        .accessibilityElement()
        .accessibilityLabel("Waveform")
        .accessibilityValue(time(at: .now).asTimeString(style: .positional))
        .accessibilityAddTraits(.allowsDirectInteraction)
        .accessibilityAdjustableAction { direction in
            seek(to: time(at: .now) + (direction == .increment ? 5 : -5))
        }
    }

    func bars(at t: Double) -> some View {
        let peaks = peaks
        let pps = pointsPerSecond
        let range = placing ? stoppedRange : nil
        return Canvas { context, canvas in
            let cx = canvas.width / 2
            let base = canvas.height * Self.baseline
            guard let peaks, !peaks.bars.isEmpty else {
                // Reading the file: a faint line where the sound will be.
                context.fill(Path(CGRect(x: 0, y: base - 0.5, width: canvas.width, height: 1)),
                             with: .color(Color.vText.opacity(0.15)))
                return
            }
            let spb = peaks.secondsPerBar
            let first = max(0, Int(((t - Double(cx / pps)) / spb).rounded(.down)) - 1)
            let last = min(peaks.bars.count - 1, Int(((t + Double(cx / pps)) / spb).rounded(.up)) + 1)
            guard first <= last else { return }
            for i in first ... last {
                let x = cx + CGFloat(Double(i) * spb - t) * pps
                let amp = max(0.05, CGFloat(peaks.bars[i]))
                let played = x + Self.barWidth / 2 <= cx
                let up = CGRect(x: x, y: base - amp * (base - 4), width: Self.barWidth, height: amp * (base - 4))
                let down = CGRect(x: x, y: base + 2, width: Self.barWidth,
                                  height: amp * (canvas.height - base - 4) * 0.8)
                let barTime = Double(i) * spb
                let inRange = range.map { $0.contains(barTime) } ?? false
                let ink = inRange ? Color.vAccentText : Color.vText
                context.fill(Path(roundedRect: up, cornerRadius: 1),
                             with: .color(played || inRange ? ink : ink.opacity(0.22)))
                context.fill(Path(roundedRect: down, cornerRadius: 1),
                             with: .color(ink.opacity(played || inRange ? 0.25 : 0.08)))
            }
        }
    }

    /// The range a comment being written covers, once Stop has ended it.
    var stoppedRange: ClosedRange<Double>? {
        guard let start = model.commentTimestamp, let end = model.commentTimestampEnd, end > start else { return nil }
        return start ... end
    }

    /// The stretch of the waveform the comment being written covers. Stopped:
    /// a solid band with edges, start → end. Still open (start dropped, Stop
    /// not pressed yet): a faint band from the start up to the playhead —
    /// what Stop would capture, growing as playback carries on.
    func rangeBand(at t: Double) -> some View {
        let cx = width / 2
        let pps = pointsPerSecond
        let start = model.commentTimestamp ?? t
        let stopped = stoppedRange != nil
        let end = stopped ? (model.commentTimestampEnd ?? start) : max(start, t)
        let x0 = cx + CGFloat(start - t) * pps
        let x1 = cx + CGFloat(end - t) * pps
        return ZStack(alignment: .leading) {
            Rectangle()
                .fill(Color.vAccentText.opacity(stopped ? 0.16 : 0.07))
                .frame(width: max(0, x1 - x0))
            if stopped {
                HStack(spacing: 0) {
                    Rectangle().fill(Color.vAccentText).frame(width: 1.5)
                    Spacer(minLength: 0)
                    Rectangle().fill(Color.vAccentText).frame(width: 1.5)
                }
                .frame(width: max(0, x1 - x0))
            }
        }
        .frame(height: Self.waveHeight)
        .frame(width: width, alignment: .leading)
        .offset(x: x0)
        .opacity(x1 - x0 > 0.5 ? 1 : 0)
        .allowsHitTesting(false)
        .transition(.opacity)
    }

    /// Everyone's comments, riding on the baseline at their moments.
    func faces(_ comments: [ApiTrackComment], at t: Double) -> some View {
        let cx = width / 2
        let pps = pointsPerSecond
        let live = Set(TimedComments.liveComments(in: comments, at: t).map(\.id))
        return ZStack {
            ForEach(comments) { c in
                let x = cx + CGFloat((c.timestampSeconds ?? 0) - t) * pps
                if x > -40, x < width + 40 {
                    let on = live.contains(c.id)
                    AvatarView(urlString: c.user.profileImageUrl, name: c.user.username, size: Self.faceSize)
                        .overlay(Circle().strokeBorder(on ? Color.vAccent : Color.vBase, lineWidth: 2))
                        .scaleEffect(on ? 1.25 : 1)
                        .opacity(placing ? 0.4 : 1)
                        .position(x: x, y: Self.waveHeight * Self.baseline)
                        .animation(.spring(duration: 0.3, bounce: 0.35), value: on)
                }
            }
        }
        .allowsHitTesting(false)
    }

    var playhead: some View {
        Rectangle()
            .fill(placing ? Color.vAccentText : Color.vText)
            .frame(width: 2, height: Self.waveHeight)
            .allowsHitTesting(false)
    }

    /// Your face above the waveform at the comment's moment while placing it,
    /// riding along with the bars as playback carries on.
    func myFace(at t: Double) -> some View {
        VStack(spacing: 4) {
            Text((model.commentTimestamp ?? 0).asTimeString(style: .positional))
                .font(.appCaption2Semibold)
                .monospacedDigit()
                .foregroundStyle(Color.vOnColor)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.vAccent, in: Capsule())
            AvatarView(urlString: model.currentUser?.profileImageUrl, name: model.currentUser?.username, size: 34)
                .overlay(Circle().strokeBorder(Color.vAccent, lineWidth: 2.5))
        }
        .fixedSize()
        .offset(x: CGFloat((model.commentTimestamp ?? t) - t) * pointsPerSecond,
                y: -Self.waveHeight / 2 - 6)
        .allowsHitTesting(false)
        .transition(.scale(scale: 0.4, anchor: .bottom).combined(with: .opacity))
    }

    var timeReadout: some View {
        TimelineView(.animation(minimumInterval: 0.2, paused: clockStopped)) { context in
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(time(at: context.date).asTimeString(style: .positional))
                    .font(.appTitle2Semibold)
                    .foregroundStyle(Color.vText)
                Text("/ \(duration > 0 ? duration.asTimeString(style: .positional) : "–:––")")
                    .font(.appSubheadline)
                    .foregroundStyle(Color.vText3)
            }
            .monospacedDigit()
        }
        .accessibilityHidden(true)
    }

    /// Sideways drag scrubs (the waveform follows the finger); a tap plays /
    /// pauses. While placing a comment the same drag moves its moment.
    var scrubGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                drag.surfaceDragActive = true
                guard duration > 0 else { return }
                if scrubStart == nil {
                    // Not moved yet: might still be a tap.
                    guard abs(value.translation.width) > 6 else { return }
                    scrubStart = time(at: .now)
                    Haptics.impact(.soft)
                    scrubTicker.prepare()
                }
                guard let start = scrubStart else { return }
                let t = min(max(0, start - Double(value.translation.width / pointsPerSecond)), duration)
                scrubTime = t
                if placing { movePlacedComment(to: t) }
                tick(t)
            }
            .onEnded { _ in
                drag.surfaceDragActive = false
                lastTickSecond = nil
                if let t = scrubTime {
                    seek(to: t)
                } else if composing {
                    // A tap while writing just puts the keyboard away.
                    dismissKeyboard()
                } else {
                    Haptics.impact()
                    controller.onPlayPause()
                }
                scrubStart = nil
                scrubTime = nil
            }
    }
}

// MARK: - Controls

private extension FilePlayerView {
    /// The transport, centred: previous file · back 5s · play / pause ·
    /// forward 5s · next file — the expanded track player's transport
    /// (PlayerButtons, swipe-only) in this player's themed ink: the same
    /// sizes, the same resting tier (64%) on every side control, the same
    /// play circle.
    var controls: some View {
        HStack(spacing: 0) {
            transportButton(.skipBack, label: "Previous file") {
                // Always the previous FILE here (back 5 handles "a bit
                // earlier"); the track player's rule restarted the current
                // file whenever it was over 3 seconds in.
                controller.onBackward(alwaysPrevious: true)
            }
            Spacer(minLength: 0)
            jumpButton(by: -5)
            Spacer(minLength: 0)
            // The track player's play / pause behaviour (instant swap, no
            // press dim, loading dim) in this player's own look.
            PlayPauseCircleButton(diameter: 64, glyphSize: 28, fill: .vInverse, glyph: .vOnInverse,
                                  shadow: false)
            Spacer(minLength: 0)
            jumpButton(by: 5)
            Spacer(minLength: 0)
            transportButton(.skipForward, label: "Next file") { controller.onForward() }
        }
    }

    /// ±5 seconds: the circular arrow with the number inside.
    func jumpButton(by seconds: Double) -> some View {
        Button {
            Haptics.impact(.soft)
            seek(to: time(at: .now) + seconds)
        } label: {
            Image(systemName: seconds < 0 ? "gobackward.5" : "goforward.5")
                .font(.system(size: 24, weight: .medium))
                .foregroundStyle(Color.vText)
                .opacity(Self.restingOpacity)
                .frame(width: 48, height: 48)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(seconds < 0 ? "Back 5 seconds" : "Forward 5 seconds")
    }

    /// The side controls' resting tier — the track player's (PlayerButtons).
    static var restingOpacity: Double { 0.64 }

    /// Previous / next file: the track player's filled 32pt skips.
    func transportButton(_ icon: LucideIcon.Name, label: String,
                         action: @escaping () -> Void) -> some View {
        Button {
            Haptics.impact()
            action()
        } label: {
            LucideIcon(icon, size: 32)
                .foregroundStyle(Color.vText)
                .opacity(Self.restingOpacity)
                .padding(8)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    /// Under the time: the full comment list, with the count.
    var commentsButton: some View {
        Button { showComments = true } label: {
            HStack(spacing: 6) {
                LucideIcon(.messageCircle, .sm)
                Text(commentCount == 0 ? "No comments yet"
                     : commentCount == 1 ? "1 comment" : "\(commentCount) comments")
                    .monospacedDigit()
                if commentCount > 0 { LucideIcon(.chevronRight, .xs) }
            }
            .font(.appFootnoteSemibold)
            .foregroundStyle(commentCount > 0 ? Color.vText : Color.vText3)
            .padding(.horizontal, 14)
            .frame(height: 34)
            .background(Color.vControl, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(commentCount == 1 ? "1 comment" : "\(commentCount) comments")
    }

    var commentsSheet: some View {
        NowPlayingCommentsPanel(
            model: model,
            onClose: { showComments = false },
            atTop: .constant(true),
            scrollLocked: false,
            isActive: true,
            followsTheme: true
        )
        .padding(.top, 20)
        .presentationDetents([.medium, .large])
        // Themed like the rest of the app (this player follows light / dark).
        .sheetBackground()
        // Solid, not the see-through material (muddy over the waveform).
        .presentationBackground(Color.vBase)
    }
}

// MARK: - Actions

private extension FilePlayerView {
    func durationChanged(_ new: Double) {
        audioDuration = new
        // Guardrail: a waveform whose length doesn't match the audio's is
        // someone else's (or a cut-short read) — drop it and draw it again.
        checkPeaksLength()
    }

    func elapsedChanged(_ new: Double?) {
        if let new, let last = lastTickElapsed, new > last + 0.01, isPlaying { audioMoving = true }
        lastTickElapsed = new
        reanchor(force: false)
    }

    /// Draws from the copy the player has already downloaded (waits for it a
    /// little — it lands within moments of starting); falls back to fetching
    /// the file itself.
    func loadPeaks() async {
        guard let id = fileId else { return }
        // Computed before (this session or a past one): straight in.
        if let cached = await WaveformStore.shared.cached(key: id) {
            guard fileId == id else { return }
            showPeaks(cached, for: id)
            return
        }
        guard let url = controller.audioURL(forFileId: id) else { return }
        var local = controller.localAudioFile(for: url)
        var waited = 0
        while local == nil, waited < 40 {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, fileId == id else { return }
            local = controller.localAudioFile(for: url)
            waited += 1
        }
        let remote = local == nil ? await controller.fetchableURL(for: url) : nil
        let loaded = try? await WaveformStore.shared.peaks(key: id, localFile: local, remote: remote,
                                                          name: controller.display.title)
        guard fileId == id, let loaded, !loaded.bars.isEmpty else { return }
        showPeaks(loaded, for: id)
    }

    /// Bars for the playing file must span its audio. A mismatch means they
    /// were read from another file (or a partial one) and saved — forget them
    /// (memory and disk) and read the file again.
    func checkPeaksLength() {
        guard let id = fileId, let shown = peaks, audioRunning,
              let real = controller.progress?.duration, real > 0 else { return }
        guard abs(shown.duration - real) > max(2, real * 0.03) else { return }
        debugLog("FilePlayer: waveform \(shown.duration)s ≠ audio \(real)s for \(id) — redrawing")
        loadedPeaks = nil
        peaksFileId = nil
        Task {
            await WaveformStore.shared.forget(key: id)
            await loadPeaks()
        }
    }

    /// Crossfades the waveform to `id`'s bars (see `.id(peaksFileId)` on the
    /// bars).
    func showPeaks(_ new: WaveformPeaks, for id: String) {
        guard peaksFileId != id || loadedPeaks != new else { return }
        withAnimation(.easeOut(duration: 0.25)) {
            loadedPeaks = new
            peaksFileId = id
        }
    }

    /// Follow playback without ever snapping on its small disagreements:
    /// the ticks lag the audio a little (and the audio takes a beat to
    /// start), so snapping to them made the waveform — and the faces on it —
    /// jump back and forth on every play / pause. Small drift is ignored
    /// (dead band); only a real jump (a seek elsewhere, a loop) re-anchors.
    func reanchor(force: Bool) {
        let elapsed = controller.progress?.elapsedTime ?? 0
        // A different file: whatever was jumped to belonged to the old one.
        if anchorFileId != fileId { seekTarget = nil }
        // Just jumped (±5, scrub, a comment): the player can still report
        // the OLD position for a tick or two. Following that snapped the
        // waveform back — and a quick second tap then jumped from the old
        // spot, so the skip looked like it hadn't worked.
        if let target = seekTarget, Date.now.timeIntervalSince(seekTargetAt) < 1.2 {
            guard abs(elapsed - target) < 1 else { return }
            seekTarget = nil
        }
        let force = force || anchorFileId != fileId
        let shown = time(at: .now)
        let drift = elapsed - shown
        // The ticks themselves wobble by a few hundredths of a second, so
        // chasing every small disagreement made the waveform (and the faces
        // on it) shiver. Inside the dead band the clock runs on its own;
        // only a real disagreement re-anchors, once.
        if force || abs(drift) > (audioRunning ? 0.4 : 1) {
            anchorTime = elapsed
            anchorDate = .now
            anchorFileId = fileId
        }
    }

    /// Play / pause keeps the waveform exactly where it is on screen.
    func holdPosition(wasPlaying: Bool) {
        guard scrubStart == nil else { return }
        guard anchorFileId == fileId else { reanchor(force: true); return }
        var shown = anchorTime
        if wasPlaying { shown += Date.now.timeIntervalSince(anchorDate) }
        if duration > 0 { shown = min(shown, duration) }
        anchorTime = shown
        anchorDate = .now
    }

    func seek(to t: Double) {
        let id = fileId
        let clamped = min(max(0, t), max(duration, 0))
        controller.seek(to: clamped)
        // A seek to the very end finishes the file, and the queue moves on
        // inside that call: the target belonged to the file we left. Taking
        // it as the new file's clock put the next file at the old one's end
        // (audio at 0:00, waveform at 2:43) and every ±5 after jumped from
        // the wrong place.
        guard fileId == id else {
            seekTarget = nil
            reanchor(force: true)
            return
        }
        seekTarget = clamped
        seekTargetAt = .now
        // The jump dips the sound out and back in: hold still till it plays.
        audioMoving = false
        lastTickElapsed = nil
        anchorTime = clamped
        anchorDate = .now
        anchorFileId = fileId
    }

    /// Re-pins the comment being written to `start`; a stopped range moves
    /// with it, keeping its length (within the file).
    func movePlacedComment(to start: Double) {
        if let oldStart = model.commentTimestamp, let end = model.commentTimestampEnd {
            let length = end - oldStart
            let clamped = min(start, max(0, duration - length))
            model.commentTimestamp = clamped
            model.commentTimestampEnd = clamped + length
        } else {
            model.commentTimestamp = start
        }
    }

    func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    /// Drops the comment being written (text, time, reply) and closes the
    /// keyboard.
    func cancelComment() { model.discardDraft() }

    /// A light tick for every second scrubbed past.
    func tick(_ t: Double) {
        let s = Int(t)
        if s != lastTickSecond {
            if lastTickSecond != nil {
                scrubTicker.selectionChanged()
                scrubTicker.prepare()
            }
            lastTickSecond = s
        }
    }
}

/// Reads the 10-a-second playback progress on the player's behalf: only this
/// empty view redraws on a tick.
private struct ProgressWatcher: View {
    let onDuration: (Double) -> Void
    let onElapsed: (Double?) -> Void

    @Environment(PlayerController.self) private var controller

    var body: some View {
        Color.clear
            .onChange(of: controller.progress?.duration ?? 0, initial: true) { _, new in onDuration(new) }
            .onChange(of: controller.progress?.elapsedTime) { _, new in onElapsed(new) }
    }
}

private struct PeaksKey: Hashable {
    let fileId: String?
    let url: URL?
}
