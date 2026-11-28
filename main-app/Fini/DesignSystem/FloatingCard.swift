import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

enum Keyboard {
    /// Ends text editing. Call this before removing a view that contains the
    /// focused text field: if the field simply disappears while focused, iOS
    /// hides the keyboard but the sheet keeps the space reserved for it.
    @MainActor
    static func dismiss() {
        #if canImport(UIKit)
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        #endif
    }
}

/// The floating panel used for pickers: it rises from the bottom, sits inset
/// from the screen edges with large rounded corners, and dims what's behind.
/// On wide layouts it is centred instead.
private struct FloatingCardModifier<Card: View>: ViewModifier {
    let isPresented: Bool
    let onDismiss: () -> Void
    @ViewBuilder let card: () -> Card

    @Environment(\.horizontalSizeClass) private var sizeClass

    func body(content: Content) -> some View {
        content
            .overlay {
                ZStack(alignment: sizeClass == .compact ? .bottom : .center) {
                    if isPresented {
                        Color.black.opacity(0.5)
                            .ignoresSafeArea()
                            .contentShape(Rectangle())
                            .onTapGesture {
                                Keyboard.dismiss()
                                onDismiss()
                            }
                            .transition(.opacity)
                            .accessibilityLabel("Dismiss")
                            .accessibilityAddTraits(.isButton)

                        card()
                            .frame(maxWidth: Theme.floatingCardMaxWidth)
                            .background(
                                Theme.card,
                                in: RoundedRectangle(cornerRadius: Theme.Radius.floatingCard, style: .continuous)
                            )
                            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.floatingCard, style: .continuous))
                            .shadow(color: .black.opacity(0.35), radius: 30, y: 10)
                            .padding(.horizontal, 8)
                            .padding(.bottom, 8)
                            .transition(
                                .move(edge: .bottom)
                                    .combined(with: .opacity)
                                    .combined(with: .scale(scale: 0.96, anchor: .bottom))
                            )
                            .zIndex(1)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: sizeClass == .compact ? .bottom : .center)
                .animation(.spring(duration: 0.38, bounce: 0.12), value: isPresented)
            }
    }
}

extension View {
    /// Presents a floating card while `isPresented` is true.
    func floatingCard<Card: View>(
        isPresented: Binding<Bool>,
        @ViewBuilder card: @escaping () -> Card
    ) -> some View {
        modifier(FloatingCardModifier(
            isPresented: isPresented.wrappedValue,
            onDismiss: { isPresented.wrappedValue = false },
            card: card
        ))
    }

    /// Presents a floating card for a non-nil item.
    func floatingCard<Item, Card: View>(
        item: Binding<Item?>,
        @ViewBuilder card: @escaping (Item) -> Card
    ) -> some View {
        modifier(FloatingCardModifier(
            isPresented: item.wrappedValue != nil,
            onDismiss: { item.wrappedValue = nil },
            card: {
                if let value = item.wrappedValue {
                    card(value)
                }
            }
        ))
    }
}

/// The title row most floating cards start with.
struct FloatingCardTitle: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Theme.textPrimary)
            .frame(maxWidth: .infinity)
            .padding(.top, Theme.Space.xl)
            .padding(.bottom, Theme.Space.m)
    }
}

/// One selectable line in a floating card, with a radio mark on the right.
struct RadioRow: View {
    let title: String
    var subtitle: String?
    var symbol: String?
    var symbolColor: Color = Theme.textSecondary
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: Theme.Space.m) {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.body.weight(.medium))
                        .foregroundStyle(symbolColor)
                        .frame(width: 26)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.body.weight(.medium))
                        .foregroundStyle(Theme.textPrimary)
                    if let subtitle {
                        Text(subtitle)
                            .font(.footnote)
                            .foregroundStyle(Theme.textSecondary)
                    }
                }
                Spacer()
                ZStack {
                    Circle().stroke(Theme.textTertiary, lineWidth: 1.5)
                    if isSelected {
                        Circle().fill(Theme.textPrimary).padding(4)
                    }
                }
                .frame(width: 22, height: 22)
            }
            .padding(.horizontal, Theme.Space.l)
            .frame(minHeight: 52)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.chip)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
