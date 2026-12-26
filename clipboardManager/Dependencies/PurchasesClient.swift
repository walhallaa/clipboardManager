//
//  PurchasesClient.swift
//  clipboardManager
//
//  Mahmut Pro is one non-consumable purchase. RevenueCat validates it and keeps
//  a copy on disk, so Pro stays unlocked offline.
//

import ComposableArchitecture
import Foundation
import RevenueCat

enum PurchaseOutcome: Equatable, Sendable {
    case unlocked
    case cancelled
    /// Ask to Buy: a parent still has to approve it.
    case pending
}

struct PurchasesClient: Sendable {
    /// Starts the SDK and emits whether Pro is unlocked, now and on every change.
    var entitlement: @Sendable () -> AsyncStream<Bool>
    /// The localized price of the one-time purchase, straight from the App Store.
    var price: @Sendable () async throws -> String
    var purchase: @Sendable () async throws -> PurchaseOutcome
    /// Whether restoring found Pro.
    var restore: @Sendable () async throws -> Bool
}

enum PurchasesError: LocalizedError {
    case unavailable

    var errorDescription: String? {
        "The App Store isn't answering right now. Check your connection and try again."
    }
}

extension PurchasesClient: DependencyKey {
    private static let entitlementID = "pro"
    private static let offeringID = "pro"
    /// RevenueCat's public SDK key: made to ship inside the app.
    private static let publicKey = "appl_YMfNzkQpOFhOzUPmlzugcpsHenf"

    private static func startIfNeeded() {
        guard !Purchases.isConfigured else { return }
        Purchases.logLevel = .error
        Purchases.configure(with: Configuration.builder(withAPIKey: publicKey).build())
    }

    private static func isUnlocked(_ info: CustomerInfo?) -> Bool {
        info?.entitlements[entitlementID]?.isActive == true
    }

    private static func package() async throws -> Package {
        startIfNeeded()
        // By name: the project's default offering is an old subscription this app doesn't sell.
        guard let package = try await Purchases.shared.offerings().offering(identifier: offeringID)?.lifetime else {
            throw PurchasesError.unavailable
        }
        return package
    }

    static let liveValue = PurchasesClient(
        entitlement: {
            AsyncStream { continuation in
                let task = Task { @MainActor in
                    startIfNeeded()
                    if let cached = Purchases.shared.cachedCustomerInfo { continuation.yield(isUnlocked(cached)) }
                    for await info in Purchases.shared.customerInfoStream { continuation.yield(isUnlocked(info)) }
                    continuation.finish()
                }
                continuation.onTermination = { _ in task.cancel() }
            }
        },
        price: { try await package().localizedPriceString },
        purchase: {
            do {
                let result = try await Purchases.shared.purchase(package: package())
                if result.userCancelled { return .cancelled }
                return isUnlocked(result.customerInfo) ? .unlocked : .pending
            } catch let error as ErrorCode where error == .paymentPendingError {
                return .pending
            } catch let error as ErrorCode where error == .purchaseCancelledError {
                return .cancelled
            }
        },
        restore: {
            startIfNeeded()
            return isUnlocked(try await Purchases.shared.restorePurchases())
        }
    )

    static let previewValue = PurchasesClient(
        entitlement: { AsyncStream { $0.yield(false) } },
        price: { "$14.99" },
        purchase: { .unlocked },
        restore: { true }
    )
    static let testValue: PurchasesClient = previewValue
}

extension DependencyValues {
    var purchases: PurchasesClient {
        get { self[PurchasesClient.self] }
        set { self[PurchasesClient.self] = newValue }
    }
}
