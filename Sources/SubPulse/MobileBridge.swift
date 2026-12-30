import Foundation
import AppKit
import CoreImage
import Darwin

@MainActor
final class MobileBridge {
    private var process: Process?
    private var pending = Data()
    private var connection = 0
    private let writer = DispatchQueue(label: "com.subpulse.mobile.send")
    private var input: FileHandle?
    var onReady: ((NSImage) -> Void)?
    enum Mode: String { case system, mic, dictation }
    var onSeen: ((String) -> Void)?
    var onConnection: ((Mode?) -> Void)?
    var onFinish: (() -> Void)?
    var onAudio: ((AudioFrame) -> Void)?
    var onFailure: ((String) -> Void)?

    static var addresses: [String] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return [] }
        defer { freeifaddrs(list) }
        var values: [String] = []
        var current = list
        while let item = current?.pointee {
            current = item.ifa_next
            guard let addr = item.ifa_addr, addr.pointee.sa_family == AF_INET,
                  String(cString: item.ifa_name).hasPrefix("en") else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let value = String(decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            let parts = value.split(separator: ".").compactMap { Int($0) }
            if parts.count == 4 && (parts[0] == 10 || (parts[0] == 172 && (16...31).contains(parts[1])) ||
                (parts[0] == 192 && parts[1] == 168)) { values.append(value) }
        }
        return values
    }

    func start(settings: SettingsStore, host: String, reset: Bool, allowInput: Bool = true) throws {
        let child = Process()
        child.executableURL = settings.pythonExecutableURL
        let script = settings.workerScriptURL.deletingLastPathComponent().appendingPathComponent("mobile_server.py")
        child.arguments = ["-I", "-B", "-u", script.path, host] + (reset ? ["--reset"] : []) + (allowInput ? ["--allow-input"] : [])
        let inbox = Pipe(), out = Pipe()
        child.standardInput = inbox
        child.standardOutput = out
        child.standardError = FileHandle.nullDevice
        input = inbox.fileHandleForWriting
        process = child
        out.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            if chunk.isEmpty { handle.readabilityHandler = nil; return }
            DispatchQueue.main.async { self?.read(chunk) }
        }
        child.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, self.process != nil else { return }
                self.onFailure?("手机服务已退出，请检查网络与端口后重试。")
            }
        }
        try child.run()
    }

    private func read(_ data: Data) {
        guard process != nil else { return }
        pending.append(data)
        while let end = pending.firstIndex(of: 10) {
            let line = pending.prefix(upTo: end)
            pending.removeSubrange(...end)
            guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let kind = obj["event"] as? String else { continue }
            switch kind {
            case "listening":
                guard let value = obj["qr"] as? String,
                      let filter = CIFilter(name: "CIQRCodeGenerator", parameters: ["inputMessage": Data(value.utf8), "inputCorrectionLevel":"M"]),
                      let code = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
                      let image = CIContext().createCGImage(code, from: code.extent) else {
                    onFailure?("无法生成配对二维码"); return
                }
                onReady?(NSImage(cgImage: image, size: code.extent.size))
            case "seen":
                onSeen?(obj["peer"] as? String ?? "")
            case "connected":
                connection = obj["session"] as? Int ?? 0
                onConnection?(Mode(rawValue: obj["mode"] as? String ?? "system"))
            case "finish":
                if connection != 0, obj["session"] as? Int == connection { onFinish?() }
            case "disconnected":
                connection = 0
                onConnection?(nil)
            case "pcm":
                guard connection != 0, let b64 = obj["data"] as? String,
                      let bytes = Data(base64Encoded: b64), bytes.count == 1280 else { continue }
                let samples = bytes.withUnsafeBytes { ptr in
                    ptr.bindMemory(to: Int16.self).map { Float($0) / 32768 }
                }
                onAudio?(AudioFrame(samples))
            case "error": onFailure?(obj["message"] as? String ?? "手机服务异常")
            default: break
            }
        }
    }

    func send(_ entry: SubtitleEntry, id: Int) {
        guard connection > 0 else { return }
        let event: [String: Any] = ["type":"caption","session":connection,"id":id,
                                    "final":entry.isFinal,"source":entry.originalText,"text":entry.translatedText]
        write(event)
    }

    func allowInput(_ enabled: Bool) {
        write(["type":"allowInput", "enabled":enabled])
    }

    func inputStatus(_ message: String, text: String? = nil, done: Bool = false) {
        guard connection > 0 else { return }
        var payload: [String: Any] = ["type": done ? "finished" : "input", "session": connection, "message": message]
        if let text, !text.isEmpty { payload["text"] = text }
        write(payload)
    }

    private func write(_ event: [String:Any]) {
        guard let input, let data = try? JSONSerialization.data(withJSONObject: event) else { return }
        writer.async { try? input.write(contentsOf: data + Data([10])) }
    }

    func stop() {
        let old = process
        process = nil
        try? input?.close()
        input = nil
        if let old, old.isRunning { old.terminate() }
    }
}
