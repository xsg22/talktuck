import SwiftUI

struct MacLANSyncView: View {
    @ObservedObject var state: AppState
    @ObservedObject private var channel: LANSyncChannel
    init(state: AppState) { self.state = state; self.channel = state.lanSyncChannel }

    private var idle: Bool { channel.status == "未连接" || channel.status.hasPrefix("连接中断") }
    private var statusColor: Color { channel.ready ? TalkTuckTheme.positive : (idle ? TalkTuckTheme.warning : TalkTuckTheme.accent) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            TalkTuckPageHeader(title: L10n.text("从 iPhone 同步"), subtitle: L10n.text("在 iPhone 的设置中打开“同步到 Mac”。")) { EmptyView() }
            TalkTuckCard(spacing: 14) {
                Text(L10n.text("录音、转录、摘要和每日回顾将复制到此 Mac；Mac 上的修改会保留。"))
                HStack(spacing: 8) {
                    Circle().fill(statusColor).frame(width: 7, height: 7)
                    Text(L10n.text(channel.status)).foregroundStyle(TalkTuckTheme.muted)
                    Spacer(minLength: 12)
                    if idle { Button(L10n.text("开始接收")) { state.startLANSync() } }
                }
                if channel.ready { Text(L10n.text(state.lanSyncMessage)).foregroundStyle(TalkTuckTheme.muted) }
                if let code = channel.code, !channel.ready {
                    Text(code).font(.system(.title, design: .monospaced)).textSelection(.enabled)
                    Text(L10n.text("请核对 iPhone 上的验证码，相同后在两端确认。"))
                    Button(L10n.text("验证码相同")) { channel.confirm() }
                }
                if let error = state.lanSyncError { Text(L10n.text(error)).foregroundStyle(TalkTuckTheme.danger) }
                if !channel.trustedDevices.isEmpty {
                    Divider().overlay(TalkTuckTheme.border)
                    Text(L10n.text("已配对设备")).font(.headline)
                    ForEach(channel.trustedDevices.keys.sorted(), id: \.self) { id in
                        HStack(spacing: 12) {
                            Image(systemName: "iphone").font(.system(size: 14, weight: .medium)).foregroundStyle(TalkTuckTheme.accent)
                                .frame(width: 34, height: 34)
                                .background(TalkTuckTheme.highlight, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            Text(channel.trustedDevices[id] ?? "iPhone").font(AppTypography.body.weight(.medium))
                            Spacer(minLength: 12)
                            Button(L10n.text("解除配对")) { channel.forget(id) }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }.onAppear { state.startLANSync() }
    }
}