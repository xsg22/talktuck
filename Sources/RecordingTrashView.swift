import SwiftUI

struct RecordingTrashView: View {
    @ObservedObject private var appLanguage = AppLanguage.shared
    @ObservedObject var state: AppState
    let restored: () -> Void
    @State private var deletion: MeetingRecord?
    var body: some View {
        VStack(alignment: .leading, spacing: 36) {
            VStack(alignment: .leading, spacing: 14) {
                Text(L10n.text("回收站")).font(.system(size: 26, weight: .semibold))
                Text(L10n.text("恢复后，录音、文字和附件会一同回到录音库。"))
                    .font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted)
            }.padding(.bottom, 8)
            if state.trashedHistory.isEmpty {
                VStack(spacing: 14) {
                    Image(systemName: "trash").font(.system(size: 40)).foregroundStyle(TalkTuckTheme.muted)
                    Text(L10n.text("回收站为空")).font(.system(size: 21, weight: .semibold))
                    Text(L10n.text("移入回收站的录音会显示在这里。")).foregroundStyle(TalkTuckTheme.muted)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(spacing: 16) {
                        ForEach(state.trashedHistory) { record in
                            TalkTuckCard {
                                HStack(spacing: 14) {
                                    Image(systemName: "trash")
                                        .font(.system(size: 14, weight: .semibold)).foregroundStyle(TalkTuckTheme.muted)
                                        .frame(width: 36, height: 36)
                                        .background(TalkTuckTheme.quiet, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    VStack(alignment: .leading, spacing: 6) {
                                        Text(record.title).font(.system(size: 14, weight: .semibold))
                                        (Text(record.created, format: .dateTime.month().day()) + Text(" · " + recordingDurationText(record.duration)))
                                            .font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted)
                                    }
                                    Spacer(minLength: 12)
                                    Button(L10n.text("恢复录音")) { if state.restoreTrash(record.id) { restored() } }
                                        .buttonStyle(TalkTuckPrimaryButtonStyle()).disabled(state.locked)
                                    Button(L10n.text("永久删除…"), role: .destructive) { deletion = record }
                                        .buttonStyle(TalkTuckSecondaryButtonStyle(destructive: true)).disabled(state.locked)
                                }.padding(.vertical, 4)
                            }.contentShape(Rectangle()).contextMenu {
                                Button(L10n.text("恢复录音")) { if state.restoreTrash(record.id) { restored() } }.disabled(state.locked)
                                Button(L10n.text("永久删除…"), role: .destructive) { deletion = record }.disabled(state.locked)
                            }
                        }
                    }
                }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .alert(L10n.text("永久删除本机录音？"), isPresented: Binding(get: { deletion != nil }, set: { if !$0 { deletion = nil } }), presenting: deletion) { record in
                Button(L10n.text("取消"), role: .cancel) { deletion = nil }
                Button(L10n.text("永久删除"), role: .destructive) { _ = state.permanentlyDeleteTrash(record.id); deletion = nil }.disabled(state.locked)
            } message: { record in
                Text(record.title + "\n\n" + L10n.text("将永久删除本机回收站中的录音、文字和附件，无法恢复。导入前的原文件和云端、其他设备的音频副本不会由此操作删除。"))
            }
    }
}

struct ConfirmTrashView: View {
    @ObservedObject private var appLanguage = AppLanguage.shared
    @ObservedObject var state: AppState
    let record: MeetingRecord
    @State private var issue = false
    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            Text(L10n.text("移到回收站？")).font(.system(size: 24, weight: .semibold))
            Text(record.title).font(.system(size: 14, weight: .medium)).lineLimit(2)
            Text(L10n.text("转录文本、托管音频和附件一起移入回收站，可以恢复；导入前的源文件保留。"))
                .font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted).lineSpacing(7).fixedSize(horizontal: false, vertical: true)
            if issue { TalkTuckInfo(text: L10n.text("操作尚未完成，请检查错误提示后重试。"), warning: true) }
            HStack {
                Button(L10n.text("取消")) { state.deletionRequest = nil }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(L10n.text("移到回收站")) { issue = !state.confirmTrash(record.id) }
                    .buttonStyle(TalkTuckPrimaryButtonStyle()).disabled(state.locked)
            }
        }.padding(28).frame(width: 470).buttonStyle(TalkTuckSecondaryButtonStyle())
    }
}
