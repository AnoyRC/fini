import AuthenticationServices
import SwiftUI

/// The sign-in buttons, shared by setup and the sign-in sheet. Signing in is
/// always optional, so whatever hosts this offers a way past it.
struct SignInPanel: View {
    /// Called once a sign-in has succeeded.
    var onSignedIn: () -> Void = {}

    @Environment(AccountModel.self) private var account
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession

    @State private var working: AccountModel.Provider?
    @State private var problem: String?
    @State private var appleNonce = ""

    var body: some View {
        VStack(spacing: Theme.Space.m) {
            if account.offersApple { appleButton }
            if account.offersGoogle {
                providerButton(.google, symbol: "g.circle.fill") { signInWithGoogle() }
            }
            if working != nil {
                HStack(spacing: Theme.Space.s) {
                    ProgressView()
                    Text("Signing in…")
                        .font(.footnote)
                        .foregroundStyle(Theme.textSecondary)
                }
                .padding(.top, Theme.Space.xs)
            }
            if let problem {
                Text(problem)
                    .font(.footnote)
                    .foregroundStyle(Theme.warning)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .disabled(working != nil)
        .animation(.snappy, value: working)
        .animation(.snappy, value: problem)
    }

    // MARK: Buttons

    @ViewBuilder
    private var appleButton: some View {
        if account.config.usesDevIdentities {
            providerButton(.apple, symbol: "apple.logo") { signInWithDevIdentity(.apple) }
        } else {
            #if os(macOS)
            // On the Mac, Apple's own button keeps a small fixed size whatever
            // frame it is given, so this one matches the other buttons and
            // starts the same request itself (AppleSignInRequest).
            providerButton(.apple, symbol: "apple.logo") { signInWithAppleOnMac() }
            #else
            SignInWithAppleButton(.continue) { request in
                prepare(request)
                problem = nil
            } onCompletion: { result in
                finishApple(result)
            }
            .signInWithAppleButtonStyle(colorScheme == .dark ? .white : .black)
            .frame(height: 54)
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous))
            #endif
        }
    }

    /// What every Apple sign-in asks for, on any platform.
    private func prepare(_ request: ASAuthorizationAppleIDRequest) {
        appleNonce = Nonce.make()
        request.requestedScopes = [.fullName, .email]
        // Apple gets the hash; the server gets the original and compares.
        request.nonce = Nonce.sha256Hex(appleNonce)
    }

    #if os(macOS)
    private func signInWithAppleOnMac() {
        problem = nil
        let request = ASAuthorizationAppleIDProvider().createRequest()
        prepare(request)
        Task {
            finishApple(await AppleSignInRequest(request).run())
        }
    }
    #endif

    private func providerButton(_ provider: AccountModel.Provider, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: Theme.Space.s) {
                Image(systemName: symbol)
                    .font(.title3)
                Text("Continue with \(provider.title)")
                    .font(.headline)
            }
            .foregroundStyle(Theme.textPrimary)
            .frame(maxWidth: .infinity)
            .frame(height: 54)
            .background(Theme.chip, in: RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    // MARK: Flows

    private func run(_ provider: AccountModel.Provider, _ work: @escaping @MainActor () async throws -> Void) {
        problem = nil
        working = provider
        Task {
            defer { working = nil }
            do {
                try await work()
                onSignedIn()
            } catch let error as APIError {
                problem = error.userMessage
            } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
                // The person closed the sheet. Nothing to report.
            } catch {
                problem = "\(provider.title) sign-in didn't finish. Try again."
            }
        }
    }

    private func finishApple(_ result: Result<ASAuthorization, any Error>) {
        switch result {
        case .failure(let error):
            // Closing the sheet is not an error worth showing.
            if (error as? ASAuthorizationError)?.code != .canceled {
                problem = "Apple sign-in didn't finish. Try again."
            }
        case .success(let authorization):
            guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
                  let data = credential.identityToken,
                  let token = String(data: data, encoding: .utf8)
            else {
                problem = "Apple sign-in didn't finish. Try again."
                return
            }
            // Apple hands over the name on the very first sign-in only.
            let name = credential.fullName.map { PersonNameComponentsFormatter().string(from: $0) }
            let code = credential.authorizationCode.flatMap { String(data: $0, encoding: .utf8) }
            let nonce = appleNonce
            run(.apple) {
                try await account.completeSignIn(
                    .apple, identityToken: token, nonce: nonce, name: name, authorizationCode: code
                )
            }
        }
    }

    private func signInWithGoogle() {
        if account.config.usesDevIdentities {
            signInWithDevIdentity(.google)
            return
        }
        guard let clientID = account.config.googleClientID else { return }
        let google = GoogleSignIn(clientID: clientID)
        let attempt = google.begin()
        run(.google) {
            let callback = try await webAuthenticationSession.authenticate(
                using: attempt.url, callbackURLScheme: google.callbackScheme
            )
            let code = try google.code(from: callback, for: attempt)
            let token = try await google.identityToken(code: code, for: attempt, transport: URLSessionTransport())
            try await account.completeSignIn(.google, identityToken: token, nonce: attempt.nonce, name: nil)
        }
    }

    private func signInWithDevIdentity(_ provider: AccountModel.Provider) {
        #if DEBUG
        run(provider) { try await account.signInWithDevIdentity(provider) }
        #endif
    }
}

/// Sign-in offered from Settings or the Pro banner, for people who skipped it
/// during setup or signed out.
struct SignInSheet: View {
    @Environment(AccountModel.self) private var account
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SheetScaffold(title: "Sign in") {
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                Text("An account is optional")
                    .font(.title2.weight(.bold))
                    .foregroundStyle(Theme.textPrimary)
                Text("fini works fully on this device without one, online or off. Signing in gets you ready for fini Pro, which backs up your data and keeps your devices in step.")
                    .font(.body)
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, Theme.Space.s)

            SignInPanel { dismiss() }
                .padding(.top, Theme.Space.s)

            Button("Not now") { dismiss() }
                .buttonStyle(.plain)
                .font(.body.weight(.medium))
                .foregroundStyle(Theme.textSecondary)
                .frame(maxWidth: .infinity, minHeight: 44)
        }
    }
}

/// The account block at the top of Settings.
struct AccountSection: View {
    @Environment(AccountModel.self) private var account
    @Environment(ProModel.self) private var pro
    @Environment(SyncEngine.self) private var sync

    @State private var showsSignIn = false
    @State private var confirmsDelete = false
    @State private var isDeleting = false
    @State private var problem: String?

    var body: some View {
        if account.isAvailable {
            SectionLabel(text: "Account").padding(.top, Theme.Space.s)

            if let user = account.user {
                signedIn(user)
            } else {
                guest
            }

            if let message = problem ?? account.notice ?? pro.notice {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(Theme.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if account.isSignedIn, pro.isPro, !pro.isConfirmedByServer {
                Text("fini Pro is active on this device. fini's server hasn't confirmed it yet.")
                    .font(.footnote)
                    .foregroundStyle(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var guest: some View {
        Group {
            Panel {
                Button {
                    showsSignIn = true
                } label: {
                    ListRow(
                        symbol: "person.crop.circle",
                        title: "Sign in",
                        subtitle: account.offersSignIn ? "Optional. With Apple or Google" : "Not set up in this build yet"
                    ) {
                        Chevron()
                    }
                }
                .buttonStyle(.plain)
                .disabled(!account.offersSignIn)
            }
            Text("You're using fini without an account. Everything is kept on this device.")
                .font(.footnote)
                .foregroundStyle(Theme.textTertiary)
        }
        .sheet(isPresented: $showsSignIn) { SignInSheet() }
    }

    private func signedIn(_ user: AccountUser) -> some View {
        Group {
            Panel {
                ListRow(
                    symbol: "person.crop.circle.fill",
                    title: user.displayName.isEmpty ? (user.email ?? "Signed in") : user.displayName,
                    subtitle: detail(user),
                    tint: Theme.positive
                ) {
                    Text(user.plan == .pro || pro.isPro ? "Pro" : "Free")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Theme.textSecondary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Theme.chip, in: Capsule())
                }
                SyncSettingsRow()
                RowDivider()
                Button {
                    Task { await account.signOut() }
                } label: {
                    FieldRow(title: "Sign out") { EmptyView() }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                ProSettingsRows()
                RowDivider()
                Button {
                    confirmsDelete = true
                } label: {
                    HStack {
                        Text(isDeleting ? "Deleting…" : "Delete account")
                            .font(.body)
                            .foregroundStyle(Theme.accent)
                        Spacer()
                    }
                    .frame(minHeight: 52)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isDeleting)
            }
            Text(syncsHere(user)
                ? "Signing out stops syncing on this device. Deleting your account also removes the copy of your data on fini's server. Either way, what's on this device stays."
                : "Signing out or deleting your account leaves the data on this device as it is.")
                .font(.footnote)
                .foregroundStyle(Theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .confirmationDialog("Delete your fini account?", isPresented: $confirmsDelete, titleVisibility: .visible) {
            Button("Delete account", role: .destructive, action: deleteAccount)
        } message: {
            Text(deleteMessage(user))
        }
    }

    /// Whether this device's data syncs with this account.
    private func syncsHere(_ user: AccountUser) -> Bool {
        sync.boundUserID == user.id
    }

    private func deleteMessage(_ user: AccountUser) -> String {
        var parts = [syncsHere(user)
            ? "This removes your account and the copy of your data on fini's server, and signs out every device."
            : "This removes your account from fini's server and signs out every device."]
        if pro.isPro || user.plan == .pro {
            parts.append("It does not cancel fini Pro: cancel that in your App Store subscriptions first, or you will keep being charged.")
        }
        parts.append("Your entries on this device stay. It can't be undone.")
        return parts.joined(separator: " ")
    }

    private func detail(_ user: AccountUser) -> String {
        var parts: [String] = []
        if !user.displayName.isEmpty, let email = user.email { parts.append(email) }
        let providers = user.providers.map { $0.capitalized }.joined(separator: " and ")
        if !providers.isEmpty { parts.append("via \(providers)") }
        return parts.joined(separator: " · ")
    }

    private func deleteAccount() {
        problem = nil
        isDeleting = true
        Task {
            defer { isDeleting = false }
            do {
                try await account.deleteAccount()
                // The server's copy is gone; what's here stays, ready to send again.
                sync.accountDeleted()
            } catch let error as APIError {
                problem = error.endsSession ? nil : "Your account wasn't deleted. \(error.userMessage)"
            } catch {
                problem = "Your account wasn't deleted. Try again."
            }
        }
    }
}
