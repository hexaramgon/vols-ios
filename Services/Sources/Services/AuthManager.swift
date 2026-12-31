//
//  AuthManager.swift
//  Services
//
//

import AuthenticationServices
import Foundation
import GoogleSignIn
import Observation
import SharedUtilities
import Supabase
import UIKit

@MainActor
@Observable
public final class AuthManager {
    public enum AuthState: Equatable {
        case loading
        case authenticated(userId: String)
        /// A valid session whose auth user owns no profile row. Signing in with
        /// Google/Apple mints the `auth.users` row on the spot, so this is where
        /// a first-time social sign-in lands — the app stays shut until the
        /// profile step runs `create_user`.
        case needsProfile(userId: String)
        case unauthenticated
    }

    public enum SignUpOutcome: Equatable {
        /// Confirm-email is off — a session arrived immediately.
        case session
        /// Confirm-email is on — the user must enter the emailed code.
        case needsVerification
        /// Anti-enumeration: a confirmed account already exists for this
        /// email (Supabase returns a fabricated user with no identities).
        case existingAccount
    }

    /// What a social provider told us about the person signing in, captured at
    /// the moment of sign-in. Apple hands the name over exactly once — on the
    /// first authorization — so it can never be fetched again later; the profile
    /// step reads this instead of asking the user to type a name Apple already
    /// provided (App Store guideline 4).
    public struct SocialIdentity: Equatable, Sendable {
        public let fullName: String?
        public let email: String?

        public init(fullName: String?, email: String?) {
            self.fullName = fullName
            self.email = email
        }
    }

    public private(set) var state: AuthState = .loading
    public private(set) var errorMessage: String?

    /// Set by the most recent Apple/Google sign-in, consumed by the
    /// complete-profile step. Cleared on sign-out so one account's name can
    /// never seed the next one's profile.
    public private(set) var pendingSocialIdentity: SocialIdentity?

    /// While the register wizard runs its post-auth steps (verify → profile →
    /// photos), the signedIn event must not flip the app into the main UI.
    /// `finishOnboarding()` releases the hold and reveals the session.
    public var holdSessionForOnboarding = false

    /// Runs just before a session that wasn't already open becomes
    /// `.authenticated` — the app's chance to drop any per-user in-memory state
    /// a late response from the PREVIOUS account wrote after sign-out's reset.
    /// The response cache is cleared here too, before the flip.
    public var willOpenAccount: (() -> Void)?

    public func setError(_ message: String?) {
        errorMessage = message
    }

    /// Sets a user-facing error from a raw error, routing it through `friendly` so
    /// SDK / internal detail never reaches the UI.
    public func setError(from error: Error) {
        errorMessage = friendly(error)
    }

    /// Translates raw Supabase auth errors into actionable, human copy.
    /// Anything unrecognised gets generic copy — SDK text is never shown.
    private func friendly(_ error: Error) -> String {
        if SupabaseError.isConnectionError(error) { return SupabaseError.offlineMessage }
        let raw = error.localizedDescription
        let lower = raw.lowercased()
        if lower.contains("invalid login credentials") {
            return "That email and password don't match. Double-check and try again."
        }
        if lower.contains("email not confirmed") {
            return "This email hasn't been verified yet — check your inbox for the code we sent."
        }
        if lower.contains("error sending") {
            return "We couldn't send the verification email just now. Wait a moment and try again."
        }
        if lower.contains("only request this after") {
            return "We just sent you a code — check your inbox, or wait a few seconds before asking for another."
        }
        if lower.contains("email rate limit") {
            return "We can't send emails right now. Try again in a little while."
        }
        if lower.contains("rate limit") || lower.contains("once every") || lower.contains("too many") {
            return "Too many attempts — give it a minute and try again."
        }
        // Supabase answers a mistyped code and an old one the same way.
        if lower.contains("expired") {
            return "That code is wrong or has expired. Check it, or request a new one."
        }
        // Leaked-password protection (Auth → Attack Protection): "Password is
        // known to be weak and easy to guess…". Same copy as the web app.
        if lower.contains("known to be weak") || lower.contains("pwned") {
            return "This password has appeared in a data breach. Choose a different one."
        }
        if lower.contains("weak password") || lower.contains("password should") {
            return "That password is too weak — try a longer one with a mix of characters."
        }
        if lower.contains("already registered") || lower.contains("already exists") {
            return "An account with this email already exists — try signing in."
        }
        debugLog("[AuthManager] unmapped auth error: \(raw)")
        return "Something went wrong. Please try again."
    }

    private let client: SupabaseClient
    private let service: SupabaseService

    public init(client: SupabaseClient = supabaseClient) {
        self.client = client
        self.service = SupabaseService(client: client)
    }

    // MARK: - Session Lifecycle

    /// Check for existing session on app launch.
    ///
    /// Offline-first (industry standard): trust the *locally stored* session —
    /// even if its access token has expired — and let the SDK refresh it in the
    /// background when the network allows. (`client.auth.session` instead
    /// refreshes over the network when the token is stale, so launching offline
    /// used to throw and spuriously sign the user out.) A genuinely revoked
    /// session still signs out via the `.signedOut` auth event when a refresh
    /// is rejected by the server.
    public func restoreSession() async {
        if let session = client.auth.currentSession {
            // Open from the stored session immediately, then confirm the
            // profile in the background: blocking the splash on a round-trip
            // would undo the offline-first launch this method exists to protect.
            // A definitive answer still demotes (or signs out) a moment later.
            state = .authenticated(userId: session.lowercasedUserId)
            Task { await resolve(session) }
        } else {
            state = .unauthenticated
        }
    }

    /// The one place `state` flips out of `.unauthenticated` — the id is
    /// normalized to DB casing (see `Session.lowercasedUserId`), and the app
    /// only opens for a session that actually owns a profile row.
    ///
    /// A session alone never meant an account exists: nothing server-side
    /// creates `public.users`, so a first-time "Continue with Google" used to
    /// land straight in the app with no profile, where every write failed a
    /// foreign key (analytics, push tokens, uploading a track).
    private func resolve(_ session: Session) async {
        let userId = session.lowercasedUserId
        // A sign-in resolves explicitly AND fires `.signedIn` — both share
        // one `get_account_status` round-trip instead of running it twice.
        if let inFlight = resolving, inFlight.userId == userId {
            return await inFlight.task.value
        }
        let token = UUID()
        let task = Task { await applyAccountStatus(userId: userId) }
        resolving = (token, userId, task)
        await task.value
        if resolving?.token == token { resolving = nil }
    }

    /// The in-flight `resolve`, shared by concurrent callers for the same user.
    private var resolving: (token: UUID, userId: String, task: Task<Void, Never>)?

    /// Already resolved for this session's user — a late `.signedIn` event
    /// after an explicit sign-in finished needs no second status check.
    private func isResolved(_ session: Session) -> Bool {
        let userId = session.lowercasedUserId
        return state == .authenticated(userId: userId) || state == .needsProfile(userId: userId)
    }

    /// Still signed in as `userId`. The checks below take a network
    /// round-trip, and the user can sign out in the meantime.
    private func isCurrentSession(_ userId: String) -> Bool {
        client.auth.currentSession?.lowercasedUserId == userId
    }

    private func applyAccountStatus(userId: String) async {
        let status = await accountStatus()
        // Signed out (or switched account) while this ran: the answer is about
        // a session that's gone, and must not open the app again.
        guard isCurrentSession(userId) else { return }
        switch status {
        case .active:
            if state != .authenticated(userId: userId) {
                await APICache.shared.clear()
                guard isCurrentSession(userId) else { return }
                willOpenAccount?()
            }
            state = .authenticated(userId: userId)
        case .missing:
            state = .needsProfile(userId: userId)
        case .deleted:
            // Tombstoned from another device while this one still held a
            // session — there's no profile left to finish, so end it.
            await signOut()
            errorMessage = "This account has been deleted."
        }
    }

    /// Fails OPEN: only a definitive answer from the server gates the app, so a
    /// flaky network can never strand a real user on the onboarding step.
    private func accountStatus() async -> AccountStatus {
        do {
            return try await service.accountStatus()
        } catch {
            debugLog("[AuthManager] account status check failed, allowing entry: \(error)")
            return .active
        }
    }

    /// Listen for auth state changes
    public func listenForAuthChanges() async {
        for await (event, session) in client.auth.authStateChanges {
            switch event {
            case .signedIn:
                if let session, !holdSessionForOnboarding, !isResolved(session) {
                    await resolve(session)
                }
            case .signedOut:
                // Covers server-driven sign-outs (revoked/rejected refresh)
                // as well as explicit ones — always drop per-user API caches.
                closeSession()
                Task { await APICache.shared.clear() }
            default:
                break
            }
        }
    }

    // MARK: - Email & Password

    /// Signs up with email/password, stashing the chosen username/location/tags
    /// in the auth metadata (mirrors the web register flow, so the web's
    /// /auth/callback can also auto-create the profile from them).
    /// Returns nil on failure with `errorMessage` set.
    public func signUpWithEmail(
        email: String,
        password: String,
        username: String,
        location: String?,
        tags: [String]
    ) async -> SignUpOutcome? {
        errorMessage = nil
        do {
            let metadata: [String: AnyJSON] = [
                "pending_username": .string(username),
                "pending_location": location.map { .string($0) } ?? .null,
                "pending_tags": tags.isEmpty ? .null : .array(tags.map { .string($0) }),
            ]
            let response = try await client.auth.signUp(email: email, password: password, data: metadata)
            if let identities = response.user.identities, identities.isEmpty {
                return .existingAccount
            }
            return response.session == nil ? .needsVerification : .session
        } catch {
            // Signing up an email that was signed up moments ago (a retry, a
            // double tap, coming back to it) asks for another code inside the
            // one-a-minute window, and Supabase turns it down: "you can only
            // request this after N seconds". Nothing's wrong — the account
            // exists and its code is already in the inbox — so go to the code.
            if Self.isRecentCodeCooldown(error) { return .needsVerification }
            errorMessage = friendly(error)
            return nil
        }
    }

    /// The per-address cooldown on code emails (a code went out under a
    /// minute ago) — as opposed to the project-wide email limit, where no
    /// email went out at all.
    private static func isRecentCodeCooldown(_ error: Error) -> Bool {
        guard let authError = error as? AuthError, authError.errorCode == .overEmailSendRateLimit else { return false }
        return authError.localizedDescription.lowercased().contains("only request this after")
    }

    /// Verifies the 6-digit signup code. The session stays held for the
    /// remaining onboarding steps when `holdSessionForOnboarding` is on.
    public func verifySignupCode(email: String, code: String) async -> Bool {
        errorMessage = nil
        do {
            let response = try await client.auth.verifyOTP(email: email, token: code, type: .signup)
            return response.session != nil
        } catch {
            errorMessage = friendly(error)
            return false
        }
    }

    public func resendSignupCode(email: String) async -> Bool {
        do {
            try await client.auth.resend(email: email, type: .signup)
            return true
        } catch {
            errorMessage = friendly(error)
            return false
        }
    }

    /// The current session's user id, even while the session is held for
    /// onboarding (when `state` hasn't flipped to authenticated yet).
    public func sessionUserId() async -> String? {
        (try? await client.auth.session)?.lowercasedUserId
    }

    /// Ends the register wizard — releases the hold and reveals the session
    /// (no-op when there is no session). Bailing out of the wizard early lands
    /// on `.needsProfile`, not in the app: the profile row is what counts.
    public func finishOnboarding() async {
        holdSessionForOnboarding = false
        if let session = try? await client.auth.session {
            await resolve(session)
        }
    }

    public func signInWithEmail(email: String, password: String) async {
        errorMessage = nil
        do {
            let session = try await client.auth.signIn(email: email, password: password)
            await resolve(session)
        } catch {
            errorMessage = friendly(error)
        }
    }

    // MARK: - Password reset (recovery)

    /// Emails a 6-digit recovery code (the "Reset Password" template must
    /// include `{{ .Token }}`, like the signup one). Also used to resend.
    public func sendPasswordReset(email: String) async -> Bool {
        errorMessage = nil
        do {
            try await client.auth.resetPasswordForEmail(email)
            return true
        } catch {
            errorMessage = friendly(error)
            return false
        }
    }

    /// Verifies the recovery code — this signs the user in, so callers set
    /// `holdSessionForOnboarding` first (same as the register wizard) so the
    /// auth UI isn't yanked away before the new password is saved.
    public func verifyRecoveryCode(email: String, code: String) async -> Bool {
        errorMessage = nil
        do {
            let response = try await client.auth.verifyOTP(email: email, token: code, type: .recovery)
            return response.session != nil
        } catch {
            errorMessage = friendly(error)
            return false
        }
    }

    /// Saves a new password for the current (recovery) session.
    public func updatePassword(_ newPassword: String) async -> Bool {
        errorMessage = nil
        do {
            try await client.auth.update(user: UserAttributes(password: newPassword))
            return true
        } catch {
            errorMessage = friendly(error)
            return false
        }
    }

    // MARK: - Sign in with Apple

    /// `nonce` is the one the request was made with (its hash is in the ID
    /// token) — Supabase checks the two match, so a replayed token fails.
    public func signInWithApple(credential: ASAuthorizationAppleIDCredential, nonce: AppleSignInNonce) async {
        errorMessage = nil
        guard let identityToken = credential.identityToken,
              let tokenString = String(data: identityToken, encoding: .utf8)
        else {
            errorMessage = "Failed to get Apple ID token"
            return
        }

        // Capture the name/email BEFORE the exchange: Authentication Services
        // fills these in only on the first authorization for this Apple ID, and
        // the profile step needs them to prefill rather than re-ask.
        pendingSocialIdentity = SocialIdentity(
            fullName: credential.fullName.flatMap(Self.formatted),
            email: credential.email
        )

        do {
            let session = try await client.auth.signInWithIdToken(
                credentials: .init(
                    provider: .apple,
                    idToken: tokenString,
                    nonce: nonce.raw
                )
            )
            await resolve(session)
        } catch {
            errorMessage = friendly(error)
        }
    }

    // MARK: - Sign in with Google (native, ID token)

    /// Presents Google's native account sheet (GoogleSignIn SDK) and exchanges
    /// the returned ID token with Supabase — no web redirect, mirroring the
    /// Apple flow above. Requires `GIDClientID` + the reversed-client-id URL
    /// scheme in Info.plist, and the iOS client id added to Supabase's Google
    /// provider (Authorized Client IDs).
    public func signInWithGoogle() async {
        errorMessage = nil
        guard let presenter = Self.topViewController() else {
            errorMessage = "Couldn't open Google Sign-In. Please try again."
            return
        }
        do {
            let result = try await GIDSignIn.sharedInstance.signIn(withPresenting: presenter)
            guard let idToken = result.user.idToken?.tokenString else {
                errorMessage = "Couldn't read your Google credentials. Please try again."
                return
            }
            // Same as Apple: the provider already knows who this is, so the
            // profile step seeds from it instead of asking.
            pendingSocialIdentity = SocialIdentity(
                fullName: result.user.profile?.name,
                email: result.user.profile?.email
            )
            let session = try await client.auth.signInWithIdToken(
                credentials: .init(
                    provider: .google,
                    idToken: idToken,
                    accessToken: result.user.accessToken.tokenString
                )
            )
            await resolve(session)
        } catch {
            // GIDSignInError.canceled (-5): the user dismissed the sheet — no-op.
            if (error as NSError).code == -5 { return }
            errorMessage = friendly(error)
        }
    }

    /// Apple hands the name over as components; nil out an empty formatting so
    /// callers can treat "no name given" uniformly (the user can hide it, and
    /// every authorization after the first omits it entirely).
    private static func formatted(_ components: PersonNameComponents) -> String? {
        let formatter = PersonNameComponentsFormatter()
        formatter.style = .default
        let name = formatter.string(from: components).trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    /// Lets GoogleSignIn consume an OAuth callback URL. The native sheet flow
    /// handles its own callback internally, but Google recommends forwarding
    /// `onOpenURL` for completeness (e.g. browser-based fallback).
    @discardableResult
    public func handleURL(_ url: URL) -> Bool {
        GIDSignIn.sharedInstance.handle(url)
    }

    /// Top-most presented view controller of the active foreground scene, used
    /// to anchor the Google sign-in sheet.
    private static func topViewController() -> UIViewController? {
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
        guard var top = scene?.keyWindow?.rootViewController else { return nil }
        while let presented = top.presentedViewController { top = presented }
        return top
    }

    // MARK: - Sign Out

    /// Local-first sign-out. The SDK removes the stored session and emits
    /// `.signedOut` *before* the network revoke call, so a failed revoke
    /// (offline, server error) must never surface as an error or leave the
    /// user "half signed out" — locally, sign-out always succeeds.
    public func signOut() async {
        // Stop pushes to this device first — the RPC needs the session that's
        // about to be dropped.
        await PushNotificationManager.shared.deactivateForSignOut()
        do {
            try await client.auth.signOut()
        } catch {
            // Best-effort revoke failed — the local session is already gone.
            debugLog("[AuthManager] signOut revoke failed (ignored): \(error)")
        }
        // Also end the Google SDK's own session so the next Google sign-in
        // shows the account picker instead of silently reusing the last one.
        GIDSignIn.sharedInstance.signOut()
        closeSession()
        pendingSocialIdentity = nil
        await APICache.shared.clear()
    }

    /// The local half of every sign-out, whoever started it.
    private func closeSession() {
        // A status check still running belongs to the session that just ended;
        // signing back in must start its own.
        resolving = nil
        state = .unauthenticated
        PushNotificationManager.shared.sessionEnded()
    }

    // MARK: - Account deletion

    /// Email of the signed-in auth user (shown on the Manage-account screen).
    public var currentEmail: String? { client.auth.currentSession?.user.email }

    /// When the auth account was created (shown on the Manage-account screen).
    public var accountCreatedAt: Date? { client.auth.currentSession?.user.createdAt }

    /// Whether the signed-in auth user has an email/password identity — drives
    /// whether the delete-account sheet asks for the password (social-only
    /// accounts confirm by typing DELETE instead; they have no password).
    public var hasPasswordIdentity: Bool {
        guard let user = client.auth.currentSession?.user else { return false }
        return (user.identities ?? []).contains { $0.provider == "email" }
    }

    /// Deletes the signed-in account via the `delete-account` edge function:
    /// the server re-verifies the password (email accounts), anonymizes the
    /// profile with the same RPC the web uses (scrub PII + drop push tokens),
    /// and deletes the auth user — then this runs the normal local sign-out
    /// teardown. Returns a user-facing error message, or nil on success.
    public func deleteAccount(password: String?) async -> String? {
        struct Body: Encodable { let password: String? }
        do {
            try await client.functions.invoke(
                "delete-account",
                options: FunctionInvokeOptions(body: Body(password: password))
            )
        } catch let error as FunctionsError {
            if case .httpError(let code, _) = error, code == 403 {
                return "That password isn't right — double-check and try again."
            }
            return "Couldn't delete your account just now. Please try again."
        } catch {
            if SupabaseError.isConnectionError(error) { return SupabaseError.offlineMessage }
            return "Couldn't delete your account just now. Please try again."
        }
        // Server side is done (the auth user is gone) — the revoke inside
        // signOut fails harmlessly; everything local is torn down as usual.
        await signOut()
        return nil
    }

    // MARK: - Helpers

    public var isAuthenticated: Bool {
        if case .authenticated = state { return true }
        return false
    }

    public var currentUserId: String? {
        if case let .authenticated(userId) = state { return userId }
        return nil
    }
}

private extension Session {
    /// Postgres UUID text is lowercase; Swift's `uuidString` is uppercase — user
    /// ids live in DB casing everywhere in the app, so normalize at the source.
    var lowercasedUserId: String { user.id.uuidString.lowercased() }
}
