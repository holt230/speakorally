import Foundation
#if SPEAKORALLY_DEVELOPMENT
import AVFoundation
#endif

enum ServiceCheckError: LocalizedError {
    case missingCloudKey
    case timedOut

    var errorDescription: String? {
        switch self {
        case .missingCloudKey: return "请先为当前云端地址保存访问密钥。"
        case .timedOut: return "服务检查超时，请检查网络、系统代理与服务状态。"
        }
    }
}

@MainActor
enum ServiceCheck {
    #if SPEAKORALLY_DEVELOPMENT
    static func syntheticAudioPipeline(cloud: Bool) async throws -> (String, String) {
        let path = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("synthetic-connection-check.caf")
        let file = try AVAudioFile(forReading: path, commonFormat: .pcmFormatInt16, interleaved: false)
        guard file.processingFormat.sampleRate == 24_000, file.processingFormat.channelCount == 1,
              file.length > 0, file.length < 24_000 * 20,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else {
            throw AppleSpeechError.badAudio
        }
        try file.read(into: buffer)
        guard let channel = buffer.int16ChannelData?[0] else { throw AppleSpeechError.badAudio }
        let audio = Data(bytes: channel, count: Int(buffer.frameLength) * 2)
        let raw: String
        if cloud {
            let endpoint = try Endpoint(UserDefaults.standard.string(forKey: "speakorally.baseURL") ?? "")
            let model = UserDefaults.standard.string(forKey: "speakorally.realtimeModel") ?? ""
            let key = try await Task.detached { try SecretStore.read(endpoint) }.value
            guard let key, !key.isEmpty else { throw ServiceCheckError.missingCloudKey }
            let service = RealtimeClient()
            let timeout = Task {
                try? await Task.sleep(nanoseconds: 45_000_000_000)
                if !Task.isCancelled { service.cancel() }
            }
            defer { timeout.cancel(); service.cancel() }
            raw = try await service.process(audio: audio, endpoint: endpoint, model: model, key: key)
        } else {
            raw = try await AppleSpeechClient().transcribe(audio, allowCloud: false)
        }
        let configuration = try TextCleanupConfiguration.saved()
        let key = try await Task.detached { try TextCleanupSecretStore.read(configuration.endpoint) }.value
        guard let key, !key.isEmpty else { throw TextServiceError.missingKey }
        let cleaned = try await TextCleanupClient().rewrite(raw, configuration: configuration, key: key)
        return (raw, cleaned)
    }
    #endif

    static func cloud(baseURL: String, model: String) async throws -> String {
        let endpoint = try Endpoint(baseURL)
        guard !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ConfigurationError.invalidModel }
        let key = try await Task.detached(priority: .userInitiated) { try SecretStore.read(endpoint) }.value
        guard let key, !key.isEmpty else { throw ServiceCheckError.missingCloudKey }
        let service = RealtimeClient()
        var timedOut = false
        let timeout = Task {
            try? await Task.sleep(nanoseconds: 25_000_000_000)
            guard !Task.isCancelled else { return }
            timedOut = true
            service.cancel()
        }
        defer { timeout.cancel(); service.cancel() }
        do { return try await service.checkConnection(endpoint: endpoint, model: model, key: key) }
        catch { if timedOut { throw ServiceCheckError.timedOut }; throw error }
    }

    static func cleanup(configuration: TextCleanupConfiguration) async throws -> String {
        let key = try await Task.detached(priority: .userInitiated) { try TextCleanupSecretStore.read(configuration.endpoint) }.value
        guard let key, !key.isEmpty else { throw TextServiceError.missingKey }
        let service = TextCleanupClient()
        var timedOut = false
        let timeout = Task {
            try? await Task.sleep(nanoseconds: 25_000_000_000)
            guard !Task.isCancelled else { return }
            timedOut = true
            service.cancel()
        }
        defer { timeout.cancel(); service.cancel() }
        do {
            return try await service.rewrite("嗯，明天下午三点开会，那个，不是两点，是三点。请大家带上测试报告，嗯，带上报告。", configuration: configuration, key: key)
        } catch { if timedOut { throw ServiceCheckError.timedOut }; throw error }
    }
}
