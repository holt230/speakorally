import AppKit
import SwiftUI

struct MainView: View {
    @EnvironmentObject private var state: AppState

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 9) {
                    if let icon = AppArtwork.icon ?? NSApplication.shared.applicationIconImage {
                        Image(nsImage: icon).resizable().interpolation(.high).frame(width: 24, height: 24)
                            .accessibilityHidden(true)
                    }
                    Text("随言").font(.system(size: 16, weight: .semibold))
                }.padding(.horizontal, 12).padding(.top, 21).padding(.bottom, 24)
                sidebarButton("语音输入", symbol: "waveform", target: .dictation)
                sidebarButton("设置", symbol: "slider.horizontal.3", target: .settings)
                sidebarButton("关于", symbol: "info.circle", target: .about)
                Spacer()
            }
            .padding(.horizontal, 12).frame(width: 190)
            .frame(maxHeight: .infinity).background(Color(nsColor: .controlBackgroundColor))
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    switch state.page {
                    case .dictation: DictationView(openSettings: { state.page = .settings })
                    case .settings: SettingsView()
                    case .about: AboutView()
                    }
                }
                .frame(maxWidth: 680, alignment: .leading)
                .padding(.horizontal, 38).padding(.vertical, 32)
                .frame(maxWidth: .infinity, alignment: .top)
            }
        }
        .frame(minWidth: 760, minHeight: 540)
        .onDisappear {
            if state.phase != .idle || state.hasPendingAudio { state.cancel() }
        }
    }

    private func sidebarButton(_ title: String, symbol: String, target: AppState.Page) -> some View {
        Button { state.page = target } label: {
            Label(title, systemImage: symbol)
                .font(.system(size: 13, weight: state.page == target ? .medium : .regular))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12).padding(.vertical, 9)
                .background(state.page == target ? Color.accentColor.opacity(0.12) : Color.clear)
                .cornerRadius(7)
        }.buttonStyle(.plain)
    }
}

struct DictationView: View {
    @EnvironmentObject private var state: AppState
    let openSettings: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 6) {
                Text("语音输入").font(.system(size: 26, weight: .semibold))
                Text("在输入框按 \(state.shortcut.label) 开始说话，再按一次结束。")
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 17) {
                HStack(alignment: .top, spacing: 12) {
                    Group {
                        if state.phase == .recording {
                            VoiceLevelMeter(level: state.audioLevel, color: .red)
                        } else {
                            Image(systemName: "mic").font(.system(size: 20)).foregroundStyle(.indigo)
                        }
                    }.frame(width: 28, height: 28)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(title).font(.system(size: 15, weight: .semibold))
                        Text(subtitle).font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if state.phase == .recording {
                        Text(duration).monospacedDigit().foregroundStyle(.secondary)
                    } else if state.phase == .processing || state.phase == .requestingPermission {
                        ProgressView().controlSize(.small)
                    }
                }
                WorkflowProgressView(state: state)
                HStack {
                    if state.phase == .recording {
                        Button("结束并整理") { state.finishRecording() }.buttonStyle(.borderedProminent)
                        Button("取消") { state.cancel() }
                    } else if state.phase == .processing || state.phase == .requestingPermission {
                        Button("取消") { state.cancel() }.disabled(state.insertionInFlight)
                    } else if state.hasPendingAudio {
                        Button(state.phase == .readyToSend ? "处理这段录音" : "重试语音识别") { state.sendPendingAudio() }
                            .buttonStyle(.borderedProminent)
                        Button("丢弃录音") { state.cancel() }
                    } else if state.canRetryCleanup {
                        Button("重试文字整理") { state.retryCleanup() }.buttonStyle(.borderedProminent)
                        Button("重新录音") { state.cancel(); state.startRecording() }.disabled(!state.canStart)
                    } else {
                        Button("开始录音") { state.startRecording() }
                            .buttonStyle(.borderedProminent).disabled(!state.canStart)
                        if state.mode == .cpa && !state.hasSavedKey { Button("前往模型设置", action: openSettings) }
                        if !state.hasCleanupKey { Button("配置文字整理", action: openSettings) }
                    }
                }
            }
            .padding(20).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.55))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.16)))
            .cornerRadius(10)

            if !state.message.isEmpty {
                Label {
                    Text(state.message).textSelection(.enabled)
                } icon: {
                    Image(systemName: state.phase == .failed ? "exclamationmark.circle" : "info.circle")
                }
                .font(.system(size: 12)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            if !state.insertionMessage.isEmpty && state.insertionMessage != state.message {
                Label(state.insertionMessage, systemImage: "cursorarrow.and.square.on.square.dashed")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if state.hasInputDiagnostics {
                HStack(spacing: 10) {
                    Button("复制输入诊断") { state.copyInputDiagnostics() }.controlSize(.small)
                    if !state.diagnosticsCopyMessage.isEmpty {
                        Text(state.diagnosticsCopyMessage).font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
            }
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(state.resultPolished || state.transcript.isEmpty ? "整理后的文字" : "识别原话 · 整理未完成")
                        .font(.system(size: 14, weight: .semibold))
                    Spacer()
                    if !state.result.isEmpty { Button(state.resultPolished ? "复制文字" : "复制原话") { state.copyResult() } }
                }
                if state.result.isEmpty {
                    Text("完成录音后，结果会显示在这里。")
                        .foregroundStyle(.tertiary).frame(maxWidth: .infinity, minHeight: 105, alignment: .topLeading)
                } else {
                    Text(state.result).textSelection(.enabled)
                        .frame(maxWidth: .infinity, minHeight: 105, alignment: .topLeading)
                }
            }.font(.system(size: 13))
            if !state.transcript.isEmpty && state.resultPolished {
                DisclosureGroup("查看识别原话") {
                    Text(state.transcript).font(.system(size: 13)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            Text(privacyNotice)
                .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var title: String {
        switch state.phase {
        case .idle: return "准备好了"
        case .requestingPermission: return "正在检查所需权限"
        case .recording: return "正在录音"
        case .readyToSend: return "录音已停止"
        case .processing: return state.processingTitle
        case .failed: return "需要处理"
        }
    }

    private var subtitle: String {
        switch state.phase {
        case .recording: return "说完后点击结束；最长 2 分钟。"
        case .processing:
            return state.processingStep == .polishing ? "去口头禅、去重复、改善表达，保留完整意思。" : "完成识别后，会统一整理文字再填入。"
        case .readyToSend: return "未处理录音最多在内存中保留 5 分钟。"
        case .failed where state.hasPendingAudio: return "未处理录音最多在内存中保留 5 分钟。"
        default:
            if state.mode == .appleDeepSeek {
                return "系统语音识别 → 文字整理"
            }
            if !state.cpaKeyStatusKnown { return "暂时无法确认中转密钥状态，请检查钥匙串权限。" }
            return state.hasSavedKey ? "云端语音识别 → 文字整理" : "请先配置语音服务的地址、模型和访问密钥。"
        }
    }

    private var privacyNotice: String {
        if state.mode == .cpa {
            return "录音发送至所配置的语音识别服务，原话发送至文字整理服务。无法确认输入位置时，结果会保留在随言。"
        }
        let speech = state.allowAppleCloud
            ? "优先本机识别；本机不可用时，音频可能交由系统在线服务处理。"
            : "语音仅在本机识别。"
        return "\(speech)原话发送至所配置的文字整理服务。无法确认输入位置时，结果会保留在随言。"
    }

    private var duration: String {
        let seconds = Int(state.elapsed)
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }
}

private struct SettingsSection<Content: View>: View {
    let title: String
    let detail: String
    let content: Content

    init(_ title: String, detail: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.detail = detail
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.system(size: 15, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Text(detail).font(.system(size: 12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 16) { content }
                .padding(20).frame(maxWidth: .infinity, alignment: .leading)
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.16)))
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject private var state: AppState
    @State private var confirmingDeletion = false

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 6) {
                Text("设置").font(.system(size: 26, weight: .semibold))
                Text("设置系统输入、语音识别与文字整理。")
                    .foregroundStyle(.secondary)
            }
            SettingsSection("语音识别", detail: "选择声音如何转成文字；两种方式都会经过文字整理。") {
                Picker("识别方式", selection: Binding(get: { state.mode }, set: { state.selectMode($0) })) {
                    Text("系统语音识别").tag(AppState.Mode.appleDeepSeek)
                    Text("云端语音服务").tag(AppState.Mode.cpa)
                }
                .pickerStyle(.segmented)
                .disabled(!state.canSwitchMode)
                if state.hasPendingAudio {
                    Text("请先处理或丢弃当前录音，再切换方案。")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                }
                if state.mode == .appleDeepSeek {
                    VStack(alignment: .leading, spacing: 10) {
                        Label("优先在本机识别", systemImage: "desktopcomputer")
                            .font(.system(size: 13, weight: .medium))
                        Toggle("本机不可用时，允许系统在线识别", isOn: Binding(
                            get: { state.allowAppleCloud }, set: { state.setAllowAppleCloud($0) }))
                        Text("开启后，本机识别不可用时，录音可能交由系统在线服务处理。")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    .font(.system(size: 13)).disabled(!state.canSwitchMode)
                } else {
                    cpaSettings
                }
            }
            TextCleanupSettingsView()
            SystemInputSettingsView()
        }
        .confirmationDialog("从钥匙串移除当前地址的密钥？", isPresented: $confirmingDeletion) {
            Button("移除密钥", role: .destructive) { state.deleteSavedKey() }
        } message: { Text("不会影响其他地址的密钥或服务端配置。") }
    }

    private var cpaSettings: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 16) {
                field("服务地址", detail: "需支持实时语音会话和 WebSocket；模型列表也可能包含其他接口的模型。") {
                    TextField("例如：https://your-service.example/v1", text: $state.draftBaseURL)
                        .textFieldStyle(.roundedBorder)
                }
                field("语音模型", detail: "填写服务支持的模型名称；留空保留已保存值。") {
                    ModelSelectionField(placeholder: "例如：your-speech-model", selection: $state.draftModel,
                                        models: state.cloudModels, isLoading: state.isLoadingCloudModels,
                                        message: state.cloudModelsMessage, fetch: { state.fetchModels(cloud: true) })
                }
                field("访问密钥", detail: "保存在本机钥匙串，按服务地址区分；留空不修改已保存的密钥。") {
                    SecureField("输入服务访问密钥", text: $state.draftKey).textFieldStyle(.roundedBorder)
                }
                HStack {
                    Button("保存设置") { state.saveSettings() }.buttonStyle(.borderedProminent)
                    Button(state.isCheckingCloud ? "检查中…" : "检查连接") { state.checkCloudConnection() }
                        .help("检查已保存的云端配置，不使用麦克风或上传录音。")
                    if state.hasSavedKey {
                        Button("移除当前地址的密钥") { confirmingDeletion = true }
                    }
                }
                .disabled(!state.canSwitchMode)
                if !state.cloudCheckMessage.isEmpty {
                    Text(state.cloudCheckMessage).font(.system(size: 12)).foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                if !state.settingsMessage.isEmpty {
                    Text(state.settingsMessage).font(.system(size: 12)).foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
            Text("录音会发送至已保存的服务地址，并由该服务及其上游处理。访问密钥保存在本机钥匙串。")
                .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .disabled(!state.canEditCloudSettings)
    }

    private func field<Content: View>(_ title: String, detail: String,
                                      @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 13, weight: .medium))
            content()
            Text(detail).font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }
}

struct SystemInputSettingsView: View {
    @EnvironmentObject private var state: AppState

    var body: some View {
        SettingsSection("系统输入", detail: "设置听写快捷键与文字填入方式。") {
            HStack {
                Text("全局快捷键")
                Spacer()
                ShortcutRecorder()
            }
            Text(state.shortcutMessage).font(.system(size: 11)).foregroundStyle(.secondary)
            Text("支持 Fn、右侧 ⌥ / ⌃ / ⌘、功能键或组合键；普通字母需搭配修饰键。Fn 可能同时触发系统功能。")
                .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if state.inputMonitoringNeeded {
                Button("前往授权单键监听") { state.requestInputMonitoring() }
                    .controlSize(.small)
            }
            Toggle("处理完成后自动填入原输入框", isOn: Binding(get: { state.autoInsertEnabled }, set: { state.setAutoInsert($0) }))
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("辅助功能权限")
                    Text(state.accessibilityGranted ? "已验证" : "需完成权限设置")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer()
                Button(state.accessibilityGranted ? "检查权限" : "前往授权") { state.requestAccessibility() }
            }
            DisclosureGroup("自动填入与隐私") {
                Text("随言在本机核对原输入框和光标位置。自动填入会使用临时剪贴板，确认写入后尝试恢复原内容；无法确认时会保留听写文字。剪贴板历史或同步工具可能保存这些文字。安全输入或输入位置变化时暂停填入。单键监听只判断按键与鼠标事件类型，不读取或上传普通按键内容。")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true).padding(.top, 6)
            }.font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .font(.system(size: 13))
        .disabled(!state.canSwitchMode)
        .onAppear { state.refreshAccessibilityStatus() }
    }
}

struct TextCleanupSettingsView: View {
    @EnvironmentObject private var state: AppState
    @State private var confirmingDeletion = false

    var body: some View {
        SettingsSection("文字整理", detail: "所有识别方式共用；去口头禅、去重复、改善表达，保留完整意思。") {
            VStack(alignment: .leading, spacing: 8) {
                Text("服务地址").font(.system(size: 12, weight: .medium))
                TextField("例如：https://your-service.example/v1", text: $state.draftCleanupBaseURL).textFieldStyle(.roundedBorder)
                Picker("接口格式", selection: $state.draftCleanupAPI) {
                    ForEach(TextAPIKind.allCases) { api in Text(api.label).tag(api) }
                }.font(.system(size: 12))
                Text("整理模型").font(.system(size: 12, weight: .medium)).padding(.top, 4)
                ModelSelectionField(placeholder: "例如：your-text-model", selection: $state.draftCleanupModel,
                                    models: state.cleanupModels, isLoading: state.isLoadingCleanupModels,
                                    message: state.cleanupModelsMessage, fetch: { state.fetchModels(cloud: false) })
                SecureField("访问密钥（留空保留已有密钥）", text: $state.draftCleanupKey).textFieldStyle(.roundedBorder)
                Text("地址、模型和密钥留空时保留已有配置；示例不参与保存。")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                DisclosureGroup("整理提示词") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("这段规则会作为系统提示词发送给整理模型，作用于所有识别方式。")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                        TextEditor(text: $state.draftCleanupPrompt)
                            .font(.system(size: 12)).frame(minHeight: 190)
                            .padding(6).overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.2)))
                            .accessibilityLabel("自定义整理提示词")
                        Button("恢复默认规则") { state.draftCleanupPrompt = TextCleanupProtocol.defaultPrompt }
                            .controlSize(.small)
                    }.padding(.top, 8)
                }.font(.system(size: 12))
            }
            HStack {
                Button("保存设置") { state.saveCleanupSettings() }.buttonStyle(.borderedProminent)
                Button(state.isCheckingCleanup ? "检查中…" : "检查整理服务") { state.checkCleanupConnection() }
                    .help("发送一条固定示例文字检查整理服务，会产生少量 API 用量。")
                if state.hasCleanupKey { Button("移除密钥") { confirmingDeletion = true } }
            }.disabled(!state.canSwitchMode)
            if !state.cleanupCheckMessage.isEmpty {
                Text(state.cleanupCheckMessage).font(.system(size: 12)).foregroundStyle(.secondary).textSelection(.enabled)
            }
            if !state.cleanupSettingsMessage.isEmpty {
                Text(state.cleanupSettingsMessage).font(.system(size: 12)).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
        .disabled(!state.canEditCleanupSettings)
        .confirmationDialog("从钥匙串移除当前整理服务的密钥？", isPresented: $confirmingDeletion) {
            Button("移除密钥", role: .destructive) { state.deleteCleanupKey() }
        } message: { Text("移除后需要重新填写该服务的访问密钥。") }
    }
}
