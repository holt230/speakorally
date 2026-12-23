import ApplicationServices
import AVFoundation
import CoreGraphics
import Foundation
import Speech

enum SystemPermission: String, CaseIterable, Identifiable {
    case microphone, speechRecognition, accessibility, inputMonitoring
    var id: String { rawValue }

    var title: String {
        switch self {
        case .microphone: return "麦克风"
        case .speechRecognition: return "语音识别"
        case .accessibility: return "辅助功能"
        case .inputMonitoring: return "输入监控"
        }
    }

    var symbol: String {
        switch self {
        case .microphone: return "mic"
        case .speechRecognition: return "waveform"
        case .accessibility: return "cursorarrow.and.square.on.square.dashed"
        case .inputMonitoring: return "keyboard"
        }
    }

    var detail: String {
        switch self {
        case .microphone: return "在你主动开始听写时，录下你的声音。"
        case .speechRecognition: return "使用 macOS 语音识别，将口述转成文字。"
        case .accessibility: return "确认输入位置，将听写结果填回原输入框。"
        case .inputMonitoring: return "识别 Fn 或右侧修饰键的单独点按。"
        }
    }

    var settingsURL: URL {
        let section: String
        switch self {
        case .microphone: section = "Privacy_Microphone"
        case .speechRecognition: section = "Privacy_SpeechRecognition"
        case .accessibility: section = "Privacy_Accessibility"
        case .inputMonitoring: section = "Privacy_ListenEvent"
        }
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(section)")!
    }
}

enum PermissionAccess: String, CaseIterable {
    case notDetermined, denied, restricted, granted

    var label: String {
        switch self {
        case .notDetermined: return "待授权"
        case .denied: return "待开启"
        case .restricted: return "受系统限制"
        case .granted: return "已验证"
        }
    }
}

struct PermissionRequirements: Equatable {
    let usesSystemSpeech: Bool
    let usesSingleModifier: Bool

    var required: [SystemPermission] {
        SystemPermission.allCases.filter { permission in
            switch permission {
            case .microphone, .accessibility: return true
            case .speechRecognition: return usesSystemSpeech
            case .inputMonitoring: return usesSingleModifier
            }
        }
    }

    func contains(_ permission: SystemPermission) -> Bool { required.contains(permission) }
}

struct PermissionSnapshot: Equatable {
    var microphone: PermissionAccess = .notDetermined
    var speechRecognition: PermissionAccess = .notDetermined
    var accessibility: PermissionAccess = .notDetermined
    var inputMonitoring: PermissionAccess = .notDetermined

    func status(for permission: SystemPermission) -> PermissionAccess {
        switch permission {
        case .microphone: return microphone
        case .speechRecognition: return speechRecognition
        case .accessibility: return accessibility
        case .inputMonitoring: return inputMonitoring
        }
    }

    func verifiedCount(for requirements: PermissionRequirements) -> Int {
        requirements.required.filter { status(for: $0) == .granted }.count
    }

    func satisfies(_ requirements: PermissionRequirements) -> Bool {
        verifiedCount(for: requirements) == requirements.required.count
    }
}

enum PermissionGatePolicy {
    static func canEnter(completedSetup: Bool, snapshot: PermissionSnapshot,
                         requirements: PermissionRequirements) -> Bool {
        completedSetup && snapshot.satisfies(requirements)
    }
}

enum SystemPermissions {
    /// Checks the current process only; does not request access, listen for events or start recording.
    static func read() -> PermissionSnapshot {
        let microphone: PermissionAccess
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: microphone = .granted
        case .denied: microphone = .denied
        case .restricted: microphone = .restricted
        case .notDetermined: microphone = .notDetermined
        @unknown default: microphone = .restricted
        }
        let speech: PermissionAccess
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: speech = .granted
        case .denied: speech = .denied
        case .restricted: speech = .restricted
        case .notDetermined: speech = .notDetermined
        @unknown default: speech = .restricted
        }
        return PermissionSnapshot(microphone: microphone, speechRecognition: speech,
                                  accessibility: AXIsProcessTrusted() && CGPreflightPostEventAccess() ? .granted : .denied,
                                  inputMonitoring: CGPreflightListenEventAccess() ? .granted : .denied)
    }
}
