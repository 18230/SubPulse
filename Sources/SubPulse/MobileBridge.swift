import Foundation
import AppKit
import Darwin

// Each pipe owns one serial decoder. Only immutable JSON values cross to the UI.
struct MobileEvent: @unchecked Sendable {
    let fields: [String: Any]
    let audio: AudioFrame?
}

struct MobileDecoder {
    private var buffer = Data()

    mutating func append(_ chunk: Data, deliver: (MobileEvent) -> Void) {
        buffer.append(chunk)
        while let end = buffer.firstIndex(of: 10) {
            let line = buffer.prefix(upTo: end)
            var fields: [String: Any]
            var pcm: Data?
            if line.first == 64 {
                let parts = String(decoding: line.dropFirst(), as: UTF8.self).split(separator: ":")
                guard parts.count == 2, let gen = Int(parts[0]), let count = Int(parts[1]),
                      (1...32000).contains(count), count.isMultiple(of: 2) else {
                    buffer.removeSubrange(...end)
                    continue
                }
                guard buffer.endIndex > end + count else { return }
                pcm = buffer[(end + 1)...(end + count)]
                buffer.removeSubrange(...(end + count))
                fields = ["event": "pcm", "session": gen]
            } else {
                buffer.removeSubrange(...end)
                guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
                fields = obj
                if obj["event"] as? String == "pcm", let data = fields.removeValue(forKey: "data") as? String {
                    pcm = Data(base64Encoded: data)
                }
            }
            var audio: AudioFrame?
            if let pcm, (1...32000).contains(pcm.count), pcm.count.isMultiple(of: 2) {
                audio = AudioFrame(pcm.withUnsafeBytes { raw in
                    stride(from: 0, to: raw.count, by: 2).map {
                        Float(raw.loadUnaligned(fromByteOffset: $0, as: Int16.self)) / 32768
                    }
                })
            }
            deliver(MobileEvent(fields: fields, audio: audio))
        }
    }
}

private final class MobilePipe: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.subpulse.mobile.decode", qos: .userInitiated)
    private var decoder = MobileDecoder()
    func receive(_ data: Data, deliver: @escaping @MainActor @Sendable (MobileEvent) -> Void) {
        queue.async {
            self.decoder.append(data) { event in DispatchQueue.main.async { deliver(event) } }
        }
    }
}

// The wire limit counts Unicode scalars, including any truncation marker.
enum ClipboardText {
    static let limit = 16_000
    static func fits(_ value: String) -> Bool {
        value.unicodeScalars.prefix(limit + 1).count <= limit
    }

    static func preview(_ value: String) -> String {
        guard !fits(value) else { return value }
        return String(value.unicodeScalars.prefix(limit - 1)) + "…"
    }
}

@MainActor
final class MobileBridge {
    private var process: Process?
    private var runID = UUID()
    private var lanRetries = 0
    private(set) var lanReady = false
    var onRecovering: ((Int) -> Void)?
    private var webRetry = 1
    private var inputEnabled = true
    private var targetLabel = ""
    private var translationEnabled = false
    private(set) var webReady = false
    var onDiscoveryName: ((String) -> Void)?
    private var webrtcProcess: Process?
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
    private let clipsDirectory: URL = {
        #if PIPELINE_TESTS
        if let root = ProcessInfo.processInfo.environment["SUBPULSE_PAIRING_DIR"] {
            return URL(fileURLWithPath: root).appendingPathComponent("clips")
        }
        #endif
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/SubPulse/Pairing/clips")
    }()
    private var webClipsDirectory: URL {
        clipsDirectory.deletingLastPathComponent().appendingPathComponent("web-clips")
    }
    private let writer = DispatchQueue(label: "com.subpulse.mobile.send")
    private var input: FileHandle?
    struct Device: Identifiable, Equatable {
        let id: String
        let name: String
        let ip: String
        let isWeb: Bool
        var code: String { id.prefix(8).uppercased() }

        init?(_ data: [String: Any], isWeb: Bool) {
            guard let id = data["id"] as? String, id.count == 64,
                  let name = data["name"] as? String, let ip = data["ip"] as? String else { return nil }
            self.id = id
            self.name = name
            self.ip = ip
            self.isWeb = isWeb
        }
    }

    var canAcceptAudio: () -> Bool = { true }
    var onReady: (() -> Void)?
    var onDevices: (([Device], [Device]) -> Void)?

    func decide(_ device: Device, action: String) {
        let payload: [String: Any] = ["type": "device", "id": device.id, "action": action]
        if device.isWeb {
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
    typealias Receipt = (VoiceInput.Result, String?) -> Void
    var onClipPushText: ((Int64, String, Receipt?) -> Void)?
    var onClipPushImage: ((URL, Int) -> VoiceInput.Result)?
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
        runID = UUID()
        lanRetries = 0
        inputEnabled = allowInput
        try launchLAN(settings: settings, host: host, reset: reset)
        startWebRTCIfAvailable(settings: settings, allowInput: allowInput)
    }

    private func launchLAN(settings: SettingsStore, host: String, reset: Bool) throws {
        let allowInput = inputEnabled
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
        let decoder = MobilePipe()
        out.fileHandleForReading.readabilityHandler = { [weak self, weak child] handle in
            guard let child else { handle.readabilityHandler = nil; return }
            let chunk = handle.availableData
            if chunk.isEmpty { handle.readabilityHandler = nil; return }
            decoder.receive(chunk) { [weak self] event in
                guard let self, self.process === child else { return }
                self.receive(event, from: .lan)
            }
        }
        child.terminationHandler = { [weak self] child in
            DispatchQueue.main.async {
                guard let self, self.process === child else { return }
                self.recoverLAN(settings: settings, host: host)
            }
        }
        try child.run()
    }

    private func recoverLAN(settings: SettingsStore, host: String) {
        process = nil
        input = nil
        lanReady = false
        if activeTransport == .lan {
            connection = 0
            activeTransport = .none
            onConnection?(nil)
        }
        let id = runID
        guard lanRetries < 6 else {
            onFailure?("手机服务多次重启失败，请检查网络与端口")
            return
        }
        let delay = min(30, 1 << lanRetries)
        lanRetries += 1
        onRecovering?(delay)
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(delay)) { [weak self] in
            guard let self, self.runID == id, self.process == nil else { return }
            do { try self.launchLAN(settings: settings, host: host, reset: false) }
            catch { self.recoverLAN(settings: settings, host: host) }
        }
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
        var environment = ProcessInfo.processInfo.environment
        environment["SUBPULSE_BINARY_PCM"] = "1"
        child.environment = environment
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
        let decoder = MobilePipe()
        out.fileHandleForReading.readabilityHandler = { [weak self, weak child] handle in
            guard let child else { handle.readabilityHandler = nil; return }
            let chunk = handle.availableData
            if chunk.isEmpty { handle.readabilityHandler = nil; return }
            decoder.receive(chunk) { [weak self] event in
                guard let self, self.webrtcProcess === child else { return }
                self.receive(event, from: .web)
            }
        }
        child.terminationHandler = { [weak self] exited in
            DispatchQueue.main.async { self?.restartWeb(exited, settings: settings) }
        }
        do { try child.run() } catch { restartWeb(child, settings: settings) }
    }

    private func restartWeb(_ exited: Process, settings: SettingsStore) {
        guard webrtcProcess === exited else { return }
        let id = runID
        webReady = false
        onDiscoveryName?("")
        webPending.removeAll()
        emitMergedDevices()
        webrtcProcess = nil
        webrtcInput = nil
        if activeTransport == .web {
            activeTransport = .none
            connection = 0
            onConnection?(nil)
        }
        let delay = webRetry
        webRetry = min(30, delay * 2)
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(delay)) { [weak self] in
            guard let self, self.runID == id, self.webrtcProcess == nil else { return }
            self.startWebRTCIfAvailable(settings: settings, allowInput: self.inputEnabled)
        }
    }

    #if PIPELINE_TESTS
    func simulateConnection(web: Bool, session: Int, connected: Bool) {
        let fields: [String: Any] = ["event": connected ? "connected" : "disconnected",
                                     "session": session, "mode": "dictation"]
        receive(MobileEvent(fields: fields, audio: nil), from: web ? .web : .lan)
    }
    #endif

    private func receive(_ event: MobileEvent, from transport: Transport) {
        let obj = event.fields
        guard let kind = obj["event"] as? String else { return }
        switch kind {
        case "listening":
            if transport == .lan {
                lanReady = true
                let started = process
                DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
                    if self?.process === started { self?.lanRetries = 0 }
                }
                onReady?()
            }
            else {
                webReady = true
                onDiscoveryName?(obj["discoveryName"] as? String ?? "")
                sendTargetLabel(targetLabel)
                sendTranslateEnabled(translationEnabled)
                let child = webrtcProcess
                DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in
                    if self?.webrtcProcess === child { self?.webRetry = 1 }
                }
            }
        case "devices":
            let requests = (obj["pending"] as? [[String: Any]] ?? []).compactMap { Device($0, isWeb: transport == .web) }
            let trusted = (obj["trusted"] as? [[String: Any]] ?? []).compactMap { Device($0, isWeb: transport == .web) }
            if transport == .web {
                webPending = requests
                webTrusted = trusted
            } else {
                lanPending = requests
                lanTrusted = trusted
            }
            emitMergedDevices()
        case "seen":
            onSeen?(obj["peer"] as? String ?? "")
        case "connected":
            guard let incoming = obj["session"] as? Int, incoming > 0 else { return }
            guard connection == 0, canAcceptAudio() else {
                let busy: [String: Any] = ["type": transport == .web ? "finished" : "busy", "outcome": "failed",
                    "session": incoming, "message": "电脑正在处理其他录音，请稍后重试"]
                if transport == .web { writeWebRTC(busy) } else { write(busy) }
                return
            }
            connection = incoming
            activeTransport = transport
            onConnection?(Mode(rawValue: obj["mode"] as? String ?? "system"))
        case "options":
            guard activeTransport == transport, connection != 0, obj["session"] as? Int == connection else { return }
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
            guard let request = obj["request"] as? String, let device = obj["device"] as? String else { return }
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
            guard activeTransport == transport, obj["session"] as? Int == connection else { return }
            connection = 0
            activeTransport = .none
            onConnection?(nil)
        case "pcm":
            guard activeTransport == transport, connection != 0, obj["session"] as? Int == connection,
                  let frame = event.audio else { return }
            onAudio?(frame)
        case "clip_push":
            let kind = obj["kind"] as? String ?? ""
            var receipt: Receipt?
            if transport == .web, let request = obj["request"] as? String {
                let sender = webrtcProcess
                receipt = { [weak self] result, translated in
                    guard let self, self.webrtcProcess === sender else { return }
                    var reply: [String: Any] = ["type": "reply", "request": request,
                        "ok": result == .inserted || result == .copied, "message": result.rawValue]
                    reply["translatedText"] = translated.map(ClipboardText.preview)
                    self.writeWebRTC(reply)
                }
            }
            if kind == "text", let text = obj["text"] as? String, !text.isEmpty, let onClipPushText {
                let cid = (obj["id"] as? NSNumber)?.int64Value ?? 0
                onClipPushText(cid, text, receipt)
            } else if kind == "image", let path = obj["path"] as? String {
                let fileURL = URL(fileURLWithPath: path).standardizedFileURL
                let folder = transport == .web ? webClipsDirectory : clipsDirectory
                guard fileURL.deletingLastPathComponent().path == folder.standardizedFileURL.path,
                      fileURL.pathExtension.lowercased() == "png" else { receipt?(.failed, nil); return }
                let result = onClipPushImage?(fileURL, obj["bytes"] as? Int ?? 0) ?? .failed
                receipt?(result, nil)
            } else { receipt?(.failed, nil) }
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
                    _ = onClipPushImage?(fileURL, obj["bytes"] as? Int ?? 0)
                }
            }
        case "clip_pin":
            if let text = obj["text"] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                onClipPin?(text, obj["original"] as? String ?? "")
            }
        case "clip_unpin":
            onClipUnpin?()
        case "remote_key":
            guard let key = obj["key"] as? String, let request = obj["request"] as? String else { return }
            var error: String? = "按键请求已过期"
            if let deadline = obj["deadline"] as? Double, deadline > Date().timeIntervalSince1970, let onRemoteKey {
                error = onRemoteKey(key)
            }
            let reply: [String: Any] = ["type": "reply", "request": request, "ok": error == nil, "message": error ?? ""]
            if transport == .web { writeWebRTC(reply) } else { write(reply) }
        case "error":
            // Python reports fatal errors just before exit. Once listening, let
            // the termination handler recover without stopping the web bridge.
            if transport == .lan && !lanReady && lanRetries == 0 {
                onFailure?(obj["message"] as? String ?? "手机服务异常")
            }
        default: break
        }
    }

    func send(_ entry: SubtitleEntry, id: Int) {
        guard connection > 0, activeTransport == .lan else { return }
        let event: [String: Any] = ["type":"caption","session":connection,"id":id,
                                    "final":entry.isFinal,"source":entry.originalText,"text":entry.translatedText]
        write(event)
    }

    func allowInput(_ enabled: Bool) {
        inputEnabled = enabled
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
        guard process != nil || webrtcProcess != nil else { return }
        let id = nextClipID()
        let safeText = ClipboardText.preview(text)
        var payload: [String: Any] = [
            "type": "clip", "id": id, "kind": "text",
            "text": safeText, "translated": translated,
            "ts": Int(Date().timeIntervalSince1970)
        ]
        if let original, !original.isEmpty, original != text {
            payload["original"] = ClipboardText.preview(original)
        }
        write(payload)
        writeWebRTC(payload)
    }

    func sendTargetLabel(_ label: String) {
        targetLabel = label
        guard process != nil || webrtcProcess != nil else { return }
        let payload: [String: Any] = ["type": "target_label", "label": label]
        write(payload)
        writeWebRTC(payload)
    }

    func sendTranslateEnabled(_ enabled: Bool) {
        translationEnabled = enabled
        guard process != nil || webrtcProcess != nil else { return }
        let payload: [String: Any] = ["type": "translate_enabled", "enabled": enabled]
        write(payload)
        writeWebRTC(payload)
    }

    func updateClipboardItem(id: Int64, text: String, original: String, translated: Bool) {
        guard id > 0, process != nil || webrtcProcess != nil else { return }
        let safeText = ClipboardText.preview(text)
        let safeOrig = ClipboardText.preview(original)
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
        guard !pngData.isEmpty, pngData.count <= 10 * 1024 * 1024 else { return }
        let id = nextClipID()
        let ts = Int(Date().timeIntervalSince1970)
        // Separate lifetimes: the Android service removes files when its history rolls over.
        for (dir, handle, queue) in [(clipsDirectory, input, writer), (webClipsDirectory, webrtcInput, webrtcWriter)] {
            guard let handle else { continue }
            let fileURL = dir.appendingPathComponent("\(id).png")
            queue.async {
                do {
                    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                    try pngData.write(to: fileURL, options: .atomic)
                    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
                    let payload: [String: Any] = [
                        "type": "clip", "id": id, "kind": "image",
                        "path": fileURL.path, "mime": "image/png",
                        "bytes": pngData.count, "width": width, "height": height, "ts": ts
                    ]
                    try handle.write(contentsOf: JSONSerialization.data(withJSONObject: payload) + Data([10]))
                } catch { try? FileManager.default.removeItem(at: fileURL) }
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
        runID = UUID()
        lanReady = false
        webReady = false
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

        for (dir, queue) in [(clipsDirectory, writer), (webClipsDirectory, webrtcWriter)] {
            queue.async {
                guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return }
                for file in files where file.pathExtension.lowercased() == "png" {
                    try? FileManager.default.removeItem(at: file)
                }
            }
        }
    }
}
