import Foundation

/// Silero has its own process so ASR and translation cannot delay speech detection.
@MainActor
final class VoiceDetector {
    private let process = Process()
    private let input = Pipe(), output = Pipe()
    private let writer = DispatchQueue(label: "com.subpulse.vad")
    private var pending: [Float] = []
    private var submitted = 0
    private var stopped = false
    var onFrame: ((AudioFrame, Double) -> Void)?
    var onFailure: (() -> Void)?

    func start(python: URL, script: URL) throws {
        process.executableURL = python
        process.arguments = ["-I", "-B", "-u", script.path]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async { self?.fail() }
        }
        try process.run()
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let bytes = handle.availableData
            if bytes.isEmpty { handle.readabilityHandler = nil; return }
            DispatchQueue.main.async { self?.consume(bytes) }
        }
    }

    func push(_ samples: [Float]) {
        pending.append(contentsOf: samples)
        if pending.count > 48000 { fail(); return }
        let count = (pending.count - submitted) / 512 * 512
        guard count > 0 else { return }
        let data = pending[submitted..<(submitted + count)].withUnsafeBytes { Data($0) }
        submitted += count
        let handle = input.fileHandleForWriting
        writer.async { [weak self] in
            do { try handle.write(contentsOf: data) }
            catch { DispatchQueue.main.async { self?.fail() } }
        }
    }

    private func consume(_ bytes: Data) {
        for value in bytes {
            guard !stopped, submitted >= 512 else { return }
            let frame = AudioFrame(Array(pending.prefix(512)))
            pending.removeFirst(512)
            submitted -= 512
            onFrame?(frame, Double(value) / 255)
        }
    }

    private func fail() {
        if !stopped { onFailure?() }
    }

    @discardableResult func stop() -> [Float] {
        stopped = true
        output.fileHandleForReading.readabilityHandler = nil
        if process.isRunning { process.terminate() }
        defer { pending = [] }
        return pending
    }
}
