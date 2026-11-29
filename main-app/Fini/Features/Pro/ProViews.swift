import RevenueCat
import RevenueCatUI
import SwiftUI

/// RevenueCat's paywall for fini Pro. What it shows (plans, prices, wording)
/// is set up in the RevenueCat dashboard, not here.
///
/// It opens only once RevenueCat knows which fini account is buying, so a
/// purchase can never be filed under nobody.
struct PaywallSheet: View {
    @Environment(ProModel.self) private var pro
    @Environment(\.dismiss) private var dismiss

    private enum Readiness { case checking, ready, unreachable }
    @State private var readiness = Readiness.checking

    var body: some View {
        Group {
            switch readiness {
            case .checking:
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .ready:
                paywall
            case .unreachable:
                unreachable
            }
        }
        .task { await check() }
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 680)
        #endif
    }

    private var paywall: some View {
        let pro = pro
        let close = dismiss

        return PaywallView(displayCloseButton: true)
            .onPurchaseCompleted { (info: CustomerInfo) in
                pro.purchased(ProStatus(info))
                close()
            }
            .onRestoreCompleted { info in
                let status = ProStatus(info)
                pro.purchased(status)
                // Stay on the paywall if there was nothing to restore.
                if status.isActive { close() }
            }
            .onRequestedDismissal { close() }
    }

    private var unreachable: some View {
        VStack(spacing: Theme.Space.l) {
            Image(systemName: "wifi.slash")
                .font(.system(size: 40))
                .foregroundStyle(Theme.textTertiary)
            Text("Couldn't reach the store")
                .font(.title3.weight(.semibold))
                .foregroundStyle(Theme.textPrimary)
            Text("fini needs a connection to show the plans. Nothing has been bought.")
                .font(.subheadline)
                .foregroundStyle(Theme.textSecondary)
                .multilineTextAlignment(.center)
            PrimaryButton(title: "Try again") {
                readiness = .checking
                Task { await check() }
            }
            Button("Close") { dismiss() }
                .buttonStyle(.plain)
                .font(.body.weight(.medium))
                .foregroundStyle(Theme.textSecondary)
                .frame(minHeight: 44)
        }
        .padding(Theme.Space.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.surface.ignoresSafeArea())
    }

    private func check() async {
        guard await pro.isLinkedToAccount() else {
            readiness = .unreachable
            return
        }
        // Linking can reveal that this account already has Pro (bought on
        // another device, say). Then there is nothing to sell.
        if pro.isPro {
            dismiss()
        } else {
            readiness = .ready
        }
    }
}

/// Where a subscriber manages their plan: RevenueCat's Customer Center on
/// iPhone and iPad.
#if os(iOS)
struct ManageSubscriptionSheet: View {
    var body: some View {
        CustomerCenterView()
    }
}
#endif

/// The sheets the Pro entry points can open.
enum ProSheet: String, Identifiable {
    case signIn, paywall, manage
    var id: String { rawValue }
}

extension View {
    /// Presents the sign-in sheet, the paywall or the subscription manager.
    ///
    /// Pro belongs to an account, so a guest signs in first; the paywall
    /// follows by itself once they have.
    func proSheets(_ sheet: Binding<ProSheet?>) -> some View {
        modifier(ProSheets(sheet: sheet))
    }
}

private struct ProSheets: ViewModifier {
    @Binding var sheet: ProSheet?

    @Environment(AccountModel.self) private var account
    @Environment(ProModel.self) private var pro

    /// Set while a guest is signing in on the way to the paywall.
    @State private var paywallFollows = false

    func body(content: Content) -> some View {
        content
            .sheet(item: $sheet, onDismiss: afterDismiss) { sheet in
                switch sheet {
                case .signIn:
                    SignInSheet()
                case .paywall:
                    PaywallSheet()
                case .manage:
                    #if os(iOS)
                    ManageSubscriptionSheet()
                    #else
                    EmptyView()
                    #endif
                }
            }
            .onChange(of: sheet) { _, newValue in
                if newValue == .signIn { paywallFollows = true }
            }
    }

    private func afterDismiss() {
        guard paywallFollows else { return }
        paywallFollows = false
        if account.isSignedIn, pro.isAvailable, !pro.isPro {
            sheet = .paywall
        }
    }
}

extension ProModel {
    /// What tapping a Pro entry point should open for this person right now.
    func entryPoint(signedIn: Bool) -> ProSheet? {
        guard isAvailable else { return nil }
        if !signedIn { return .signIn }
        if !isPro { return .paywall }
        #if os(iOS)
        return .manage
        #else
        // The Mac has no Customer Center; the App Store's own page is opened instead.
        return nil
        #endif
    }
}

/// fini Pro at the top of the menu and of Settings.
struct ProBanner: View {
    @Environment(AccountModel.self) private var account
    @Environment(ProModel.self) private var pro

    @State private var sheet: ProSheet?
    @State private var showsInfo = false

    var body: some View {
        Button(action: tapped) {
            HStack(spacing: Theme.Space.m) {
                Image(systemName: pro.isPro ? "checkmark.seal.fill" : "icloud.fill")
                    .font(.title2)
                    .foregroundStyle(.white)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text("fini Pro")
                            .font(.headline)
                            .foregroundStyle(.white)
                        if let badge {
                            Text(badge)
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(.white.opacity(0.22), in: Capsule())
                        }
                    }
                    Text(subtitle)
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.85))
                }
                Spacer(minLength: 0)
            }
            .padding(Theme.Space.l)
            .background(
                LinearGradient(
                    colors: [Color(hex: "E5484D"), Color(hex: "FF8A3D")],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                ),
                in: RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous)
            )
            .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
        }
        .buttonStyle(.plain)
        .proSheets($sheet)
        .alert("fini Pro is on its way", isPresented: $showsInfo) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Pro backs up your data and keeps it in step across your iPhone, iPad and Mac. It isn't available in this version of fini yet; until it is, everything stays on this device and fini is free to use.")
        }
    }

    private var badge: String? {
        if !pro.isAvailable { return "Soon" }
        return pro.isPro ? "Active" : nil
    }

    private var subtitle: String {
        if !pro.isAvailable {
            return !account.isSignedIn && account.offersSignIn
                ? "Sign in to be ready for backup and sync"
                : "Back up and sync across your devices"
        }
        if pro.isPro { return "Your plan is active. Tap to manage it" }
        return account.isSignedIn ? "See the plans" : "Sign in to see the plans"
    }

    private func tapped() {
        guard pro.isAvailable else {
            // No store in this build: explain, or offer sign-in to a guest.
            if !account.isSignedIn, account.offersSignIn { sheet = .signIn } else { showsInfo = true }
            return
        }
        if let next = pro.entryPoint(signedIn: account.isSignedIn) {
            sheet = next
        } else {
            Task { await pro.manage() }
        }
    }
}

/// The fini Pro rows in the account block of Settings.
struct ProSettingsRows: View {
    @Environment(AccountModel.self) private var account
    @Environment(ProModel.self) private var pro

    @State private var sheet: ProSheet?

    var body: some View {
        if pro.isAvailable, account.isSignedIn {
            RowDivider()
            Button {
                if let next = pro.entryPoint(signedIn: true) {
                    sheet = next
                } else {
                    Task { await pro.manage() }
                }
            } label: {
                FieldRow(title: "fini Pro") {
                    Text(pro.isPro ? "Manage" : "See the plans")
                        .font(.body.weight(.medium))
                        .foregroundStyle(Theme.textPrimary)
                    Chevron()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .proSheets($sheet)

            RowDivider()
            Button {
                Task { await pro.restore() }
            } label: {
                FieldRow(title: pro.isRestoring ? "Restoring…" : "Restore purchases") { EmptyView() }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(pro.isRestoring)

            // The App Store asks for these wherever a subscription is offered.
            if let privacy = account.config.privacyURL, let terms = account.config.termsURL {
                RowDivider()
                websiteRow("Privacy policy", privacy)
                RowDivider()
                websiteRow("Terms of use", terms)
            }
        }
    }

    private func websiteRow(_ title: String, _ url: URL) -> some View {
        Link(destination: url) {
            FieldRow(title: title) {
                Image(systemName: "arrow.up.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.textTertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// The step in setup that offers fini Pro to someone who has just signed in.
/// It can always be passed over.
struct ProSetupStep: View {
    @Environment(ProModel.self) private var pro

    @State private var sheet: ProSheet?

    var body: some View {
        VStack(spacing: Theme.Space.l) {
            if pro.isPro {
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: 44))
                    .foregroundStyle(Theme.positive)
                Text("fini Pro is active")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(Theme.textPrimary)
            } else {
                Button {
                    sheet = .paywall
                } label: {
                    Text("See the plans")
                        .font(.headline)
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 54)
                        .background(
                            LinearGradient(
                                colors: [Color(hex: "E5484D"), Color(hex: "FF8A3D")],
                                startPoint: .topLeading, endPoint: .bottomTrailing
                            ),
                            in: RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
                        )
                        .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .proSheets($sheet)
    }
}
