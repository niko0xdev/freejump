import AVFoundation
import Foundation
import FreeJumpCore

/// Captures the default microphone as 16 kHz mono PCM16 in
/// `VoicePCM.windowMilliseconds` windows. Audio stays in memory; nothing
/// here writes it to disk or to a log.
final class MicrophoneRecorder: @unchecked Sendable {
    enum RecorderError: Error {
        case noInput
        case converter
    }

    /// Called on a private queue for each window, with its level in dBFS.
    var onWindow: ((Data, Double) -> Void)?

    private let engine = AVAudioEngine()
    private let queue = DispatchQueue(label: "io.github.niko0xdev.freejump.mic")
    private let target = AVAudioFormat(
        commonFormat: .pcmFormatInt16,
        sampleRate: Double(VoicePCM.sampleRate),
        channels: 1,
        interleaved: true
    )!
    private var converter: AVAudioConverter?
    private var pending = Data()
    private(set) var isRunning = false

    private var windowBytes: Int { VoicePCM.sampleRate * VoicePCM.windowMilliseconds / 1000 * 2 }

    func start() throws {
        guard !isRunning else { return }
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw RecorderError.noInput }
        guard let converter = AVAudioConverter(from: format, to: target) else { throw RecorderError.converter }
        self.converter = converter
        queue.sync { pending.removeAll(keepingCapacity: true) }

        input.installTap(onBus: 0, bufferSize: 1_024, format: format) { [weak self] buffer, _ in
            self?.convert(buffer)
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw error
        }
        isRunning = true
    }

    func stop() {
        guard isRunning else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        isRunning = false
        // Deliver what is left so the end of the last word is not lost.
        queue.sync {
            if !pending.isEmpty {
                let rest = pending
                pending.removeAll()
                let level = VoicePCM.rmsDBFS(VoicePCM.samples(rest))
                onWindow?(rest, level)
            }
        }
    }

    private func convert(_ buffer: AVAudioPCMBuffer) {
        guard let converter else { return }
        let ratio = target.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio + 32)
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
        var consumed = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if consumed {
                status.pointee = .noDataNow
                return nil
            }
            consumed = true
            status.pointee = .haveData
            return buffer
        }
        guard error == nil, out.frameLength > 0, let channel = out.int16ChannelData else { return }
        let chunk = Data(bytes: channel[0], count: Int(out.frameLength) * 2)
        queue.async { [weak self] in
            guard let self else { return }
            self.pending.append(chunk)
            let step = self.windowBytes
            while self.pending.count >= step {
                let window = self.pending.prefix(step)
                self.pending.removeFirst(step)
                let data = Data(window)
                self.onWindow?(data, VoicePCM.rmsDBFS(VoicePCM.samples(data)))
            }
        }
    }
}
