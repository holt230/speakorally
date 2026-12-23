import AVFoundation
import Foundation
import Speech

enum AppleSpeechError: LocalizedError {
    case permission, unavailable, noOnDevice, badAudio, empty, failed

    var errorDescription: String? {
        switch self {
        case .permission: return "需要语音识别权限。请在系统设置的隐私与安全性中允许随言使用语音识别。"
        case .unavailable: return "当前中文语音识别不可用，请检查系统语言和网络后重试。"
        case .noOnDevice: return "这台 Mac 当前没有可用的本机中文识别。可在设置中选择允许 Apple 在线识别，或检查系统听写语言资源。"
        case .badAudio: return "录音格式无法用于系统识别，请重新录制。"
        case .empty: return "没有识别到文字，请重新试说。"
        case .failed: return "系统语音识别未完成，请检查系统听写语言资源或稍后重试。"
        }
    }
}

/// Processes the bounded PCM recording in memory; no audio file is created.
final class AppleSpeechClient {
    private let lock = NSLock()
    private var recognitionTask: SFSpeechRecognitionTask?
    private var continuation: CheckedContinuation<String, Error>?
    private var cancelled = false

    static func requestPermission() async -> Bool {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: return true
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                SFSpeechRecognizer.requestAuthorization { status in
                    continuation.resume(returning: status == .authorized)
                }
            }
        default: return false
        }
    }

    func transcribe(_ audio: Data, allowCloud: Bool) async throws -> String {
        guard SFSpeechRecognizer.authorizationStatus() == .authorized else { throw AppleSpeechError.permission }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN")), recognizer.isAvailable else {
            throw AppleSpeechError.unavailable
        }
        let onDevice = recognizer.supportsOnDeviceRecognition
        guard onDevice || allowCloud else { throw AppleSpeechError.noOnDevice }
        guard !audio.isEmpty, audio.count.isMultiple(of: 2),
              let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 24_000,
                                         channels: 1, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(audio.count / 2)),
              let channel = buffer.int16ChannelData?[0] else { throw AppleSpeechError.badAudio }
        audio.withUnsafeBytes { bytes in
            if let source = bytes.baseAddress { memcpy(channel, source, audio.count) }
        }
        buffer.frameLength = AVAudioFrameCount(audio.count / 2)

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = false
        request.requiresOnDeviceRecognition = onDevice

        return try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { continuation in
                lock.lock()
                if cancelled {
                    lock.unlock()
                    continuation.resume(throwing: CancellationError())
                    return
                }
                self.continuation = continuation
                lock.unlock()
                let task = recognizer.recognitionTask(with: request) { [weak self] result, error in
                    if let result, result.isFinal {
                        let text = result.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines)
                        self?.finish(text.isEmpty ? .failure(AppleSpeechError.empty) : .success(text))
                    } else if error != nil {
                        self?.finish(.failure(AppleSpeechError.failed))
                    }
                }
                lock.lock()
                let shouldCancel = cancelled || self.continuation == nil
                if !shouldCancel { recognitionTask = task }
                lock.unlock()
                if shouldCancel { task.cancel(); return }
                request.append(buffer)
                request.endAudio()
            }
        }, onCancel: { self.cancel() })
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let task = recognitionTask
        recognitionTask = nil
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()
        task?.cancel()
        continuation?.resume(throwing: CancellationError())
    }

    private func finish(_ result: Result<String, Error>) {
        lock.lock()
        let continuation = self.continuation
        self.continuation = nil
        recognitionTask = nil
        lock.unlock()
        continuation?.resume(with: result)
    }
}
