import SwiftUI
import StoreKit

/// TalkTuck 会员：AI 点数余额、点数明细与月度 / 年度会员、点数包的购买入口（Mac App Store 内购）。
struct TalkTuckMembershipPanel: View {
    @ObservedObject var account: TalkTuckAccountStore
    @ObservedObject private var language = AppLanguage.shared
    @State private var purchaser: TalkTuckPurchaseClient?
    @State private var client: TalkTuckCloudClient?
    @State private var products: [Product] = []
    @State private var usage: TalkTuckCloudClient.Usage?
    @State private var entries: [TalkTuckCloudClient.UsageEntry] = []
    @State private var cursor: Int64?
    @State private var scale = 100
    @State private var showEntries = false
    @State private var busy = false
    @State private var message: String?
    @State private var deliveryPending = false
    private let ids = TalkTuckPurchaseClient.Products(monthly: "com.xsg.talktuck.membership.monthly", yearly: "com.xsg.talktuck.membership.yearly", topup: "com.xsg.talktuck.points.1600")

    private var planProducts: [Product] { products.filter { $0.id != ids.topup } }
    private var topupProducts: [Product] { products.filter { $0.id == ids.topup } }

    var body: some View {
        TalkTuckCard(spacing: 18) {
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(L10n.text("TalkTuck 会员")).font(AppTypography.heading)
                    Text(L10n.text("云端文本与语音模型按 AI 点数计费，订阅后每月自动发放点数。"))
                        .font(AppTypography.secondary).foregroundStyle(.secondary)
                }
                Spacer(minLength: 12)
                Text(L10n.text(membershipLabel(usage?.membership)))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(usage?.membership?.status == "active" ? TalkTuckTheme.accent : TalkTuckTheme.muted)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background((usage?.membership?.status == "active" ? TalkTuckTheme.accent : TalkTuckTheme.muted).opacity(0.1), in: Capsule())
                    .fixedSize()
            }
            if let usage {
                HStack(alignment: .lastTextBaseline, spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.text("剩余 AI 点数")).font(AppTypography.secondary).foregroundStyle(.secondary)
                        Text((Double(usage.availableUnits) / Double(max(1, usage.scale))).formatted())
                            .font(AppTypography.displayNumber(36)).foregroundStyle(TalkTuckTheme.ink).monospacedDigit()
                    }
                    Spacer(minLength: 12)
                    VStack(alignment: .trailing, spacing: 8) {
                        if let time = usage.nextExpiry {
                            Text(L10n.format("下次重置：{0}", Date(timeIntervalSince1970: Double(time) / 1000).formatted(date: .abbreviated, time: .omitted)))
                                .font(.system(size: 12)).foregroundStyle(TalkTuckTheme.muted)
                        }
                        Button(L10n.text(showEntries ? "收起明细" : "点数明细")) {
                            showEntries.toggle()
                            if showEntries && entries.isEmpty { Task { await loadEntries(before: nil) } }
                        }
                    }
                }
            } else {
                HStack(spacing: 10) {
                    Text(L10n.text(busy ? "正在读取会员状态…" : "AI 点数暂不可用")).font(AppTypography.secondary).foregroundStyle(.secondary)
                    Spacer()
                    Button(L10n.text("重试")) { Task { await setup() } }.disabled(busy)
                }
            }
            if showEntries {
                VStack(spacing: 0) {
                    if entries.isEmpty && !busy { Text(L10n.text("暂无点数明细")).font(AppTypography.secondary).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6) }
                    ForEach(entries) { entry in
                        HStack(spacing: 12) {
                            Text(L10n.text(entryLabel(entry.kind))).font(AppTypography.secondary)
                            Spacer()
                            Text(Date(timeIntervalSince1970: Double(entry.createdAt) / 1000).formatted(date: .abbreviated, time: .shortened))
                                .font(.system(size: 12)).foregroundStyle(TalkTuckTheme.muted)
                            Text((Double(entry.amount) / Double(max(1, scale))).formatted())
                                .font(AppTypography.secondary.weight(.medium)).monospacedDigit().frame(minWidth: 56, alignment: .trailing)
                        }.padding(.vertical, 8)
                        Divider().overlay(TalkTuckTheme.border)
                    }
                    if let cursor { Button(L10n.text("加载更多")) { Task { await loadEntries(before: cursor) } }.disabled(busy).padding(.top, 8) }
                }
            }
            Divider().overlay(TalkTuckTheme.border)
            VStack(alignment: .leading, spacing: 12) {
                Text(L10n.text("订阅与点数包")).font(AppTypography.body.weight(.semibold)).foregroundStyle(TalkTuckTheme.ink)
                if products.isEmpty {
                    HStack(spacing: 10) {
                        Text(L10n.text("商品暂不可用，请稍后重试。")).font(AppTypography.secondary).foregroundStyle(.secondary)
                        Button(L10n.text("重试")) { Task { await setup() } }.disabled(busy)
                    }
                }
                ForEach(planProducts, id: \.id) { product in
                    productRow(product, primary: product.id == ids.yearly)
                }
                if !topupProducts.isEmpty {
                    Text(L10n.text("点数包")).font(.system(size: 12, weight: .semibold)).foregroundStyle(TalkTuckTheme.muted).padding(.top, 4)
                    ForEach(topupProducts, id: \.id) { product in productRow(product, primary: false) }
                }
            }
            HStack(spacing: 16) {
                Button(L10n.text("恢复购买")) { Task { await restore() } }.disabled(busy || usage?.purchasesAvailable != true)
                if usage?.membership?.status == "active" {
                    Link(L10n.text("管理订阅"), destination: URL(string: "https://apps.apple.com/account/subscriptions")!)
                        .buttonStyle(.plain).foregroundStyle(TalkTuckTheme.accent).underline()
                }
                Spacer(minLength: 0)
                if busy { ProgressView().controlSize(.small) }
            }.font(AppTypography.secondary)
            Text(L10n.text("月付与年付会自动续订，可在 Apple 账户中管理或取消。"))
                .font(.system(size: 12)).foregroundStyle(TalkTuckTheme.muted)
            if let message { Text(message).font(.system(size: 13)).foregroundStyle(TalkTuckTheme.accent).fixedSize(horizontal: false, vertical: true) }
        }
        .task(id: account.userId) { await setup() }
        .onDisappear { purchaser?.stopListening() }
    }

    private func productRow(_ product: Product, primary: Bool) -> some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text(product.displayName).font(AppTypography.body.weight(.medium)).foregroundStyle(TalkTuckTheme.ink)
                Text(product.description).font(.system(size: 12)).foregroundStyle(TalkTuckTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            Button(product.displayPrice) { Task { await buy(product) } }
                .buttonStyle(primary ? AnyButtonStyle(TalkTuckPrimaryButtonStyle()) : AnyButtonStyle(TalkTuckSecondaryButtonStyle()))
                .disabled(busy || deliveryPending || usage?.purchasesAvailable != true)
        }
        .padding(.vertical, 2)
    }

    @MainActor private func setup() async {
        let owner = account.userId
        purchaser?.stopListening()
        usage = nil; entries = []; cursor = nil; showEntries = false; deliveryPending = false
        guard owner != nil else { products = []; return }
        let transport = TalkTuckMembershipTransport(login: {
            guard let access = account.syncAccess else { return nil }
            return (access.server, access.token, access.userId)
        })
        let cloud = TalkTuckCloudClient(transport: transport)
        let purchase = TalkTuckPurchaseClient(products: ids, account: { account.userId }, transport: { path, body in try await transport.post(path, body: body) })
        client = cloud; purchaser = purchase
        let fresh = try? await cloud.usage()
        guard !Task.isCancelled, owner == account.userId else { return }
        usage = fresh
        if fresh?.purchasesAvailable == true { purchase.startListening() }
        let loaded = (try? await purchase.loadProducts()) ?? []
        guard !Task.isCancelled, owner == account.userId else { return }
        products = [ids.monthly, ids.yearly, ids.topup].compactMap { id in loaded.first { $0.id == id } }
    }
    private func membershipLabel(_ membership: TalkTuckCloudClient.Usage.Membership?) -> String {
        switch membership?.status {
        case "active":
            if membership?.plan == "monthly" { return L10n.text("月度会员") }
            if membership?.plan == "yearly" { return L10n.text("年度会员") }
            return L10n.text("已订阅")
        case "inactive": return L10n.text("订阅已结束")
        case "none": return L10n.text("未订阅")
        default: return L10n.text("会员状态暂不可用")
        }
    }
    @MainActor private func buy(_ product: Product) async {
        guard let purchaser else { return }; busy = true; defer { busy = false }
        do {
            switch try await purchaser.purchase(product) {
            case .delivered: message = L10n.text("购买成功，点数已更新。"); usage = try? await client?.usage()
            case .pending: message = L10n.text("购买等待确认，请稍后查看。")
            case .deliveryPending:
                deliveryPending = true
                message = L10n.text("购买等待到账，请尝试恢复购买。")
            case .cancelled: message = nil
            }
        } catch { message = L10n.text("购买暂未完成，请检查账号和网络后重试。") }
    }
    @MainActor private func restore() async {
        guard let purchaser else { return }; busy = true; defer { busy = false }
        do {
            try await purchaser.restore()
            usage = try? await client?.usage()
            deliveryPending = false
            message = L10n.text("购买记录已同步。")
        } catch { message = L10n.text("暂时无法恢复购买，请稍后重试。") }
    }
    @MainActor private func loadEntries(before: Int64?) async {
        guard let client, !busy else { return }; busy = true; defer { busy = false }
        do {
            let page = try await client.usageEntries(before: before)
            guard page.scale > 0 else { throw TalkTuckMembershipTransport.TransportError.invalidResponse }
            scale = page.scale; entries.append(contentsOf: page.entries); cursor = page.nextBefore
        } catch { message = L10n.text("点数明细暂不可用，请稍后重试。") }
    }
    private func entryLabel(_ kind: String) -> String {
        switch kind {
        case "grant": return L10n.text("点数到账")
        case "reserve": return L10n.text("点数预留")
        case "release": return L10n.text("预留退回")
        case "settle": return L10n.text("点数结算")
        case "refund_hold": return L10n.text("退款冻结")
        case "refund_reversed": return L10n.text("退款撤销")
        default: return L10n.text("点数变动")
        }
    }
}

/// 让「主按钮 / 次按钮」两种主题胶囊样式能放进同一个三元表达式。
struct AnyButtonStyle: ButtonStyle {
    private let make: (Configuration) -> AnyView
    init<S: ButtonStyle>(_ style: S) { make = { AnyView(style.makeBody(configuration: $0)) } }
    func makeBody(configuration: Configuration) -> some View { make(configuration) }
}