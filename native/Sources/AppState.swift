import AppKit
import ApplicationServices
import AVFoundation
import Carbon
import CoreGraphics
import Foundation

@MainActor
final class AppState: ObservableObject {
    enum Page { case dictation, settings, about }
    enum Phase: Equatable { case idle, requestingPermission, recording, readyToSend, processing, failed }
    enum Mode: String { case appleDeepSeek, cpa }
    enum ProcessingStep { case none, recognizing, polishing, inserting }
    enum SystemFeedback {
        case none, inserted, clipboardNotice, retained, uncertain
        var dismissDelay: UInt64? {
            switch self {
            case .inserted: return 0
            case .retained, .uncertain: return 4_000_000_000
            case .clipboardNotice: return 6_000_000_000
            case .none: return nil
            }
        }
    }

    @Published private(set) var phase: Phase = .idle {
        didSet {
            if phase == .failed, oldValue != .failed {
                scheduleFailurePanelDismiss()
                let failedID = activeID
                Task { @MainActor in
                    guard activeID == failedID, phase == .failed else { return }
                    InsertionDiagnostics.note("failedAt", String(describing: processingStep))
                    InsertionDiagnostics.finish("processing-failed")
                }
            }
        }
    }
    @Published var page: Page = .dictation
    @Published private(set) var result = ""
    @Published private(set) var transcript = ""
    @Published private(set) var processingStep: ProcessingStep = .none
    @Published private(set) var resultPolished = false
    @Published private(set) var insertionMessage = ""
    @Published private(set) var hasInputDiagnostics = false
    @Published private(set) var diagnosticsCopyMessage = ""
    @Published private(set) var isCheckingCloud = false
    @Published private(set) var cloudCheckMessage = ""
    @Published private(set) var isCheckingCleanup = false
    @Published private(set) var cleanupCheckMessage = ""
    @Published private(set) var isLoadingCloudModels = false
    @Published private(set) var cloudModels: [String] = []
    @Published private(set) var cloudModelsMessage = ""
    @Published private(set) var isLoadingCleanupModels = false
    @Published private(set) var cleanupModels: [String] = []
    @Published private(set) var cleanupModelsMessage = ""
    @Published private(set) var message = ""
    @Published private(set) var elapsed: TimeInterval = 0
    @Published private(set) var audioLevel: Float = 0
    @Published private(set) var hasSavedKey = false
    @Published private(set) var cpaKeyStatusKnown = false
    @Published private(set) var savedBaseURL: String
    @Published private(set) var savedModel: String
    @Published var draftBaseURL: String { didSet { if draftBaseURL != oldValue { invalidateModelCatalog(cloud: true) } } }
    @Published var draftModel: String
    @Published var draftKey = "" { didSet { if draftKey != oldValue { invalidateModelCatalog(cloud: true) } } }
    @Published var settingsMessage = ""
    @Published private(set) var mode: Mode = .appleDeepSeek
    @Published private(set) var hasCleanupKey = false
    @Published private(set) var cleanupKeyStatusKnown = false
    @Published private(set) var allowAppleCloud = false
    @Published var draftAllowAppleCloud = false
    @Published var draftCleanupKey = "" { didSet { if draftCleanupKey != oldValue { invalidateModelCatalog(cloud: false) } } }
    @Published var draftCleanupModel = ""
    @Published private(set) var savedCleanupModel = ""
    @Published var draftCleanupBaseURL = "" { didSet { if draftCleanupBaseURL != oldValue { invalidateModelCatalog(cloud: false) } } }
    @Published private(set) var savedCleanupBaseURL = ""
    @Published var draftCleanupPrompt = TextCleanupProtocol.defaultPrompt
    @Published private(set) var savedCleanupPrompt = TextCleanupProtocol.defaultPrompt
    @Published var draftCleanupAPI: TextAPIKind = .chatCompletions
    @Published private(set) var savedCleanupAPI: TextAPIKind = .chatCompletions
    @Published var cleanupSettingsMessage = ""
    @Published private(set) var shortcut: DictationShortcut = .optionSpace
    @Published private(set) var shortcutMessage = "正在注册快捷键。"
    @Published private(set) var isCapturingShortcut = false
    @Published private(set) var inputMonitoringNeeded = false
    @Published private(set) var accessibilityGranted = false
    @Published private(set) var permissions = PermissionSnapshot()
    @Published private(set) var requestingSystemPermission: SystemPermission?
    @Published private(set) var permissionMessage = ""
    @Published private(set) var permissionSetupCompleted = false
    @Published private(set) var autoInsertEnabled = true
    @Published private(set) var systemFeedback: SystemFeedback = .none
    @Published private(set) var insertionInFlight = false

    private let recorder = AudioRecorder()
    private var pendingAudio: Data?
    private var startedAt: Date?
    private var timer: Timer?
    private var activeID = UUID()
    private var processingTask: Task<Void, Never>?
    private var timeoutTask: Task<Void, Never>?
    private var expirationTask: Task<Void, Never>?
    private var client: RealtimeClient?
    private var speechClient: AppleSpeechClient?
    private var cleanupClient: TextCleanupClient?
    private var sleepObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?
    private var activationObserver: NSObjectProtocol?
    private var appActivationObserver: NSObjectProtocol?
    private var shortcutController: GlobalShortcut?
    private var registeredShortcut: DictationShortcut?
    private var permissionTimer: Timer?
    private var cpaStatusRevision: UInt64 = 0
    private var cleanupStatusRevision: UInt64 = 0
    private var cloudModelsRevision: UInt64 = 0
    private var cleanupModelsRevision: UInt64 = 0
    private var cloudModelsTask: Task<Void, Never>?
    private var cleanupModelsTask: Task<Void, Never>?
    private var cloudModelsClient: ModelCatalogClient?
    private var cleanupModelsClient: ModelCatalogClient?
    private lazy var dictationPanel = DictationPanelController()
    private var panelHideTask: Task<Void, Never>?
    private var capturedTarget: CapturedTextTarget?
    private var captureFailure: String?
    private var targetApplicationChanged = false
    private var systemSessionActive = false
    private var windowOpener: (() -> Void)?
    private let baseKey = "speakorally.baseURL"
    private let modelKey = "speakorally.realtimeModel"

    init() {
        let base = UserDefaults.standard.string(forKey: baseKey) ?? ""
        let model = UserDefaults.standard.string(forKey: modelKey) ?? ""
        savedBaseURL = base
        savedModel = model
        draftBaseURL = ""
        draftModel = ""
        mode = Mode(rawValue: UserDefaults.standard.string(forKey: "speakorally.inputMode") ?? "") ?? .appleDeepSeek
        allowAppleCloud = UserDefaults.standard.bool(forKey: "speakorally.allowAppleCloud")
        draftAllowAppleCloud = allowAppleCloud
        let cleanupFields = TextCleanupConfiguration.savedFields()
        savedCleanupBaseURL = cleanupFields.baseURL
        draftCleanupBaseURL = ""
        savedCleanupModel = cleanupFields.model
        draftCleanupModel = ""
        savedCleanupPrompt = cleanupFields.prompt
        draftCleanupPrompt = cleanupFields.prompt
        savedCleanupAPI = cleanupFields.api
        draftCleanupAPI = cleanupFields.api
        refreshKeyStatus()
        refreshCleanupStatus()
        permissionSetupCompleted = UserDefaults.standard.bool(forKey: "speakorally.permissionSetupCompleted")
        autoInsertEnabled = UserDefaults.standard.object(forKey: "speakorally.autoInsert") as? Bool ?? true
        let savedShortcut = UserDefaults.standard.data(forKey: "speakorally.shortcutConfig")
            .flatMap { try? JSONDecoder().decode(DictationShortcut.self, from: $0) }
        let legacyShortcut = DictationShortcut.legacy(UserDefaults.standard.string(forKey: "speakorally.shortcut") ?? "")
        if let savedShortcut, savedShortcut.isValid { shortcut = savedShortcut }
        else { shortcut = legacyShortcut ?? .optionSpace }
        let globalShortcut = GlobalShortcut { [weak self] in
            Task { @MainActor in self?.handleGlobalShortcut() }
        }
        shortcutController = globalShortcut
        refreshPermissions()
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, NSApplication.shared.isActive || self.needsPermissionSetup || self.phase != .idle else { return }
                self.refreshPermissions()
            }
        }
        permissionTimer?.tolerance = 0.4
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.interruptRecording() }
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.shortcutController?.resetKeyState()
                self?.refreshPermissions()
            }
        }
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] notification in
            let processID = (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
            Task { @MainActor in
                guard let self, self.systemSessionActive, let target = self.capturedTarget,
                      let processID, processID != target.processID else { return }
                self.targetApplicationChanged = true
            }
        }
        appActivationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.refreshPermissions() }
        }
    }

    var permissionRequirements: PermissionRequirements {
        PermissionRequirements(usesSystemSpeech: mode == .appleDeepSeek, usesSingleModifier: shortcut.isSingleModifier)
    }
    var needsPermissionSetup: Bool {
        !PermissionGatePolicy.canEnter(completedSetup: permissionSetupCompleted, snapshot: permissions,
                                       requirements: permissionRequirements)
    }
    var canStart: Bool { !needsPermissionSetup && !insertionInFlight && !isCapturingShortcut &&
        hasCleanupKey && cleanupKeyStatusKnown &&
        (phase == .idle || phase == .failed) }
    var hasPendingAudio: Bool { pendingAudio != nil }
    var canRetryCleanup: Bool { phase == .failed && !transcript.isEmpty && !resultPolished && pendingAudio == nil }
    var canSwitchMode: Bool { !insertionInFlight &&
        (phase == .idle || phase == .failed) && pendingAudio == nil }
    var canEditCloudSettings: Bool { canSwitchMode && !isCheckingCloud }
    var canEditCleanupSettings: Bool { canSwitchMode && !isCheckingCleanup }

    var processingTitle: String {
        switch processingStep {
        case .recognizing: return "正在识别语音"
        case .polishing: return "正在整理文字"
        case .inserting: return "正在填入输入框"
        case .none: return "正在准备"
        }
    }
    var panelIssueTitle: String {
        guard phase == .failed else { return InsertionDiagnostics.retainedTitle }
        if !hasCleanupKey || !cleanupKeyStatusKnown { return "请配置文字整理" }
        switch processingStep {
        case .recognizing: return "语音识别未完成"
        case .polishing: return "文字整理未完成"
        case .inserting: return "未能填入输入框"
        case .none: return "录音未完成"
        }
    }
    var needsAttention: Bool {
        needsPermissionSetup || phase == .failed || systemFeedback == .retained || systemFeedback == .uncertain || systemFeedback == .clipboardNotice
    }

    func configureWindowOpener(_ action: @escaping () -> Void) { windowOpener = action }
    func openMainWindow() {
        dictationPanel.hide()
        if phase == .idle { systemFeedback = .none }
        windowOpener?()
    }
    func openAbout() {
        page = .about
        openMainWindow()
    }
    func hideSystemPanel() { dictationPanel.hide() }
    func refreshAccessibilityStatus() { refreshPermissions() }

    func refreshPermissions() {
        let snapshot = SystemPermissions.read()
        if permissions != snapshot { permissions = snapshot }
        accessibilityGranted = snapshot.accessibility == .granted
        inputMonitoringNeeded = shortcut.isSingleModifier && snapshot.inputMonitoring != .granted
        guard snapshot.satisfies(permissionRequirements) else {
            if permissionSetupCompleted {
                permissionSetupCompleted = false
                UserDefaults.standard.set(false, forKey: "speakorally.permissionSetupCompleted")
                permissionMessage = "所需权限发生变化，请完成授权后继续。"
            }
            shortcutController?.suspend()
            registeredShortcut = nil
            isCapturingShortcut = false
            shortcutMessage = "完成权限设置后启用快捷键。"
            if phase == .recording || phase == .processing || phase == .requestingPermission || pendingAudio != nil {
                cancel()
            }
            return
        }
        registerSavedShortcutIfReady()
    }

    func completePermissionSetup() {
        refreshPermissions()
        guard requestingSystemPermission == nil, permissions.satisfies(permissionRequirements) else {
            permissionMessage = "还有所需权限未通过，请逐项开启后重试。"
            return
        }
        permissionSetupCompleted = true
        UserDefaults.standard.set(true, forKey: "speakorally.permissionSetupCompleted")
        permissionMessage = ""
        registerSavedShortcutIfReady()
    }

    private func registerSavedShortcutIfReady() {
        guard !needsPermissionSetup, !isCapturingShortcut, registeredShortcut != shortcut,
              let controller = shortcutController else { return }
        let status = controller.register(shortcut)
        registeredShortcut = status == noErr ? shortcut : nil
        shortcutMessage = status == noErr ? "快捷键已注册。" : shortcutFailureMessage(status)
        if status == ShortcutRegistrationStatus.accessibilityRequired || status == ShortcutRegistrationStatus.inputMonitoringRequired {
            permissions = SystemPermissions.read()
            permissionSetupCompleted = false
            UserDefaults.standard.set(false, forKey: "speakorally.permissionSetupCompleted")
            permissionMessage = "系统尚未允许快捷键监听。请检查权限；若 macOS 提示重新打开应用，请退出后重开。"
        }
    }

    func requestSystemPermission(_ permission: SystemPermission) {
        guard requestingSystemPermission == nil else { return }
        requestingSystemPermission = permission
        permissionMessage = ""
        Task {
            switch permission {
            case .microphone:
                if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                    _ = await AVCaptureDevice.requestAccess(for: .audio)
                } else {
                    NSWorkspace.shared.open(permission.settingsURL)
                }
            case .speechRecognition:
                if permissions.speechRecognition == .notDetermined {
                    _ = await AppleSpeechClient.requestPermission()
                } else {
                    NSWorkspace.shared.open(permission.settingsURL)
                }
            case .accessibility:
                let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
                let readable = AXIsProcessTrustedWithOptions(options)
                let canPost = readable && CGRequestPostEventAccess()
                if !readable || !canPost { NSWorkspace.shared.open(permission.settingsURL) }
            case .inputMonitoring:
                if !CGRequestListenEventAccess() { NSWorkspace.shared.open(permission.settingsURL) }
            }
            requestingSystemPermission = nil
            refreshPermissions()
            if permissions.status(for: permission) != .granted {
                permissionMessage = "请在系统设置中允许随言使用\(permission.title)，返回此页后会自动复查。"
            }
        }
    }

    func requestAccessibility() { requestSystemPermission(.accessibility) }
    func requestInputMonitoring() { requestSystemPermission(.inputMonitoring) }

    private func shortcutFailureMessage(_ status: OSStatus) -> String {
        switch status {
        case ShortcutRegistrationStatus.accessibilityRequired: return "单独修饰键需要辅助功能权限。"
        case ShortcutRegistrationStatus.inputMonitoringRequired: return "单独修饰键需要输入监控权限。"
        case ShortcutRegistrationStatus.monitorUnavailable: return "无法启动单键监听，请检查系统权限。"
        default: return "快捷键注册失败（\(status)），可能与系统或其他应用冲突。"
        }
    }

    func setAutoInsert(_ enabled: Bool) {
        guard canSwitchMode else { return }
        autoInsertEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "speakorally.autoInsert")
    }

    func setAllowAppleCloud(_ enabled: Bool) {
        guard canSwitchMode else { return }
        allowAppleCloud = enabled
        draftAllowAppleCloud = enabled
        UserDefaults.standard.set(enabled, forKey: "speakorally.allowAppleCloud")
    }

    func beginShortcutCapture() -> Bool {
        guard !needsPermissionSetup, canSwitchMode, !isCapturingShortcut, let controller = shortcutController else { return false }
        isCapturingShortcut = true
        controller.suspend()
        registeredShortcut = nil
        shortcutMessage = "按下单键或组合，松开后保存；按 Esc 取消。"
        return true
    }

    func finishShortcutCapture(_ candidate: DictationShortcut?) {
        guard isCapturingShortcut, let controller = shortcutController else { return }
        let previous = shortcut
        let next = candidate ?? previous
        isCapturingShortcut = false
        let snapshot = SystemPermissions.read()
        let requirements = PermissionRequirements(usesSystemSpeech: mode == .appleDeepSeek,
                                                 usesSingleModifier: next.isSingleModifier)
        if !snapshot.satisfies(requirements) {
            // Keep the user's choice while permission setup replaces the main window.
            shortcut = next
            if candidate != nil, let data = try? JSONEncoder().encode(next) {
                UserDefaults.standard.set(data, forKey: "speakorally.shortcutConfig")
            }
            refreshPermissions()
            return
        }
        let status = controller.register(next)
        if status == noErr {
            shortcut = next
            registeredShortcut = next
            inputMonitoringNeeded = false
            if candidate != nil, let data = try? JSONEncoder().encode(next) {
                UserDefaults.standard.set(data, forKey: "speakorally.shortcutConfig")
            }
            shortcutMessage = candidate == nil ? "已取消，原快捷键仍可使用。" : "快捷键已注册。"
        } else if candidate != nil && controller.register(previous) == noErr {
            registeredShortcut = previous
            shortcutMessage = "\(shortcutFailureMessage(status))已恢复原快捷键。"
        } else {
            registeredShortcut = nil
            shortcutMessage = shortcutFailureMessage(status)
        }
    }

    private func handleGlobalShortcut() {
        refreshPermissions()
        guard !needsPermissionSetup else { openMainWindow(); return }
        guard !isCapturingShortcut else { return }
        switch phase {
        case .recording:
            finishRecording()
        case .idle, .failed:
            guard !insertionInFlight else { return }
            guard pendingAudio == nil else {
                message = "请先处理或丢弃上一次录音。"
                dictationPanel.show(state: self)
                return
            }
            panelHideTask?.cancel()
            if IsSecureEventInputEnabled() {
                clearSystemSession(hidePanel: false)
                message = "检测到系统安全输入，已阻止录音。"
                phase = .failed
                dictationPanel.show(state: self)
                return
            }
            systemFeedback = .none
            InsertionDiagnostics.begin(entry: "global-shortcut")
            InsertionDiagnostics.note("autoInsert", String(autoInsertEnabled))
            hasInputDiagnostics = true
            diagnosticsCopyMessage = ""
            systemSessionActive = true
            targetApplicationChanged = false
            capturedTarget = nil
            captureFailure = nil
            if autoInsertEnabled {
                switch CapturedTextTarget.capture() {
                case .success(let target):
                    capturedTarget = target
                    insertionMessage = "将填入 \(target.applicationName) 的原输入位置。"
                case .failure(let failure):
                    if case .secure = failure {
                        clearSystemSession(hidePanel: false)
                        message = "检测到安全输入框，已阻止录音。"
                        phase = .failed
                        dictationPanel.show(state: self)
                        return
                    }
                    captureFailure = failure.message
                    insertionMessage = failure.message
                }
            } else {
                InsertionDiagnostics.note("validation", "auto-insert-off")
                captureFailure = "自动填入已关闭，文字将保留供复制。"
            }
            dictationPanel.show(state: self)
            startRecording(fromSystem: true)
        case .requestingPermission, .processing, .readyToSend:
            break
        }
    }

    private func completeSystemSession(allowInsert: Bool, fallback: String? = nil) async {
        guard systemSessionActive else { return }
        let sessionID = activeID
        systemSessionActive = false
        let target = capturedTarget
        capturedTarget = nil
        let outcome: InsertionOutcome
        if !allowInsert {
            outcome = .retained(fallback ?? "文字已保留，未自动填入。")
        } else if let target {
            insertionInFlight = true
            processingStep = .inserting
            outcome = await target.insert(result, applicationChanged: targetApplicationChanged)
            insertionInFlight = false
        } else {
            outcome = .retained(captureFailure ?? "未能确认原输入位置。")
        }
        captureFailure = nil
        guard activeID == sessionID else { return }
        switch outcome {
        case .inserted(let clipboardNote):
            InsertionDiagnostics.finish("inserted")
            systemFeedback = clipboardNote == nil ? .inserted : .clipboardNotice
            message = "已填入原输入框；请核对文字，不会自动发送。\(clipboardNote ?? "")"
        case .retained(let reason):
            if !allowInsert { InsertionDiagnostics.note("stage", String(describing: processingStep)) }
            InsertionDiagnostics.finish("retained-before-write")
            systemFeedback = .retained
            message = "\(reason) 结果已保留，可打开随言复制。"
        case .uncertain(let reason):
            InsertionDiagnostics.finish("posted-but-unconfirmed")
            systemFeedback = .uncertain
            message = reason
        }
        insertionMessage = message
        schedulePanelDismiss(for: systemFeedback)
    }

    private func schedulePanelDismiss(for feedback: SystemFeedback) {
        panelHideTask?.cancel()
        guard let delay = feedback.dismissDelay else { return }
        if delay == 0 {
            dictationPanel.hide()
            return
        }
        panelHideTask = Task {
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled, phase == .idle, systemFeedback == feedback else { return }
            // Keep the result and diagnostic message in the main window.
            dictationPanel.hide()
        }
    }

    private func scheduleFailurePanelDismiss() {
        panelHideTask?.cancel()
        panelHideTask = Task {
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            guard !Task.isCancelled, phase == .failed else { return }
            dictationPanel.hide()
        }
    }

    private func clearSystemSession(hidePanel: Bool) {
        systemSessionActive = false
        capturedTarget = nil
        captureFailure = nil
        targetApplicationChanged = false
        panelHideTask?.cancel()
        systemFeedback = .none
        if hidePanel { dictationPanel.hide() }
    }

    func selectMode(_ value: Mode) {
        guard canSwitchMode else { return }
        mode = value
        UserDefaults.standard.set(value.rawValue, forKey: "speakorally.inputMode")
        message = ""
        refreshPermissions()
    }

    func refreshCleanupStatus() {
        cleanupStatusRevision &+= 1
        let revision = cleanupStatusRevision
        cleanupKeyStatusKnown = false
        let base = savedCleanupBaseURL
        if base.isEmpty {
            hasCleanupKey = false
            cleanupKeyStatusKnown = true
            return
        }
        Task.detached(priority: .utility) { [weak self] in
            let outcome: (Bool?, String) = {
                do { return (try TextCleanupSecretStore.exists(Endpoint(base)), "") }
                catch { return (nil, error.localizedDescription) }
            }()
            await MainActor.run { [weak self] in
                guard let self, self.cleanupStatusRevision == revision, self.savedCleanupBaseURL == base else { return }
                if let exists = outcome.0 {
                    self.hasCleanupKey = exists
                    self.cleanupKeyStatusKnown = true
                } else {
                    self.hasCleanupKey = false
                    self.cleanupKeyStatusKnown = false
                    self.cleanupSettingsMessage = outcome.1
                }
            }
        }
    }

    func saveCleanupSettings() {
        guard canEditCleanupSettings else { return }
        cleanupCheckMessage = ""
        do {
            let base = draftCleanupBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            let model = draftCleanupModel.trimmingCharacters(in: .whitespacesAndNewlines)
            let configuration = try TextCleanupConfiguration(baseURL: base.isEmpty ? savedCleanupBaseURL : base,
                                                               model: model.isEmpty ? savedCleanupModel : model,
                                                               prompt: draftCleanupPrompt, api: draftCleanupAPI)
            let key = draftCleanupKey.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.union(.controlCharacters).contains($0) }) else {
                throw ConfigurationError.invalidKey
            }
            if !key.isEmpty { try TextCleanupSecretStore.save(key, for: configuration.endpoint) }
            draftCleanupKey = ""
            savedCleanupModel = configuration.model
            draftCleanupModel = ""
            savedCleanupBaseURL = configuration.endpoint.account
            draftCleanupBaseURL = ""
            savedCleanupPrompt = configuration.prompt
            draftCleanupPrompt = configuration.prompt
            savedCleanupAPI = configuration.api
            UserDefaults.standard.set(configuration.model, forKey: "speakorally.cleanupModel")
            UserDefaults.standard.set(configuration.endpoint.account, forKey: "speakorally.cleanupBaseURL")
            UserDefaults.standard.set(configuration.prompt, forKey: "speakorally.cleanupPrompt")
            UserDefaults.standard.set(configuration.api.rawValue, forKey: "speakorally.cleanupAPI")
            cleanupStatusRevision &+= 1
            cleanupKeyStatusKnown = false
            hasCleanupKey = try TextCleanupSecretStore.exists(configuration.endpoint)
            cleanupKeyStatusKnown = true
            cleanupSettingsMessage = hasCleanupKey ? "设置已保存，两种识别方式都会经过文字整理。" : "请保存整理服务密钥后开始听写。"
        } catch { cleanupSettingsMessage = error.localizedDescription }
    }

    func deleteCleanupKey() {
        guard canEditCleanupSettings else { return }
        do {
            try TextCleanupSecretStore.delete(Endpoint(savedCleanupBaseURL))
            cleanupStatusRevision &+= 1
            hasCleanupKey = false
            cleanupKeyStatusKnown = true
            draftCleanupKey = ""
            cleanupSettingsMessage = "已从钥匙串移除当前整理服务密钥。"
        } catch { cleanupSettingsMessage = error.localizedDescription }
    }

    func refreshKeyStatus() {
        cpaStatusRevision &+= 1
        let revision = cpaStatusRevision
        let raw = savedBaseURL
        if raw.isEmpty {
            hasSavedKey = false
            cpaKeyStatusKnown = true
            return
        }
        cpaKeyStatusKnown = false
        Task.detached(priority: .utility) { [weak self] in
            let outcome: (Bool?, String) = {
                do { return (try SecretStore.exists(Endpoint(raw)), "") }
                catch { return (nil, error.localizedDescription) }
            }()
            await MainActor.run { [weak self] in
                guard let self, self.cpaStatusRevision == revision, self.savedBaseURL == raw else { return }
                if let exists = outcome.0 {
                    self.hasSavedKey = exists
                    self.cpaKeyStatusKnown = true
                } else {
                    self.hasSavedKey = false
                    self.cpaKeyStatusKnown = false
                    self.settingsMessage = outcome.1
                }
            }
        }
    }

    func saveSettings() {
        guard canEditCloudSettings else { return }
        cloudCheckMessage = ""
        do {
            let baseDraft = draftBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            let modelDraft = draftModel.trimmingCharacters(in: .whitespacesAndNewlines)
            let endpoint = try Endpoint(baseDraft.isEmpty ? savedBaseURL : baseDraft)
            let model = modelDraft.isEmpty ? savedModel : modelDraft
            guard !model.isEmpty else { throw ConfigurationError.invalidModel }
            let secret = draftKey.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !secret.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.union(.controlCharacters).contains($0) }) else {
                throw ConfigurationError.invalidKey
            }
            guard pendingAudio == nil || endpoint.account == savedBaseURL else {
                settingsMessage = "请先整理或丢弃当前录音，再切换服务地址。"
                return
            }
            if !secret.isEmpty { try SecretStore.save(secret, for: endpoint) }
            savedBaseURL = endpoint.account
            savedModel = model
            draftBaseURL = ""
            draftModel = ""
            draftKey = ""
            UserDefaults.standard.set(savedBaseURL, forKey: baseKey)
            UserDefaults.standard.set(savedModel, forKey: modelKey)
            cpaStatusRevision &+= 1
            do {
                hasSavedKey = try SecretStore.exists(endpoint)
                cpaKeyStatusKnown = true
                settingsMessage = hasSavedKey ? "设置已保存。" : "地址和模型已保存，请填写访问密钥。"
            } catch {
                hasSavedKey = false
                cpaKeyStatusKnown = false
                settingsMessage = error.localizedDescription
            }
        } catch {
            settingsMessage = error.localizedDescription
        }
    }

    func deleteSavedKey() {
        guard canEditCloudSettings else { return }
        do {
            try SecretStore.delete(Endpoint(savedBaseURL))
            cpaStatusRevision &+= 1
            hasSavedKey = false
            cpaKeyStatusKnown = true
            draftKey = ""
            settingsMessage = "已从钥匙串移除当前地址的密钥。"
        } catch {
            settingsMessage = error.localizedDescription
        }
    }

    func startRecording(fromSystem: Bool = false) {
        refreshPermissions()
        guard !needsPermissionSetup else { openMainWindow(); return }
        guard hasCleanupKey, cleanupKeyStatusKnown else {
            message = "请先在设置中配置文字整理服务，所有听写都会经过整理后再填入。"
            phase = .failed
            clearSystemSession(hidePanel: true)
            openMainWindow()
            return
        }
        guard canStart else { return }
        if !fromSystem {
            clearSystemSession(hidePanel: true)
            InsertionDiagnostics.begin(entry: "main-window")
            hasInputDiagnostics = true
            diagnosticsCopyMessage = ""
        }
        if mode == .cpa && !hasSavedKey {
            message = cpaKeyStatusKnown ? "请先在模型设置中保存当前地址的中转访问密钥。" : "暂时无法确认中转密钥状态，请检查钥匙串权限。"
            phase = .failed
            return
        }
        discardPendingAudio()
        result = ""
        transcript = ""
        resultPolished = false
        processingStep = .none
        if !fromSystem { insertionMessage = "在其他应用中使用全局快捷键，完成后会填回原输入框。" }
        message = ""
        elapsed = 0
        audioLevel = 0
        activeID = UUID()
        phase = .requestingPermission
        do {
            try recorder.start()
            startedAt = Date()
            phase = .recording
            timer = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.tick() }
            }
        } catch {
            phase = .failed
            message = (error as? LocalizedError)?.errorDescription ?? "无法开始录音，请检查麦克风输入设备。"
        }
    }

    private func tick() {
        guard phase == .recording, let startedAt else { return }
        elapsed = Date().timeIntervalSince(startedAt)
        audioLevel = max(recorder.level, audioLevel * 0.72)
        if !recorder.isRunning {
            interruptRecording()
        } else if elapsed >= 120 {
            finishRecording(sendImmediately: false)
        }
    }

    func finishRecording(sendImmediately: Bool = true) {
        refreshPermissions()
        guard phase == .recording else { return }
        timer?.invalidate()
        timer = nil
        audioLevel = 0
        if systemSessionActive && IsSecureEventInputEnabled() {
            recorder.discard()
            capturedTarget = nil
            captureFailure = "检测到系统安全输入，录音已丢弃且未发送。"
            activeID = UUID()
            phase = .failed
            message = "检测到系统安全输入，录音已丢弃且未发送。"
            return
        }
        do {
            pendingAudio = try recorder.finish()
            if sendImmediately {
                sendPendingAudio()
            } else {
                phase = .readyToSend
                message = "已达到 2 分钟上限，录音已停止。请选择整理或丢弃。"
                scheduleExpiration()
            }
        } catch {
            phase = .failed
            message = error.localizedDescription
        }
    }

    func sendPendingAudio() {
        refreshPermissions()
        guard !needsPermissionSetup else { openMainWindow(); return }
        guard let audio = pendingAudio else { return }
        if mode == .appleDeepSeek {
            processAppleAudio(audio)
            return
        }
        do {
            let endpoint = try Endpoint(savedBaseURL)
            guard let key = try SecretStore.read(endpoint), !key.isEmpty else {
                phase = .failed
                message = "找不到当前地址的密钥，请在模型设置中重新保存。"
                scheduleExpiration()
                return
            }
            expirationTask?.cancel()
            let id = UUID()
            activeID = id
            let service = RealtimeClient()
            client = service
            phase = .processing
            processingStep = .recognizing
            message = "正在通过云端服务识别语音。"
            let model = savedModel
            processingTask = Task {
                do {
                    let text = try await service.process(audio: audio, endpoint: endpoint, model: model, key: key)
                    guard activeID == id, phase == .processing else { return }
                    timeoutTask?.cancel()
                    client = nil
                    pendingAudio = nil
                    await polishTranscript(text, id: id)
                } catch {
                    guard activeID == id, phase == .processing else { return }
                    timeoutTask?.cancel()
                    client = nil
                    phase = .failed
                    message = (error as? RealtimeError)?.errorDescription ?? "处理未完成，请检查网络后重试。"
                    scheduleExpiration()
                }
            }
            timeoutTask = Task {
                try? await Task.sleep(nanoseconds: 90_000_000_000)
                guard !Task.isCancelled, activeID == id, phase == .processing else { return }
                activeID = UUID()
                processingTask?.cancel()
                client?.cancel()
                client = nil
                phase = .failed
                message = "处理超时，录音暂存在内存中，可重试或丢弃。"
                scheduleExpiration()
            }
        } catch {
            phase = .failed
            message = error.localizedDescription
            scheduleExpiration()
        }
    }

    private func processAppleAudio(_ audio: Data) {
        expirationTask?.cancel()
        let id = UUID()
        activeID = id
        let speech = AppleSpeechClient()
        speechClient = speech
        let cloudAllowed = allowAppleCloud
        phase = .processing
        processingStep = .recognizing
        message = "正在使用系统语音识别。"
        processingTask = Task {
            do {
                let raw = try await speech.transcribe(audio, allowCloud: cloudAllowed)
                guard activeID == id, phase == .processing else { return }
                speechClient = nil
                pendingAudio = nil
                await polishTranscript(raw, id: id)
            } catch {
                guard activeID == id, phase == .processing else { return }
                timeoutTask?.cancel()
                speechClient = nil
                phase = .failed
                message = (error as? AppleSpeechError)?.errorDescription ?? "系统语音识别未完成，请重试。"
                scheduleExpiration()
            }
        }
        timeoutTask = Task {
            try? await Task.sleep(nanoseconds: 90_000_000_000)
            guard !Task.isCancelled, activeID == id, phase == .processing else { return }
            activeID = UUID()
            processingTask?.cancel()
            speechClient?.cancel()
            speechClient = nil
            cleanupClient?.cancel()
            cleanupClient = nil
            phase = pendingAudio == nil ? .idle : .failed
            message = pendingAudio == nil ? "整理超时，已保留识别原话，可直接复制。" : "系统识别超时，录音暂存在内存中，可重试或丢弃。"
            if pendingAudio == nil { await completeSystemSession(allowInsert: false, fallback: "整理超时，识别原话已保留。") }
            if pendingAudio != nil { scheduleExpiration() }
        }
    }

    /// Both recognizers must pass through this step before automatic insertion.
    private func polishTranscript(_ raw: String, id: UUID) async {
        guard activeID == id, phase == .processing, !Task.isCancelled else { return }
        transcript = raw
        result = raw
        resultPolished = false
        processingStep = .polishing
        message = "正在去除口头禅和重复、改善表达，保留完整意思。"
        timeoutTask?.cancel()
        timeoutTask = Task {
            try? await Task.sleep(nanoseconds: 60_000_000_000)
            guard !Task.isCancelled, activeID == id, phase == .processing, !insertionInFlight else { return }
            activeID = UUID()
            processingTask?.cancel()
            cleanupClient?.cancel()
            cleanupClient = nil
            await completeSystemSession(allowInsert: false, fallback: "文字整理超时，原话已保留。")
            phase = .failed
            message = "文字整理超时，原话已保留，可单独重试整理。"
        }
        do {
            let configuration = try TextCleanupConfiguration(baseURL: savedCleanupBaseURL, model: savedCleanupModel,
                                                               prompt: savedCleanupPrompt, api: savedCleanupAPI)
            let key = try await Task.detached(priority: .userInitiated) { try TextCleanupSecretStore.read(configuration.endpoint) }.value
            try Task.checkCancellation()
            guard activeID == id, phase == .processing else { return }
            guard let key, !key.isEmpty else { throw TextServiceError.missingKey }
            let formatter = TextCleanupClient()
            cleanupClient = formatter
            let edited = try await formatter.rewrite(raw, configuration: configuration, key: key)
            guard activeID == id, phase == .processing, !Task.isCancelled else { return }
            cleanupClient = nil
            timeoutTask?.cancel()
            result = edited
            resultPolished = true
            message = "文字整理完成，识别原话已保留。"
            await completeSystemSession(allowInsert: true)
            guard activeID == id, phase == .processing else { return }
            phase = .idle
            processingStep = .none
        } catch {
            guard activeID == id, phase == .processing else { return }
            cleanupClient?.cancel()
            cleanupClient = nil
            timeoutTask?.cancel()
            let reason = (error as? LocalizedError)?.errorDescription ?? "文字整理未完成，请检查网络后重试。"
            await completeSystemSession(allowInsert: false, fallback: reason)
            guard activeID == id else { return }
            phase = .failed
            message = "\(reason) 原话已保留，可单独重试整理。"
        }
    }

    func retryCleanup() {
        guard canRetryCleanup, canSwitchMode else { return }
        refreshPermissions()
        guard !needsPermissionSetup else { openMainWindow(); return }
        clearSystemSession(hidePanel: true)
        let raw = transcript
        let id = UUID()
        activeID = id
        phase = .processing
        processingTask = Task { await polishTranscript(raw, id: id) }
    }

    func checkCloudConnection() {
        guard canEditCloudSettings else { return }
        isCheckingCloud = true
        cloudCheckMessage = "正在检查已保存的云端配置…"
        let base = savedBaseURL, model = savedModel
        Task {
            do {
                let connectedModel = try await ServiceCheck.cloud(baseURL: base, model: model)
                cloudCheckMessage = "连接已通过 · \(connectedModel)（未使用麦克风）"
            } catch {
                cloudCheckMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
            isCheckingCloud = false
        }
    }

    private func invalidateModelCatalog(cloud: Bool) {
        if cloud {
            cloudModelsRevision &+= 1
            cloudModelsTask?.cancel()
            cloudModelsClient?.cancel()
            cloudModelsClient = nil
            isLoadingCloudModels = false
            cloudModels = []
            cloudModelsMessage = ""
        } else {
            cleanupModelsRevision &+= 1
            cleanupModelsTask?.cancel()
            cleanupModelsClient?.cancel()
            cleanupModelsClient = nil
            isLoadingCleanupModels = false
            cleanupModels = []
            cleanupModelsMessage = ""
        }
    }

    func fetchModels(cloud: Bool) {
        guard cloud ? canEditCloudSettings : canEditCleanupSettings else { return }
        if cloud ? isLoadingCloudModels : isLoadingCleanupModels { return }
        invalidateModelCatalog(cloud: cloud)
        let baseDraft = (cloud ? draftBaseURL : draftCleanupBaseURL).trimmingCharacters(in: .whitespacesAndNewlines)
        let base = baseDraft.isEmpty ? (cloud ? savedBaseURL : savedCleanupBaseURL) : baseDraft
        let enteredKey = (cloud ? draftKey : draftCleanupKey).trimmingCharacters(in: .whitespacesAndNewlines)
        let revision = cloud ? cloudModelsRevision : cleanupModelsRevision
        if cloud { isLoadingCloudModels = true } else { isLoadingCleanupModels = true }
        let task = Task {
            do {
                let endpoint = try Endpoint(base)
                let key: String?
                if enteredKey.isEmpty {
                    key = try await Task.detached(priority: .userInitiated) {
                        try cloud ? SecretStore.read(endpoint) : TextCleanupSecretStore.read(endpoint)
                    }.value
                } else { key = enteredKey }
                try Task.checkCancellation()
                guard let key, !key.isEmpty else { throw ModelCatalogError.missingKey }
                let client = ModelCatalogClient()
                if cloud { cloudModelsClient = client } else { cleanupModelsClient = client }
                let models = try await client.fetch(endpoint: endpoint, key: key)
                try Task.checkCancellation()
                guard revision == (cloud ? cloudModelsRevision : cleanupModelsRevision) else { return }
                if cloud {
                    cloudModels = models
                    cloudModelsMessage = "已获取 \(models.count) 个模型，请选择支持当前实时语音接口的模型。"
                } else {
                    cleanupModels = models
                    cleanupModelsMessage = "已获取 \(models.count) 个模型，可从列表选择或手动填写。"
                }
            } catch {
                guard !Task.isCancelled, revision == (cloud ? cloudModelsRevision : cleanupModelsRevision) else { return }
                let reason = (error as? LocalizedError)?.errorDescription ?? "获取模型失败，请检查服务和网络。"
                if cloud { cloudModelsMessage = reason } else { cleanupModelsMessage = reason }
            }
            guard revision == (cloud ? cloudModelsRevision : cleanupModelsRevision) else { return }
            if cloud { isLoadingCloudModels = false; cloudModelsClient = nil }
            else { isLoadingCleanupModels = false; cleanupModelsClient = nil }
        }
        if cloud { cloudModelsTask = task } else { cleanupModelsTask = task }
    }

    func checkCleanupConnection() {
        guard canEditCleanupSettings else { return }
        isCheckingCleanup = true
        cleanupCheckMessage = "正在检查文字整理服务…"
        Task {
            do {
                let configuration = try TextCleanupConfiguration(baseURL: savedCleanupBaseURL, model: savedCleanupModel,
                                                                   prompt: savedCleanupPrompt, api: savedCleanupAPI)
                _ = try await ServiceCheck.cleanup(configuration: configuration)
                cleanupCheckMessage = "文字整理已通过 · \(configuration.model)"
            } catch {
                cleanupCheckMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
            isCheckingCleanup = false
        }
    }

    func cancel() {
        InsertionDiagnostics.finish("cancelled")
        let wasInserting = insertionInFlight
        clearSystemSession(hidePanel: true)
        activeID = UUID()
        timer?.invalidate()
        timer = nil
        audioLevel = 0
        processingTask?.cancel()
        timeoutTask?.cancel()
        client?.cancel()
        client = nil
        speechClient?.cancel()
        speechClient = nil
        cleanupClient?.cancel()
        cleanupClient = nil
        recorder.discard()
        discardPendingAudio()
        phase = .idle
        processingStep = .none
        message = wasInserting ? "已发出的粘贴无法撤回，请检查原输入框，避免重复粘贴。" : "本次操作已取消。已发送至服务的音频无法撤回。"
    }

    private func interruptRecording() {
        guard phase == .recording else { return }
        timer?.invalidate()
        timer = nil
        audioLevel = 0
        recorder.discard()
        capturedTarget = nil
        captureFailure = "录音已中断，未自动填入。"
        activeID = UUID()
        phase = .failed
        message = "录音被系统或输入设备中断，请检查麦克风后重试。"
    }

    private func scheduleExpiration() {
        expirationTask?.cancel()
        expirationTask = Task {
            try? await Task.sleep(nanoseconds: 300_000_000_000)
            guard !Task.isCancelled, phase == .failed || phase == .readyToSend else { return }
            pendingAudio = nil
            capturedTarget = nil
            captureFailure = "录音已过期，未自动填入。"
            phase = .failed
            message = "未处理的录音已在 5 分钟后从内存中清除，请重新录制。"
        }
    }

    private func discardPendingAudio() {
        expirationTask?.cancel()
        expirationTask = nil
        pendingAudio = nil
    }

    func copyResult() {
        guard !result.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(result, forType: .string)
        message = "已复制，可粘贴到需要的位置；不会自动发送。"
    }

    func copyInputDiagnostics() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(InsertionDiagnostics.report(), forType: .string)
        diagnosticsCopyMessage = "诊断信息已复制，不包含口述、输入框正文或密钥。"
    }
}
