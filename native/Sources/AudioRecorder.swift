import AVFoundation
import Foundation

enum RecordingError: LocalizedError {
    case noInput
    case conversion
    case tooShort
    case silent

    var errorDescription: String? {
        switch self {
        case .noInput: return "没有可用的麦克风输入，请检查系统输入设备。"
        case .conversion: return "录音格式转换失败，请检查麦克风后重试。"
        case .tooShort: return "录音太短，请再试一次。"
        case .silent: return "没有采集到可用音频，请检查麦克风后重试。"
        }
    }
}

enum AudioLevelMeter {
    /// A 0...1 display level from the existing PCM buffer; no audio is retained here.
    static func normalized(_ samples: UnsafeBufferPointer<Int16>) -> Float {
        guard !samples.isEmpty else { return 0 }
        var sum = 0.0
        for sample in samples {
            let value = Double(sample) / 32768.0
            sum += value * value
        }
        let rms = sqrt(sum / Double(samples.count))
        let decibels = 20 * log10(max(rms, 0.000001))
        return Float(min(1, max(0, (decibels + 55) / 45)))
    }
}

/// The only retained audio is bounded PCM in memory; no audio file is created.
final class AudioRecorder {
    private let engine = AVAudioEngine()
    private let lock = NSLock()
    private var samples = Data()
    private var active = false
    private var conversionFailed = false
    private var heardNonzeroSample = false
    private var measuredLevel: Float = 0
    private var tapInstalled = false
    private let maximumBytes = 120 * 24_000 * 2

    var isRunning: Bool { engine.isRunning }
    var level: Float {
        lock.lock()
        defer { lock.unlock() }
        return measuredLevel
    }

    func start() throws {
        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0,
              let outputFormat = AVAudioFormat(commonFormat: .pcmFormatInt16,
                                               sampleRate: 24_000,
                                               channels: 1,
                                               interleaved: false),
              let converter = AVAudioConverter(from: inputFormat, to: outputFormat) else {
            throw RecordingError.noInput
        }

        lock.lock()
        samples = Data()
        conversionFailed = false
        heardNonzeroSample = false
        measuredLevel = 0
        active = true
        lock.unlock()

        input.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { [weak self] buffer, _ in
            self?.consume(buffer, converter: converter, outputFormat: outputFormat)
        }
        tapInstalled = true
        do {
            engine.prepare()
            try engine.start()
        } catch {
            discard()
            throw error
        }
    }

    private func consume(_ buffer: AVAudioPCMBuffer, converter: AVAudioConverter, outputFormat: AVAudioFormat) {
        lock.lock()
        defer { lock.unlock() }
        guard active, !conversionFailed, samples.count < maximumBytes else { return }
        let ratio = outputFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(ceil(Double(buffer.frameLength) * ratio) + 64)
        guard let converted = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else {
            conversionFailed = true
            return
        }
        var provided = false
        var conversionError: NSError?
        let status = converter.convert(to: converted, error: &conversionError) { _, inputStatus in
            if provided {
                inputStatus.pointee = .noDataNow
                return nil
            }
            provided = true
            inputStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, conversionError == nil, let channel = converted.int16ChannelData?[0] else {
            conversionFailed = true
            return
        }
        let frameCount = Int(converted.frameLength)
        measuredLevel = AudioLevelMeter.normalized(UnsafeBufferPointer(start: channel, count: frameCount))
        if !heardNonzeroSample {
            for index in 0..<frameCount where abs(Int(channel[index])) > 4 {
                heardNonzeroSample = true
                break
            }
        }
        let bytes = min(frameCount * MemoryLayout<Int16>.size, maximumBytes - samples.count)
        if bytes > 0 { samples.append(Data(bytes: channel, count: bytes)) }
    }

    func finish() throws -> Data {
        stopEngine()
        lock.lock()
        defer { lock.unlock() }
        let result = samples
        samples = Data()
        guard !conversionFailed else { throw RecordingError.conversion }
        guard result.count >= 24_000 * 2 / 4 else { throw RecordingError.tooShort }
        guard heardNonzeroSample else { throw RecordingError.silent }
        return result
    }

    func discard() {
        stopEngine()
        lock.lock()
        samples = Data()
        lock.unlock()
    }

    private func stopEngine() {
        lock.lock()
        active = false
        measuredLevel = 0
        lock.unlock()
        if tapInstalled {
            engine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        if engine.isRunning { engine.stop() }
    }
}
