//
//  PaywallFeature.swift
//  clipboardManager
//
//  The Mahmut Pro window: what it adds, one price, buy or restore.
//

import ComposableArchitecture
import Foundation

@Reducer
struct PaywallFeature {
    @ObservableState
    struct State: Equatable {
        /// The feature that led here; its row is highlighted.
        var highlighted: ProFeature?
        var price: String?
        var isLoadingPrice = false
        var work: Work?
        var message: Message?
        @Shared(.isPro) var isPro

        enum Work: Equatable, Sendable { case buying, restoring }
        struct Message: Equatable, Sendable {
            var text: String
            var isError = false
        }
    }

    enum Action {
        case windowVisibilityChanged(Bool)
        case loadPrice
        case priceLoaded(String?)
        case buyTapped
        case purchaseFinished(PurchaseOutcome)
        case restoreTapped
        case restoreFinished(Bool)
        case failed(String)
        case closeTapped
    }

    private enum CancelID { case price }

    @Dependency(\.purchases) var purchases
    @Dependency(\.paywallWindow) var window

    var body: some ReducerOf<Self> {
        Reduce { state, action in
            switch action {
            case let .windowVisibilityChanged(visible):
                state.message = nil
                guard visible else { return .cancel(id: CancelID.price) }
                return state.price == nil && !state.isPro ? .send(.loadPrice) : .none

            case .loadPrice:
                guard !state.isLoadingPrice else { return .none }
                state.isLoadingPrice = true
                state.message = nil
                return .run { send in
                    await send(.priceLoaded(try? await purchases.price()))
                }

            case let .priceLoaded(price):
                state.isLoadingPrice = false
                state.price = price
                if price == nil {
                    state.message = .init(text: PurchasesError.unavailable.localizedDescription, isError: true)
                }
                return .none

            case .buyTapped:
                guard state.work == nil, !state.isPro else { return .none }
                // The price never loaded: the button says Try Again.
                guard state.price != nil else { return .send(.loadPrice) }
                state.work = .buying
                state.message = nil
                return .run { send in
                    await send(.purchaseFinished(try await purchases.purchase()))
                } catch: { error, send in
                    await send(.failed(error.localizedDescription))
                }

            case let .purchaseFinished(outcome):
                state.work = nil
                switch outcome {
                case .unlocked: state.$isPro.withLock { $0 = true }
                case .cancelled: break
                case .pending: state.message = .init(text: "Waiting for approval. Pro unlocks by itself once it's approved.")
                }
                return .none

            case .restoreTapped:
                guard state.work == nil else { return .none }
                state.work = .restoring
                state.message = nil
                return .run { send in
                    await send(.restoreFinished(try await purchases.restore()))
                } catch: { error, send in
                    await send(.failed(error.localizedDescription))
                }

            case let .restoreFinished(found):
                state.work = nil
                if found {
                    state.$isPro.withLock { $0 = true }
                } else {
                    state.message = .init(text: "No earlier purchase was found for this Apple Account.")
                }
                return .none

            case let .failed(text):
                state.work = nil
                state.message = .init(text: text, isError: true)
                return .none

            case .closeTapped:
                return .run { _ in await window.close() }
            }
        }
    }
}

struct PaywallWindowClient: Sendable {
    var open: @Sendable () async -> Void
    var close: @Sendable () async -> Void
}

extension PaywallWindowClient: TestDependencyKey {
    static let previewValue = PaywallWindowClient(open: {}, close: {})
    static let testValue: PaywallWindowClient = previewValue
}

extension DependencyValues {
    var paywallWindow: PaywallWindowClient {
        get { self[PaywallWindowClient.self] }
        set { self[PaywallWindowClient.self] = newValue }
    }
}
