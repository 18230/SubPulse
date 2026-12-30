import Foundation
import AppKit

@main
struct PipelineTests {
    @MainActor static func main() async throws {
        let scratch = NSPasteboard.withUniqueName()
        defer { scratch.releaseGlobally() }
        var target: String?
        let input = VoiceInput(board: scratch, insert: { text in
            guard target != nil else { return nil }
            target?.append(text)
            return .inserted
        })
        precondition(input.commit("你好", id: 1) == .copied)
        precondition(input.commit("重复", id: 1) == nil)
        precondition(input.commit("世界", id: 2) == .copied && scratch.string(forType: .string) == "你好世界")
        scratch.clearContents()
        precondition(input.commit("New", id: 3) == .copied && scratch.string(forType: .string) == "New")
        target = ""
        precondition(input.commit("Hello\nworld", id: 4) == .inserted && target == "Hello world")
        precondition(scratch.string(forType: .string) == "New")
        target = nil
        input.reset()
        // Text cleanup and ASCII separator edge cases.
        precondition(VoiceInput.cleanText("  Hello\r\n  world  ") == "Hello world")
        precondition(VoiceInput.separator("(", "a") == "")
        precondition(VoiceInput.separator("/", "a") == "")
        precondition(VoiceInput.separator("a", "b") == " ")
        precondition(VoiceInput.separator(".", "W") == " ")
        precondition(VoiceInput.separator("你", "好") == "")
        precondition(VoiceInput.separator("a", ",") == "")
        // Clipboard-preserving paste restores original multi-type snapshot across consecutive pastes.
        let pasteBoard = NSPasteboard.withUniqueName()
        defer { pasteBoard.releaseGlobally() }
        let originalItem = NSPasteboardItem()
        originalItem.setString("orig", forType: .string)
        originalItem.setData(Data("<b>orig</b>".utf8), forType: .html)
        pasteBoard.clearContents()
        precondition(pasteBoard.writeObjects([originalItem]))
        var pasted: [String] = []
        var sawTransient = true
        let paster = VoiceInput(board: pasteBoard, pasteAction: { board in
            let item = board.pasteboardItems?.first
            pasted.append(item?.string(forType: .string) ?? "")
            if item?.data(forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType")) == nil {
                sawTransient = false
            }
            return true
        }, restoreDelayMs: 60)
        precondition(paster.pasteWithRestore("第一句"))
        precondition(paster.pasteWithRestore("第二句"))
        precondition(pasted == ["第一句", "第二句"] && sawTransient)
        try await Task.sleep(for: .milliseconds(120))
        precondition(pasteBoard.pasteboardItems?.first?.string(forType: .string) == "orig")
        precondition(pasteBoard.pasteboardItems?.first?.data(forType: .html) == Data("<b>orig</b>".utf8))
        // Do not clobber clipboard if the user copied something else while waiting to restore.
        precondition(paster.pasteWithRestore("临时"))
        pasteBoard.clearContents()
        precondition(pasteBoard.setString("user-copy", forType: .string))
        try await Task.sleep(for: .milliseconds(120))
        precondition(pasteBoard.string(forType: .string) == "user-copy")
        // Verify commit(id:) cancels any pending restore timer before writing copied fallback text.
        let fallbackBoard = NSPasteboard.withUniqueName()
        defer { fallbackBoard.releaseGlobally() }
        fallbackBoard.clearContents()
        precondition(fallbackBoard.setString("before", forType: .string))
        let fallbackInput = VoiceInput(board: fallbackBoard, insert: { _ in nil }, pasteAction: { _ in true }, restoreDelayMs: 60)
        precondition(fallbackInput.pasteWithRestore("temp"))
        precondition(fallbackInput.commit("fallback", id: 1) == .copied)
        try await Task.sleep(for: .milliseconds(120))
        precondition(fallbackBoard.string(forType: .string) == "fallback")
        print("PASS: isolated clipboard, focus, no duplicate insertion or return key, paste snapshot/restore")
        var vad = SpeechSegmenter()
        func feed(_ value: Float, _ count: Int) -> SpeechSegment? {
            vad.push(AudioFrame(Array(repeating: value, count: count)), mode: .lowLatency, draftInterval: 0.65)
        }
        precondition(feed(0, 8000) == nil)
        precondition(feed(0.15, 1600) == nil)
        let a = feed(0, 8000)!
        precondition(a.isFinal && a.samples.count == 13600)
        precondition(a.samples.filter { $0 != 0 }.count == 1600)
        precondition(a.start == 0.25 && a.end == 1.1)
        let d1 = feed(0.2, 16000)!
        let d2 = feed(0.3, 16000)!
        let b = feed(0.4, 64000)!
        precondition(!d1.isFinal && !d2.isFinal && b.isFinal && b.start == a.end && b.end == 7.1)
        precondition(feed(0.2, 6400) == nil)
        precondition(vad.flush()?.samples.count == 6400 && vad.flush() == nil)
        precondition(feed(0.2, 3200) == nil)
        precondition(vad.flush(minSamples: 5600) == nil)
        precondition(feed(0.2, 3200) == nil)
        precondition(vad.flush(minSamples: 3200)?.samples.count == 3200)

        var queue = SpeechQueue()
        queue.offer(a)
        precondition(queue.take(seq: 1)?.id == a.id)
        queue.offer(d1)
        queue.offer(d2)
        precondition(!queue.finish(999) && queue.take(seq: 2) == nil)
        precondition(queue.finish(1) && queue.take(seq: 2)?.samples.count == d2.samples.count)
        queue.offer(d2)
        queue.offer(b)
        precondition(queue.hasFinal && queue.finish(2))
        precondition(queue.take(seq: 3)?.start == b.start && queue.active?.segment.isFinal == true)
        precondition(queue.finish(3) && queue.take(seq: 4) == nil)
        print("PASS: onset, silence, sample clock, forced cut, tail flush, newest draft, final priority, stale response")
        var history: [SubtitleEntry] = []
        func entry(_ segment: SpeechSegment) -> SubtitleEntry {
            SubtitleEntry(id: UUID(), timestamp: Date(), startOffsetSec: segment.start, endOffsetSec: segment.end,
                          originalText: "test", translatedText: "测试", detectedLanguage: "en", isFinal: true, latencyMs: 999)
        }
        let first = entry(a), second = entry(b)
        precondition(history.record(second) && !history.record(first))
        precondition(history == [first, second])
        print("PASS: reversed API completion and overlay order")
        let glossary = Glossary("SubPulse=字幕助手\nAI=人工智能")
        precondition(glossary.apply("SubPulse AI RAIL") == "字幕助手 人工智能 RAIL")
        var smart = SpeechSegmenter()
        let music = AudioFrame(Array(repeating: Float(0.3), count: 512))
        _ = smart.push(music, mode: .lowLatency, draftInterval: 1, probability: 0.01)
        precondition(!smart.active)
        let quiet = AudioFrame(Array(repeating: Float(0.002), count: 16000))
        _ = smart.push(quiet, mode: .lowLatency, draftInterval: 1, probability: 0.99)
        precondition(smart.active)
        smart.updateHint(id: smart.id, text: "Stop.", end: smart.time)
        let pause = AudioFrame(Array(repeating: Float.zero, count: 6000))
        precondition(smart.push(pause, mode: .lowLatency, draftInterval: 1, probability: 0.05)?.isFinal == true)
        print("PASS: glossary, VAD hysteresis and punctuation")
        precondition(TargetLanguageOption.simplifiedChinese.matches(detectedLanguage: "Chinese", text: "你好"))
        precondition(TargetLanguageOption.simplifiedChinese.matches(detectedLanguage: "", text: "今天天气真不错"))
        precondition(!TargetLanguageOption.simplifiedChinese.matches(detectedLanguage: "English", text: "Hello"))
        precondition(!TargetLanguageOption.simplifiedChinese.matches(detectedLanguage: "Cantonese", text: "你好"))
        precondition(!TargetLanguageOption.traditionalChinese.matches(detectedLanguage: "Chinese", text: "你好"))
        precondition(TargetLanguageOption.english.matches(detectedLanguage: "English", text: "Hello world"))
        precondition(!TargetLanguageOption.english.matches(detectedLanguage: "Chinese", text: "你好"))
        precondition(TargetLanguageOption.japanese.matches(detectedLanguage: "Japanese", text: "こんにちは"))
        precondition(!TargetLanguageOption.japanese.matches(detectedLanguage: "Chinese", text: "こんにちは"))
        precondition(TargetLanguageOption.cantonese.matches(detectedLanguage: "Cantonese", text: "唔该"))
        precondition(!TargetLanguageOption.cantonese.matches(detectedLanguage: "Chinese", text: "谢谢"))
        print("PASS: global target language matching and skip rules")
        if CommandLine.arguments.contains("--fixture") {
            let settings = SettingsStore()
            var received = false
            try await ModelDownload().run(model: "ok", settings: settings) { bytes, total in
                received = bytes == 10 && total == 100
            }
            precondition(received)
            let job = ModelDownload()
            do {
                try await job.run(model: "cancel", settings: settings) { _, _ in job.cancel() }
                preconditionFailure("Cancellation must throw")
            } catch is CancellationError {}
            do {
                try await ModelDownload().run(model: "error", settings: settings) { _, _ in }
                preconditionFailure("Error must propagate")
            } catch { precondition(error.localizedDescription.contains("NetworkError")) }
            print("PASS: download progress, cancellation, error")
        }
        if CommandLine.arguments.contains("--mobile") {
            let env = ProcessInfo.processInfo.environment
            UserDefaults.standard.register(defaults: ["model": env["SUBPULSE_TEST_MODEL"] ?? "mlx-community/Qwen3-ASR-1.7B-8bit"])
            let settings = SettingsStore()
            let originalDisplay = settings.mobileDisplay
            let originalAllowInput = settings.allowVoiceInput
            let coordinator = SubtitleCoordinator(settings: settings, voiceInput: input)
            let checkRoutes = CommandLine.arguments.contains("--routes")
            if checkRoutes { settings.isOverlayVisible = false }
            coordinator.startMobile()
            defer {
                settings.allowVoiceInput = originalAllowInput
                coordinator.shutdown()
            }
            for _ in 0..<450 {
                if coordinator.pairingImage != nil || !coordinator.mobileMode { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            guard let image = coordinator.pairingImage else {
                print(coordinator.mobileMessage)
                throw CocoaError(.fileReadUnknown)
            }
            if let path = env["SUBPULSE_TEST_QR"], let data = image.tiffRepresentation,
               let png = NSBitmapImageRep(data:data)?.representation(using:.png,properties:[:]) {
                try png.write(to: URL(fileURLWithPath:path))
            }
            print("Wi-Fi ready", coordinator.mobileHost)
            if checkRoutes {
                defer { settings.mobileDisplay = originalDisplay }
                for route in MobileDisplay.allCases {
                    coordinator.setMobileDisplay(route)
                    precondition(SettingsStore().mobileDisplay == route)
                    precondition(settings.isOverlayVisible == route.showsMac)
                    let client = Process()
                    client.executableURL = settings.pythonExecutableURL
                    client.arguments = ["-I", "-B", "Tests/mobile_smoke.py", coordinator.mobileHost]
                        + (route == .mac ? ["--mac-only"] : (route == .both ? ["--mic"] : []))
                    try client.run()
                    var sawDraft = false, sawFinal = false
                    for _ in 0..<900 {
                        try await Task.sleep(for: .milliseconds(30))
                        if let line = coordinator.overlayLine {
                            precondition(route.showsMac && coordinator.mobileOnline)
                            if line.isFinal && line.translatedText.contains("天气") { sawFinal = true }
                            if !line.isFinal { sawDraft = true }
                            if route == .both && sawFinal {
                                coordinator.setMobileDisplay(.phone)
                                precondition(coordinator.overlayLine == nil && !settings.isOverlayVisible)
                                coordinator.setMobileDisplay(.both)
                                precondition(coordinator.overlayLine == line && coordinator.mobileOnline)
                            }
                        }
                        if !client.isRunning { break }
                    }
                    if client.isRunning { client.terminate(); preconditionFailure("test client timed out") }
                    precondition(client.terminationStatus == 0)
                    precondition(sawFinal == route.showsMac && sawDraft == route.showsMac)
                    precondition(coordinator.overlayLine == nil && coordinator.history.isEmpty)
                    precondition(coordinator.finalLine == nil && coordinator.draftLine == nil)
                    print("PASS: display", route, "and cleanup")
                }
                let originalTranslateInput = settings.translateVoiceInput
                settings.translateVoiceInput = false
                defer { settings.translateVoiceInput = originalTranslateInput }
                for allowed in [false, true] {
                    coordinator.allowVoiceInput = allowed
                    let client = Process()
                    client.executableURL = settings.pythonExecutableURL
                    client.arguments = ["-I", "-B", "Tests/voice_smoke.py", coordinator.mobileHost, allowed ? "enabled" : "blocked"]
                    try client.run()
                    for _ in 0..<800 {
                        try await Task.sleep(for: .milliseconds(30))
                        if !client.isRunning { break }
                        if let line = coordinator.overlayLine {
                            precondition(line.originalText == line.translatedText)
                        }
                        precondition(coordinator.history.isEmpty)
                    }
                    if client.isRunning { client.terminate(); preconditionFailure("voice timeout") }
                    precondition(client.terminationStatus == 0)
                }
                let dictated = scratch.string(forType: .string)?.lowercased() ?? ""
                precondition(dictated.contains("weather") && dictated.contains("chinese") && !dictated.contains("天气"))
                precondition(dictated.components(separatedBy: "weather").count == 2)
                print("PASS: Mac opt-in, dictation only, clipboard, end-of-stream flush")
                coordinator.stopMobile()
                precondition(settings.isOverlayVisible)
                return
            }
            for _ in 0..<12000 {
                try await Task.sleep(for:.milliseconds(100))
                if !coordinator.mobileMode || !FileManager.default.fileExists(atPath: ".build/mobile-test.active") { break }
            }
            precondition(coordinator.history.isEmpty && coordinator.finalLine == nil)
            return
        }
        if CommandLine.arguments.contains("--demo") {
            if let testModel = ProcessInfo.processInfo.environment["SUBPULSE_TEST_MODEL"] {
                UserDefaults.standard.register(defaults: ["model": testModel])
            }
            let settings = SettingsStore()
            precondition(settings.translationBackend == .localHyMT)
            let coordinator = SubtitleCoordinator(settings: settings)
            defer { coordinator.shutdown() }
            coordinator.refreshCache()
            for _ in 0..<120 {
                if !coordinator.cacheBusy { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            precondition(coordinator.cacheError == nil && coordinator.cacheItems.count == 7)
            let current = settings.selectedModel.rawValue
            precondition(coordinator.cacheItems.contains { $0.id == current && $0.ready && $0.bytes > 0 })
            precondition(coordinator.protects(current) && coordinator.protects(settings.selectedMTModel.rawValue))
            print("PASS: model cache, selected model protection", current)
            coordinator.runDemoTest()
            for _ in 0..<900 {
                try await Task.sleep(for: .milliseconds(100))
                if let entry = coordinator.finalLine {
                    print(entry.originalText, entry.translatedText, entry.latencyMs, "ms")
                    precondition(!entry.originalText.isEmpty && entry.translatedText.isMostlyChinese)
                    precondition(entry.startOffsetSec == 0 && entry.endOffsetSec > 2)
                    print("PASS: offline demo and SRT", coordinator.exportSRT())
                    coordinator.clearHistory()
                    let pcm = try SubtitleCoordinator.demoPCM()
                    try await coordinator.replay(pcm + Array(repeating: 0, count: 16000))
                    for _ in 0..<100 {
                        if coordinator.history.count >= 1 { break }
                        try await Task.sleep(for: .milliseconds(100))
                    }
                    let lines = coordinator.history
                    print(coordinator.exportSRT())
                    precondition(lines.count >= 1 && coordinator.draftLine == nil)
                    precondition(zip(lines, lines.dropFirst()).allSatisfy { $0.endOffsetSec <= $1.startOffsetSec + 0.00001 })
                    precondition(lines.last!.endOffsetSec <= Double(pcm.count) / 16000 + 1.001)
                    precondition(!coordinator.statusLogLines.contains { $0.contains("回退音量") })
                    precondition(lines.count == 1 && lines[0].originalText.contains("super useful"))
                    print("PASS: real-time replay with local models")
                    return
                }
                if let warning = coordinator.warningMessage { print(warning); break }
            }
            print(coordinator.statusLogLines.suffix(6))
            throw CocoaError(.fileReadUnknown)
        }
    }
}
