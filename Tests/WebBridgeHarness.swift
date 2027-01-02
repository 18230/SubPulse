// Isolated integration driver. Never writes to the system clipboard or a focused app.
import AppKit

@main
struct WebBridgeHarness {
    @MainActor static func main() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let dir = env["SUBPULSE_PAIRING_DIR"], dir == env["SUBPULSE_TEST_RUNTIME"],
              env["SUBPULSE_ENABLE_WEBRTC"] == "1" else { throw CocoaError(.fileNoSuchFile) }
        let server = MobileBridge()
        let settings = SettingsStore()
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); server.stop() }
        var launches = 0
        server.onReady = { launches += 1 }
        server.onFailure = { message in preconditionFailure("Unexpected shutdown: \(message)") }
        var denyFirst = env["SUBPULSE_TEST_REAPPLY"] == "1"
        server.onDevices = { requests, _ in
            for device in requests where device.isWeb {
                server.decide(device, action: denyFirst ? "deny" : "allow")
                denyFirst = false
            }
        }
        var count = 0, samples = 0
        server.onConnection = { mode in if mode != nil { samples = 0 } }
        server.onAudio = { frame in
            precondition(frame.samples.allSatisfy { $0 == Float(257) / 32768 })
            samples += frame.samples.count
        }
        server.onFinish = {
            precondition(samples == 32001)
            count += 1
            server.inputStatus("QA-\(count)", outcome: "copied", done: true)
        }
        server.onClipPushText = { _, text, reply in
            if text == "force-failure" { reply?(.failed, nil); return }
            board.clearContents()
            reply?(board.setString(text, forType: .string) ? .copied : .failed, nil)
        }
        server.onClipPushImage = { url, bytes in
            guard let data = try? Data(contentsOf: url), data.count == bytes else { return .failed }
            board.clearContents()
            guard board.setData(data, forType: .png), board.data(forType: .png) == data else { return .failed }
            server.sendClipboardImage(pngData: data, width: 960, height: 640)
            return .copied
        }
        try server.start(settings: settings, host: "127.0.0.1", reset: false)
        for i in 0..<18000 {
            try await Task.sleep(for: .milliseconds(100))
            if i == 70 { precondition(launches == 2 && server.lanReady, "LAN crash recovery failed") }
            if FileManager.default.fileExists(atPath: dir + "/complete") && launches == 2 { return }
        }
        throw CocoaError(.fileReadUnknown)
    }
}
