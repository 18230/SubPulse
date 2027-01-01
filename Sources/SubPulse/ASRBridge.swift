import Foundation

struct ModelCacheItem: Identifiable, Decodable {
    let id: String
    let bytes: Int64
    let ready: Bool
    var name: String { String(id.split(separator: "/").last ?? "") }
    var size: String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
}

struct ASRTranscriptionOutput: Sendable {
    let seq: Int
    let utteranceId: Int
    let isFinal: Bool
    let text: String
    let language: String
    let elapsedMs: Int
    let audioSec: Double
    let translated: String
    let mtElapsedMs: Int
}

@MainActor
final class ASRBridge {
    private static let correctionBudgetMs = 1_000
    private let writer = DispatchQueue(label: "com.subpulse.engine.writer", qos: .userInitiated)
    private var generation = 0
    private var process: Process?
    private var stdinHandle: FileHandle?
    private var stdoutBuffer = Data()
    private var isStarted = false
    private(set) var loadedModel: String?
    private(set) var loadedMTModel: String?
    private(set) var dictationModel: String?
    private var correction: (id: String, deadline: ContinuousClock.Instant, completion: (String?) -> Void)?
    private var correctionTimeout: Task<Void, Never>?

    var onCache: (([ModelCacheItem]?, String?) -> Void)?
    var onReady: (() -> Void)?
    var onLoading: ((String, String, String) -> Void)?   // (kind, model, message)
    var onLoaded: ((String, String, Double) -> Void)?    // (kind, model, elapsedSec)
    var onResult: ((ASRTranscriptionOutput) -> Void)?
    var onTranslation: ((Int, String, Int) -> Void)?
    var onError: ((Int?, String) -> Void)?
    var onLog: ((String) -> Void)?
    var onTerminated: ((Int32) -> Void)?

    private let pythonURL: URL
    private let workerURL: URL

    init(pythonURL: URL, workerURL: URL) {
        self.pythonURL = pythonURL
        self.workerURL = workerURL
    }

    func startIfNeeded() throws {
        if isStarted, let proc = process, proc.isRunning {
            return
        }

        guard FileManager.default.fileExists(atPath: pythonURL.path) else {
            throw NSError(domain: "SubPulse.ASRBridge", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "内置引擎缺失，请重新安装 SubPulse。"
            ])
        }
        guard FileManager.default.fileExists(atPath: workerURL.path) else {
            throw NSError(domain: "SubPulse.ASRBridge", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "找不到引擎脚本：\(workerURL.path)"
            ])
        }

        generation += 1
        let token = generation
        let proc = Process()
        proc.executableURL = pythonURL
        proc.arguments = ["-I", "-B", "-u", workerURL.path]

        var env = ProcessInfo.processInfo.environment
        // Networking is confined to the explicit model preparation process.
        env["HF_HUB_OFFLINE"] = "1"
        env["TRANSFORMERS_OFFLINE"] = "1"
        env["TOKENIZERS_PARALLELISM"] = "false"
        proc.environment = env

        let inPipe = Pipe()
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardInput = inPipe
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        self.stdinHandle = inPipe.fileHandleForWriting
        self.stdoutBuffer = Data()

        outPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            DispatchQueue.main.async { [weak self] in
                guard self?.generation == token else { return }
                self?.consumeStdout(data)
            }
        }

        errPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let line = String(data: data, encoding: .utf8) else { return }
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            DispatchQueue.main.async { [weak self] in
                guard self?.generation == token else { return }
                self?.onLog?(trimmed)
            }
        }

        proc.terminationHandler = { [weak self] finished in
            let status = finished.terminationStatus
            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
            DispatchQueue.main.async { [weak self] in
                guard self?.generation == token else { return }
                self?.isStarted = false
                self?.loadedModel = nil
                self?.loadedMTModel = nil
                self?.dictationModel = nil
                self?.cancelCorrection()
                self?.process = nil
                self?.stdinHandle = nil
                self?.onTerminated?(status)
            }
        }

        try proc.run()
        self.process = proc
        self.isStarted = true
    }

    func requestCache(selected: [String], remove: String?) {
        var payload: [String: any Sendable] = ["cmd": "cache", "selected": selected]
        if let remove { payload["remove"] = remove }
        send(payload)
    }

    func loadModel(_ modelId: String) throws {
        try startIfNeeded()
        send([
            "cmd": "load",
            "model": modelId
        ])
    }

    func loadMTModel(_ modelId: String) throws {
        try startIfNeeded()
        dictationModel = nil
        send([
            "cmd": "load_mt",
            "model": modelId
        ])
    }

    func prepareDictation() {
        guard let model = loadedMTModel, dictationModel != model else { return }
        send(["cmd": "prepare_dictation"])
    }

    // The engine can still be finishing an inference when the UI deadline expires.
    // A late, duplicate or cancelled reply must never reach a later input session.
    func correctDictation(_ text: String, model: String, completion: @escaping (String?) -> Void) {
        guard isStarted, dictationModel == model, loadedMTModel == model, correction == nil else {
            completion(nil)
            return
        }
        let id = UUID().uuidString
        let deadline = ContinuousClock.now + .milliseconds(Self.correctionBudgetMs)
        correction = (id, deadline, completion)
        correctionTimeout = Task { [weak self] in
            do { try await Task.sleep(until: deadline, tolerance: .zero, clock: .continuous) }
            catch { return }
            self?.finishCorrection(id, text: nil)
        }
        send(["cmd": "correct_dictation", "id": id, "text": text, "model": model,
              "expires": Date().timeIntervalSince1970 + Double(Self.correctionBudgetMs) / 1000])
    }

    func cancelCorrection() {
        correctionTimeout?.cancel()
        correctionTimeout = nil
        correction = nil
    }

    private func finishCorrection(_ id: String, text: String?) {
        guard let request = correction, request.id == id else { return }
        cancelCorrection()
        request.completion(ContinuousClock.now < request.deadline ? text : nil)
    }

    func transcribe(
        pcm: [Float],
        seq: Int,
        utteranceId: Int,
        isFinal: Bool,
        language: String?,
        context: String
    ) {
        guard isStarted, !pcm.isEmpty else { return }
        var payload: [String: any Sendable] = [
            "cmd": "transcribe", "seq": seq, "utterance_id": utteranceId,
            "is_final": isFinal, "context": context
        ]
        if let language, !language.isEmpty { payload["language"] = language }
        send(payload, pcm: pcm)
    }

    func translate(seq: Int, text: String, context: String, targetLang: String = "简体中文", sourceLang: String = "") {
        send(["cmd": "translate", "seq": seq, "text": text, "context": context, "target_lang": targetLang, "source_lang": sourceLang])
    }

    func stop() {
        cancelCorrection()
        dictationModel = nil
        guard let proc = process else { return }
        if proc.isRunning {
            send(["cmd": "quit"])
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.5) {
                if proc.isRunning {
                    proc.terminate()
                }
            }
        }
        generation += 1
        isStarted = false
        loadedModel = nil
        loadedMTModel = nil
        process = nil
        stdinHandle = nil
    }

    private func send(_ payload: [String: any Sendable], pcm: [Float]? = nil) {
        let seq = payload["seq"] as? Int
        guard let handle = stdinHandle else {
            onError?(seq, "本地引擎未连接")
            return
        }
        let token = generation
        writer.async { [weak self] in
            do {
                var dict = payload
                if let pcm {
                    dict["pcm_b64"] = pcm.withUnsafeBytes { Data($0).base64EncodedString() }
                }
                var line = try JSONSerialization.data(withJSONObject: dict)
                line.append(0x0A)
                try handle.write(contentsOf: line)
            } catch {
                DispatchQueue.main.async { [weak self] in
                    guard self?.generation == token else { return }
                    self?.onError?(seq, "发送指令给本地引擎失败: \(error.localizedDescription)")
                }
            }
        }
    }

    private func consumeStdout(_ chunk: Data) {
        stdoutBuffer.append(chunk)
        while let newlineIndex = stdoutBuffer.firstIndex(of: 0x0A) {
            let lineData = stdoutBuffer.subdata(in: stdoutBuffer.startIndex..<newlineIndex)
            stdoutBuffer.removeSubrange(stdoutBuffer.startIndex...newlineIndex)
            guard !lineData.isEmpty else { continue }
            handleJSONLine(lineData)
        }
    }

    private func handleJSONLine(_ data: Data) {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let event = obj["event"] as? String else {
            return
        }

        switch event {
        case "cache":
            struct Response: Decodable { let items: [ModelCacheItem]?; let error: String? }
            if let result = try? JSONDecoder().decode(Response.self, from: data) {
                onCache?(result.items, result.error)
            } else { onCache?(nil, "无法读取缓存列表") }
        case "ready":
            onReady?()
        case "loading":
            let kind = obj["kind"] as? String ?? "asr"
            let model = obj["model"] as? String ?? ""
            let msg = obj["message"] as? String ?? "正在加载模型…"
            onLoading?(kind, model, msg)
        case "loaded":
            let kind = obj["kind"] as? String ?? "asr"
            let model = obj["model"] as? String ?? ""
            let elapsed = obj["elapsed_sec"] as? Double ?? 0
            if kind == "mt" {
                loadedMTModel = model
            } else {
                loadedModel = model
            }
            onLoaded?(kind, model, elapsed)
        case "dictation_ready":
            if let model = obj["model"] as? String, model == loadedMTModel {
                dictationModel = obj["ready"] as? Bool == true ? model : nil
            }
        case "corrected":
            if let id = obj["id"] as? String {
                finishCorrection(id, text: obj["text"] as? String)
            }
        case "translated":
            if let seq = obj["seq"] as? Int {
                onTranslation?(seq, obj["translated"] as? String ?? "", obj["mt_elapsed_ms"] as? Int ?? 0)
            }
        case "result":
            let out = ASRTranscriptionOutput(
                seq: obj["seq"] as? Int ?? 0,
                utteranceId: obj["utterance_id"] as? Int ?? 0,
                isFinal: obj["is_final"] as? Bool ?? true,
                text: obj["text"] as? String ?? "",
                language: obj["language"] as? String ?? "",
                elapsedMs: obj["elapsed_ms"] as? Int ?? 0,
                audioSec: obj["audio_sec"] as? Double ?? 0,
                translated: obj["translated"] as? String ?? "",
                mtElapsedMs: obj["mt_elapsed_ms"] as? Int ?? 0
            )
            onResult?(out)
        case "error":
            let seq = obj["seq"] as? Int
            let msg = obj["message"] as? String ?? "未知引擎错误"
            onError?(seq, msg)
        default:
            break
        }
    }
}
