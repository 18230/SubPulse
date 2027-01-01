import Foundation

/// The downloader has a separate process, so cancellation cannot kill the MLX worker.
@MainActor
final class ModelDownload {
    private var process: Process?
    private var cancelled = false
    private struct Event: Decodable {
        let bytes: Int64?
        let total: Int64?
        let done: Bool?
        let error: String?
    }

    func cancel() {
        cancelled = true
        if let process, process.isRunning { process.terminate() }
    }

    func run(model: String, settings: SettingsStore,
             progress: (Int64, Int64) -> Void) async throws {
        let child = Process()
        child.executableURL = settings.pythonExecutableURL
        let script = settings.workerScriptURL.deletingLastPathComponent().appendingPathComponent("model_cache.py")
        child.arguments = ["-I", "-B", "-u", script.path, model]
        var env = ProcessInfo.processInfo.environment
        if let endpoint = settings.modelDownloadSource.endpoint {
            env["HF_ENDPOINT"] = endpoint
        } else {
            env.removeValue(forKey: "HF_ENDPOINT")
        }
        child.environment = env
        let pipe = Pipe()
        child.standardOutput = pipe
        child.standardError = FileHandle.nullDevice
        child.standardInput = FileHandle.nullDevice
        try child.run()
        process = child
        defer { process = nil }
        var finished = false
        var problem: String?
        for try await line in pipe.fileHandleForReading.bytes.lines {
            guard let event = try? JSONDecoder().decode(Event.self, from: Data(line.utf8)) else { continue }
            if let bytes = event.bytes, let total = event.total { progress(bytes, total) }
            if event.done == true { finished = true }
            if let error = event.error { problem = error }
        }
        if cancelled { throw CancellationError() }
        if !finished {
            let detail = problem ?? "下载进程退出"
            throw NSError(domain: "SubPulse.Download", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "下载失败（\(detail)），可尝试切换下载源或检查网络与磁盘空间后重试。"
            ])
        }
    }
}
