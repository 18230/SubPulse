import Foundation
import AVFoundation
import CoreMedia
import AudioToolbox
import ScreenCaptureKit
import Combine

/// Captures system audio (via ScreenCaptureKit) or microphone (via AVAudioEngine)
/// and emits 16kHz mono Float32 PCM chunks.
@MainActor
final class AudioCaptureService: ObservableObject {
    @Published private(set) var inputLevel: Float = 0

    var onPCMChunk: ((AudioFrame) -> Void)?
    var onError: ((String) -> Void)?
    var onLog: ((String) -> Void)?

    private var stream: SCStream?
    private var streamOutput: SystemAudioStreamOutput?
    private let sampleQueue = DispatchQueue(label: "com.subpulse.audio", qos: .userInteractive)
    private var audioEngine: AVAudioEngine?
    private var generation = 0
    private var lastMeterUpdate = 0.0

    nonisolated private static let targetSampleRate: Double = 16000.0

    func start(source: AudioSourceOption) async throws {
        stop()
        switch source {
        case .systemAudio:
            try await startSystemAudio()
        case .microphone:
            try startMicrophone()
        }
    }

    func stop() {
        generation += 1
        if let stream {
            let s = stream
            self.stream = nil
            self.streamOutput = nil
            s.stopCapture(completionHandler: nil)
        }
        if let engine = audioEngine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            self.audioEngine = nil
        }
        inputLevel = 0
    }

    private func startSystemAudio() async throws {
        let token = generation
        let preflight = CGPreflightScreenCaptureAccess()
        onLog?("CGPreflightScreenCaptureAccess = \(preflight)")

        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            onLog?("SCShareableContent 成功: displays=\(content.displays.count), apps=\(content.applications.count)")
        } catch {
            onLog?("SCShareableContent 失败: \(error)")
            throw NSError(domain: "SubPulse.Audio", code: 10, userInfo: [
                NSLocalizedDescriptionKey: "未获得「录屏与系统录音」权限（若刚重编过应用，请在系统设置中重新勾选 SubPulse 并重启）。(\(error.localizedDescription))"
            ])
        }

        guard generation == token else { throw CancellationError() }
        guard let display = content.displays.first else {
            throw NSError(domain: "SubPulse.Audio", code: 11, userInfo: [
                NSLocalizedDescriptionKey: "未检测到可用显示器"
            ])
        }

        let ownPID = ProcessInfo.processInfo.processIdentifier
        let excludedApps = content.applications.filter { $0.processID == ownPID }
        let filter = SCContentFilter(display: display, excludingApplications: excludedApps, exceptingWindows: [])

        let config = SCStreamConfiguration()
        config.capturesAudio = true
        config.excludesCurrentProcessAudio = true
        config.sampleRate = Int(Self.targetSampleRate)
        config.channelCount = 1
        // Minimize video overhead since we only consume system audio
        config.width = 2
        config.height = 2
        config.minimumFrameInterval = CMTime(value: 1, timescale: 1)

        let output = SystemAudioStreamOutput(
            onSamples: { [weak self] samples in
                let frame = AudioFrame(samples)
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.generation == token else { return }
                    self.emitSamples(frame)
                }
            },
            onLog: { [weak self] msg in
                Task { @MainActor [weak self] in
                    self?.onLog?(msg)
                }
            },
            onStopError: { [weak self] message in
                Task { @MainActor [weak self] in
                    guard self?.generation == token else { return }
                    self?.onError?(message)
                }
            }
        )
        self.streamOutput = output

        let stream = SCStream(filter: filter, configuration: config, delegate: output)
        try stream.addStreamOutput(output, type: .audio, sampleHandlerQueue: sampleQueue)
        do {
            try await stream.startCapture()
            onLog?("SCStream.startCapture() 成功启动")
        } catch {
            onLog?("SCStream.startCapture() 失败: \(error)")
            throw error
        }

        guard generation == token else {
            try? await stream.stopCapture()
            throw CancellationError()
        }
        self.stream = stream
    }

    private func startMicrophone() throws {
        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)
        let tap = try makeMicrophoneTap(inputFormat: inputFormat, token: generation)
        inputNode.installTap(onBus: 0, bufferSize: 2048, format: inputFormat, block: tap)

        engine.prepare()
        try engine.start()
        self.audioEngine = engine
    }

    // AVAudioEngine calls the tap on its own queue. Construct both callbacks
    // outside MainActor so Swift 6 doesn't assert main-queue isolation on entry.
    nonisolated func makeMicrophoneTap(inputFormat: AVAudioFormat, token: Int) throws -> AVAudioNodeTapBlock {
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw NSError(domain: "SubPulse.Audio", code: 22, userInfo: [
                NSLocalizedDescriptionKey: "麦克风不可用，请检查系统输入设备"
            ])
        }
        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Self.targetSampleRate,
            channels: 1,
            interleaved: false
        ) else {
            throw NSError(domain: "SubPulse.Audio", code: 20, userInfo: [
                NSLocalizedDescriptionKey: "无法创建 16kHz 音频格式"
            ])
        }

        guard let converter = AVAudioConverter(from: inputFormat, to: targetFormat) else {
            throw NSError(domain: "SubPulse.Audio", code: 21, userInfo: [
                NSLocalizedDescriptionKey: "无法创建音频重采样转换器"
            ])
        }
        let ratio = Self.targetSampleRate / inputFormat.sampleRate
        return { [weak self] buffer, _ in
            let capacity = AVAudioFrameCount(max(128, Int(ceil(Double(buffer.frameLength) * ratio)) + 32))
            guard let outBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else { return }

            var error: NSError?
            var consumed = false
            converter.convert(to: outBuffer, error: &error) { _, outStatus in
                if consumed {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                consumed = true
                outStatus.pointee = .haveData
                return buffer
            }

            if error == nil, outBuffer.frameLength > 0, let channelData = outBuffer.floatChannelData?[0] {
                let count = Int(outBuffer.frameLength)
                let samples = Array(UnsafeBufferPointer(start: channelData, count: count))
                let frame = AudioFrame(samples)
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.generation == token else { return }
                    self.emitSamples(frame)
                }
            }
        }
    }

    private func emitSamples(_ frame: AudioFrame) {
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastMeterUpdate >= 0.05 {
            lastMeterUpdate = now
            inputLevel = inputLevel * 0.6 + min(1, frame.rms * 10) * 0.4
        }
        onPCMChunk?(frame)
    }
}

private final class SystemAudioStreamOutput: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let onSamples: @Sendable ([Float]) -> Void
    private let onLog: @Sendable (String) -> Void
    private let onStopError: @Sendable (String) -> Void
    private var loggedFirstFrame = false

    init(onSamples: @escaping @Sendable ([Float]) -> Void,
         onLog: @escaping @Sendable (String) -> Void,
         onStopError: @escaping @Sendable (String) -> Void) {
        self.onSamples = onSamples
        self.onLog = onLog
        self.onStopError = onStopError
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        onLog("SCStream didStopWithError: \(error)")
        onStopError("系统音频捕获已中断：\(error.localizedDescription)")
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, sampleBuffer.isValid else { return }
        guard let desc = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbdPtr = CMAudioFormatDescriptionGetStreamBasicDescription(desc) else {
            if !loggedFirstFrame {
                loggedFirstFrame = true
                onLog("收到音频帧但缺少 ASBD 描述")
            }
            return
        }
        let asbd = asbdPtr.pointee
        let numFrames = CMSampleBufferGetNumSamples(sampleBuffer)
        guard numFrames > 0 else { return }

        if !loggedFirstFrame {
            loggedFirstFrame = true
            onLog("首帧音频 ASBD: sr=\(asbd.mSampleRate) ch=\(asbd.mChannelsPerFrame) bits=\(asbd.mBitsPerChannel) flags=\(asbd.mFormatFlags) frames=\(numFrames)")
        }

        let channels = max(1, Int(asbd.mChannelsPerFrame))
        let isFloat = (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0
        let isNonInterleaved = (asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0
        let sampleRate = asbd.mSampleRate > 0 ? asbd.mSampleRate : 16000.0

        // Use CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer for reliable
        // aligned audio extraction across all macOS ScreenCaptureKit buffer layouts.
        var neededSize = 0
        CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: &neededSize,
            bufferListOut: nil,
            bufferListSize: 0,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: 0,
            blockBufferOut: nil
        )
        let allocSize = max(neededSize, MemoryLayout<AudioBufferList>.size)
        let rawABL = UnsafeMutableRawPointer.allocate(
            byteCount: allocSize,
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { rawABL.deallocate() }
        let ablPtr = rawABL.bindMemory(to: AudioBufferList.self, capacity: 1)

        var blockBuffer: CMBlockBuffer?
        let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: nil,
            bufferListOut: ablPtr,
            bufferListSize: allocSize,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            blockBufferOut: &blockBuffer
        )
        guard status == noErr else { return }

        let buffers = UnsafeMutableAudioBufferListPointer(ablPtr)
        guard !buffers.isEmpty else { return }

        var mono: [Float] = []
        mono.reserveCapacity(numFrames)

        if isFloat && asbd.mBitsPerChannel == 32 {
            if isNonInterleaved && buffers.count >= channels {
                let firstData = buffers[0].mData
                guard firstData != nil else { return }
                let perChannel = min(numFrames, Int(buffers[0].mDataByteSize) / MemoryLayout<Float>.size)
                var sumBuf = [Float](repeating: 0, count: perChannel)
                for c in 0..<channels {
                    guard let mData = buffers[c].mData else { continue }
                    let floats = mData.assumingMemoryBound(to: Float.self)
                    let count = min(perChannel, Int(buffers[c].mDataByteSize) / MemoryLayout<Float>.size)
                    for i in 0..<count {
                        sumBuf[i] += floats[i]
                    }
                }
                let inv = 1.0 / Float(channels)
                for i in 0..<perChannel {
                    mono.append(sumBuf[i] * inv)
                }
            } else if let mData = buffers[0].mData {
                let floatCount = Int(buffers[0].mDataByteSize) / MemoryLayout<Float>.size
                let floats = mData.assumingMemoryBound(to: Float.self)
                let frames = min(numFrames, floatCount / channels)
                for i in 0..<frames {
                    var sum: Float = 0
                    for c in 0..<channels {
                        sum += floats[i * channels + c]
                    }
                    mono.append(sum / Float(channels))
                }
            } else {
                return
            }
        } else if !isFloat && asbd.mBitsPerChannel == 16, let mData = buffers[0].mData {
            let intCount = Int(buffers[0].mDataByteSize) / MemoryLayout<Int16>.size
            let ints = mData.assumingMemoryBound(to: Int16.self)
            let frames = min(numFrames, intCount / channels)
            for i in 0..<frames {
                var sum: Float = 0
                for c in 0..<channels {
                    sum += Float(ints[i * channels + c]) / 32768.0
                }
                mono.append(sum / Float(channels))
            }
        } else {
            return
        }

        guard !mono.isEmpty else { return }

        // Linear resample if macOS delivers a different sample rate than 16kHz
        if abs(sampleRate - 16000.0) > 100.0 && mono.count > 1 {
            let ratio = sampleRate / 16000.0
            let outCount = Int(Double(mono.count) / ratio)
            if outCount > 0 {
                var resampled = [Float](repeating: 0, count: outCount)
                for i in 0..<outCount {
                    let pos = Double(i) * ratio
                    let idx = Int(pos)
                    let frac = Float(pos - Double(idx))
                    if idx + 1 < mono.count {
                        resampled[i] = mono[idx] * (1.0 - frac) + mono[idx + 1] * frac
                    } else if idx < mono.count {
                        resampled[i] = mono[idx]
                    }
                }
                onSamples(resampled)
                return
            }
        }

        onSamples(mono)
    }
}
