//
//  RegisterScreen.swift
//  Volspire
//
//  Signup, v3 — a conversation, not a form. One question at a time, asked in
//  a small label over a single pill field (with its own round "go" button)
//  docked right above the keyboard. Above it, your profile assembles itself as
//  you answer: the avatar circle and `@username` appear once the account has a
//  password, the handle types itself in live, the city slots in under it, and
//  the photo lands in the circle. Nothing pages away — the profile stays put
//  and only the question changes, so it reads as one screen settling rather
//  than a stack of steps.
//
//  The view model's steps and backend order are untouched (email → password →
//  profile → code → photos → done). The screen only splits the profile step
//  into its own beats — username, then location, then the collab opt-in — so
//  no beat ever asks for more than one thing.
//

import AuthenticationServices
import DesignSystem
import MapKit
import PhotosUI
import Services
import SwiftUI

struct RegisterScreen: View {
    /// Which way the wizard was left. The chevron unwinds to wherever the
    /// wizard was opened from; the "Already have an account?" link means
    /// something more specific and should land on sign-in itself.
    /// `existingAccount` lands on sign-in with that email filled in and a
    /// "Welcome back" heading — the email already has an account.
    enum Exit { case back, signIn, existingAccount(email: String) }

    /// The single question on screen. The view model's step 2 (profile) is
    /// split into three of these; every other step is one.
    enum Prompt: Hashable { case email, password, username, location, collab, code, photo, done }

    @Environment(Dependencies.self) private var dependencies

    /// Injected fully-formed so the slide-in transition animates real content
    /// (a lazily-created view model would insert an empty frame that pops).
    @State var viewModel: RegisterViewModel
    /// Hands the container the screen to swap to (it swaps them in place).
    let onExit: (Exit) -> Void

    /// Which beat of the profile step is showing (0 username, 1 location,
    /// 2 collab). Only meaningful on step 2.
    @State private var beat = 0
    /// Counts wrong codes; each one plays the code field's shake.
    @State private var codeShakes = 0

    @FocusState private var focus: Prompt?

    /// MapKit city/region autocomplete for the location beat (same completer
    /// as Edit Profile).
    @State private var locationCompleter = LocationCompleter()

    @State private var avatarItem: PhotosPickerItem?
    @State private var bannerItem: PhotosPickerItem?
    @State private var showAvatarPicker = false
    @State private var showBannerPicker = false
    /// The picked cover, awaiting the 5:2 strip crop (shared with Edit Profile).
    @State private var bannerCropTarget: CropTarget?
    /// Legal docs presented from the signup agreement checkbox.
    @State private var showTermsDoc = false
    @State private var showPrivacyDoc = false

    private static let profileBeats = 3

    private var prompt: Prompt {
        switch viewModel.step {
        case 0: .email
        case 1: .password
        case 2: [Prompt.username, .location, .collab][min(beat, Self.profileBeats - 1)]
        case 3: .code
        case 4: .photo
        default: .done
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            AuthWizardBackBar(canGoBack: canGoBack, disabled: viewModel.loading, onBack: goBack)

            stage
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .authArrive(1)

            dock
                .padding(.horizontal, 20)
                .padding(.bottom, 12)
                .frame(maxWidth: 440)
                .frame(maxWidth: .infinity)
                .authArrive(2)
        }
        .overlay(alignment: .top) { entryLayer }
        // No canvas of its own: it sits on whatever is behind it (the welcome
        // screen's field when opened from there, so its pieces can arrive
        // without a page arriving; CompleteProfileScreen supplies one).
        .animation(.smooth(duration: 0.45), value: prompt)
        .modifier(SignupHaptics(prompt: prompt, verifyError: viewModel.verifyError, error: viewModel.error))
        .authSwipeBack(isEnabled: canSwipeBack, action: goBack)
        .sheet(isPresented: $showTermsDoc) { SettingsDocScreen(doc: .terms, inSheet: true) }
        .sheet(isPresented: $showPrivacyDoc) { SettingsDocScreen(doc: .privacy, inSheet: true) }
        .photosPicker(isPresented: $showAvatarPicker, selection: $avatarItem, matching: .images)
        .photosPicker(isPresented: $showBannerPicker, selection: $bannerItem, matching: .images)
        .onChange(of: avatarItem) { _, item in
            guard let item else { return }
            Task {
                // Only what the circle shows, at the size Edit Profile saves —
                // a whole camera photo was uploaded, and everyone who saw this
                // avatar downloaded it.
                guard let data = try? await item.loadTransferable(type: Data.self),
                      let image = await Task.detached(priority: .userInitiated, operation: {
                          UIImage.centerSquare(from: data, side: 1024)
                      }).value
                else { return }
                withAnimation(.spring(response: 0.45, dampingFraction: 0.72)) { viewModel.avatarImage = image }
            }
        }
        .onChange(of: bannerItem) { _, item in
            // Crop it like Edit Profile does, rather than uploading the raw photo.
            loadImage(item) { bannerCropTarget = CropTarget(image: $0.normalizedUp()) }
        }
        .fullScreenCover(item: $bannerCropTarget) { target in
            ImageCropperView(
                image: target.image,
                onCrop: { data in
                    viewModel.bannerImage = UIImage(data: data)
                    bannerCropTarget = nil
                },
                onCancel: { bannerCropTarget = nil },
                aspectRatio: ProfileLayout.bannerCropAspect,
                // 2400×960: sharp at 3x across the strip.
                outputSize: ProfileLayout.bannerOutputSize,
                allowsFitMode: false,
                guides: ProfileLayout.bannerGuides
            )
        }
        .onChange(of: viewModel.step) { _, step in
            // Leaving the profile step resets its beats. Arriving back on it
            // sets the beat before the step changes (goBack), never here — a
            // beat applied after the step showed the wrong question for a frame.
            if step != 2 { beat = 0 }
            focusPrompt()
        }
        // A username the server rejected at create time (taken in the gap
        // since the check) sends the profile step back to its first beat.
        .onChange(of: viewModel.usernameStatus) { _, status in
            if status == .taken, viewModel.step == 2, beat != 0 { moveBeat(to: 0) }
        }
        // Step 0 found an existing account for this email → Sign in, prefilled.
        .onChange(of: viewModel.existingAccountEmail) { _, email in
            if let email { leaveWizard(to: .existingAccount(email: email)) }
        }
    }

    // MARK: - Navigation

    /// Hidden mid-verification (the verify beat has its own "start over"), on
    /// the done beat, and on the username once the account exists (the email
    /// and password behind it are already settled).
    private var canGoBack: Bool {
        if viewModel.mode == .signUp, viewModel.hasSession, viewModel.step == 2, beat == 0 { return false }
        return viewModel.step != 3 && viewModel.step < RegisterViewModel.totalSteps
    }

    /// In `.completeProfile` the only way back from the first beat is out of
    /// the account entirely, which is too destructive to hang off a gesture —
    /// that one stays a deliberate tap on the chevron.
    private var canSwipeBack: Bool {
        canGoBack && !viewModel.loading && !isProfileSetupRoot
    }

    private var isProfileSetupRoot: Bool {
        viewModel.mode == .completeProfile && viewModel.step == 2 && beat == 0
    }

    private func goBack() {
        if viewModel.step == 2, beat > 0 {
            moveBeat(to: beat - 1)
        } else if isProfileSetupRoot {
            // Nothing sits behind the profile step in this mode — backing out
            // means ending the session, not returning to login.
            Task { await viewModel.abandonProfileSetup() }
        } else if viewModel.step == 0 {
            leaveWizard(to: .back)
        } else {
            // Back into the profile step (from photos, or from code via the
            // chevron-less path) resumes on its last beat.
            if viewModel.previousStep == 2 { beat = Self.profileBeats - 1 }
            viewModel.goBack()
        }
    }

    /// Steps between the profile step's beats; the direction drives the same
    /// rise / fall the step changes use.
    private func moveBeat(to target: Int) {
        viewModel.slideForward = target > beat
        withAnimation(.smooth(duration: 0.45)) { beat = target }
        focusPrompt()
    }

    /// Keyboard handling when the question changes: put it away for questions
    /// with no text field.
    ///
    /// The email page is never focused this way — on first open or coming
    /// back to it (start over, back from the password), it arrives with the
    /// keyboard down and the providers in view; the keyboard comes up when
    /// the field is tapped. Focusing it on arrival had the page coming in
    /// while the keyboard rose and the providers faded at the same time.
    ///
    /// Text questions aren't focused from here at all: each field claims the
    /// keyboard itself once it's actually on screen (SignupPromptField), while
    /// the outgoing field — still mounted for its exit transition — keeps it
    /// until then, so the keyboard is handed straight across. Setting focus
    /// here, before the new field existed, was silently dropped: the old field
    /// went, the keyboard fell (leaving the field floating mid-screen), and a
    /// retry brought it back up.
    private func focusPrompt() {
        switch prompt {
        case .password, .username, .location: break
        default: focus = nil
        }
    }

    /// Closes the wizard. If a held session exists (user verified but bailed
    /// early), release it — the profile gate decides where they actually land.
    private func leaveWizard(to exit: Exit) {
        Task {
            await dependencies.authManager.finishOnboarding()
            onExit(exit)
        }
    }

    // MARK: - Stage (what's being built, above the question)

    @ViewBuilder
    private var stage: some View {
        ZStack {
            if viewModel.step == 0 {
                // Drawn by `entryLayer` instead, out of the keyboard's reach.
                Color.clear
            } else if viewModel.step == 1 {
                // The profile isn't being built yet — that starts with the
                // username, the step after this.
                stageTitle("Choose a password")
                    .transition(.blurFade(y: -16))
            } else {
                // Shrinks to a compact row, then out of the way, when the
                // question below needs the room (the roles picker on a small
                // phone with the keyboard up).
                // Both always in place; only their opacity changes. Swapping one
                // in for the other on every result change (each keystroke can
                // bring results or none) made the preview jump about and the
                // panel arrive off to one side.
                ZStack {
                    ViewThatFits(in: .vertical) {
                        profileHero(compact: false)
                        profileHero(compact: true)
                        Color.clear.frame(height: 0)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    // Out of the way once a city is being typed, and it stays
                    // out until the field is left — not back and forth with
                    // each set of results.
                    .opacity(typingLocation ? 0 : 1)

                    if prompt == .location {
                        locationSuggestions
                            .opacity(showingLocationSuggestions ? 1 : 0)
                            .allowsHitTesting(showingLocationSuggestions)
                    }
                }
                .animation(.easeOut(duration: 0.2), value: typingLocation)
                .animation(.easeOut(duration: 0.15), value: showingLocationSuggestions)
                .transition(.blurFade(y: 16, scale: 0.94))
            }
        }
        .padding(.horizontal, 24)
    }

    private func stageTitle(_ text: String) -> some View {
        VStack {
            Spacer(minLength: 0)
            Text(text)
                .font(.appTitleXL)
                .foregroundStyle(Color.vText)
                .multilineTextAlignment(.center)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: 440)
    }

    /// Step 0: the one-tap ways in, above the email question.
    /// Step 0's title and one-tap ways in, pinned to a spot measured from the
    /// whole screen (the keyboard ignored). Centred in the space above the
    /// question, the title was pushed by two things at once as the email field
    /// took focus — the keyboard shrinking that space and the providers
    /// collapsing — each on its own curve, so it wobbled. Pinned, it never
    /// moves; the providers just fade where they are.
    @ViewBuilder
    private var entryLayer: some View {
        if viewModel.step == 0 {
            // A fixed offset below the back bar — nothing measured. Sizing it
            // from the available height made it jump as the keyboard came or
            // went (coming back to the start with the keyboard still up).
            entryStage
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 24)
                .padding(.top, 52 + 120)
                .frame(maxHeight: .infinity, alignment: .top)
                .ignoresSafeArea(.keyboard)
            .authArrive(1)
            .transition(.blurFade(y: -16))
        }
    }

    private var entryStage: some View {
        let typing = focus == .email
        return VStack(spacing: 10) {
            Text("Create your account")
                .font(.appTitleXL)
                .foregroundStyle(Color.vText)
                .multilineTextAlignment(.center)
                .padding(.bottom, 18)

            // While the email is being typed the keyboard covers this part
            // of the screen, so the other ways in fade out of the way (in
            // place — nothing around them moves) and back when it goes.
            VStack(spacing: 10) {
                AppleAuthButton(label: "Continue with Apple") { credential, nonce in
                    Task { await dependencies.authManager.signInWithApple(credential: credential, nonce: nonce) }
                } onError: { error in
                    dependencies.authManager.setError(from: error)
                }

                GoogleAuthButton(label: "Continue with Google") {
                    Task { await dependencies.authManager.signInWithGoogle() }
                }

                AuthBottomLink(prompt: "Already have an account?", action: "Sign in") {
                    leaveWizard(to: .signIn)
                }
            }
            .opacity(typing ? 0 : 1)
            .allowsHitTesting(!typing)
            .animation(.easeOut(duration: 0.2), value: typing)
        }
        .frame(maxWidth: 440)
    }

    /// The profile as it stands: the handle typing itself in, the city under
    /// it. The avatar circle only arrives on the photo beat, where it's the
    /// picker — before that there's nothing to put in it.
    private func profileHero(compact: Bool) -> some View {
        let size: CGFloat = compact ? 52 : 104
        let photoBeat = prompt == .photo
        let handle = viewModel.username

        return VStack(spacing: compact ? 6 : 12) {
            if viewModel.step >= 4, FeatureFlags.profileBanners, !compact {
                profileCard
                    .transition(.blurFade(y: 10, scale: 0.96))
            } else if viewModel.step >= 4 {
                Button {
                    showAvatarPicker = true
                } label: {
                    SignupAvatar(image: viewModel.avatarImage, size: size, inviting: photoBeat)
                }
                .buttonStyle(CardPress())
                .disabled(viewModel.loading || prompt == .done)
                .accessibilityLabel(viewModel.avatarImage == nil ? "Add profile photo" : "Change profile photo")
                .transition(.blurFade(y: 10, scale: 0.9))
            }

            VStack(spacing: 3) {
                Text(handle.isEmpty ? "@username" : "@\(handle)")
                    .font(compact ? .appCalloutSemibold : .appTitle2Semibold)
                    .foregroundStyle(handle.isEmpty ? Color.vText4 : Color.vText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)

                if !viewModel.location.isEmpty {
                    HStack(spacing: 4) {
                        LucideIcon(.mapPin, .xs)
                        Text(viewModel.location).lineLimit(1)
                    }
                    .font(.appFootnote)
                    .foregroundStyle(Color.vText3)
                    .transition(.blurFade(y: -6))
                }

                if prompt == .done {
                    Text("You're all set.")
                        .font(.appFootnote)
                        .foregroundStyle(Color.vText3)
                        .padding(.top, 2)
                        .transition(.blurFade(y: 6))
                }
            }
            .animation(.smooth(duration: 0.3), value: viewModel.location.isEmpty)
        }
        .padding(.vertical, 12)
    }

    /// The photo step's header, laid out like the real profile: the banner
    /// across the top and the avatar overlapping its bottom edge. Each is its
    /// own picker, with a "+" until it's filled, and shows the picked image
    /// in place. Read-only on the done step.
    private var profileCard: some View {
        let avatarSize: CGFloat = 92
        let editable = prompt == .photo && !viewModel.loading
        return VStack(spacing: 0) {
            Button {
                showBannerPicker = true
            } label: {
                ZStack {
                    Color.vField
                    if let banner = viewModel.bannerImage {
                        Image(uiImage: banner)
                            .resizable()
                            .scaledToFill()
                            .transition(.opacity)
                    } else {
                        // In the top half: the avatar covers the bottom middle.
                        HStack(spacing: 6) {
                            LucideIcon(.image, .md)
                            Text("Add banner")
                                .font(.appFootnoteMedium)
                        }
                        .foregroundStyle(Color.vText3)
                        .offset(y: -avatarSize * 0.22)
                    }
                }
                .aspectRatio(ProfileLayout.bannerCropAspect, contentMode: .fit)
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: Radius.panel, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: Radius.panel, style: .continuous))
            }
            .buttonStyle(CardPress())
            .disabled(!editable)
            .accessibilityLabel(viewModel.bannerImage == nil ? "Add banner" : "Change banner")

            Button {
                showAvatarPicker = true
            } label: {
                SignupAvatar(image: viewModel.avatarImage, size: avatarSize, inviting: prompt == .photo)
                    // A ring of the page colour, cut out of the banner.
                    .padding(4)
                    .background(Color.authCanvas, in: Circle())
            }
            .buttonStyle(CardPress())
            .disabled(!editable)
            .accessibilityLabel(viewModel.avatarImage == nil ? "Add profile photo" : "Change profile photo")
            .padding(.top, -(avatarSize / 2 + 4))
        }
        .frame(maxWidth: 440)
        .animation(.smooth(duration: 0.3), value: viewModel.bannerImage == nil)
    }

    // MARK: - Dock (the one question)

    private var dock: some View {
        ZStack(alignment: .bottom) {
            question(prompt)
                .id(prompt)
                .transition(.asymmetric(
                    insertion: .blurFade(y: viewModel.slideForward ? 26 : -26),
                    removal: .blurFade(y: viewModel.slideForward ? -26 : 26)
                ))
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private func question(_ prompt: Prompt) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            switch prompt {
            case .email: emailQuestion
            case .password: passwordQuestion
            case .username: usernameQuestion
            case .location: locationQuestion
            case .collab: collabQuestion
            case .code: codeQuestion
            case .photo: photoQuestion
            case .done: doneQuestion
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // Errors and notices ease in and out instead of popping.
        .animation(.smooth(duration: 0.28), value: viewModel.error)
        .animation(.smooth(duration: 0.28), value: viewModel.existingAccount)
        .animation(.smooth(duration: 0.28), value: viewModel.verifyError)
    }

    /// The step's error and the existing-account notice, just above the label.
    @ViewBuilder
    private var notices: some View {
        if viewModel.existingAccount {
            existingAccountNotice(viewModel)
        } else if let error = viewModel.error {
            Text(error)
                .font(.appFootnote)
                .foregroundStyle(Color.vError)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 4)
                .transition(.blurFade(y: 6))
        }
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .font(.appFootnoteMedium)
            .foregroundStyle(Color.vText3)
            .padding(.leading, 4)
    }

    // ── Email ──

    private var emailQuestion: some View {
        Group {
            notices
            label("Email")
            SignupPromptField(
                text: Binding(get: { viewModel.email }, set: { viewModel.email = $0 }),
                placeholder: "you@example.com",
                keyboard: .emailAddress,
                contentType: .emailAddress,
                canSubmit: viewModel.canContinue,
                busy: viewModel.loading,
                focus: $focus, id: .email
            ) {
                Task { await viewModel.goNext() }
            }
        }
    }

    // ── Password (+ the email path's consent) ──

    private var passwordQuestion: some View {
        Group {
            // EULA gate for the email path — the last question before
            // `handleSignUp` can create the account. Social sign-ins never get
            // here and take the same consent on the collab beat instead.
            termsAgreement(viewModel)
                .padding(.bottom, 6)

            notices

            // The rules as a single line of marks that pop as they pass.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { passwordRules }
                VStack(alignment: .leading, spacing: 6) { passwordRules }
            }
            .padding(.leading, 4)
            .padding(.bottom, 2)

            label("Password")
            SignupPromptField(
                // One field: the reveal toggle replaces retyping it, so the
                // confirm copy simply follows what's typed.
                text: Binding(get: { viewModel.password }, set: {
                    viewModel.password = $0
                    viewModel.confirmPassword = $0
                }),
                placeholder: "8+ characters",
                secure: true,
                contentType: .newPassword,
                canSubmit: viewModel.canContinue,
                busy: viewModel.loading,
                focus: $focus, id: .password
            ) {
                // The account is created after the profile step, so this just
                // moves on.
                Task { await viewModel.goNext() }
            }
        }
    }

    @ViewBuilder
    private var passwordRules: some View {
        ForEach(viewModel.passwordChecks, id: \.label) { rule in
            HStack(spacing: 7) {
                PopMark(isOn: rule.ok, rest: .dot, size: 16)
                Text(rule.label)
                    .font(.appSubheadline)
                    .foregroundStyle(rule.ok ? Color.vText2 : Color.vText3)
                    .fixedSize()
            }
        }
    }

    // ── Username ──

    private var usernameQuestion: some View {
        Group {
            notices
            // A social sign-in arrives here signed in, often with a handle
            // already picked for them — say so.
            if viewModel.mode == .completeProfile {
                Text(viewModel.subtitle(for: 2))
                    .font(.appFootnote)
                    .foregroundStyle(Color.vText2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 4)
                    .padding(.bottom, 6)
            }
            // "Taken" sits at the far end of the label's own line, so it
            // never pushes the field or the profile above it around.
            label("Username")
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .trailing) {
                    if viewModel.usernameStatus == .taken {
                        Text("Already taken")
                            .font(.appFootnoteMedium)
                            .foregroundStyle(Color.vError)
                            .padding(.trailing, 4)
                            .transition(.opacity)
                    }
                }
                .animation(.easeOut(duration: 0.15), value: viewModel.usernameStatus == .taken)
            SignupPromptField(
                text: Binding(get: { viewModel.username }, set: { viewModel.usernameChanged($0) }),
                placeholder: "yourname",
                contentType: .username,
                canSubmit: usernameReady,
                busy: false,
                focus: $focus, id: .username
            ) {
                moveBeat(to: 1)
            } status: {
                // Available / taken pop in like the pickers' check; the spinner
                // shows while it's checking.
                ZStack {
                    if viewModel.usernameStatus == .checking {
                        ProgressView().controlSize(.small).tint(Color.vText3)
                    }
                    PopMark(isOn: viewModel.usernameStatus == .available, rest: .none, size: 20)
                    PopMark(isOn: viewModel.usernameStatus == .taken, mark: .cross, rest: .none,
                            tint: Color.vError, size: 20)
                }
                .frame(width: 22, height: 22)
            }
        }
    }

    private var usernameReady: Bool {
        viewModel.usernameValid && viewModel.usernameStatus != .taken && viewModel.usernameStatus != .checking
    }

    // ── Location ──

    private var locationQuestion: some View {
        Group {
            // Optional, and says so: a Skip pill at the end of the label's
            // line, its right edge flush with the field's (clears anything
            // typed and moves on).
            HStack(alignment: .center) {
                label("Where are you based? · Optional")
                Spacer(minLength: 8)
                Button {
                    viewModel.location = ""
                    locationCompleter.clear()
                    moveBeat(to: 2)
                } label: {
                    Text("Skip")
                        .font(.appCalloutSemibold)
                        .foregroundStyle(Color.vText)
                        .padding(.horizontal, 16)
                        .frame(height: 34)
                        .background(Color.vField, in: Capsule())
                        .contentShape(.capsule)
                }
                .buttonStyle(CardPress())
            }
            SignupPromptField(
                text: Binding(get: { viewModel.location },
                              set: { viewModel.location = $0.singleLined.capped(at: InputLimits.location) }),
                placeholder: "City",
                contentType: .addressCity,
                capitalization: .words,
                canSubmit: true,
                busy: false,
                focus: $focus, id: .location
            ) {
                locationCompleter.clear()
                moveBeat(to: 2)
            }
            .onChange(of: viewModel.location) { _, value in locationCompleter.update(value) }
        }
    }

    /// A city is being typed (the field has focus and text).
    private var typingLocation: Bool {
        prompt == .location && focus == .location && !viewModel.location.isEmpty
    }

    private var showingLocationSuggestions: Bool {
        typingLocation && !locationCompleter.suggestions.isEmpty
    }

    /// City suggestions, in the open space above the question (where the
    /// profile preview sits), bottom-aligned just over the field. In the dock
    /// they grew and shrank it as results came and went, and on a short
    /// screen (or with the AutoFill bar up) that pushed the field itself out
    /// of view. Here the dock never changes height; when room is tight, fewer
    /// rows show instead.
    private var locationSuggestions: some View {
        let all = Array(locationCompleter.suggestions.prefix(3))
        return VStack(spacing: 0) {
            Spacer(minLength: 0)
            ViewThatFits(in: .vertical) {
                suggestionPanel(all)
                suggestionPanel(Array(all.prefix(2)))
                suggestionPanel(Array(all.prefix(1)))
                Color.clear.frame(height: 0)
            }
        }
        // The stage is inset 24pt, the field 20pt — line the panel up with it.
        .padding(.horizontal, -4)
        .padding(.bottom, 4)
    }

    private func suggestionPanel(_ suggestions: [MKLocalSearchCompletion]) -> some View {
        VStack(spacing: 0) {
            ForEach(suggestions, id: \.self) { suggestion in
                Button {
                    viewModel.location = Self.formattedLocation(suggestion).capped(at: InputLimits.location)
                    locationCompleter.clear()
                    moveBeat(to: 2)
                } label: {
                    HStack(spacing: 10) {
                        LucideIcon(.mapPin, .sm).foregroundStyle(Color.vText3)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(suggestion.title)
                                .font(.appCallout).foregroundStyle(Color.vText).lineLimit(1)
                            if !suggestion.subtitle.isEmpty {
                                Text(suggestion.subtitle)
                                    .font(.appFootnote).foregroundStyle(Color.vText3).lineLimit(1)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .contentShape(.rect)
                }
                .buttonStyle(CardPress())
            }
        }
        .padding(.vertical, 4)
        .frame(maxWidth: 440)
        .background(Color.vField, in: RoundedRectangle(cornerRadius: Radius.panel, style: .continuous))
    }

    /// Condenses a completion into "City, Region" (drops the trailing country
    /// when a state/region is present) — same rule as Edit Profile.
    private static func formattedLocation(_ suggestion: MKLocalSearchCompletion) -> String {
        let region = suggestion.subtitle
            .split(separator: ",").first
            .map(String.init)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return region.isEmpty ? suggestion.title : "\(suggestion.title), \(region)"
    }

    // ── Collab opt-in (+ roles, + a social sign-in's consent) ──

    private var collabQuestion: some View {
        Group {
            // Social sign-in never sees the password question, where the email
            // path takes the EULA — so it's collected here, before
            // `create_user` runs.
            if viewModel.mode == .completeProfile {
                termsAgreement(viewModel)
                    .padding(.bottom, 6)
            }

            notices

            if viewModel.openToCollab {
                // Roles belong to the opt-in: they show (and are saved) only
                // once it's on.
                VStack(alignment: .leading, spacing: 8) {
                    Text("Your roles · up to \(ProfileRoles.max), optional")
                        .font(.appFootnoteMedium)
                        .foregroundStyle(Color.vText3)
                        .padding(.leading, 4)
                    RolePicker(selection: Binding(get: { viewModel.tags }, set: { viewModel.tags = $0 }))
                }
                .padding(.bottom, 8)
                .transition(.blurFade(y: 10))
            }

            label("Open to collaboration?")
            Text("Your city and music show on the Collab map so other artists can find you. Change it any time in Settings.")
                .font(.appFootnote)
                .foregroundStyle(Color.vText3)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 4)
                .padding(.bottom, 4)

            HStack(spacing: 10) {
                SecondaryButton("Not now") {
                    withAnimation(.smooth(duration: 0.3)) { viewModel.openToCollab = false }
                    Task { await viewModel.goNext() }
                }
                .buttonStyle(CardPress())
                .disabled(viewModel.loading || !viewModel.canContinue)

                if viewModel.openToCollab {
                    AuthCTA(title: "Continue", isLoading: viewModel.loading, isDisabled: !viewModel.canContinue) {
                        Task { await viewModel.goNext() }
                    }
                } else {
                    AuthCTA(title: "I'm open", isDisabled: viewModel.loading) {
                        withAnimation(.smooth(duration: 0.35)) { viewModel.openToCollab = true }
                    }
                }
            }
        }
        .animation(.smooth(duration: 0.35), value: viewModel.openToCollab)
    }

    // ── Verify email ──

    private var codeQuestion: some View {
        Group {
            // A profile write that failed after the code was accepted (step
            // stays here) reports through `error`, not `verifyError`.
            notices
            if let verifyError = viewModel.verifyError {
                Text(verifyError)
                    .font(.appFootnote)
                    .foregroundStyle(Color.vError)
                    .padding(.leading, 4)
                    .transition(.blurFade(y: 6))
            }

            label("Code sent to \(viewModel.email)")
            AuthCodeField(
                code: Binding(get: { viewModel.otpCode }, set: { viewModel.otpCode = $0 }),
                disabled: viewModel.loading,
                autoFocus: true,
                onEdit: { viewModel.verifyError = nil },
                onFilled: { Task { await viewModel.verifyOtp() } }
            )
            // A short shake when a code is turned down.
            .modifier(Shake(travel: CGFloat(codeShakes)))
            .onChange(of: viewModel.verifyError) { _, error in
                guard error != nil else { return }
                withAnimation(.linear(duration: 0.42)) { codeShakes += 1 }
            }

            // The sixth digit auto-submits; this is the retry when that
            // attempt failed (a network blip leaves the digits in place, and
            // an unchanged code never auto-submits again).
            AuthCTA(
                title: "Verify",
                isLoading: viewModel.loading,
                isDisabled: viewModel.otpCode.count != 6
            ) {
                Task { await viewModel.verifyOtp() }
            }
            .padding(.top, 4)

            HStack {
                AuthResendButton(state: resendState) {
                    Task { await viewModel.resend() }
                }
                .fixedSize()
                Spacer(minLength: 8)
                Button {
                    viewModel.resetToStart()
                } label: {
                    Text("Wrong email?")
                        .font(.appSubheadline)
                        .foregroundStyle(Color.vText3)
                        .underline()
                }
                .buttonStyle(CardPress())
            }
            .padding(.horizontal, 4)
            .padding(.top, 4)
        }
    }

    /// The view model's resend status in the shared button's terms.
    private var resendState: AuthResendButton.ResendState {
        switch viewModel.resendStatus {
        case .idle: .idle
        case .sending: .sending
        case .sent: .sent
        }
    }

    // ── Photo ──

    private var photoQuestion: some View {
        let banners = FeatureFlags.profileBanners
        let picked = viewModel.avatarImage != nil || viewModel.bannerImage != nil
        return Group {
            notices
            label(banners ? "Add a profile photo and banner" : "Add a profile photo")
            Text(banners
                 ? "Tap the circle or the banner above. Both are optional — change them any time from your profile."
                 : "Tap the circle above. It's optional — change it any time from your profile.")
                .font(.appFootnote)
                .foregroundStyle(Color.vText3)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 4)
                .padding(.bottom, 4)

            // One way on, straight into the app: skip while nothing's picked,
            // continue once it is.
            if picked {
                AuthCTA(title: "Continue to App", isLoading: viewModel.loading) {
                    Task { await viewModel.finish() }
                }
            } else {
                SecondaryButton("Skip for now") {
                    Task { await viewModel.finish() }
                }
                .buttonStyle(CardPress())
                .disabled(viewModel.loading)
            }
        }
    }

    // ── Done ──

    private var doneQuestion: some View {
        AuthCTA(title: "Continue to Profile") {
            Task { await viewModel.enterApp() }
        }
    }

    // MARK: - Consent

    /// Age/Terms + Privacy acceptance — SEPARATE checkboxes, each with its
    /// legal link flowing inline with the copy to the row's full width.
    private func termsAgreement(_ viewModel: RegisterViewModel) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            agreementRow(checked: viewModel.agreedToTerms, text: Self.termsString) {
                viewModel.agreedToTerms.toggle()
            }
            agreementRow(checked: viewModel.agreedToPrivacy, text: Self.privacyString) {
                viewModel.agreedToPrivacy.toggle()
            }
        }
        .padding(.horizontal, 4)
        .environment(\.openURL, OpenURLAction { url in
            switch url.absoluteString {
            case "volspire://terms": showTermsDoc = true
            case "volspire://privacy": showPrivacyDoc = true
            default: break
            }
            return .handled
        })
    }

    private func agreementRow(
        checked: Bool, text: AttributedString, toggle: @escaping () -> Void
    ) -> some View {
        // Centre-aligned: the box sits on the row's vertical middle (between
        // the lines when the sentence wraps), not hanging off the first line.
        HStack(alignment: .center, spacing: 11) {
            Button {
                withAnimation(.snappy(duration: 0.15)) { toggle() }
            } label: {
                ZStack {
                    RoundedRectangle(cornerRadius: Radius.tile, style: .continuous)
                        .fill(checked ? Color.vInverse : Color.ink(0.06))
                    RoundedRectangle(cornerRadius: Radius.tile, style: .continuous)
                        .strokeBorder(Color.ink(checked ? 0 : 0.25), lineWidth: 1.5)
                    if checked {
                        LucideIcon(.check, .md).foregroundStyle(Color.vOnInverse)
                    }
                }
                .frame(width: 28, height: 28)
                .padding(.vertical, 2)
                .contentShape(.rect)
            }
            .buttonStyle(CardPress())
            .sensoryFeedback(.selection, trigger: checked)

            Text(text)
                .fixedSize(horizontal: false, vertical: true)
                .tint(Color.vText)
            Spacer(minLength: 0)
        }
    }

    private static var termsString: AttributedString {
        var lead = AttributedString("I'm 13 or older and agree to Volspire's ")
        lead.font = .appFootnote
        lead.foregroundColor = Color.vText2
        var terms = AttributedString("Terms of Service")
        terms.font = .appFootnoteMedium
        terms.link = URL(string: "volspire://terms")
        return lead + terms
    }

    private static var privacyString: AttributedString {
        var lead = AttributedString("I have read and agree to the ")
        lead.font = .appFootnote
        lead.foregroundColor = Color.vText2
        var privacy = AttributedString("Privacy Policy")
        privacy.font = .appFootnoteMedium
        privacy.link = URL(string: "volspire://privacy")
        return lead + privacy
    }

    // MARK: - Helpers

    private func loadImage(_ item: PhotosPickerItem?, assign: @escaping (UIImage) -> Void) {
        guard let item else { return }
        Task {
            if let data = try? await item.loadTransferable(type: Data.self),
               let image = UIImage(data: data)
            {
                assign(image)
            }
        }
    }

    // MARK: - Existing-account notice

    private func existingAccountNotice(_ viewModel: RegisterViewModel) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("An account already exists for \(viewModel.email).")
                .font(.appCalloutRegular)
                .foregroundStyle(Color.vText)
            HStack(spacing: 4) {
                Button {
                    leaveWizard(to: .existingAccount(email: viewModel.email.trimmingCharacters(in: .whitespaces)))
                } label: {
                    Text("Sign in instead")
                        .foregroundStyle(Color.vText)
                        .fontWeight(.medium)
                        .underline()
                }
                .buttonStyle(CardPress())
                Text("or")
                    .foregroundStyle(Color.vText3)
                Button {
                    viewModel.resetToStart()
                } label: {
                    Text("use a different email")
                        .foregroundStyle(Color.vText)
                        .fontWeight(.medium)
                        .underline()
                }
                .buttonStyle(CardPress())
            }
            .font(.appFootnote)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.vCard, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
    }
}

// MARK: - Pieces

/// The single answer field: a pill on the field fill, with the round ink "go"
/// button inside its trailing end (grey until the answer is valid, a spinner
/// while it's being checked). Return submits too.
private struct SignupPromptField<Status: View>: View {
    @Binding var text: String
    let placeholder: String
    var secure = false
    var keyboard: UIKeyboardType = .default
    var contentType: UITextContentType?
    var capitalization: TextInputAutocapitalization = .never
    let canSubmit: Bool
    let busy: Bool
    let focus: FocusState<RegisterScreen.Prompt?>.Binding
    let id: RegisterScreen.Prompt
    let onSubmit: () -> Void
    @ViewBuilder var status: Status

    @State private var revealed = false

    var body: some View {
        HStack(spacing: 10) {
            Group {
                if secure, !revealed {
                    SecureField("", text: $text, prompt: Text(placeholder).foregroundStyle(Color.vText4))
                } else {
                    TextField("", text: $text, prompt: Text(placeholder).foregroundStyle(Color.vText4))
                }
            }
            .font(.appBody)
            .foregroundStyle(Color.vText)
            .tint(Color.vText)
            .keyboardType(keyboard)
            .textContentType(contentType)
            .textInputAutocapitalization(capitalization)
            .autocorrectionDisabled()
            .focused(focus, equals: id)
            // Claims the keyboard once on screen (see RegisterScreen.focusPrompt);
            // the email page never does — it opens with the keyboard down.
            .task {
                guard id != .email else { return }
                try? await Task.sleep(for: .milliseconds(30))
                focus.wrappedValue = id
                // On the screen's very first appearance a focus set mid-entrance
                // can be dropped; try once more, only if nothing took it.
                try? await Task.sleep(for: .milliseconds(450))
                if focus.wrappedValue == nil { focus.wrappedValue = id }
            }
            .submitLabel(.next)
            .onSubmit { if canSubmit, !busy { onSubmit() } }

            status

            if secure {
                Button {
                    revealed.toggle()
                    focus.wrappedValue = id
                } label: {
                    LucideIcon(revealed ? .eyeOff : .eye, .lg)
                        .foregroundStyle(Color.vText3)
                        .frame(width: 34, height: 34)
                        .minimumHitArea(for: 34)
                }
                .buttonStyle(CardPress())
                .accessibilityLabel(revealed ? "Hide password" : "Show password")
            }

            Button {
                if canSubmit, !busy { onSubmit() }
            } label: {
                ZStack {
                    Circle().fill(canSubmit ? Color.vInverse : Color.ink(0.12))
                    if busy {
                        ProgressView().controlSize(.small).tint(Color.vOnInverse)
                    } else {
                        LucideIcon(.arrowRight, .md)
                            .foregroundStyle(canSubmit ? Color.vOnInverse : Color.vText3)
                    }
                }
                .frame(width: 38, height: 38)
                .contentShape(.circle)
            }
            .buttonStyle(CardPress())
            .disabled(!canSubmit || busy)
            .accessibilityLabel("Continue")
            .animation(.smooth(duration: 0.2), value: canSubmit)
        }
        .padding(.leading, 18)
        .padding(.trailing, 7)
        .frame(height: 52)
        .background(
            focus.wrappedValue == id ? Color.vFieldFocus : Color.vField,
            in: Capsule()
        )
        .animation(.easeInOut(duration: 0.15), value: focus.wrappedValue == id)
    }
}

extension SignupPromptField where Status == EmptyView {
    init(
        text: Binding<String>, placeholder: String, secure: Bool = false,
        keyboard: UIKeyboardType = .default, contentType: UITextContentType? = nil,
        capitalization: TextInputAutocapitalization = .never,
        canSubmit: Bool, busy: Bool,
        focus: FocusState<RegisterScreen.Prompt?>.Binding, id: RegisterScreen.Prompt,
        onSubmit: @escaping () -> Void
    ) {
        self.init(
            text: text, placeholder: placeholder, secure: secure, keyboard: keyboard,
            contentType: contentType, capitalization: capitalization,
            canSubmit: canSubmit, busy: busy, focus: focus, id: id,
            onSubmit: onSubmit, status: { EmptyView() }
        )
    }
}

/// The profile circle: the field fill with a small "+" badge until a photo
/// lands in it. `inviting` (the photo beat) adds a slow breathing ring so the
/// circle reads as the thing to tap.
private struct SignupAvatar: View {
    let image: UIImage?
    let size: CGFloat
    let inviting: Bool

    @State private var breathe = false

    var body: some View {
        ZStack {
            Circle().fill(Color.vField)
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .transition(.blurFade(y: 0, scale: 1.15))
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .background {
            if inviting, image == nil {
                Circle()
                    .stroke(Color.ink(0.10), lineWidth: 1.5)
                    .scaleEffect(breathe ? 1.16 : 1.0)
                    .opacity(breathe ? 0 : 1)
                    .animation(.easeOut(duration: 1.6).repeatForever(autoreverses: false), value: breathe)
                    .onAppear { breathe = true }
                    .onDisappear { breathe = false }
            }
        }
        .overlay(alignment: .bottomTrailing) {
            ZStack {
                Circle().fill(Color.authCanvas)
                Circle().fill(Color.vField).padding(2.5)
                LucideIcon(image == nil ? .plus : .camera, .xs)
                    .foregroundStyle(Color.vText2)
            }
            .frame(width: size * 0.26, height: size * 0.26)
            .offset(x: -size * 0.02, y: -size * 0.02)
        }
    }
}

#Preview {
    @Previewable @State var dependencies = Dependencies.stub
    ZStack {
        AuthCanvas()
        RegisterScreen(
            viewModel: RegisterViewModel(
                authManager: dependencies.authManager,
                supabaseService: dependencies.supabaseService
            ),
            onExit: { _ in }
        )
    }
    .environment(dependencies)
}

/// Side-to-side shake, played by animating `travel` up by one.
private struct Shake: GeometryEffect {
    var travel: CGFloat
    var animatableData: CGFloat {
        get { travel }
        set { travel = newValue }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        // Three swings, easing out as they go.
        let t = travel - floor(travel)
        let swing = sin(t * .pi * 6) * 9 * (1 - t)
        return ProjectionTransform(CGAffineTransform(translationX: swing, y: 0))
    }
}

/// A soft tap as each question arrives; a buzz when something's turned down
/// (a wrong code, a failed step).
private struct SignupHaptics: ViewModifier {
    let prompt: RegisterScreen.Prompt
    let verifyError: String?
    let error: String?

    func body(content: Content) -> some View {
        content
            .sensoryFeedback(.impact(weight: .light, intensity: 0.6), trigger: prompt)
            .sensoryFeedback(trigger: verifyError) { _, new in new == nil ? nil : .error }
            .sensoryFeedback(trigger: error) { _, new in new == nil ? nil : .error }
    }
}
