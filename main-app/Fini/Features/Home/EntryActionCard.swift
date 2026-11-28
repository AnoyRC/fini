import FiniCore
import SwiftUI

/// The floating card that opens when an entry is tapped on Home: what it was,
/// and the things you can do with it.
struct EntryActionCard: View {
    let entry: LedgerEntry
    /// Set for an estimate that still needs its real amount.
    var onConfirm: (() -> Void)?
    /// Set for entries the editor can open (expenses and income).
    var onEdit: (() -> Void)?
    let onRemove: () -> Void

    @Environment(\.currencyCode) private var currency

    var body: some View {
        let detail = entry.detailLine(showsDay: false)

        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: Theme.Space.m) {
                Text(entry.displayTitle)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(2)
                Spacer(minLength: Theme.Space.s)
                Text(entry.amountLabel(currency: currency))
                    .font(.title3.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(entry.amountTint)
                    .lineLimit(1)
                    .layoutPriority(1)
            }

            Text(entry.day.fullDate)
                .font(.body.weight(.medium))
                .foregroundStyle(Theme.textSecondary)
                .padding(.top, 2)

            if !detail.isEmpty {
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, Theme.Space.m)
            }

            if entry.isEstimate {
                Text(entry.kind == .income
                    ? "This is an estimate. Confirm it with what really landed."
                    : "This is an estimate. Confirm it with what was really charged.")
                    .font(.subheadline)
                    .foregroundStyle(Theme.warning)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, Theme.Space.s)
            }

            if !entry.note.isEmpty {
                Text(entry.note)
                    .font(.subheadline)
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, Theme.Space.s)
            }

            HStack(spacing: Theme.Space.s) {
                if let onConfirm {
                    ActionTile(title: "Confirm", symbol: "checkmark.square.fill", action: onConfirm)
                }
                if let onEdit {
                    ActionTile(title: "Edit", symbol: "pencil", action: onEdit)
                }
                ActionTile(
                    title: "Remove", symbol: "delete.left.fill",
                    tint: Theme.accent, fill: Theme.accent.opacity(0.14),
                    action: onRemove
                )
            }
            .padding(.top, Theme.Space.xxl)
        }
        .padding(Theme.Space.xl)
    }
}

/// One square action in a floating card: a symbol over its name.
struct ActionTile: View {
    let title: String
    let symbol: String
    var tint: Color = Theme.textPrimary
    var fill: Color = Theme.chip
    let action: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 19, weight: .semibold))
                    .frame(height: 22)
                Text(title)
                    .font(.subheadline.weight(.medium))
            }
            .foregroundStyle(tint)
            .frame(maxWidth: .infinity)
            .frame(height: 72)
            .background(fill, in: shape)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
    }
}
