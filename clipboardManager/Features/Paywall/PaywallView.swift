//
//  PaywallView.swift
//  clipboardManager
//
//  One window, one price: a side by side comparison of Mahmut and Mahmut Pro.
//

import AppKit
import ComposableArchitecture
import SwiftUI

struct PaywallView: View {
    let store: StoreOf<PaywallFeature>
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    static let size = CGSize(width: 640, height: 640)

    private static let columnWidth: CGFloat = 104

    var body: some View {
        VStack(spacing: 0) {
            header
            comparison
                .padding(.top, 20)
            Spacer(minLength: 14)
            footer
        }
        .padding(.horizontal, 36)
        .padding(.top, 8)
        .padding(.bottom, 22)
        .frame(width: Self.size.width, height: Self.size.height)
        .background(alignment: .top) { glow }
        .animation(reduceMotion ? .easeOut(duration: 0.15) : .smooth(duration: 0.3), value: store.isPro)
        .animation(.easeOut(duration: 0.18), value: store.message)
        .animation(.easeOut(duration: 0.18), value: store.work)
    }

    private var glow: some View {
        LinearGradient(colors: [Color.accentColor.opacity(0.26), Color.accentColor.opacity(0)], startPoint: .top, endPoint: .bottom)
            .frame(height: 230)
            .ignoresSafeArea()
            .accessibilityHidden(true)
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 18) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 76, height: 76)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(store.isPro ? "You have Mahmut Pro" : "Mahmut Pro")
                    .font(.largeTitle.weight(.bold))
                    .contentTransition(.opacity)
                Text(store.isPro ? "Everything below is unlocked. Thank you!" : "Pay once. Keep it on every Mac you own.")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .contentTransition(.opacity)
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: - Comparison

    private var comparison: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                Text("Mahmut").foregroundStyle(.secondary).frame(width: Self.columnWidth)
                Text("Pro").foregroundStyle(.tint).frame(width: Self.columnWidth)
            }
            .font(.headline)
            .frame(height: 34)
            .accessibilityHidden(true)

            basicsRow
            ForEach(ProFeature.allCases) { feature in
                Divider().opacity(0.5)
                row(feature)
            }
        }
        .padding(.bottom, 4)
        .background(alignment: .trailing) {
            // The Pro column stands out as one continuous shape.
            RoundedRectangle(cornerRadius: 16)
                .fill(Color.accentColor.opacity(0.1))
                .strokeBorder(Color.accentColor.opacity(0.35), lineWidth: 1)
                .frame(width: Self.columnWidth)
        }
    }

    private var basicsRow: some View {
        rowLayout(symbol: "clipboard", title: "The whole clipboard", detail: "Unlimited history, search, folders, masking, Quick Look") {
            check(false)
        } pro: {
            check(true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("The whole clipboard: unlimited history, search, folders, masking and Quick Look. Included in both.")
    }

    private func row(_ feature: ProFeature) -> some View {
        rowLayout(symbol: feature.symbol, title: feature.title, detail: feature.blurb, highlighted: feature == store.highlighted) {
            if let allowance = feature.basicAllowance {
                Text(allowance).font(.callout).foregroundStyle(.secondary)
            } else {
                Image(systemName: "minus").foregroundStyle(.tertiary)
            }
        } pro: {
            if let allowance = feature.proAllowance {
                Text(allowance).font(.callout.weight(.semibold))
            } else {
                check(true)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(feature.title): \(feature.blurb). Mahmut: \(feature.basicAllowance ?? "not included"). Pro: \(feature.proAllowance ?? "included").")
    }

    private func check(_ prominent: Bool) -> some View {
        Image(systemName: "checkmark")
            .font(.body.weight(.bold))
            .foregroundStyle(prominent ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
    }

    private func rowLayout(
        symbol: String, title: String, detail: String, highlighted: Bool = false,
        @ViewBuilder basic: () -> some View, @ViewBuilder pro: () -> some View
    ) -> some View {
        HStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(highlighted ? AnyShapeStyle(.white) : AnyShapeStyle(.tint))
                    .frame(width: 32, height: 32)
                    .background(highlighted ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(Color.accentColor.opacity(0.13)), in: .rect(cornerRadius: 9))
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.headline)
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 10)
            basic().frame(width: Self.columnWidth)
            pro().frame(width: Self.columnWidth)
        }
        .frame(height: 54)
    }

    // MARK: - Footer

    private var footer: some View {
        VStack(spacing: 10) {
            if let message = store.message {
                Label(message.text, systemImage: message.isError ? "exclamationmark.triangle.fill" : "info.circle.fill")
                    .font(.callout)
                    .foregroundStyle(message.isError ? Color.orange : Color.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity)
            }
            if store.isPro {
                Button { store.send(.closeTapped) } label: {
                    Text("Done").frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.extraLarge)
                .keyboardShortcut(.defaultAction)
            } else {
                Button { store.send(.buyTapped) } label: {
                    buyLabel.frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.extraLarge)
                .keyboardShortcut(.defaultAction)
                .disabled(store.work != nil || store.isLoadingPrice)
                Text("One-time purchase. No subscription.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 16) {
                if !store.isPro {
                    Button(store.work == .restoring ? "Restoring…" : "Restore Purchase") { store.send(.restoreTapped) }
                        .disabled(store.work != nil)
                }
                Link("Terms of Use", destination: URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")!)
                Link("Privacy Policy", destination: URL(string: "https://muratcankoc.wixsite.com/ammckproductions/mahmut-clipboard-policy")!)
            }
            .buttonStyle(.link)
            .font(.caption)
        }
    }

    @ViewBuilder
    private var buyLabel: some View {
        if store.work == .buying || store.isLoadingPrice {
            ProgressView().controlSize(.small)
        } else if let price = store.price {
            Text("Get Mahmut Pro for \(price)").fontWeight(.semibold)
        } else {
            Text("Try Again").fontWeight(.semibold)
        }
    }
}

/// Marks something that needs Pro, wherever it's listed.
struct ProBadge: View {
    var body: some View {
        Text("PRO")
            .font(.system(size: 9, weight: .heavy))
            .foregroundStyle(.white)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(Color.accentColor, in: .capsule)
            .accessibilityLabel("Needs Mahmut Pro")
    }
}
