import SwiftUI
import AppKit

/// 侧栏「声纹」页：同步或录制个人声纹库、查看样本，并在本地转写后按声纹匹配说话人姓名。
struct VoiceprintSettingsView: View {
    @ObservedObject var state: AppState
    @ObservedObject private var library: VoiceprintLibrary
    @ObservedObject private var modelStore = VoiceprintModelStore.shared
    @ObservedObject private var appLanguage = AppLanguage.shared
    /// 点击「去 iPhone 同步」时由主窗口切到 iPhone 同步页。
    var openSync: () -> Void = {}

    @State private var selectedPerson: UUID?
    @State private var recording: VoiceprintRecordingRequest?
    @State private var pendingDeletion: VoiceprintPerson?
    @State private var nameDraft = ""
    @State private var aliasesDraft = ""

    init(state: AppState, openSync: @escaping () -> Void = {}) {
        self.state = state
        self.openSync = openSync
        self.library = state.voiceprints
    }

    private var selected: VoiceprintPerson? {
        guard let selectedPerson else { return nil }
        return library.people.first { $0.id == selectedPerson }
    }

    private var statusText: String {
        if modelStore.downloading { return L10n.text("正在下载声纹模型") }
        if !modelStore.installed { return L10n.text("声纹模型尚未下载") }
        if library.usableCount == 0 { return L10n.text("模型已就绪 · 还没有可匹配的声纹") }
        return library.automatic ? L10n.text("自动匹配已开启 · 本地转写后为发言人匹配姓名") : L10n.text("自动匹配已关闭")
    }

    private var statusColor: Color {
        if !modelStore.installed || modelStore.downloading { return TalkTuckTheme.warning }
        if library.usableCount == 0 || !library.automatic { return TalkTuckTheme.muted }
        return TalkTuckTheme.positive
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.text("声纹识别")).font(.system(size: 23, weight: .semibold)).foregroundStyle(TalkTuckTheme.ink)
                Text(L10n.text("录制你的声音，或把 iPhone 的完整声纹库同步到这台 Mac；本地转写区分说话人后会自动匹配姓名。声纹只保存在你的设备上。"))
                    .font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted).fixedSize(horizontal: false, vertical: true)
            }.padding(.horizontal, 34).padding(.top, 22)
            Divider().overlay(TalkTuckTheme.border).padding(.top, 12)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    heroCard
                    ViewThatFits(in: .horizontal) {
                        if selected != nil {
                            Grid(alignment: .topLeading, horizontalSpacing: 16, verticalSpacing: 16) {
                                GridRow(alignment: .top) {
                                    libraryPanel.frame(minWidth: 420, maxWidth: .infinity)
                                    detailPanel.frame(width: 360)
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                            VStack(alignment: .leading, spacing: 16) {
                                libraryPanel
                                detailPanel
                            }
                        } else {
                            libraryPanel.frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    footerNote
                }
                .padding(.horizontal, 34).padding(.top, 16).padding(.bottom, 24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }.background(TalkTuckTheme.window)
        }
        .background(TalkTuckTheme.window).tint(TalkTuckTheme.accent).focusEffectDisabled()
        .onAppear {
            if selectedPerson == nil || !library.people.contains(where: { $0.id == selectedPerson }) {
                selectedPerson = library.people.first?.id
            }
            syncDrafts()
        }
        .onChange(of: library.people.map(\.id)) { _, ids in
            if let selectedPerson, !ids.contains(selectedPerson) { self.selectedPerson = ids.first }
            if selectedPerson == nil { selectedPerson = ids.first }
            syncDrafts()
        }
        .onChange(of: selectedPerson) { _, _ in syncDrafts() }
        .sheet(item: $recording) { request in
            VoiceprintRecordingSheet(kind: request.kind, library: library, modelStore: modelStore) { id in
                selectedPerson = id
            }
        }
        .confirmationDialog(L10n.text("删除人物声纹？"), isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }), titleVisibility: .visible) {
            Button(L10n.text("删除声纹"), role: .destructive) {
                if let person = pendingDeletion { library.removePerson(person.id) }
                pendingDeletion = nil
            }
            Button(L10n.text("取消"), role: .cancel) { pendingDeletion = nil }
        } message: {
            if let person = pendingDeletion {
                Text(L10n.format("会移除「{0}」及其全部声纹样本，之后的录音不会再匹配到这个姓名。", person.name))
            }
        }
    }

    // MARK: 顶部状态与录制入口

    private var heroCard: some View {
        TalkTuckCard(spacing: 12) {
            HStack(alignment: .center, spacing: 14) {
                Image(systemName: "person.wave.2").font(.system(size: 20, weight: .medium)).foregroundStyle(TalkTuckTheme.accent)
                    .frame(width: 46, height: 46)
                    .background(TalkTuckTheme.highlight, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                VStack(alignment: .leading, spacing: 4) {
                    Text(library.usableCount > 0 ? L10n.format("已启用 {0} 位人物", String(library.usableCount)) : L10n.text("还没有可匹配的声纹"))
                        .font(.system(size: 18, weight: .semibold)).foregroundStyle(TalkTuckTheme.ink).lineLimit(1)
                    HStack(spacing: 6) {
                        Circle().fill(statusColor).frame(width: 6, height: 6)
                        Text(statusText).font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.muted).lineLimit(1)
                    }
                }
                Spacer(minLength: 12)
                Button(L10n.text("录制我的声音")) { recording = VoiceprintRecordingRequest(kind: .myVoice) }
                    .buttonStyle(TalkTuckPrimaryButtonStyle())
                    .disabled(!library.modelReady || library.enrolling)
                    .accessibilityIdentifier("voiceprint-record-self")
                Button(L10n.text("添加其他人的声音")) { recording = VoiceprintRecordingRequest(kind: .newOther) }
                    .buttonStyle(TalkTuckSecondaryButtonStyle())
                    .disabled(!library.modelReady || library.enrolling)
                    .accessibilityIdentifier("voiceprint-add-other")
            }
            if !modelStore.installed || modelStore.downloading { modelDownloadRow }
            Divider().overlay(TalkTuckTheme.border)
            HStack(alignment: .top, spacing: 24) {
                statColumn("\(library.usableCount)", unit: L10n.text("位"), label: L10n.text("可匹配人物"))
                statColumn("\(library.totalSampleCount)", unit: L10n.text("个"), label: L10n.text("声纹样本"))
                syncColumn
            }
        }
    }

    private var modelDownloadRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: "arrow.down.circle").font(.system(size: 15, weight: .medium)).foregroundStyle(TalkTuckTheme.accent)
                    .frame(width: 30, height: 30).background(TalkTuckTheme.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.text("声纹模型 · 约 34 MB")).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(TalkTuckTheme.ink)
                    Text(L10n.text(modelStore.downloading && !modelStore.status.isEmpty ? modelStore.status : "CAM++ 说话人向量与重叠检测模型，下载后保存在本机，用于录制和匹配声纹。"))
                        .font(.system(size: 11.5)).foregroundStyle(TalkTuckTheme.muted).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                if modelStore.downloading {
                    HStack(spacing: 8) {
                        ProgressView(value: modelStore.progress).frame(width: 86)
                        Text("\(Int((modelStore.progress * 100).rounded()))%").font(.system(size: 12, weight: .semibold)).foregroundStyle(TalkTuckTheme.muted).monospacedDigit().frame(width: 38, alignment: .trailing)
                        Button(L10n.text("取消")) { modelStore.cancel() }.buttonStyle(TalkTuckSecondaryButtonStyle())
                    }
                } else {
                    Button(L10n.text("下载声纹模型")) { modelStore.download() }
                        .buttonStyle(TalkTuckPrimaryButtonStyle())
                        .accessibilityIdentifier("voiceprint-download-model")
                }
            }
            if let error = modelStore.error {
                Text(error).font(.system(size: 12)).foregroundStyle(TalkTuckTheme.danger).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(TalkTuckTheme.quiet, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityIdentifier("voiceprint-model-row")
    }

    private func statColumn(_ value: String, unit: String, label: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value).font(AppTypography.displayTitle(24)).foregroundStyle(TalkTuckTheme.ink).lineLimit(1)
                Text(unit).font(.system(size: 12, weight: .medium)).foregroundStyle(TalkTuckTheme.muted).lineLimit(1)
            }.frame(height: 26, alignment: .leading)
            Text(label).font(.system(size: 11, weight: .medium)).foregroundStyle(TalkTuckTheme.muted)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var syncColumn: some View {
        VStack(alignment: .leading, spacing: 3) {
            Group {
                if let date = library.syncedAt {
                    Text(date.formatted(.dateTime.month().day().hour().minute().locale(L10n.locale)))
                } else {
                    Text(L10n.text("尚未同步")).foregroundStyle(TalkTuckTheme.muted)
                }
            }
            .font(.system(size: 17, weight: .semibold)).foregroundStyle(TalkTuckTheme.ink).lineLimit(1).minimumScaleFactor(0.85)
            .frame(height: 26, alignment: .leading)
            Text(L10n.text("iPhone 声纹同步")).font(.system(size: 11, weight: .medium)).foregroundStyle(TalkTuckTheme.muted)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: 声纹库

    private var libraryPanel: some View {
        VoiceprintPanel(spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(L10n.text("声纹库")).font(AppTypography.heading)
                Spacer(minLength: 12)
                Text(L10n.format("{0} 位人物", String(library.people.count))).font(.system(size: 12)).foregroundStyle(TalkTuckTheme.muted)
            }
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 12) {
                    Image(systemName: "sparkle.magnifyingglass").font(.system(size: 13, weight: .medium)).foregroundStyle(TalkTuckTheme.accent)
                        .frame(width: 28, height: 28).background(TalkTuckTheme.highlight, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.text("转写后自动匹配说话人")).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(TalkTuckTheme.ink)
                        Text(L10n.text("关闭后保留声纹库，但新的转写不会按声纹改名。")).font(.system(size: 11.5)).foregroundStyle(TalkTuckTheme.muted)
                    }
                    Spacer(minLength: 8)
                    Toggle("", isOn: Binding(get: { library.automatic }, set: { library.setAutomatic($0) }))
                        .labelsHidden().toggleStyle(.switch).tint(TalkTuckTheme.positive)
                        .accessibilityLabel(L10n.text("转写后自动匹配说话人"))
                        .accessibilityIdentifier("voiceprint-automatic")
                }
                HStack(alignment: .center, spacing: 12) {
                    Image(systemName: "dial.medium").font(.system(size: 13, weight: .medium)).foregroundStyle(TalkTuckTheme.accent)
                        .frame(width: 28, height: 28).background(TalkTuckTheme.highlight, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.text("声纹匹配阈值")).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(TalkTuckTheme.ink)
                        Text(L10n.text("越高越严格，默认 55；越高越不容易误认陌生声音。")).font(.system(size: 11.5)).foregroundStyle(TalkTuckTheme.muted)
                    }
                    Spacer(minLength: 8)
                    HStack(spacing: 8) {
                        Text("\(library.matchingThreshold)").font(.system(size: 14, weight: .semibold)).foregroundStyle(TalkTuckTheme.ink).monospacedDigit().frame(width: 24, alignment: .trailing)
                        Stepper("", value: Binding(get: { library.matchingThreshold }, set: { library.setMatchingThreshold($0) }), in: 1...95)
                            .labelsHidden()
                            .accessibilityLabel(L10n.text("声纹匹配阈值"))
                            .accessibilityIdentifier("voiceprint-threshold")
                    }
                }
            }
            Divider().overlay(TalkTuckTheme.border)
            if library.people.isEmpty {
                emptyLibrary
            } else {
                VStack(spacing: 2) {
                    ForEach(library.people) { person in personRow(person) }
                }
            }
            Divider().overlay(TalkTuckTheme.border)
            VStack(alignment: .leading, spacing: 9) {
                Text(L10n.text("声纹怎么用")).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(TalkTuckTheme.ink)
                guideRow(1, L10n.text("录制自己的声音，或在 iPhone 上同步声纹库到这台 Mac"))
                guideRow(2, L10n.text("在「语音模型」准备好本地语音模型，录音转写时会自动区分不同的说话人"))
                guideRow(3, L10n.text("打开「转写后自动匹配说话人」，发言人名称会自动换成声纹里的姓名，仍可手动修改或合并"))
                HStack(alignment: .center, spacing: 10) {
                    Image(systemName: "iphone").font(.system(size: 13, weight: .medium)).foregroundStyle(TalkTuckTheme.accent)
                    Text(L10n.text("在 iPhone 同步里开启「声纹」，完整声纹库会随录音同步过来。"))
                        .font(.system(size: 12)).foregroundStyle(TalkTuckTheme.muted).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button(L10n.text("去同步设置"), action: openSync).buttonStyle(TalkTuckSecondaryButtonStyle())
                        .accessibilityIdentifier("voiceprint-open-sync")
                }
                .padding(.top, 2)
            }
            Spacer(minLength: 0)
            Button {
                recording = VoiceprintRecordingRequest(kind: .newOther)
            } label: {
                Label(L10n.text("添加其他人的声音"), systemImage: "plus")
            }
            .buttonStyle(TalkTuckSecondaryButtonStyle())
            .frame(maxWidth: .infinity, alignment: .leading)
            .disabled(!library.modelReady || library.enrolling)
            .accessibilityIdentifier("voiceprint-library-add")
        }
    }

    private var emptyLibrary: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.text("还没有声纹人物")).font(.system(size: 14, weight: .semibold)).foregroundStyle(TalkTuckTheme.ink)
            Text(L10n.text("在上方录制你的声音；如果 iPhone 上已经建立声纹，在 iPhone 同步里开启「声纹」后同步一次就会出现在这里。"))
                .font(.system(size: 12)).foregroundStyle(TalkTuckTheme.muted).fixedSize(horizontal: false, vertical: true)
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(TalkTuckTheme.quiet, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityIdentifier("voiceprint-empty-library")
    }

    private func personRow(_ person: VoiceprintPerson) -> some View {
        let isSelected = selectedPerson == person.id
        return Button { selectedPerson = person.id } label: {
            HStack(spacing: 11) {
                avatar(person, size: 32)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(person.name).font(.system(size: 14, weight: .semibold)).foregroundStyle(TalkTuckTheme.ink).lineLimit(1)
                        if library.myPersonID == person.id { badge(L10n.text("我"), tint: TalkTuckTheme.highlight, ink: TalkTuckTheme.highlightInk) }
                        if !person.enabled { badge(L10n.text("已停用"), tint: TalkTuckTheme.quiet, ink: TalkTuckTheme.muted) }
                        else if !library.hasUsableVoiceprint(person) { badge(L10n.text("待核对"), tint: TalkTuckTheme.quiet, ink: TalkTuckTheme.warning) }
                    }
                    if let alias = person.aliases?.first, !alias.isEmpty {
                        Text(L10n.format("别名：{0}", alias)).font(.system(size: 11.5)).foregroundStyle(TalkTuckTheme.muted).lineLimit(1)
                    } else {
                        Text(L10n.format("{0} 个样本", String(person.samples.count))).font(.system(size: 11.5)).foregroundStyle(TalkTuckTheme.muted).lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if person.aliases?.isEmpty == false { Text(L10n.format("{0} 个样本", String(person.samples.count))).font(.system(size: 11.5)).foregroundStyle(TalkTuckTheme.muted) }
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(TalkTuckTheme.muted.opacity(0.7))
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isSelected ? TalkTuckTheme.selection : Color.clear, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("voiceprint-person-" + person.id.uuidString)
    }

    private func avatar(_ person: VoiceprintPerson, size: CGFloat) -> some View {
        Text(String(person.name.prefix(1)))
            .font(.system(size: size * 0.42, weight: .semibold)).foregroundStyle(TalkTuckTheme.ink)
            .frame(width: size, height: size).background(TalkTuckTheme.avatar, in: Circle())
    }

    private func badge(_ text: String, tint: Color, ink: Color) -> some View {
        Text(text).font(.system(size: 10, weight: .semibold)).foregroundStyle(ink)
            .padding(.horizontal, 6).padding(.vertical, 2).background(tint, in: Capsule())
    }

    // MARK: 人物详情

    private var detailPanel: some View {
        VoiceprintPanel(spacing: 10) {
            if let person = selected {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 10) {
                        avatar(person, size: 40)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(person.name).font(.system(size: 17, weight: .semibold)).foregroundStyle(TalkTuckTheme.ink).lineLimit(1)
                            Text(detailSubtitle(person)).font(.system(size: 12)).foregroundStyle(TalkTuckTheme.muted).lineLimit(1)
                        }
                        Spacer(minLength: 8)
                    }
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text(L10n.text("姓名")).font(.system(size: 11, weight: .semibold)).foregroundStyle(TalkTuckTheme.muted)
                    HStack(spacing: 8) {
                        TextField(L10n.text("姓名"), text: $nameDraft)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit { commitName(person) }
                            .accessibilityIdentifier("voiceprint-name-field")
                        if nameDraft.trimmingCharacters(in: .whitespacesAndNewlines) != person.name {
                            Button(L10n.text("保存")) { commitName(person) }.buttonStyle(TalkTuckSecondaryButtonStyle())
                                .disabled(nameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text(L10n.text("其他称呼")).font(.system(size: 11, weight: .semibold)).foregroundStyle(TalkTuckTheme.muted)
                    HStack(spacing: 8) {
                        TextField(L10n.text("例如：老板、阿杰（用逗号分隔）"), text: $aliasesDraft)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit { commitAliases(person) }
                            .accessibilityIdentifier("voiceprint-alias-field")
                        if aliasesDraft.trimmingCharacters(in: .whitespacesAndNewlines) != (person.aliases ?? []).joined(separator: "、") {
                            Button(L10n.text("保存")) { commitAliases(person) }.buttonStyle(TalkTuckSecondaryButtonStyle())
                        }
                    }
                }
                Toggle(isOn: Binding(get: { person.enabled }, set: { library.setEnabled($0, for: person.id) })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.text("用于识别")).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(TalkTuckTheme.ink)
                        Text(L10n.text("关闭后保留声纹样本，但不会参与说话人匹配。")).font(.system(size: 11.5)).foregroundStyle(TalkTuckTheme.muted)
                    }
                }
                .toggleStyle(.switch).tint(TalkTuckTheme.positive)
                .accessibilityIdentifier("voiceprint-person-enabled")
                Divider().overlay(TalkTuckTheme.border)
                HStack(alignment: .firstTextBaseline) {
                    Text(L10n.text("声纹样本")).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(TalkTuckTheme.ink)
                    Spacer(minLength: 8)
                    Text(L10n.format("共 {0} 个", String(person.samples.count))).font(.system(size: 11.5)).foregroundStyle(TalkTuckTheme.muted)
                }
                if person.samples.isEmpty {
                    Text(L10n.text("还没有声纹样本，录制一次即可用于匹配。"))
                        .font(.system(size: 12)).foregroundStyle(TalkTuckTheme.muted).fixedSize(horizontal: false, vertical: true)
                } else {
                    VStack(spacing: 4) {
                        ForEach(person.samples) { sample in sampleRow(sample, person: person) }
                    }
                }
                Spacer(minLength: 4)
                HStack(spacing: 10) {
                    Button(L10n.text("录制声纹样本")) { recording = VoiceprintRecordingRequest(kind: .person(person.id)) }
                        .buttonStyle(TalkTuckSecondaryButtonStyle())
                        .disabled(!library.modelReady || library.enrolling)
                        .accessibilityIdentifier("voiceprint-record-sample")
                    Spacer(minLength: 8)
                    Button(L10n.text("删除人物声纹")) { pendingDeletion = person }
                        .buttonStyle(TalkTuckSecondaryButtonStyle(destructive: true))
                        .accessibilityIdentifier("voiceprint-delete-person")
                }
            } else {
                emptyDetail
            }
        }
    }

    private func detailSubtitle(_ person: VoiceprintPerson) -> String {
        var parts: [String] = []
        if library.myPersonID == person.id { parts.append(L10n.text("我的声音")) }
        if library.hasUsableVoiceprint(person) { parts.append(L10n.text("可用于匹配")) } else { parts.append(L10n.text("暂无可用样本")) }
        return parts.joined(separator: " · ")
    }

    private func sampleRow(_ sample: VoiceprintSample, person: VoiceprintPerson) -> some View {
        HStack(spacing: 9) {
            Image(systemName: sample.needsReview == true ? "exclamationmark.triangle" : (library.isLocalSample(sample.id) ? "mic" : "iphone"))
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(sample.needsReview == true ? TalkTuckTheme.warning : TalkTuckTheme.accent)
                .frame(width: 26, height: 26)
                .background(TalkTuckTheme.quiet, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(sample.needsReview == true ? L10n.text("需要重新录制核对") : (library.isLocalSample(sample.id) ? L10n.text("本机录制") : L10n.text("同步自 iPhone")))
                    .font(.system(size: 12.5, weight: .medium)).foregroundStyle(TalkTuckTheme.ink).lineLimit(1)
                Text(sample.created.formatted(.dateTime.year().month().day().locale(L10n.locale)))
                    .font(.system(size: 11)).foregroundStyle(TalkTuckTheme.muted)
            }
            Spacer(minLength: 6)
            if library.sampleHasAudio(sample) {
                Button {
                    library.playSample(sample)
                } label: {
                    Image(systemName: library.playingSample == sample.id ? "stop.fill" : "play.fill").font(.system(size: 10, weight: .semibold))
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.borderless)
                .help(library.playingSample == sample.id ? L10n.text("停止试听") : L10n.text("试听声纹样本"))
            }
            Button {
                library.removeSample(sample.id, from: person.id)
            } label: {
                Image(systemName: "trash").font(.system(size: 11, weight: .medium)).foregroundStyle(TalkTuckTheme.muted)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.borderless)
            .help(L10n.text("删除样本"))
            .accessibilityLabel(L10n.text("删除样本"))
        }
        .padding(.horizontal, 9).padding(.vertical, 5)
        .background(TalkTuckTheme.quiet, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var emptyDetail: some View {
        VStack(alignment: .leading, spacing: 10) {
            Image(systemName: "person.crop.circle.badge.questionmark")
                .font(.system(size: 24, weight: .medium)).foregroundStyle(TalkTuckTheme.accent)
            Text(L10n.text("选择左侧的人物查看姓名、别名与声纹样本。"))
                .font(.system(size: 13)).foregroundStyle(TalkTuckTheme.muted).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func guideRow(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(String(number)).font(.system(size: 11, weight: .bold)).foregroundStyle(TalkTuckTheme.ink)
                .frame(width: 20, height: 20).background(TalkTuckTheme.quiet, in: Circle())
                .overlay(Circle().stroke(TalkTuckTheme.border, lineWidth: 1))
            Text(text).font(AppTypography.secondary).foregroundStyle(TalkTuckTheme.ink).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    private var footerNote: some View {
        Text(L10n.text("同步会带上完整声纹库：人物、别名、启用状态、可用声纹样本及样本录音片段，可在这台 Mac 上试听。在这台 Mac 新录的样本会保留在声纹库里，不会被下次同步覆盖。模型来自 FluidInference 开源 CoreML 版本（CAM++ / Pyannote）。"))
            .font(.system(size: 11.5)).foregroundStyle(TalkTuckTheme.muted).fixedSize(horizontal: false, vertical: true)
    }

    private func syncDrafts() {
        guard let person = selected else { nameDraft = ""; aliasesDraft = ""; return }
        nameDraft = person.name
        aliasesDraft = (person.aliases ?? []).joined(separator: "、")
    }

    private func commitName(_ person: VoiceprintPerson) {
        let cleaned = library.cleanName(nameDraft)
        guard !cleaned.isEmpty else { nameDraft = person.name; return }
        library.renamePerson(person.id, to: cleaned)
        nameDraft = cleaned
    }

    private func commitAliases(_ person: VoiceprintPerson) {
        let parts = aliasesDraft.split(whereSeparator: { ",，、;；\n".contains($0) }).map(String.init)
        library.setAliases(parts, for: person.id)
        aliasesDraft = (library.people.first { $0.id == person.id }?.aliases ?? []).joined(separator: "、")
    }
}

/// 与 TalkTuckCard 同款外观、允许在等高行里向下撑满的卡片容器。
private struct VoiceprintPanel<Content: View>: View {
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

// MARK: - 录制声纹弹层

enum VoiceprintRecordingKind: Equatable { case myVoice, newOther, person(UUID) }

struct VoiceprintRecordingRequest: Identifiable {
    let id = UUID()
    let kind: VoiceprintRecordingKind
}

struct VoiceprintRecordingSheet: View {
    let kind: VoiceprintRecordingKind
    @ObservedObject var library: VoiceprintLibrary
    @ObservedObject var modelStore: VoiceprintModelStore
    var onSaved: (UUID) -> Void = { _ in }
    @Environment(\.dismiss) private var dismiss
    @StateObject private var recorder = VoiceprintRecorder()
    @State private var name = ""
    @State private var busy = false
    @State private var saved = false
    @State private var errorText: String?

    private var promptText: String {
        L10n.text("今天我留了一点时间，慢慢走过熟悉的街道。我听见风吹过树叶。我还记下了几件小事，想和朋友分享。")
    }

    private var title: String {
        switch kind {
        case .myVoice: return L10n.text("录制我的声音")
        case .newOther: return L10n.text("添加其他人的声音")
        case .person: return L10n.text("录制声纹样本")
        }
    }

    private var subtitle: String {
        switch kind {
        case .myVoice:
            if let mine = library.myProfile { return L10n.format("将添加到「{0}」的声纹样本", mine.name) }
            return L10n.text("会创建「我」的人物声纹，之后录音里你的声音会自动匹配姓名。")
        case .newOther: return L10n.text("填写对方姓名后朗读提示句，会创建一个新的人物声纹。")
        case .person(let id): return L10n.format("将添加到「{0}」的声纹样本", library.people.first { $0.id == id }?.name ?? "")
        }
    }

    private var canStart: Bool {
        if case .newOther = kind { return !library.cleanName(name).isEmpty }
        return true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: saved ? "checkmark.circle.fill" : "waveform.circle")
                    .font(.system(size: 26, weight: .medium))
                    .foregroundStyle(saved ? TalkTuckTheme.positive : TalkTuckTheme.accent)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.system(size: 19, weight: .semibold)).foregroundStyle(TalkTuckTheme.ink)
                    Text(subtitle).font(.system(size: 12.5)).foregroundStyle(TalkTuckTheme.muted).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            if case .newOther = kind {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L10n.text("姓名")).font(.system(size: 11, weight: .semibold)).foregroundStyle(TalkTuckTheme.muted)
                    TextField(L10n.text("例如：张三"), text: $name)
                        .textFieldStyle(.roundedBorder)
                        .disabled(recorder.phase != .idle || busy || saved)
                        .accessibilityIdentifier("voiceprint-recording-name")
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.text("请用平常语速朗读")).font(.system(size: 11, weight: .semibold)).foregroundStyle(TalkTuckTheme.muted)
                Text(promptText).font(.system(size: 17, weight: .medium)).foregroundStyle(TalkTuckTheme.ink).lineSpacing(5)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(TalkTuckTheme.quiet, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(TalkTuckTheme.border, lineWidth: 1))

            VStack(spacing: 8) {
                waveform
                HStack(spacing: 8) {
                    if saved {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(TalkTuckTheme.positive)
                        Text(L10n.text("声纹样本已保存")).font(.system(size: 13, weight: .semibold)).foregroundStyle(TalkTuckTheme.positive)
                    } else if busy {
                        ProgressView().controlSize(.small)
                        Text(L10n.text("正在提取声纹…")).font(.system(size: 13)).foregroundStyle(TalkTuckTheme.muted)
                    } else if recorder.phase == .recording {
                        Circle().fill(TalkTuckTheme.recording).frame(width: 7, height: 7)
                        Text(timeText).font(.system(size: 13, weight: .semibold)).foregroundStyle(TalkTuckTheme.ink).monospacedDigit()
                        Text(L10n.text("正在录音")).font(.system(size: 12)).foregroundStyle(TalkTuckTheme.muted)
                    } else if recorder.phase == .preparing {
                        ProgressView().controlSize(.small)
                        Text(L10n.text("正在准备录音…")).font(.system(size: 13)).foregroundStyle(TalkTuckTheme.muted)
                    } else {
                        Text(timeText).font(.system(size: 13, weight: .semibold)).foregroundStyle(TalkTuckTheme.muted).monospacedDigit()
                        Text(L10n.text("点击开始录音")).font(.system(size: 12)).foregroundStyle(TalkTuckTheme.muted)
                    }
                }.frame(height: 22)
            }
            if let errorText {
                Text(errorText).font(.system(size: 12.5)).foregroundStyle(TalkTuckTheme.danger).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("voiceprint-recording-error")
            }
            if !library.modelReady {
                Text(L10n.text("请先在声纹识别页下载声纹模型，再录制声纹。"))
                    .font(.system(size: 12.5)).foregroundStyle(TalkTuckTheme.warning)
            }
            HStack(spacing: 10) {
                Spacer(minLength: 0)
                if saved {
                    Button(L10n.text("完成")) { dismiss() }.buttonStyle(TalkTuckPrimaryButtonStyle())
                } else if busy {
                    Button(L10n.text("取消")) {}.buttonStyle(TalkTuckSecondaryButtonStyle()).disabled(true)
                } else if recorder.phase == .recording {
                    Button(L10n.text("结束录制并添加")) { finish() }
                        .buttonStyle(TalkTuckPrimaryButtonStyle())
                        .accessibilityIdentifier("voiceprint-recording-finish")
                    Button(L10n.text("取消录制")) { recorder.cancel(); errorText = nil }
                        .buttonStyle(TalkTuckSecondaryButtonStyle())
                } else if recorder.phase == .preparing || recorder.phase == .finishing {
                    Button(L10n.text("取消")) { recorder.cancel(); errorText = nil }
                        .buttonStyle(TalkTuckSecondaryButtonStyle())
                } else {
                    Button(L10n.text("开始录制")) { start() }
                        .buttonStyle(TalkTuckPrimaryButtonStyle())
                        .disabled(!library.modelReady || !canStart)
                        .accessibilityIdentifier("voiceprint-recording-start")
                    Button(L10n.text("取消")) { dismiss() }.buttonStyle(TalkTuckSecondaryButtonStyle())
                }
            }
        }
        .padding(24)
        .frame(width: 540)
        .background(TalkTuckTheme.window)
        .onChange(of: recorder.phase) { _, phase in
            if phase == .finishing, !busy, !saved { finish() }
        }
        .onDisappear { recorder.cancel() }
    }

    private var timeText: String {
        let current = recorder.phase == .recording ? recorder.seconds : (recorder.seconds > 0 ? min(recorder.seconds, Double(VoiceprintRecorder.maximumSeconds)) : 0)
        let total = Int(current.rounded(.down))
        return String(format: "%02d:%02d / 00:%02d", total / 60, total % 60, VoiceprintRecorder.maximumSeconds)
    }

    private var waveform: some View {
        let values: [Float] = recorder.marks.isEmpty ? Array(repeating: 0.08, count: 48) : Array(recorder.marks.suffix(48))
        return HStack(alignment: .center, spacing: 3) {
            ForEach(Array(values.enumerated()), id: \.offset) { _, value in
                Capsule()
                    .fill(recorder.phase == .recording ? TalkTuckTheme.recording : TalkTuckTheme.waveformRest)
                    .frame(width: 4, height: max(4, CGFloat(min(1, value)) * 46))
            }
        }
        .frame(maxWidth: .infinity, minHeight: 52, maxHeight: 52, alignment: .center)
        .accessibilityHidden(true)
    }

    private func start() {
        errorText = nil
        Task { @MainActor in
            await recorder.start()
            if let error = recorder.error { errorText = error }
        }
    }

    private func finish() {
        guard !busy, !saved else { return }
        guard let url = recorder.stop() else {
            errorText = recorder.error ?? L10n.text("没有录到声音，请重试。")
            return
        }
        busy = true; errorText = nil
        let kind = self.kind
        let name = self.name
        Task { @MainActor in
            let result: Result<UUID, VoiceprintEnrollmentError>
            switch kind {
            case .myVoice:
                result = await library.addRecordedSample(person: library.myProfile?.id, newPersonName: nil, audioURL: url)
            case .newOther:
                result = await library.addRecordedSample(person: nil, newPersonName: name, audioURL: url)
            case .person(let id):
                result = await library.addRecordedSample(person: id, newPersonName: nil, audioURL: url)
            }
            try? FileManager.default.removeItem(at: url)
            busy = false
            switch result {
            case .success(let id):
                saved = true; onSaved(id)
                UsageAnalytics.shared.record("feature_use", ["feature": "voiceprint_enroll"])
                try? await Task.sleep(for: .milliseconds(650))
                dismiss()
            case .failure(let error):
                errorText = error.errorDescription
            }
        }
    }
}