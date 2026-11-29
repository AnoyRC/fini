import SwiftUI

/// The sync row in the account block of Settings: where sync stands, and a
/// way to run it now or to make the choice it is waiting for.
struct SyncSettingsRow: View {
    @Environment(SyncEngine.self) private var sync
    @Environment(AccountModel.self) private var account

    @State private var showsChoice = false

    var body: some View {
        RowDivider()
        HStack(spacing: Theme.Space.m) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Sync")
                    .font(.body)
                    .foregroundStyle(Theme.textPrimary)
                status
                    .font(.footnote)
                    .foregroundStyle(statusColor)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: Theme.Space.s)
            action
        }
        .frame(minHeight: 52)
        .sheet(isPresented: $showsChoice) { SyncChoiceSheet() }
    }

    @ViewBuilder private var status: some View {
        switch sync.status {
        case .off:
            Text(account.isSignedIn && account.user?.plan != .pro ? "Part of fini Pro" : "Off")
        case .idle:
            if let last = sync.lastSyncedAt {
                Text("Up to date. Synced \(Text(last, style: .relative)) ago")
            } else {
                Text("Not synced yet")
            }
        case .syncing:
            Text("Syncing…")
        case .unreachable:
            Text("Couldn't reach fini's server. It will try again.")
        case .proRequired:
            Text("Sync is part of fini Pro")
        case .upgradeRequired:
            Text("Update fini on this device to keep syncing")
        case .failed:
            Text("Sync ran into a problem. It will try again later.")
        case .needsChoice:
            Text("Off on this device until you choose what to keep")
        }
    }

    private var statusColor: Color {
        switch sync.status {
        case .unreachable, .failed, .upgradeRequired, .needsChoice: Theme.warning
        default: Theme.textTertiary
        }
    }

    @ViewBuilder private var action: some View {
        switch sync.status {
        case .needsChoice:
            Button("Choose") { showsChoice = true }
                .buttonStyle(.plain)
                .font(.body.weight(.medium))
                .foregroundStyle(Theme.textPrimary)
        case .off, .proRequired, .upgradeRequired:
            EmptyView()
        default:
            Button {
                Task { await sync.syncNow() }
            } label: {
                if sync.status == .syncing {
                    ProgressView().controlSize(.small)
                } else {
                    Text("Sync now")
                        .font(.body.weight(.medium))
                        .foregroundStyle(Theme.textPrimary)
                }
            }
            .buttonStyle(.plain)
            .disabled(sync.status == .syncing)
        }
    }
}

/// Asked when this device and the fini account both hold data, or when this
/// device's data was synced with a different account. fini can't merge two
/// ledgers (it can't tell that both recorded the same lunch), so the choice
/// is to replace this device's data or to leave sync off here for now.
struct SyncChoiceSheet: View {
    @Environment(SyncEngine.self) private var sync
    @Environment(\.dismiss) private var dismiss

    @State private var isReplacing = false

    var body: some View {
        SheetScaffold(title: "Sync") {
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                Text(heading)
                    .font(.title2.weight(.bold))
                    .foregroundStyle(Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(message)
                    .font(.body)
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, Theme.Space.s)

            DestructiveButton(title: isReplacing ? "Replacing…" : replaceTitle, action: replace)
                .disabled(isReplacing)
                .padding(.top, Theme.Space.s)

            Text("This removes the entries, cards, people, trips and recurring items on this device. It can't be undone.")
                .font(.footnote)
                .foregroundStyle(Theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)

            Button("Not now") {
                sync.dismissChoice()
                dismiss()
            }
            .buttonStyle(.plain)
            .font(.body.weight(.medium))
            .foregroundStyle(Theme.textSecondary)
            .frame(maxWidth: .infinity, minHeight: 44)
            .disabled(isReplacing)
        }
        .onChange(of: sync.status) { _, status in
            // The question went away (signed out, another account): close.
            if case .needsChoice = status { return }
            if !isReplacing { dismiss() }
        }
        .onDisappear {
            // Swiping the sheet away counts as "Not now".
            if case .needsChoice = sync.status { sync.dismissChoice() }
        }
    }

    private var choice: SyncEngine.Choice? {
        if case .needsChoice(let choice) = sync.status { return choice }
        return nil
    }

    private var heading: String {
        switch choice {
        case .otherAccount: "This device's data belongs to another account"
        default: "This device and your account both have data"
        }
    }

    private var message: String {
        switch choice {
        case .otherAccount(accountHasData: true):
            "What's here was synced with a different fini account, so it won't be sent to this one. You can replace it with what's in the account you're signed in to now. Until you do, this device doesn't sync."
        case .otherAccount(accountHasData: false):
            "What's here was synced with a different fini account, so it won't be sent to this one. The account you're signed in to now has nothing in it yet, so replacing would leave this device empty. Until you choose, this device doesn't sync."
        default:
            "fini can't combine the two: it can't tell whether both recorded the same lunch, so it would count it twice. You can replace what's on this device with what's in your fini account. Until you do, this device doesn't sync."
        }
    }

    private var replaceTitle: String {
        choice == .otherAccount(accountHasData: false) ? "Replace and start empty" : "Replace this device's data"
    }

    private func replace() {
        isReplacing = true
        Task {
            await sync.replaceThisDevice()
            isReplacing = false
            dismiss()
        }
    }
}
