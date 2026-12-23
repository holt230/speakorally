import AppKit
import Carbon
import Dispatch
import Speech
import SwiftUI

struct SpeakOrallyApp: App {
    @StateObject private var state = AppState()
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        Window("随言", id: "main") {
            AppRootView().environmentObject(state)
                .onAppear {
                    if let icon = AppArtwork.icon { NSApplication.shared.applicationIconImage = icon }
                    state.configureWindowOpener {
                        openWindow(id: "main")
                        NSApplication.shared.activate(ignoringOtherApps: true)
                    }
                }
        }
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("关于随言") { state.openAbout() }
            }
        }
        MenuBarExtra("随言", systemImage: state.needsAttention ? "exclamationmark.circle" : "waveform") {
            Text(state.needsPermissionSetup ? "请先完成系统权限设置" : "\(state.shortcut.label) 开始 / 结束录音")
            Button(state.needsPermissionSetup ? "完成权限设置" : "打开随言") {
                state.openMainWindow()
            }
            Divider()
            Button("退出随言") { NSApplication.shared.terminate(nil) }
        }
    }
}

@main
enum EntryPoint {
    static func main() {
        if CommandLine.arguments.contains("--version") {
            print("随言 \(AppMetadata.version) (\(AppMetadata.build))")
            exit(0)
        }
        #if SPEAKORALLY_DEVELOPMENT
        if let index = CommandLine.arguments.firstIndex(of: "--mock-model-catalog"),
           CommandLine.arguments.indices.contains(index + 1) {
            let base = CommandLine.arguments[index + 1]
            Task { @MainActor in
                do {
                    let endpoint = try Endpoint(base)
                    guard endpoint.baseURL.scheme == "http", endpoint.baseURL.host == "127.0.0.1" else {
                        print("FAIL model mock requires local loopback"); exit(1)
                    }
                    let models = try await ModelCatalogClient().fetch(endpoint: endpoint, key: "test-model-list-key")
                    guard models == ["custom-a", "custom-b"] else { print("FAIL unexpected model list"); exit(1) }
                    print("PASS native model catalog request, deduplication and selection data")
                    exit(0)
                } catch { print("FAIL model catalog mock: \(error.localizedDescription)"); exit(1) }
            }
            dispatchMain()
        }
        if CommandLine.arguments.contains("--live-model-catalog") {
            let cleanup = CommandLine.arguments.contains("--cleanup")
            Task { @MainActor in
                do {
                    let base = cleanup ? try TextCleanupConfiguration.saved().endpoint :
                        try Endpoint(UserDefaults.standard.string(forKey: "speakorally.baseURL") ?? "")
                    let key = try await Task.detached {
                        try cleanup ? TextCleanupSecretStore.read(base) : SecretStore.read(base)
                    }.value
                    guard let key, !key.isEmpty else { throw ModelCatalogError.missingKey }
                    let models = try await ModelCatalogClient().fetch(endpoint: base, key: key)
                    print("PASS saved \(cleanup ? "cleanup" : "speech") service model list: \(models.count) entries")
                    exit(0)
                } catch { print("FAIL model list: \(error.localizedDescription)"); exit(1) }
            }
            dispatchMain()
        }
        if CommandLine.arguments.contains("--live-audio-check") {
            let cloud = !CommandLine.arguments.contains("--system-recognizer")
            Task { @MainActor in
                do {
                    let (raw, cleaned) = try await ServiceCheck.syntheticAudioPipeline(cloud: cloud)
                    let output: [String: Any] = ["status": "passed", "source": cloud ? "cloud" : "system",
                                                  "audio": "fixed synthetic Mandarin sample", "recognized": raw, "polished": cleaned]
                    let data = try JSONSerialization.data(withJSONObject: output, options: [.sortedKeys])
                    print(String(decoding: data, as: UTF8.self))
                    exit(0)
                } catch {
                    print("FAIL synthetic audio pipeline: \((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)")
                    exit(1)
                }
            }
            dispatchMain()
        }
        if CommandLine.arguments.contains("--live-cloud-check") || CommandLine.arguments.contains("--live-cleanup-check") {
            let cloud = CommandLine.arguments.contains("--live-cloud-check")
            Task { @MainActor in
                do {
                    if cloud {
                        let base = UserDefaults.standard.string(forKey: "speakorally.baseURL") ?? ""
                        let model = UserDefaults.standard.string(forKey: "speakorally.realtimeModel") ?? ""
                        let result = try await ServiceCheck.cloud(baseURL: base, model: model)
                        print("PASS native cloud session and WebSocket: \(result); no audio uploaded")
                    } else {
                        let result = try await ServiceCheck.cleanup(configuration: TextCleanupConfiguration.saved())
                        print("PASS live cleanup of synthetic text: \(result)")
                    }
                    exit(0)
                } catch {
                    print("FAIL \((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)")
                    exit(1)
                }
            }
            dispatchMain()
        }
        if CommandLine.arguments.contains("--insertion-probe") {
            Task { @MainActor in
                let status = await CapturedTextTarget.runSyntheticProbe()
                exit(status ? 0 : 1)
            }
            dispatchMain()
        }
        if CommandLine.arguments.contains("--self-test") {
            exit(SelfTests.run() ? 0 : 1)
        }
        if CommandLine.arguments.contains("--permission-status") {
            let snapshot = SystemPermissions.read()
            print("Application: \(Bundle.main.bundleURL.path)")
            for permission in SystemPermission.allCases {
                print("\(permission.rawValue): \(snapshot.status(for: permission).rawValue)")
            }
            exit(0)
        }
        if let index = CommandLine.arguments.firstIndex(of: "--permissions-preview"),
           CommandLine.arguments.indices.contains(index + 1) {
            let path = CommandLine.arguments[index + 1]
            Task { @MainActor in
                do {
                    _ = NSApplication.shared
                    try PermissionSetupPreview.write(to: path)
                    print("PASS native permissions preview (synthetic permission states)")
                    exit(0)
                } catch {
                    print("FAIL native permissions preview: \(error.localizedDescription)")
                    exit(1)
                }
            }
            dispatchMain()
        }
        if CommandLine.arguments.contains("--shortcut-probe") {
            // Register rare test combinations without posting key events or using microphone/network.
            _ = NSApplication.shared
            NSApplication.shared.setActivationPolicy(.prohibited)
            let controller = GlobalShortcut(action: {})
            let flags = UInt32(controlKey | optionKey | shiftKey)
            let first = DictationShortcut(keyCode: UInt32(kVK_F12), modifiers: flags, keyName: "F12")
            let second = DictationShortcut(keyCode: UInt32(kVK_F11), modifiers: flags, keyName: "F11")
            let firstStatus = controller.register(first)
            guard firstStatus == noErr else { print("FAIL first shortcut registration: \(firstStatus)"); exit(1) }
            let secondStatus = controller.register(second)
            guard secondStatus == noErr else { print("FAIL shortcut replacement: \(secondStatus)"); exit(1) }
            controller.suspend()
            let restoreStatus = controller.register(first)
            guard restoreStatus == noErr else { print("FAIL shortcut restoration: \(restoreStatus)"); exit(1) }
            controller.suspend()
            print("PASS system shortcut registration, replacement and restoration")
            exit(0)
        }
        if let index = CommandLine.arguments.firstIndex(of: "--panel-preview"),
           CommandLine.arguments.indices.contains(index + 1) {
            let path = CommandLine.arguments[index + 1]
            Task { @MainActor in
                do {
                    _ = NSApplication.shared
                    try DictationPanelPreview.write(to: path)
                    print("PASS native panel preview")
                    exit(0)
                } catch {
                    print("FAIL native panel preview: \(error.localizedDescription)")
                    exit(1)
                }
            }
            dispatchMain()
        }
        if CommandLine.arguments.contains("--speech-capabilities") {
            let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN"))
            print("Chinese recognizer available: \(recognizer?.isAvailable ?? false)")
            print("On-device recognition available: \(recognizer?.supportsOnDeviceRecognition ?? false)")
            print("Authorization status: \(SFSpeechRecognizer.authorizationStatus().rawValue)")
            exit(0)
        }
        if let index = CommandLine.arguments.firstIndex(of: "--mock-cleanup-test"),
           CommandLine.arguments.indices.contains(index + 1) {
            let rawURL = CommandLine.arguments[index + 1]
            Task { @MainActor in
                do {
                    guard let url = URL(string: rawURL), url.scheme == "http", url.host == "127.0.0.1" else {
                        print("FAIL mock test requires 127.0.0.1 over HTTP")
                        exit(1)
                    }
                    let api: TextAPIKind = CommandLine.arguments.contains("--responses") ? .responses : .chatCompletions
                    let configuration = try TextCleanupConfiguration(baseURL: url.absoluteString, model: "test-model",
                                                                       prompt: "custom synthetic cleanup rule", api: api)
                    let result = try await TextCleanupClient().rewrite("这是合成测试文字", configuration: configuration, key: "test-only-key")
                    guard result == "模拟整理结果" else { print("FAIL unexpected mock result"); exit(1) }
                    print("PASS local mock cleanup round trip: \(api.rawValue)")
                    exit(0)
                } catch {
                    print("FAIL local mock cleanup round trip: \(error.localizedDescription)")
                    exit(1)
                }
            }
            dispatchMain()
        }
        if let index = CommandLine.arguments.firstIndex(of: "--mock-integration-test"),
           CommandLine.arguments.indices.contains(index + 1) {
            let url = CommandLine.arguments[index + 1]
            Task { @MainActor in
                do {
                    let endpoint = try Endpoint(url)
                    guard endpoint.baseURL.scheme == "http", endpoint.baseURL.host == "127.0.0.1" else {
                        print("FAIL mock test requires 127.0.0.1 over HTTP")
                        exit(1)
                    }
                    let client = RealtimeClient()
                    let text = try await client.process(audio: Data(repeating: 0, count: 12_000),
                                                        endpoint: endpoint,
                                                        model: "test-model", key: "test-only-key")
                    guard text == "模拟结果" else {
                        print("FAIL unexpected mock result")
                        exit(1)
                    }
                    print("PASS local mock realtime round trip")
                    exit(0)
                } catch {
                    print("FAIL local mock realtime round trip: \(error.localizedDescription)")
                    exit(1)
                }
            }
            dispatchMain()
        }
        #else
        if CommandLine.arguments.dropFirst().contains(where: { $0.hasPrefix("--") }) {
            fputs("Unsupported argument.\n", stderr)
            exit(64)
        }
        #endif
        SpeakOrallyApp.main()
    }
}
