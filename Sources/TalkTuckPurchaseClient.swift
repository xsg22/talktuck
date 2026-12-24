import Foundation
import StoreKit
import OSLog

/// StoreKit delivery primitive. The caller supplies an authenticated transport
/// and must keep this disabled until the server and product IDs are configured.
@MainActor final class TalkTuckPurchaseClient {
    private static let log = Logger(subsystem: "com.xsg.talktuck", category: "membership")
    struct Products {
        let monthly: String
        let yearly: String
        let topup: String
        var identifiers: Set<String> { [monthly, yearly, topup] }
        var isValid: Bool { identifiers.count == 3 && identifiers.allSatisfy { !$0.isEmpty && $0 == $0.trimmingCharacters(in: .whitespacesAndNewlines) } }
    }
    enum PurchaseError: Error { case notConfigured, loginRequired, accountChanged, bindingInvalid, unverified, unknownProduct, notDelivered }
    enum Outcome { case delivered, pending, deliveryPending, cancelled }
    private struct Binding: Decodable { let appAccountToken: UUID }
    private struct Delivery: Decodable { let status: String }
    typealias Transport = @MainActor (_ path: String, _ body: [String: String]) async throws -> Data
    private let products: Products
    private let transport: Transport
    private let account: @MainActor () -> UUID?
    private var updates: Task<Void, Never>?

    init(products: Products, account: @escaping @MainActor () -> UUID?, transport: @escaping Transport) {
        self.products = products; self.account = account; self.transport = transport
    }
    deinit { updates?.cancel() }

    func loadProducts() async throws -> [Product] {
        guard products.isValid else { throw PurchaseError.notConfigured }
        return try await Product.products(for: products.identifiers)
    }
    func purchase(_ product: Product) async throws -> Outcome {
        Self.log.info("membership_purchase_start version=1")
        guard products.isValid, products.identifiers.contains(product.id) else { throw PurchaseError.unknownProduct }
        guard let user = account() else { throw PurchaseError.loginRequired }
        let binding = try JSONDecoder().decode(Binding.self, from: await transport("v2/me/apple-purchase-binding", [:]))
        guard account() == user else { throw PurchaseError.accountChanged }
        switch try await product.purchase(options: [.appAccountToken(binding.appAccountToken)]) {
        case .success(let verification):
            do {
                try await deliver(verification, expectedAccount: user, expectedToken: binding.appAccountToken)
            } catch {
                Self.log.notice("membership_purchase_delivery_pending version=1")
                return .deliveryPending
            }
            Self.log.info("membership_purchase_delivered version=1")
            return .delivered
        case .pending: Self.log.info("membership_purchase_pending version=1"); return .pending
        case .userCancelled: Self.log.info("membership_purchase_cancelled version=1"); return .cancelled
        @unknown default: throw PurchaseError.notDelivered
        }
    }

    /// Restores only verified transactions for the current account. Consumable
    /// balances are restored from the server ledger, not reconstructed locally.
    func restore() async throws {
        Self.log.info("membership_restore_start version=1")
        guard products.isValid else { throw PurchaseError.notConfigured }
        guard let user = account() else { throw PurchaseError.loginRequired }
        let binding = try JSONDecoder().decode(Binding.self, from: await transport("v2/me/apple-purchase-binding", [:]))
        try await AppStore.sync()
        for await verification in Transaction.currentEntitlements {
            guard account() == user else { throw PurchaseError.accountChanged }
            if case .verified(let transaction) = verification,
               products.identifiers.contains(transaction.productID), transaction.appAccountToken == binding.appAccountToken {
                try await deliver(verification, expectedAccount: user, expectedToken: binding.appAccountToken)
            }
        }
        for await verification in Transaction.unfinished {
            guard account() == user else { throw PurchaseError.accountChanged }
            if case .verified(let transaction) = verification,
               products.identifiers.contains(transaction.productID), transaction.appAccountToken == binding.appAccountToken {
                try await deliver(verification, expectedAccount: user, expectedToken: binding.appAccountToken)
            }
        }
        Self.log.info("membership_restore_completed version=1")
    }

    func startListening() {
        guard updates == nil else { return }
        updates = Task { [weak self] in
            for await verification in Transaction.updates {
                guard !Task.isCancelled, let self else { return }
                guard let user = self.account(),
                      let data = try? await self.transport("v2/me/apple-purchase-binding", [:]),
                      let binding = try? JSONDecoder().decode(Binding.self, from: data) else { continue }
                try? await self.deliver(verification, expectedAccount: user, expectedToken: binding.appAccountToken)
            }
        }
    }
    func stopListening() { updates?.cancel(); updates = nil }

    private func deliver(_ verification: VerificationResult<Transaction>, expectedAccount: UUID, expectedToken: UUID) async throws {
        guard case .verified(let transaction) = verification else { throw PurchaseError.unverified }
        guard account() == expectedAccount else { throw PurchaseError.accountChanged }
        guard transaction.appAccountToken == expectedToken else { throw PurchaseError.bindingInvalid }
        let path: String
        if transaction.productID == products.topup { path = "v2/me/apple-topups" }
        else if [products.monthly, products.yearly].contains(transaction.productID) { path = "v2/me/apple-subscriptions" }
        else { throw PurchaseError.unknownProduct }
        let payload = try await transport(path, ["signedTransaction": verification.jwsRepresentation])
        guard account() == expectedAccount else { throw PurchaseError.accountChanged }
        let result = try JSONDecoder().decode(Delivery.self, from: payload)
        guard result.status == "active" else { throw PurchaseError.notDelivered }
        await transaction.finish()
    }
}
