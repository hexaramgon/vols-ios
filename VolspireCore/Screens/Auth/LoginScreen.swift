//
//  LoginScreen.swift
//  Volspire
//
//  The whole unauthenticated stack, over one flat app-base canvas: the welcome
//  landing is the root, with sign-in, register and password-reset pushed from
//  it. The sign-in form itself is v2 — left-aligned wordmark + heading, one
//  grouped email/password card with the gradient CTA beneath, providers under a
//  quiet "or continue with", and the create-account link at the bottom.
//

import AuthenticationServices
import DesignSystem
import Services
import SwiftUI

struct LoginScreen: View {
    /// Sign-in and register open OVER the welcome landing (a fade-and-lift
    /// this screen runs itself, `accountOpen`) rather than being pushed onto a
    /// stack with the welcome as its root. A push either slid (abrupt off
    /// the blue welcome) or, as a zoom, brought the system's swipe-down
    /// dismissal with it — which SwiftUI can't switch off, and which threw the
    /// whole onboarding away mid-sign-up. Over the welcome there's no system
    /// gesture at all; the pages' own chevron and edge swipe are the way back.
    ///
    /// Inside, sign-in and register are one place showing whichever `page` is
    /// current; their "Sign in" / "Create account" links crossfade between
    /// them. The account screen has its own stack for what's pushed from it
    /// (password reset).
    private enum Route: Hashable { case forgot }

    /// The page inside `.account`. `visit` gives register a fresh wizard (and
    /// view model) each time it's switched to. Carried in the value, not read
    /// from `@State`, because the destination's builder is captured.
    fileprivate enum AccountPage: Hashable {
        case signIn(existingEmail: String?)
        case register(visit: Int)
    }

    @Environment(Dependencies.self) var dependencies
    @State private var email = ""
    @State private var password = ""
    @State private var isLoading = false
    @State private var path: [Route] = []
    @State private var accountOpen = false
    @State private var page: AccountPage = .register(visit: 0)
    /// Counts trips to register, so each gets a fresh wizard.
    @State private var registerVisits = 0
    /// Flips true after a failed email sign-in — only then does the
    /// "Forgot password?" link appear.
    @State private var loginFailed = false

    private var authManager: AuthManager {
        dependencies.authManager
    }

    var body: some View {
        ZStack {
            // Moves its own pieces out of the way (print off to the left,
            // lockup and buttons down, its blue easing to the page colour in
            // light) — never scaled as a whole, which resized the print.
            BangWelcomeScreen(
                onCreateAccount: startRegister,
                onSignIn: { startSignIn() },
                departed: accountOpen
            )

            if accountOpen {
                NavigationStack(path: $path) {
                    AccountPages(page: $page) { page in accountPage(page) }
                        .navigationDestination(for: Route.self, destination: destination)
                }
                // No page arrives: it has no background of its own, so the
                // welcome's field carries straight through while the welcome's
                // pieces move out and these pieces drift in (`AccountPages`).
                // On the way back they drift off to the right.
                .transition(.asymmetric(
                    insertion: .identity,
                    removal: .opacity.combined(with: .offset(x: 56))
                ))
                .zIndex(1)
            }
        }
        .background(AuthCanvas())
    }

    @ViewBuilder
    private func destination(_ route: Route) -> some View {
        switch route {
        case .forgot:
            ForgotPasswordFlow(initialEmail: email) {
                authManager.setError(nil)
                pop()
            }
            .authNavigationChrome(allowsSystemBack: false)
        }
    }

    @ViewBuilder
    private func accountPage(_ page: AccountPage) -> some View {
        switch page {
        case let .signIn(existingEmail):
            loginForm(existingEmail: existingEmail)
                .authNavigationChrome()
        case .register:
            // Built right here rather than hoisted into `@State` and read back:
            // this builder is captured, so it can run before an assignment made
            // in the same update lands, and an optional read as nil rendered a
            // blank screen. RegisterScreen keeps it in its own `@State`, and the
            // page's `visit` (its identity) gives each switch here a fresh one.
            //
            // The wizard owns its own step-back, so the system pop is off; it
            // exits the stack explicitly through `onExit`.
            RegisterScreen(
                viewModel: RegisterViewModel(
                    authManager: authManager,
                    supabaseService: dependencies.supabaseService
                )
            ) { exit in
                switch exit {
                case .back: pop()
                case .signIn: startSignIn()
                case let .existingAccount(email): startSignIn(prefill: email)
                }
            }
            .authNavigationChrome(allowsSystemBack: false)
        }
    }

    /// Back one level: out of password reset, else off the account screen
    /// to the welcome landing.
    ///
    /// Leaving with the keyboard up (sign-up's email page focuses on open)
    /// puts the keyboard away first and fades the page once it's down —
    /// doing both at once had the keyboard dropping through the fade.
    private func pop() {
        if !path.isEmpty {
            path.removeLast()
        } else if accountOpen {
            // Nil target = the first responder; true if a field had focus.
            let keyboardWasUp = UIApplication.shared.sendAction(
                #selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil
            )
            Task { @MainActor in
                if keyboardWasUp { try? await Task.sleep(for: .milliseconds(280)) }
                withAnimation(Self.slide) { accountOpen = false }
            }
        }
    }

    /// Opens the wizard on fresh state each visit. From the welcome screen it
    /// brings the account screen up; from sign-in it switches the page in
    /// place — the two forms never stack, and back always returns to the
    /// welcome landing.
    private func startRegister() {
        authManager.setError(nil)
        registerVisits += 1
        show(.register(visit: registerVisits))
    }

    /// Same contract for sign-in: a fresh page (fields cleared — they live on
    /// this stack host, so they'd otherwise survive a round-trip through
    /// register). `prefill`: sign-up found an existing account for this email.
    private func startSignIn(prefill: String? = nil) {
        authManager.setError(nil)
        email = prefill ?? ""
        password = ""
        loginFailed = false
        show(.signIn(existingEmail: prefill))
    }

    /// The one curve for the account page's slide and the welcome's parallax.
    private static let slide = Animation.spring(response: 0.5, dampingFraction: 0.92)

    private func show(_ next: AccountPage) {
        if accountOpen {
            // Already on the account screen: crossfade to the other page.
            path = []
            withAnimation(.smooth(duration: 0.35)) { page = next }
        } else {
            page = next
            withAnimation(Self.slide) { accountOpen = true }
        }
    }

    /// The sign-in page. Its own view (fed live bindings) rather than a
    /// builder on this struct: the navigation destination closure is captured,
    /// so a form built here read stale state — Sign In stayed disabled after
    /// typing the password on the prefilled "Welcome back" page.
    private func loginForm(existingEmail: String?) -> some View {
        SignInForm(
            email: $email,
            password: $password,
            isLoading: $isLoading,
            loginFailed: $loginFailed,
            existingEmail: existingEmail,
            onBack: pop,
            onForgot: {
                authManager.setError(nil)
                path.append(.forgot)
            },
            onRegister: startRegister,
            onSwipeBack: {
                if path.isEmpty { pop() }
            }
        )
    }
}

// MARK: - Sign-in form

/// Sign-in runs through the wizards' own `AuthStepPage`, so its heading,
/// spacing and scroll behaviour are register's by construction rather than
/// by hand-matched numbers. The wordmark is gone — the welcome screen one
/// push back already carries the brand, and register never had one.
private struct SignInForm: View {
    @Environment(Dependencies.self) private var dependencies

    @Binding var email: String
    @Binding var password: String
    @Binding var isLoading: Bool
    /// Flips true after a failed email sign-in — only then does the
    /// "Forgot password?" link appear.
    @Binding var loginFailed: Bool
    /// Sent here by sign-up because this email already has an account — the
    /// form says so ("Welcome back") and the cursor starts in the password
    /// field, since the email is filled in.
    let existingEmail: String?
    let onBack: () -> Void
    let onForgot: () -> Void
    let onRegister: () -> Void
    let onSwipeBack: () -> Void

    private var authManager: AuthManager { dependencies.authManager }

    private var canSubmit: Bool {
        !email.trimmingCharacters(in: .whitespaces).isEmpty && !password.isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            // Same chevron the wizards use — sign-in is pushed from the landing
            // now, so it needs the way back out.
            AuthWizardBackBar(disabled: isLoading, onBack: onBack)

            AuthStepPage(
                title: "Welcome back",
                // Just the title — except when sign-up sent you here, where
                // the one line explains why you're on sign-in at all.
                subtitle: existingEmail.map { "You already have an account with \($0). Enter your password to sign in." }
                    ?? "",
                error: authManager.errorMessage
            ) {
                VStack(alignment: .leading, spacing: 0) {
                    AuthFieldGroup {
                        AuthRow(
                            icon: .mail,
                            placeholder: "Email address",
                            text: $email,
                            keyboard: .emailAddress,
                            contentType: .emailAddress
                        )
                        AuthRowDivider()
                        AuthSecureRow(placeholder: "Password", text: $password, autoFocus: existingEmail != nil)
                    }

                    // Appears only once a sign-in attempt has failed.
                    if loginFailed {
                        Button {
                            onForgot()
                        } label: {
                            Text("Forgot password?")
                                .font(.appFootnote)
                                .foregroundStyle(Color.vText3)
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .padding(.top, 12)
                        .transition(.opacity)
                    }
                }
            } footer: {
                AuthCTA(
                    title: "Sign In",
                    isLoading: isLoading,
                    isDisabled: !canSubmit
                ) {
                    Task {
                        isLoading = true
                        await authManager.signInWithEmail(email: email, password: password)
                        if authManager.errorMessage != nil {
                            withAnimation(.easeInOut(duration: 0.25)) { loginFailed = true }
                        }
                        isLoading = false
                    }
                }
                .padding(.top, 24)

                AuthOrDivider()
                    .padding(.vertical, 24)

                VStack(spacing: 10) {
                    AppleAuthButton(label: "Continue with Apple") { credential, nonce in
                        Task {
                            isLoading = true
                            await authManager.signInWithApple(credential: credential, nonce: nonce)
                            isLoading = false
                        }
                    } onError: { error in
                        authManager.setError(from: error)
                    }

                    GoogleAuthButton(label: "Continue with Google", isLoading: isLoading) {
                        Task {
                            isLoading = true
                            await authManager.signInWithGoogle()
                            isLoading = false
                        }
                    }
                }
                // One sign-in at a time — a second one racing the first would
                // decide the account by whichever finishes last.
                .disabled(isLoading)

                AuthBottomLink(prompt: "New to Volspire?", action: "Create account", onTap: onRegister)
                    .padding(.top, 8)
            }
        }
        // Load-bearing, not a fallback: measured on iOS 26, hiding the navigation
        // bar also disables the system's interactive pop, so this gesture is the
        // only back swipe sign-in has. Restoring the real finger-tracking pop
        // means letting the bar render, which puts a system back button above
        // our own chevron — see `authNavigationChrome`.
        //
        // The `path.last` check keeps it a no-op if a future iOS revives the
        // system gesture; sign-in only ever sits at depth 1, so even both firing
        // together can't pop past the landing.
        .authSwipeBack(isEnabled: !isLoading, action: onSwipeBack)
    }
}

// MARK: - Forgot password (email → code → new password)

/// In-app reset flow: Supabase emails a 6-digit recovery code; verifying it
/// signs the user in (session held, like the register wizard), then the new
/// password is saved and the session is revealed — landing them in the app.
private struct ForgotPasswordFlow: View {
    @Environment(Dependencies.self) private var dependencies

    let initialEmail: String
    let onClose: () -> Void

    @State private var step = 0
    @State private var forward = true
    @State private var email = ""
    @State private var code = ""
    @State private var newPassword = ""
    @State private var confirmPassword = ""
    @State private var isLoading = false
    @State private var resendState: AuthResendButton.ResendState = .idle

    private var authManager: AuthManager { dependencies.authManager }

    private var passwordsOK: Bool {
        newPassword.count >= 8 && newPassword == confirmPassword
    }

    /// Back on the new-password step cancels the reset: it signs out of the
    /// recovery session (otherwise a failing save left no way out, and
    /// killing the app logged in with the password unchanged).
    private var canGoBack: Bool { true }

    var body: some View {
        VStack(spacing: 0) {
            AuthWizardBackBar(canGoBack: canGoBack, disabled: isLoading, onBack: goBack)

            ZStack {
                Group {
                    switch step {
                    case 0: emailStep
                    case 1: codeStep
                    default: passwordStep
                    }
                }
                .transition(.push(from: forward ? .trailing : .leading))
            }
        }
        .background(AuthCanvas())
        .authSwipeBack(isEnabled: canGoBack && !isLoading, action: goBack)
        .onAppear { email = initialEmail }
    }

    private func goBack() {
        if step == 0 {
            onClose()
        } else if step == 2 {
            Task {
                isLoading = true
                await authManager.signOut()
                authManager.holdSessionForOnboarding = false
                isLoading = false
                onClose()
            }
        } else {
            go(to: 0)
        }
    }

    private func go(to newStep: Int) {
        forward = newStep > step
        withAnimation(.smooth(duration: 0.35)) { step = newStep }
    }

    private func page(_ title: String, _ subtitle: String, @ViewBuilder content: () -> some View) -> some View {
        AuthStepPage(title: title, subtitle: subtitle, error: authManager.errorMessage) {
            content()
        }
    }

    // Step 0: email
    private var emailStep: some View {
        page("Reset password", "We'll email you a 6-digit code.") {
            VStack(spacing: 24) {
                AuthFieldGroup {
                    AuthRow(
                        icon: .mail,
                        placeholder: "Email address",
                        text: $email,
                        keyboard: .emailAddress,
                        contentType: .emailAddress
                    )
                }

                AuthCTA(
                    title: "Send Code",
                    isLoading: isLoading,
                    isDisabled: email.trimmingCharacters(in: .whitespaces).isEmpty
                ) {
                    Task {
                        isLoading = true
                        if await authManager.sendPasswordReset(email: email) {
                            code = ""
                            go(to: 1)
                        }
                        isLoading = false
                    }
                }
            }
        }
    }

    // Step 1: code
    private var codeStep: some View {
        page("Enter the code", "We sent a 6-digit code to \(email).") {
            VStack(spacing: 24) {
                AuthCodeField(
                    code: $code,
                    disabled: isLoading,
                    onFilled: { Task { await verify() } }
                )

                AuthCTA(
                    title: "Verify",
                    isLoading: isLoading,
                    isDisabled: code.count != 6
                ) {
                    Task { await verify() }
                }

                AuthResendButton(state: resendState) {
                    Task {
                        resendState = .sending
                        // A failure shows through `authManager.errorMessage`.
                        guard await authManager.sendPasswordReset(email: email) else {
                            resendState = .idle
                            return
                        }
                        resendState = .sent
                        // Another one can be asked for after a minute.
                        try? await Task.sleep(for: .seconds(60))
                        resendState = .idle
                    }
                }
            }
        }
    }

    private func verify() async {
        guard !isLoading, code.count == 6 else { return }
        isLoading = true
        // Verifying signs the user in — hold the session so the auth UI stays
        // until the new password is saved.
        authManager.holdSessionForOnboarding = true
        if await authManager.verifyRecoveryCode(email: email, code: code) {
            go(to: 2)
        } else {
            authManager.holdSessionForOnboarding = false
        }
        isLoading = false
    }

    // Step 2: new password
    private var passwordStep: some View {
        page("New password", "Use at least 8 characters.") {
            VStack(alignment: .leading, spacing: 24) {
                AuthFieldGroup {
                    AuthSecureRow(placeholder: "New password", text: $newPassword, contentType: .newPassword)
                    AuthRowDivider()
                    AuthSecureRow(placeholder: "Confirm password", text: $confirmPassword, contentType: .newPassword)
                }

                if !confirmPassword.isEmpty, newPassword != confirmPassword {
                    AuthPasswordMismatchLabel()
                }

                AuthCTA(
                    title: "Update Password",
                    isLoading: isLoading,
                    isDisabled: !passwordsOK
                ) {
                    Task {
                        isLoading = true
                        if await authManager.updatePassword(newPassword) {
                            // Reveal the held session — lands them in the app.
                            await authManager.finishOnboarding()
                        }
                        isLoading = false
                    }
                }
            }
        }
    }
}

#Preview {
    @Previewable @State var dependencies = Dependencies.stub
    LoginScreen()
        .environment(dependencies)
}

// MARK: - Account pages

/// Sign-in and register in one place: the current page, crossfading (with
/// a hair of scale) when the links between them switch it. Transparent, over
/// the welcome's field; on first appearance it cues its pieces to arrive.
private struct AccountPages<Content: View>: View {
    @Binding var page: LoginScreen.AccountPage
    @ViewBuilder var content: (LoginScreen.AccountPage) -> Content

    @State private var arrived = false

    var body: some View {
        ZStack {
            content(page)
                .id(page)
                .transition(.opacity.combined(with: .scale(scale: 0.985)))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.authArrived, arrived)
        .containerBackground(.clear, for: .navigation)
        .onAppear { arrived = true }
    }
}
