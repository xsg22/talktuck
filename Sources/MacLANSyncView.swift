import SwiftUI
import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins

/// 侧栏「iPhone 同步」页：设备状态、同步内容选项、配对步骤与最近收进来的录音。
struct MacLANSyncView: View {
    @ObservedObject var state: AppState
    @ObservedObject private var channel: LANSyncChannel
    @ObservedObject private var preferences = LANSyncPreferences.shared
    @ObservedObject private var voiceprints: VoiceprintLibrary
    @ObservedObject private var appLanguage = AppLanguage.shared
    /// 点击最近同步的录音时，由主窗口切回录音库并打开详情。
    var openRecord: (UUID) -> Void = { _ in }

    init(state: AppState, openRecord: @escaping (UUID) -> Void = { _ in }) {
        self.state = state
        self.openRecord = openRecord
        self.channel = state.lanSyncChannel
        self.voiceprints = state.voiceprints
    }

    private var pairedIDs: [String] { channel.trustedDevices.keys.sorted() }
    private var pairedNames: [String] { channel.trustedDevices.values.sorted() }
    private var pairedSummary: String {
        guard let first = pairedNames.first else { return "" }
        return pairedNames.count > 1 ? L10n.format("{0} 等 {1} 台", first, String(pairedNames.count)) : first
    }
    private var deviceTitle: String { pairedNames.isEmpty ? L10n.text("尚未配对 iPhone") : pairedSummary }
    private var statusText: String { preferences.receiveEnabled ? L10n.text(channel.status) : L10n.text("已暂停接收") }
    private var statusColor: Color {
        guard preferences.receiveEnabled else { return TalkTuckTheme.muted }
        if channel.ready { return TalkTuckTheme.positive }
        return channel.code == nil ? TalkTuckTheme.accent : TalkTuckTheme.warning
    }
    private var iphoneRecordings: [MeetingRecord] {
        state.history.filter { $0.source == .iphone }.sorted { $0.created > $1.created }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.text("iPhone 同步")).font(.system(size: 23, weight: .semibold)).foregroundStyle(TalkTuckTheme.ink)
                Text(L10n.text("在同一 Wi-Fi 下与 iPhone 配对，录音、转写、摘要、每日回顾与声纹库会双向同步。"))
                    .font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted).fixedSize(horizontal: false, vertical: true)
            }.padding(.horizontal, 34).padding(.top, 26)
            Divider().overlay(TalkTuckTheme.border).padding(.top, 14)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    deviceCard
                    ViewThatFits(in: .horizontal) {
                        Grid(alignment: .topLeading, horizontalSpacing: 16, verticalSpacing: 16) {
                            GridRow(alignment: .top) {
                                contentCard.frame(minWidth: 420, maxWidth: .infinity)
                                pairingCard.frame(width: 344)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                        VStack(alignment: .leading, spacing: 16) {
                            contentCard
                            pairingCard
                        }
                    }
                    if !iphoneRecordings.isEmpty { recentCard }
                }
                .padding(.horizontal, 34).padding(.top, 20).padding(.bottom, 34)
                .frame(maxWidth: .infinity, alignment: .leading)
            }.background(TalkTuckTheme.window)
        }
        .background(TalkTuckTheme.window).tint(TalkTuckTheme.accent).focusEffectDisabled()
        .onAppear { if preferences.receiveEnabled { state.startLANSync() } }
    }

    // MARK: 设备与同步状态

    private var deviceCard: some View {
        TalkTuckCard(spacing: 16) {
            HStack(alignment: .center, spacing: 14) {
                Image(systemName: "iphone").font(.system(size: 20, weight: .medium)).foregroundStyle(TalkTuckTheme.accent)
                    .frame(width: 46, height: 46)
                    .background(TalkTuckTheme.highlight, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                VStack(alignment: .leading, spacing: 4) {
                    Text(deviceTitle).font(.system(size: 18, weight: .semibold)).foregroundStyle(TalkTuckTheme.ink).lineLimit(1)
                    HStack(spacing: 6) {
                        Circle().fill(statusColor).frame(width: 6, height: 6)
                        Text(statusText).font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted).lineLimit(1)
                    }
                }
                Spacer(minLength: 12)
                if preferences.receiveEnabled {
                    Button(L10n.text("暂停接收")) { preferences.receiveEnabled = false; state.stopLANSync() }
                        .accessibilityIdentifier("lan-sync-receive-toggle")
                } else {
                    Button(L10n.text("开始接收")) { preferences.receiveEnabled = true; state.startLANSync() }
                        .buttonStyle(TalkTuckPrimaryButtonStyle())
                        .accessibilityIdentifier("lan-sync-receive-toggle")
                }
                unpairButton
            }
            if !preferences.receiveEnabled {
                Text(L10n.text("暂停后不会查找或接受 iPhone 的连接，已同步到本机的内容不受影响。"))
                    .font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted).fixedSize(horizontal: false, vertical: true)
            } else if channel.ready {
                HStack(alignment: .center, spacing: 7) {
                    if state.lanSyncActive {
                        ProgressView().controlSize(.mini)
                        Text(L10n.text("正在同步…")).font(.system(size: 13)).foregroundStyle(TalkTuckTheme.muted)
                    } else {
                        Text(L10n.text(state.lanSyncMessage)).font(.system(size: 13)).foregroundStyle(TalkTuckTheme.muted).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .accessibilityIdentifier("lan-sync-status-text")
            }
            if preferences.receiveEnabled, let code = channel.code, !channel.ready {
                VStack(alignment: .leading, spacing: 8) {
                    Text(L10n.text("6 位验证码")).font(.system(size: 11, weight: .semibold)).foregroundStyle(TalkTuckTheme.muted)
                    HStack(alignment: .center, spacing: 12) {
                        Text(code).font(.system(size: 28, weight: .semibold, design: .monospaced)).tracking(3).textSelection(.enabled)
                        Spacer(minLength: 12)
                        Button(L10n.text("验证码相同")) { channel.confirm() }.buttonStyle(TalkTuckPrimaryButtonStyle())
                    }
                    Text(L10n.text("请核对 iPhone 上的验证码，相同后在两端确认。")).font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted)
                }
                .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                .background(TalkTuckTheme.quiet, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .accessibilityIdentifier("lan-verification-panel")
            }
            if state.lanSyncNeedsIPhoneUpgrade {
                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12.5, weight: .semibold))
                    Text(L10n.text("检测到旧版 iPhone App，需要升级 iPhone App 后才能同步。"))
                        .font(.system(size: 13, weight: .medium))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(TalkTuckTheme.danger)
                .accessibilityIdentifier("lan-sync-iphone-upgrade-required")
            }
            if let error = state.lanSyncError { Text(L10n.text(error)).foregroundStyle(TalkTuckTheme.danger) }
            Divider().overlay(TalkTuckTheme.border)
            HStack(alignment: .top, spacing: 24) {
                statColumn("\(iphoneRecordings.count)", unit: L10n.text("条"), label: L10n.text("已同步录音"))
                statColumn("\(voiceprints.usableCount)", unit: L10n.text("位"), label: L10n.text("声纹人物"))
                statColumn("\(state.dailyReviews.byDay.count)", unit: L10n.text("天"), label: L10n.text("每日回顾"))
                VStack(alignment: .leading, spacing: 3) {
                    lastReceivedValue.lineLimit(1).minimumScaleFactor(0.85).frame(height: 30, alignment: .leading)
                    Text(L10n.text("最近收到")).font(.system(size: 11, weight: .medium)).foregroundStyle(TalkTuckTheme.muted)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    @ViewBuilder private var unpairButton: some View {
        if pairedIDs.count == 1, let id = pairedIDs.first {
            Button(L10n.text("解除配对")) { channel.forget(id) }.accessibilityIdentifier("lan-unpair-" + id)
        } else if pairedIDs.count > 1 {
            Menu(L10n.text("解除配对")) {
                ForEach(pairedIDs, id: \.self) { id in
                    Button(channel.trustedDevices[id] ?? "iPhone") { channel.forget(id) }
                }
            }.menuStyle(.borderlessButton).fixedSize()
        }
    }

    @ViewBuilder private var lastReceivedValue: some View {
        if let date = state.lanLastReceivedAt {
            Text(date.formatted(.dateTime.month().day().hour().minute().locale(L10n.locale)))
                .font(.system(size: 17, weight: .semibold)).foregroundStyle(TalkTuckTheme.ink)
        } else {
            Text(L10n.text("尚未收到")).font(.system(size: 15, weight: .semibold)).foregroundStyle(TalkTuckTheme.muted)
        }
    }

    private func statColumn(_ value: String, unit: String, label: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value).font(AppTypography.displayTitle(24)).foregroundStyle(TalkTuckTheme.ink).lineLimit(1)
                Text(unit).font(.system(size: 12, weight: .medium)).foregroundStyle(TalkTuckTheme.muted).lineLimit(1)
            }.frame(height: 30, alignment: .leading)
            Text(label).font(.system(size: 11, weight: .medium)).foregroundStyle(TalkTuckTheme.muted)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: 同步内容

    private var contentCard: some View {
        SyncPanel(spacing: 12) {
            Text(L10n.text("同步内容")).font(AppTypography.heading)
            Text(L10n.text("录音、转写、摘要、重点与照片会在两台设备间双向同步，保持两边一致。"))
                .font(.system(size: 11.5)).foregroundStyle(TalkTuckTheme.muted).fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 8) {
                contentRow(L10n.text("声纹"), detail: L10n.text("完整声纹库，用于本机说话人匹配"), symbol: "person.wave.2",
                           isOn: Binding(get: { preferences.receiveVoiceprints }, set: { next in
                               preferences.receiveVoiceprints = next
                               if !next { state.dropSyncedVoiceprints() }
                           }), id: "lan-content-voiceprints")
                contentRow(L10n.text("每日回顾"), detail: L10n.text("关闭后按本机录音整理"), symbol: "sun.max",
                           isOn: Binding(get: { preferences.receiveDailyReviews }, set: { next in
                               preferences.receiveDailyReviews = next
                               if !next { state.dropSyncedDailyReviews() }
                           }), id: "lan-content-daily-reviews")
            }
            Spacer(minLength: 0)
            Text(L10n.text("关闭的项目会在下次同步时从这台 Mac 移除。"))
                .font(.system(size: 11.5)).foregroundStyle(TalkTuckTheme.muted).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func contentRow(_ title: String, detail: String, symbol: String, isOn: Binding<Bool>, id: String) -> some View {
        rowShell(title: title, detail: detail, symbol: symbol) {
            Toggle("", isOn: isOn).labelsHidden().toggleStyle(.switch).tint(TalkTuckTheme.positive).accessibilityLabel(title)
        }
        .accessibilityIdentifier(id)
    }

    private func rowShell<Accessory: View>(title: String, detail: String, symbol: String, @ViewBuilder accessory: () -> Accessory) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: symbol).font(.system(size: 13, weight: .medium)).foregroundStyle(TalkTuckTheme.accent)
                .frame(width: 30, height: 30)
                .background(TalkTuckTheme.highlight, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(TalkTuckTheme.ink).lineLimit(1)
                Text(detail).font(.system(size: 11.5)).foregroundStyle(TalkTuckTheme.muted).lineLimit(1)
            }
            Spacer(minLength: 8)
            accessory()
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(TalkTuckTheme.quiet, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: 配对步骤

    private var pairingCard: some View {
        SyncPanel(spacing: 12) {
            Text(pairedNames.isEmpty ? L10n.text("配对 iPhone") : L10n.text("配对另一台 iPhone")).font(AppTypography.heading)
            HStack(alignment: .center, spacing: 14) {
                appStoreQR
                VStack(alignment: .leading, spacing: 8) {
                    Text(L10n.text("下载 TalkTuck iPhone 版")).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(TalkTuckTheme.ink)
                    Link(L10n.text("在 App Store 查看"), destination: AppStoreQR.url).font(.system(size: 12, weight: .semibold))
                }
                Spacer(minLength: 0)
            }
            Text(L10n.text("用 iPhone 相机扫码，或在 App Store 搜索「TalkTuck」。"))
                .font(.system(size: 12)).foregroundStyle(TalkTuckTheme.muted).fixedSize(horizontal: false, vertical: true)
            Divider().overlay(TalkTuckTheme.border)
            VStack(alignment: .leading, spacing: 10) {
                stepRow(1, L10n.text("iPhone 打开 TalkTuck → 设置 → 同步到 Mac"))
                stepRow(2, L10n.text("两台设备连同一个 Wi-Fi，选择这台 Mac"))
                stepRow(3, L10n.text("核对两端 6 位验证码，点击「验证码相同」"))
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder private var appStoreQR: some View {
        if let image = AppStoreQR.image {
            Image(nsImage: image).interpolation(.none).resizable()
                .frame(width: 88, height: 88)
                .padding(6)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(TalkTuckTheme.border, lineWidth: 1))
                .accessibilityLabel(L10n.text("TalkTuck App Store 二维码"))
        } else {
            Image(systemName: "qrcode").font(.system(size: 40)).foregroundStyle(TalkTuckTheme.muted)
                .frame(width: 100, height: 100)
                .background(TalkTuckTheme.quiet, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }

    private func stepRow(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(String(number)).font(.system(size: 11, weight: .bold)).foregroundStyle(TalkTuckTheme.ink)
                .frame(width: 20, height: 20)
                .background(TalkTuckTheme.quiet, in: Circle())
                .overlay(Circle().stroke(TalkTuckTheme.border, lineWidth: 1))
            Text(text).font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.ink).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    // MARK: 最近从 iPhone 同步

    private var recentCard: some View {
        TalkTuckCard(spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(L10n.text("最近从 iPhone 同步")).font(AppTypography.heading)
                Spacer(minLength: 12)
                Text(L10n.format("共 {0} 条", String(iphoneRecordings.count))).font(.system(size: 12)).foregroundStyle(TalkTuckTheme.muted)
            }
            VStack(spacing: 0) {
                ForEach(Array(iphoneRecordings.prefix(5).enumerated()), id: \.element.id) { index, record in
                    if index > 0 { Divider().overlay(TalkTuckTheme.border) }
                    Button { openRecord(record.id) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "iphone").font(.system(size: 13, weight: .medium)).foregroundStyle(TalkTuckTheme.accent)
                                .frame(width: 30, height: 30)
                                .background(TalkTuckTheme.highlight, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(record.title).font(AppTypography.body.weight(.medium)).foregroundStyle(TalkTuckTheme.ink).lineLimit(1)
                                Text(recordSubtitle(record)).font(.system(size: 12)).foregroundStyle(TalkTuckTheme.muted).lineLimit(1)
                            }
                            Spacer(minLength: 12)
                            Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(TalkTuckTheme.muted.opacity(0.7))
                        }
                        .padding(.vertical, 8).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                        .accessibilityLabel(record.title + ", " + recordSubtitle(record))
                }
            }
        }
    }

    private func recordSubtitle(_ record: MeetingRecord) -> String {
        var parts = [record.created.formatted(.dateTime.month().day().hour().minute().locale(L10n.locale))]
        if record.audioRemoved == true { parts.append(L10n.text("音频已删除")) }
        else if let label = record.lanTranscriptionLabel { parts.append(L10n.text(label)) }
        return parts.joined(separator: " · ")
    }
}

/// iPhone 版 TalkTuck 的 App Store 页面二维码，供 Mac 端直接扫码下载。
private enum AppStoreQR {
    static let url = URL(string: "https://apps.apple.com/cn/app/talktuck/id6833743118")!
    static let image: NSImage? = {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(url.absoluteString.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let context = CIContext()
        guard let cgImage = context.createCGImage(output, from: output.extent) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }()
}


/// 与 TalkTuckCard 同款外观、但允许在等高行里向下撑满的卡片容器。
private struct SyncPanel<Content: View>: View {
    var spacing: CGFloat = 12
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: spacing) { content }
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(TalkTuckTheme.surface, in: RoundedRectangle(cornerRadius: 17, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 17, style: .continuous).stroke(TalkTuckTheme.border, lineWidth: 1))
    }
}
