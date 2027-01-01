import Foundation
import AppKit
import Darwin

@MainActor
final class MobileBridge {
    private var process: Process?
    private var pending = Data()
    private var webrtcProcess: Process?
    private var webrtcPending = Data()
    private var webrtcInput: FileHandle?
    private let webrtcWriter = DispatchQueue(label: "com.subpulse.mobile.webrtc.send")
    private enum Transport { case none, lan, web }
    private var activeTransport: Transport = .none
    private var connection = 0
    private var lastClipID: Int64 = 0
    private var lanPending: [Device] = []
    private var lanTrusted: [Device] = []
    private var webPending: [Device] = []
    private var webTrusted: [Device] = []
    private var webDeviceIDs: Set<String> = []
    private let clipsDirectory: URL = {
        #if PIPELINE_TESTS
        if let root = ProcessInfo.processInfo.environment["SUBPULSE_PAIRING_DIR"] {
            return URL(fileURLWithPath: root).appendingPathComponent("clips")
        }
        #endif
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/SubPulse/Pairing/clips")
    }()
    private let writer = DispatchQueue(label: "com.subpulse.mobile.send")
    private var input: FileHandle?
    struct Device: Identifiable, Equatable {
        let id: String
        let name: String
        let ip: String
        let isWeb: Bool
        var code: String { id.prefix(8).uppercased() }

        init?(_ data: [String: Any], isWeb: Bool = false) {
            guard let id = data["id"] as? String, id.count == 64,
                  let name = data["name"] as? String, let ip = data["ip"] as? String else { return nil }
            self.id = id
            self.name = name
            self.ip = ip
            self.isWeb = isWeb
        }
    }

    var onReady: (() -> Void)?
    var onDevices: (([Device], [Device]) -> Void)?

    func decide(_ device: Device, action: String) {
        let payload: [String: Any] = ["type": "device", "id": device.id, "action": action]
        if webDeviceIDs.contains(device.id) {
            writeWebRTC(payload)
        } else {
            write(payload)
        }
    }

    private func emitMergedDevices() {
        onDevices?(lanPending + webPending, lanTrusted + webTrusted)
    }

    enum Mode: String { case system, mic, dictation }
    var onSeen: ((String) -> Void)?
    var onConnection: ((Mode?) -> Void)?
    struct InputOptions {
        let pressReturn, attachClipboard, translate: Bool
        let device, snapshot: String
    }
    var onOptions: ((InputOptions) -> Void)?
    var onFinish: (() -> Void)?
    var onCapture: ((String, String) -> ClipboardTracker.Item?)?
    var onRelease: ((String, String) -> Void)?
    var onAudio: ((AudioFrame) -> Void)?
    var onClipPushText: ((Int64, String) -> Void)?
    var onClipPushImage: ((URL, Int) -> Void)?
    var onClipDeliverText: ((String, Bool) -> Void)?
    var onClipPin: ((String, String) -> Void)?
    var onClipUnpin: (() -> Void)?
    var onRemoteKey: ((String) -> String?)?
    var onTranslateToggle: ((Bool) -> Void)?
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
            DispatchQueue.main.async { self?.read(chunk, from: .lan) }
        }
        child.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, self.process != nil else { return }
                self.onFailure?("手机服务已退出，请检查网络与端口后重试。")
            }
        }
        try child.run()
        startWebRTCIfAvailable(settings: settings, allowInput: allowInput)
    }

    private func startWebRTCIfAvailable(settings: SettingsStore, allowInput: Bool) {
        #if PIPELINE_TESTS
        guard ProcessInfo.processInfo.environment["SUBPULSE_ENABLE_WEBRTC"] == "1" else { return }
        #endif
        let binary = settings.workerScriptURL.deletingLastPathComponent().appendingPathComponent("subpulse-webrtc")
        guard FileManager.default.isExecutableFile(atPath: binary.path) else { return }
        let child = Process()
        child.executableURL = binary
        let hostName = Host.current().localizedName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = (hostName?.isEmpty == false ? hostName! : "Mac")
        child.arguments = [
            "-name", name,
            "-allow-input=\(allowInput ? "true" : "false")",
        ]
        let inbox = Pipe(), out = Pipe()
        child.standardInput = inbox
        child.standardOutput = out
        child.standardError = FileHandle.nullDevice
        webrtcInput = inbox.fileHandleForWriting
        webrtcProcess = child
        out.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            if chunk.isEmpty { handle.readabilityHandler = nil; return }
            DispatchQueue.main.async { self?.read(chunk, from: .web) }
        }
        child.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async {
                guard let self else { return }
                if self.activeTransport == .web {
                    self.activeTransport = .none
                    self.connection = 0
                    self.onConnection?(nil)
                }
                self.webrtcProcess = nil
                self.webrtcInput = nil
            }
        }
        try? child.run()
    }

    private func read(_ data: Data, from transport: Transport) {
        if transport == .lan {
            guard process != nil else { return }
            pending.append(data)
            drainLines(&pending, from: transport)
        } else {
            guard webrtcProcess != nil else { return }
            webrtcPending.append(data)
            drainLines(&webrtcPending, from: transport)
        }
    }

    private func drainLines(_ buffer: inout Data, from transport: Transport) {
        while let end = buffer.firstIndex(of: 10) {
            let line = buffer.prefix(upTo: end)
            buffer.removeSubrange(...end)
            guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let kind = obj["event"] as? String else { continue }
            switch kind {
            case "listening":
                if transport == .lan { onReady?() }
            case "devices":
                let requests = (obj["pending"] as? [[String: Any]] ?? []).compactMap { Device($0, isWeb: transport == .web) }
                let trusted = (obj["trusted"] as? [[String: Any]] ?? []).compactMap { Device($0, isWeb: transport == .web) }
                if transport == .web {
                    webPending = requests
                    webTrusted = trusted
                    webDeviceIDs = Set((requests + trusted).map(\.id))
                } else {
                    lanPending = requests
                    lanTrusted = trusted
                }
                emitMergedDevices()
            case "seen":
                onSeen?(obj["peer"] as? String ?? "")
            case "connected":
                guard connection == 0 || activeTransport == transport else { continue }
                connection = obj["session"] as? Int ?? 0
                activeTransport = transport
                onConnection?(Mode(rawValue: obj["mode"] as? String ?? "system"))
            case "options":
                guard activeTransport == transport, connection != 0, obj["session"] as? Int == connection else { continue }
                onOptions?(InputOptions(
                    pressReturn: obj["pressReturn"] as? Bool ?? false,
                    attachClipboard: obj["attachClipboard"] as? Bool ?? false,
                    translate: obj["translate"] as? Bool ?? false,
                    device: obj["device"] as? String ?? "",
                    snapshot: obj["snapshot"] as? String ?? ""
                ))
            case "finish":
                if activeTransport == transport, connection != 0, obj["session"] as? Int == connection { onFinish?() }
            case "capture_clip":
                guard let request = obj["request"] as? String, let device = obj["device"] as? String else { continue }
                let item = onCapture?(device, request)
                let meta = ClipboardTracker.previewPayload(for: item)
                let reply: [String: Any] = ["type": "reply", "request": request, "snapshot": item == nil ? "" : request,
                                            "kind": meta.kind, "preview": meta.preview]
                if transport == .web { writeWebRTC(reply) } else { write(reply) }
            case "release_clip":
                if let device = obj["device"] as? String, let id = obj["snapshot"] as? String {
                    onRelease?(device, id)
                }
            case "disconnected":
                guard activeTransport == transport else { continue }
                connection = 0
                activeTransport = .none
                onConnection?(nil)
            case "pcm":
                guard activeTransport == transport, connection != 0, obj["session"] as? Int == connection,
                      let b64 = obj["data"] as? String, let bytes = Data(base64Encoded: b64),
                      !bytes.isEmpty, bytes.count <= 32000, bytes.count.isMultiple(of: 2) else { continue }
                let samples = bytes.withUnsafeBytes { ptr in
                    ptr.bindMemory(to: Int16.self).map { Float($0) / 32768 }
                }
                onAudio?(AudioFrame(samples))
            case "clip_push":
                let kind = obj["kind"] as? String ?? ""
                if kind == "text", let text = obj["text"] as? String, !text.isEmpty {
                    let cid = (obj["id"] as? NSNumber)?.int64Value ?? 0
                    onClipPushText?(cid, text)
                } else if kind == "image", let path = obj["path"] as? String {
                    let fileURL = URL(fileURLWithPath: path).standardizedFileURL
                    let allowedDir = clipsDirectory.standardizedFileURL.path
                    if fileURL.deletingLastPathComponent().path == allowedDir,
                       fileURL.pathExtension.lowercased() == "png" {
                        onClipPushImage?(fileURL, obj["bytes"] as? Int ?? 0)
                    }
                }
            case "set_translate":
                if let enabled = obj["enabled"] as? Bool {
                    onTranslateToggle?(enabled)
                }
            case "clip_deliver":
                let kind = obj["kind"] as? String ?? ""
                if kind == "text", let text = obj["text"] as? String, !text.isEmpty {
                    onClipDeliverText?(text, obj["translated"] as? Bool ?? false)
                } else if kind == "image", let path = obj["path"] as? String {
                    let fileURL = URL(fileURLWithPath: path).standardizedFileURL
                    let allowedDir = clipsDirectory.standardizedFileURL.path
                    if fileURL.deletingLastPathComponent().path == allowedDir,
                       fileURL.pathExtension.lowercased() == "png" {
                        onClipPushImage?(fileURL, obj["bytes"] as? Int ?? 0)
                    }
                }
            case "clip_pin":
                if let text = obj["text"] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    onClipPin?(text, obj["original"] as? String ?? "")
                }
            case "clip_unpin":
                onClipUnpin?()
            case "remote_key":
                guard let key = obj["key"] as? String, let request = obj["request"] as? String else { continue }
                var error: String? = "按键请求已过期"
                if let deadline = obj["deadline"] as? Double, deadline > Date().timeIntervalSince1970, let onRemoteKey {
                    error = onRemoteKey(key)
                }
                let reply: [String: Any] = ["type": "reply", "request": request, "ok": error == nil, "message": error ?? ""]
                if transport == .web { writeWebRTC(reply) } else { write(reply) }
            case "error":
                if transport == .lan { onFailure?(obj["message"] as? String ?? "手机服务异常") }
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
        let payload: [String: Any] = ["type": "allowInput", "enabled": enabled]
        write(payload)
        writeWebRTC(payload)
    }

    func inputStatus(_ message: String, text: String? = nil, outcome: String? = nil, done: Bool = false) {
        guard connection > 0 else { return }
        var payload: [String: Any] = ["type": done ? "finished" : "input", "session": connection, "message": message]
        if let text, !text.isEmpty { payload["text"] = text }
        if let outcome, !outcome.isEmpty { payload["outcome"] = outcome }
        if activeTransport == .web {
            writeWebRTC(payload)
        } else {
            write(payload)
        }
    }

    private func nextClipID() -> Int64 {
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        lastClipID = max(nowMs, lastClipID + 1)
        return lastClipID
    }

    func sendClipboardText(text: String, original: String? = nil, translated: Bool = false) {
        guard process != nil else { return }
        let id = nextClipID()
        let safeText = text.count > 16_000 ? String(text.prefix(16_000)) + "…" : text
        var payload: [String: Any] = [
            "type": "clip", "id": id, "kind": "text",
            "text": safeText, "translated": translated,
            "ts": Int(Date().timeIntervalSince1970)
        ]
        if let original, !original.isEmpty, original != text {
            payload["original"] = original.count > 16_000 ? String(original.prefix(16_000)) + "…" : original
        }
        write(payload)
        writeWebRTC(payload)
    }

    func sendTargetLabel(_ label: String) {
        guard process != nil else { return }
        let payload: [String: Any] = ["type": "target_label", "label": label]
        write(payload)
        writeWebRTC(payload)
    }

    func sendTranslateEnabled(_ enabled: Bool) {
        guard process != nil else { return }
        let payload: [String: Any] = ["type": "translate_enabled", "enabled": enabled]
        write(payload)
        writeWebRTC(payload)
    }

    func updateClipboardItem(id: Int64, text: String, original: String, translated: Bool) {
        guard process != nil, id > 0 else { return }
        let safeText = text.count > 16_000 ? String(text.prefix(16_000)) + "…" : text
        let safeOrig = original.count > 16_000 ? String(original.prefix(16_000)) + "…" : original
        let payload: [String: Any] = [
            "type": "clip_update",
            "id": id,
            "text": safeText,
            "original": safeOrig,
            "translated": translated,
        ]
        write(payload)
        writeWebRTC(payload)
    }

    func sendClipboardImage(pngData: Data, width: Int, height: Int) {
        guard let input, process != nil, !pngData.isEmpty, pngData.count <= 10 * 1024 * 1024 else { return }
        let id = nextClipID()
        let dir = clipsDirectory
        let fileURL = dir.appendingPathComponent("\(id).png")
        let ts = Int(Date().timeIntervalSince1970)
        let webHandle = webrtcInput
        let webQ = webrtcWriter
        writer.async {
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                try pngData.write(to: fileURL, options: .atomic)
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
                let payload: [String: Any] = [
                    "type": "clip", "id": id, "kind": "image",
                    "path": fileURL.path, "mime": "image/png",
                    "bytes": pngData.count, "width": width, "height": height, "ts": ts
                ]
                let data = try JSONSerialization.data(withJSONObject: payload)
                try input.write(contentsOf: data + Data([10]))
                if let webHandle,
                   let webData = try? JSONSerialization.data(withJSONObject: [
                       "type": "clip", "id": id, "kind": "image",
                       "bytes": pngData.count, "ts": ts
                   ]) {
                    webQ.async { try? webHandle.write(contentsOf: webData + Data([10])) }
                }
            } catch {
                try? FileManager.default.removeItem(at: fileURL)
            }
        }
    }

    private func write(_ event: [String:Any]) {
        guard let input, let data = try? JSONSerialization.data(withJSONObject: event) else { return }
        writer.async { try? input.write(contentsOf: data + Data([10])) }
    }

    private func writeWebRTC(_ event: [String: Any]) {
        guard let webrtcInput, let data = try? JSONSerialization.data(withJSONObject: event) else { return }
        webrtcWriter.async { try? webrtcInput.write(contentsOf: data + Data([10])) }
    }

    func stop() {
        let old = process
        process = nil
        try? input?.close()
        input = nil
        if let old, old.isRunning { old.terminate() }

        let oldWeb = webrtcProcess
        webrtcProcess = nil
        try? webrtcInput?.close()
        webrtcInput = nil
        if let oldWeb, oldWeb.isRunning { oldWeb.terminate() }
        activeTransport = .none
        connection = 0
        lanPending.removeAll()
        lanTrusted.removeAll()
        webPending.removeAll()
        webTrusted.removeAll()
        webDeviceIDs.removeAll()

        let dir = clipsDirectory
        writer.async {
            if let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
                for f in files where f.pathExtension.lowercased() == "png" {
                    try? FileManager.default.removeItem(at: f)
                }
            }
        }
    }
}
