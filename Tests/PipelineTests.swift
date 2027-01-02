import Foundation
import AppKit
import AVFoundation
import CoreAudio
import CryptoKit

@main
struct PipelineTests {
    @MainActor static func testMobileTranslationPreferences() {
        let defaults = UserDefaults.standard
        let keys = ["translateSyncedClipboard", "dictationPunctuation", "formatDictationNumbers", "cleanDictationFillers"]
        let previous = keys.map { defaults.object(forKey: $0) }
        defer {
            for (key, value) in zip(keys, previous) { defaults.set(value, forKey: key) }
        }
        for key in keys { defaults.removeObject(forKey: key) }
        let settings = SettingsStore()
        precondition(!settings.translateSyncedClipboard)
        precondition(settings.dictationPunctuation == .concise)
        precondition(settings.formatDictationNumbers && !settings.cleanDictationFillers)
        settings.formatDictationNumbers = false
        settings.cleanDictationFillers = true
        precondition(!SettingsStore().formatDictationNumbers && SettingsStore().cleanDictationFillers)
        settings.dictationPunctuation = .none
        precondition(SettingsStore().dictationPunctuation == .none)
        settings.translateSyncedClipboard = true
        precondition(SettingsStore().translateSyncedClipboard)
        precondition(TargetLanguageOption.english.shortBadge == "EN")
        precondition(TargetLanguageOption.simplifiedChinese.shortBadge == "中文")
        precondition(TargetLanguageOption.french.shortBadge == "法语")
        precondition(TargetLanguageOption.german.shortBadge == "德语")
        precondition(TargetLanguageOption.thai.shortBadge == "泰语")
        print("PASS: dictation preferences, clipboard translation default off, target short badges")
    }

    static func testHeldSpeech() {
        let voice = AudioFrame(Array(repeating: 0.05, count: 512))
        let silence = AudioFrame(Array(repeating: 0, count: 512))
        for gap in [0, 16, 90, 200, 1200, 8000] {
            var buffer = DictationBuffer()
            for _ in 0..<12 { precondition(buffer.push(voice, probability: 0.93) == nil) }
            for _ in 0..<gap { precondition(buffer.push(silence, probability: 0) == nil) }
            for _ in 0..<12 { precondition(buffer.push(voice, probability: 0.93) == nil) }
            let final = buffer.flush()!
            precondition(final.samples.count <= 24 * 512 + 3840 && final.samples.filter { $0 > 0 }.count == 24 * 512)
            precondition(buffer.flush() == nil)
        }
        var noise = DictationBuffer()
        for _ in 0..<100 { precondition(noise.push(voice, probability: 0.1) == nil) }
        _ = noise.push(voice, probability: 0.99)
        precondition(noise.flush() == nil)
        for _ in 0..<8 { _ = noise.push(voice, probability: nil) }
        precondition(noise.flush() != nil)
        let simple = DictationPunctuation.concise
        precondition(simple.format("我想让你。帮我优化一下，这个项目。") == "我想让你帮我优化一下这个项目")
        precondition(simple.format("今天有时间吗？我想和你聊聊。") == "今天有时间吗？我想和你聊聊")
        precondition(simple.format("真的？") == "真的？" && simple.format("好！") == "好！")
        precondition(simple.format("。！") == "")
        precondition(DictationPunctuation.smart.format("你好。") == "你好。")
        precondition(DictationPunctuation.none.format("版本 0.9.11，时间 12:30。") == "版本 0.9.11时间 12:30")
        print("PASS: adaptive pauses through 256s, transient noise, short speech and punctuation")
    }

    static func testDictationEditing() {
        func clean(_ input: String) -> String {
            DictationText.prepare(input, numbers: true, fillers: true)
        }
        let cases = [
            ("一千二百三十四", "1234"),
            ("嗯，那个，我想，呃，明天去。", "我想，明天去。"),
            ("准备好文档。呃。第二件事。", "准备好文档。第二件事。"),
            ("你好。呃。呃。下一句。", "你好。下一句。"),
            ("呃……我再想想。", "我再想想。"),
            ("呃。额……呃... 继续说。", "继续说。"),
            ("先停一下……我再想想。", "先停一下……我再想想。"),
            ("他说“呃。呃。下一句。”", "他说“呃。呃。下一句。”"),
            ("呃……", "呃……"),
            ("嗯……我再想想。", "嗯……我再想想。"),
            ("去吗？嗯。明天呢？", "去吗？嗯。明天呢？"),
            ("嗯。", "嗯。"), ("那个文件放在桌面。", "那个文件放在桌面。"),
            ("他说“嗯，三十元”。", "他说“嗯，三十元”。"),
            ("二零二六年十二月三十一日，下午三点零五分", "2026年12月31日，下午3:05"),
            ("明天上午十点半，一共一千二百三十四元。", "明天上午10:30，一共1234元。"),
            ("下午三点一刻，百分之十二点五", "下午3:15，12.5%"),
            ("编号零零三四，电话一三八零零一三八零零零", "编号0034，电话13800138000"),
            ("费用两百元，耗时二十分钟", "费用200元，耗时20分钟"),
            ("星期三一起出发，一心一意，预算一千二", "星期三一起出发，一心一意，预算一千二"),
            ("版本 0.9.12，时间 12:30，金额 3.50", "版本 0.9.12，时间 12:30，金额 3.50")
        ]
        for (raw, expected) in cases {
            let value = clean(raw)
            precondition(value == expected && clean(value) == value, "\(raw) => \(value)")
            precondition(DictationText.prepare(raw, numbers: false, fillers: false) == raw)
        }
        precondition(DictationText.prepare("嗯，三十元", numbers: true, fillers: false) == "嗯，30元")
        precondition(DictationText.prepare("呃。呃……继续。", numbers: true, fillers: false) == "呃。呃……继续。")
        precondition(DictationText.prepare("呃。呃……继续。", numbers: false, fillers: true) == "继续。")
        precondition(DictationText.prepare("嗯，三十元", numbers: false, fillers: true) == "三十元")
        precondition(DictationPunctuation.smart.format("请把。这个，项目发给我") == "请把这个项目发给我。")
        precondition(DictationPunctuation.concise.format("可以吗。明天见，。") == "可以吗？明天见")
        precondition(DictationPunctuation.concise.format("这个问题解决了吗") == "这个问题解决了吗？")
        precondition(DictationPunctuation.none.format("时间3:30，增长12.5%。") == "时间3:30增长12.5%")
        precondition(DictationPunctuation.smart.format("这是第一句。明天再见。") == "这是第一句。明天再见。")
        var tracker = DictationIntegrity()
        for id in [1,2,3] { tracker.expect(id) }
        precondition(tracker.accept(1, text:"第一段") && !tracker.complete)
        var lost = tracker, empty = tracker, duplicate = tracker
        precondition(!lost.accept(3, text:"第三段") && !lost.complete)
        precondition(!empty.accept(2, text:"。") && !empty.complete)
        precondition(!duplicate.accept(1, text:"第一段") && !duplicate.complete)
        precondition(tracker.accept(2, text:"第二段") && tracker.accept(3, text:"第三段") && tracker.complete)
        var single = DictationIntegrity()
        single.expect(1)
        precondition(single.accept(1, text: "hello"))
        single.translationFallback = true
        precondition(!single.complete)
        tracker.translationFallback = true
        precondition(!tracker.complete)
        print("PASS: complete ordered dictation, missing/failed segments, Chinese numbers, fillers, punctuation")
    }

    @MainActor static func testCorrection() async throws {
        precondition(DictationText.canCorrect("这个借口的返回值"))
        precondition(!DictationText.canCorrect("Hello, everyone!"))
        precondition(!DictationText.canCorrect(String(repeating: "长", count: 91)))
        let longText = "我想把语音输入改成流失识别，然后帮我查一下这个项目的原马在哪里，顺便检查一下这段函数的反回值是不是有点问题，还要确认一下业务逻辑是否正常，最后再把今天改动的代码完整地推到远程仓库里并验证全部测试是否都能通过。"
        precondition(longText.count > 90 && DictationText.canCorrect(longText))
        let longCand = "我想把语音输入改成流式识别，然后帮我查一下这个项目的源码在哪里，顺便检查一下这段函数的返回值是不是有点问题，还要确认一下业务逻辑是否正常，最后再把今天改动的代码完整地推到远程仓库里并验证全部测试是否都能通过。"
        precondition(DictationText.validated(longCand, for: longText) == longCand)
        let mixedInvalid = "我想把语音输入改成流式识别，然后帮我查一下这个项目的源码在哪里，顺便检查一下这段函数的返回值是不是有点问题，还要确认一下不务逻辑是否正常，最后再把今天改动的代码完整地推到远程仓库里并验证全部测试是否都能通过。"
        precondition(DictationText.validated(mixedInvalid, for: longText) == longCand)
        let raw = "我想用流失识别。"
        precondition(DictationText.validated("我想用流式识别。", for: raw) == "我想用流式识别。")
        for candidate in [nil, "", "我想用流式识别", "我想用流式识别！", "我想用流式识字。", "我想用不式识别。"] {
            precondition(DictationText.validated(candidate, for: raw) == raw)
        }
        for raw in ["别发给他", "不要发", "API 返回", "三十元"] {
            let changed = "改" + raw.dropFirst()
            precondition(DictationText.validated(changed, for: raw) == raw)
        }
        precondition(DictationText.validated("编号00124", for: "编号00123") == "编号00123")
        precondition(DictationText.validated("请先删除", for: "请勿删除") == "请勿删除")
        precondition(DictationText.technicalSpacing("帮我把代码推到 Git Hub 上") == "帮我把代码推到 GitHub 上")
        precondition(DictationText.technicalSpacing("Open AI 的 API") == "OpenAI 的 API")
        precondition(DictationText.technicalSpacing("项目名 Git Hub 分开写") == "项目名 Git Hub 分开写")
        let idioms = "时间一点一点地流逝，一点一滴积累，价格十九点九零元。"
        precondition(DictationText.prepare(idioms, numbers: true, fillers: false, plain: true)
                     == "时间一点一点地流逝，一点一滴积累，价格19.90元。")

        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let bridge = ASRBridge(pythonURL: URL(fileURLWithPath: "/usr/bin/python3"),
                               workerURL: root.appendingPathComponent("Tests/correction_fixture.py"))
        defer { bridge.stop() }
        var received = [String?]()
        for option in MTModelOption.allCases {
            try bridge.loadMTModel(option.rawValue)
            precondition(bridge.dictationModel == nil)
            for _ in 0..<200 {
                if bridge.loadedMTModel == option.rawValue { break }
                try await Task.sleep(for: .milliseconds(5))
            }
            bridge.prepareDictation()
            for _ in 0..<200 {
                if bridge.dictationModel == option.rawValue { break }
                try await Task.sleep(for: .milliseconds(5))
            }
            precondition(bridge.dictationModel == option.rawValue)
            received.removeAll()
            bridge.correctDictation("流失识别", model: option.rawValue) { received.append($0) }
            try await Task.sleep(for: .milliseconds(50))
            precondition(received == ["流式识别"])
        }
        let model = bridge.loadedMTModel!
        received.removeAll()
        bridge.correctDictation("快", model: "stale") { received.append($0) }
        precondition(received == [nil])
        received.removeAll()
        let start = ContinuousClock.now
        var elapsed: Duration?
        bridge.correctDictation("慢", model: model) {
            elapsed = start.duration(to: .now)
            received.append($0)
        }
        try await Task.sleep(for: .milliseconds(3230))
        precondition(received == [nil] && elapsed! >= .seconds(3) && elapsed! < .milliseconds(3100))
        print("PASS: dictation deadline, late reply ignored", elapsed!)
        received.removeAll()
        bridge.correctDictation("取消", model: model) { received.append($0) }
        bridge.cancelCorrection()
        bridge.correctDictation("流失识别", model: model) { received.append($0) }
        try await Task.sleep(for: .milliseconds(120))
        precondition(received == ["流式识别"])
        print("PASS: correction guard, model changes, duplicate replies and cancelled input")
    }

    @MainActor static func testTranslationKeyStore() throws {
        let id = "com.subpulse.tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: id)!
        defer { defaults.removePersistentDomain(forName: id) }
        defaults.set("legacy-fixture", forKey: "apiKey")
        let failing = TranslationKeyStore(read: { nil }, write: { _ in throw CocoaError(.fileWriteUnknown) })
        let failed = SettingsStore(defaults: defaults, keyStore: failing)
        precondition(failed.apiKey == "legacy-fixture" && failed.apiKeyWarning != nil)
        failed.apiKey = "session-only"
        precondition(defaults.string(forKey: "apiKey") == "legacy-fixture")
        let unreadable = TranslationKeyStore(read: { nil }, write: { _ in })
        precondition(unreadable.restore(from: defaults).warning != nil)
        precondition(defaults.string(forKey: "apiKey") == "legacy-fixture")

        let live = ProcessInfo.processInfo.environment["SUBPULSE_TEST_KEYCHAIN"] == "1"
        let store = live ? TranslationKeyStore.keychain(service: id) : TranslationKeyStore.appStore()
        defer { try? store.write("") }
        let settings = SettingsStore(defaults: defaults, keyStore: store)
        precondition(settings.apiKey == "legacy-fixture" && settings.apiKeyWarning == nil)
        precondition(defaults.object(forKey: "apiKey") == nil)
        settings.apiKey = "new-fixture"
        precondition(SettingsStore(defaults: defaults, keyStore: store).apiKey == "new-fixture")
        precondition(defaults.object(forKey: "apiKey") == nil)
        settings.apiKey = ""
        let cleared = try store.read()
        precondition(cleared == nil && settings.apiKeyWarning == nil)
        print("PASS: translation credential migration, failure recovery, update and deletion, keychain=\(live)")
    }

    @MainActor static func testMicrophoneTap() async throws {
        // Exercise the real tap and converter on a worker, without microphone permission.
        let service = AudioCaptureService()
        var received = 0
        service.onPCMChunk = { frame in
            MainActor.preconditionIsolated()
            precondition(frame.rms > 0 && frame.samples.allSatisfy { $0.isFinite })
            received += frame.samples.count
        }
        for pass in 0..<2 {
            try await Task.detached {
                dispatchPrecondition(condition: .notOnQueue(.main))
                let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
                let tap = try service.makeMicrophoneTap(inputFormat: format, token: 0)
                let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 2048)!
                buffer.frameLength = 2048
                for i in 0..<2048 { buffer.floatChannelData![0][i] = 0.1 }
                for n in 0..<12 {
                    tap(buffer, AVAudioTime(sampleTime: AVAudioFramePosition(n * 2048), atRate: 48_000))
                }
            }.value
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
            if pass == 0 {
                precondition((8_000...8_192).contains(received), "microphone resampling failed")
                service.stop()
                received = 0
            } else {
                precondition(received == 0, "stopped microphone delivered late frames")
            }
        }
        print("PASS: background microphone tap, 48→16 kHz conversion, main actor delivery and stale frame rejection")
    }

    @MainActor static func main() async throws {
        try await testMicrophoneTap()
        try testTranslationKeyStore()
        let limit = String(repeating: "🙂", count: 16_000)
        precondition(ClipboardText.fits(limit) && !ClipboardText.fits(limit + "字"))
        precondition(ClipboardText.preview(limit + "字") == String(limit.dropLast()) + "…")
        precondition(!ClipboardText.fits(String(repeating: "e\u{301}", count: 8_001)))
        print("PASS: shared clipboard Unicode limits")
        var decoder = MobileDecoder()
        var frames: [[Float]] = []
        let bytes = Data([10, 0, 0, 128])
        let inputStream = Data("@7:4\n".utf8) + bytes + Data("{\"event\":\"pcm\",\"session\":7,\"data\":\"\(bytes.base64EncodedString())\"}\n".utf8)
        for byte in inputStream {
            decoder.append(Data([byte])) { event in
                precondition(event.fields["session"] as? Int == 7)
                frames.append(event.audio!.samples)
            }
        }
        precondition(frames == [[10.0 / 32768, -1], [10.0 / 32768, -1]])
        print("PASS: fragmented binary and legacy PCM with embedded newline")
        let sessions = MobileBridge()
        var states: [Bool] = []
        sessions.onConnection = { states.append($0 != nil) }
        sessions.simulateConnection(web: true, session: 3, connected: true)
        sessions.simulateConnection(web: false, session: 3, connected: true)
        sessions.simulateConnection(web: false, session: 3, connected: false)
        sessions.simulateConnection(web: true, session: 2, connected: false)
        precondition(states == [true])
        sessions.simulateConnection(web: true, session: 3, connected: false)
        sessions.simulateConnection(web: false, session: 4, connected: true)
        precondition(states == [true, false, true])
        print("PASS: conflicting transports and stale disconnects")
        testMobileTranslationPreferences()
        testHeldSpeech()
        testDictationEditing()
        try await testCorrection()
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
        queue.offer(a)
        _ = queue.take(seq: 5)
        queue.offer(b)
        var resumed = queue.suspended()
        precondition(!resumed.finish(5) && resumed.take(seq: 6)?.start == a.start)
        precondition(resumed.finish(6) && resumed.take(seq: 7)?.start == b.start)
        for _ in 0..<SpeechQueue.maxPendingFinals { precondition(resumed.offer(a)) }
        precondition(!resumed.offer(b))
        print("PASS: queue isolation, replay and bounds")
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

        // Clipboard + voice combo tracker & multiline preservation.
        let comboBoard = NSPasteboard.withUniqueName()
        defer { comboBoard.releaseGlobally() }
        comboBoard.clearContents()
        precondition(comboBoard.setString("stale-before-launch", forType: .string))
        let tracker = ClipboardTracker(board: comboBoard)
        var copies = 0
        tracker.onUserCopy = { _ in copies += 1 }
        comboBoard.clearContents()
        precondition(comboBoard.setString("line1\n\nline2", forType: .string))
        tracker.pollNow()
        precondition(copies == 1)
        _ = tracker.capture(device: "phone", id: "first")
        comboBoard.clearContents()
        precondition(comboBoard.setString("temp-paste", forType: .string))
        tracker.markInternalWrite(comboBoard.changeCount)
        tracker.pollNow()
        precondition(copies == 1)
        precondition(tracker.take(device: "other", id: "first") == nil)
        precondition(tracker.take(device: "phone", id: "wrong") == nil)
        guard case .text(let frozen)? = tracker.take(device: "phone", id: "first") else {
            preconditionFailure("lost snapshot")
        }
        precondition(frozen == "line1\n\nline2" && tracker.take(device: "phone", id: "first") == nil)
        comboBoard.clearContents()
        precondition(comboBoard.setString("older clip", forType: .string))
        _ = tracker.capture(device: "phone", id: "old")
        guard case .text(let explicitText)? = tracker.currentItem() else {
            preconditionFailure("Expected currentItem() to return older non-concealed text")
        }
        precondition(explicitText == "older clip")
        let pText = ClipboardTracker.previewPayload(for: .text("第一行\n\n  第二行  " + String(repeating: "字", count: 50)))
        precondition(pText.kind == "text" && !pText.preview.contains("\n") && pText.preview.hasSuffix("…"))
        precondition(ClipboardTracker.previewPayload(for: nil).kind == "none")
        let secretItem = NSPasteboardItem()
        secretItem.setString("hunter2", forType: .string)
        secretItem.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        comboBoard.clearContents()
        precondition(comboBoard.writeObjects([secretItem]))
        precondition(tracker.capture(device: "phone", id: "secret") == nil)
        precondition(tracker.take(device: "phone", id: "old") == nil)
        precondition(tracker.currentItem() == nil)
        // Formatting, identical skip, and truncation.
        let combined = ClipboardTracker.combine(speech: "看看这段", clipboard: "line1\n\nline2")
        precondition(combined == "看看这段\n\n> line1\n>\n> line2")
        precondition(ClipboardTracker.combine(speech: "hello", clipboard: "hello") == "hello")
        precondition(ClipboardTracker.combine(speech: "ask", clipboard: String(repeating: "a", count: 30), maxChars: 10) == "ask\n\n> aaaaaaaaaa…")
        var multiOut = ""
        let multiInput = VoiceInput(board: comboBoard, insert: { s in multiOut = s; return .inserted })
        precondition(multiInput.commit(combined, id: 1, preserveNewlines: true) == .inserted && multiOut == combined)
        precondition(multiInput.commit("a\nb", id: 2, preserveNewlines: false) == .inserted && multiOut == "a b")
        print("PASS: clipboard+voice device-bound snapshots, concealed skip, and multiline commit")

        // Image clipboard detection, rich-text priority, Finder fileURL image detection, and image->text paste order (no newline).
        let imgBoard = NSPasteboard.withUniqueName()
        defer { imgBoard.releaseGlobally() }
        let fakePng = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x01, 0x02])
        let imgTracker = ClipboardTracker(board: imgBoard)
        // Pure PNG screenshot copy -> detected as .image.
        let pngItem = NSPasteboardItem()
        pngItem.setData(fakePng, forType: .png)
        imgBoard.clearContents()
        precondition(imgBoard.writeObjects([pngItem]))
        guard case .image(let capturedSnap, let capturedBytes)? = imgTracker.currentItem() else {
            preconditionFailure("Expected PNG clipboard to be detected as image")
        }
        precondition(capturedBytes == fakePng.count)
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 3200, pixelsHigh: 800,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let large = bitmap.representation(using: .png, properties: [:])!
        let scaled = ClipboardTracker.pngData(from: .init(items: [[(.png, large)]]))!
        precondition(scaled.width == 2560 && scaled.height == 640)
        precondition(ClipboardTracker.pngData(from: .init(items: [[(.png, scaled.data)]]))?.data == scaled.data)
        print("PASS: downsample large Mac image and preserve small PNG")
        // Rich text carrying both string and TIFF preview -> stays .text.
        let richItem = NSPasteboardItem()
        richItem.setString("rich text", forType: .string)
        richItem.setData(Data([0x49, 0x49, 0x2A, 0x00]), forType: .tiff)
        imgBoard.clearContents()
        precondition(imgBoard.writeObjects([richItem]))
        guard case .text(let richText)? = imgTracker.currentItem() else {
            preconditionFailure("Expected rich text with TIFF preview to stay text")
        }
        precondition(richText == "rich text")
        // Finder image fileURL (even with filename string) -> detected as .image.
        let finderItem = NSPasteboardItem()
        finderItem.setString("file:///tmp/screenshot.png", forType: .fileURL)
        finderItem.setString("screenshot.png", forType: .string)
        imgBoard.clearContents()
        precondition(imgBoard.writeObjects([finderItem]))
        guard case .image? = imgTracker.currentItem() else {
            preconditionFailure("Expected Finder image file URL to be detected as image")
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
        try png.write(to: file)
        imgBoard.clearContents()
        precondition(imgBoard.setString(file.absoluteString, forType: .fileURL))
        let photo = imgTracker.capture(device: "phone", id: "photo")
        try FileManager.default.removeItem(at: file)
        precondition(ClipboardTracker.previewPayload(for: photo).preview == "图片（1×1）")
        guard case .image(let locked, _)? = imgTracker.take(device: "phone", id: "photo") else {
            preconditionFailure("missing Finder image")
        }
        precondition(locked.items.first?.first?.1 == png)
        // Image paste followed by spoken text with NO newline, then original clipboard restored.
        let comboPasteBoard = NSPasteboard.withUniqueName()
        defer { comboPasteBoard.releaseGlobally() }
        let origClip = NSPasteboardItem()
        origClip.setData(fakePng, forType: .png)
        comboPasteBoard.clearContents()
        precondition(comboPasteBoard.writeObjects([origClip]))
        var sequenceLog: [String] = []
        let imgPaster = VoiceInput(board: comboPasteBoard, pasteAction: { board in
            let item = board.pasteboardItems?.first
            if item?.data(forType: .png) == fakePng {
                sequenceLog.append("IMAGE")
            } else if let str = item?.string(forType: .string) {
                sequenceLog.append("TEXT:\(str)")
            }
            return true
        }, restoreDelayMs: 60)
        var stopAfterFirst = false
        imgPaster.testUnicode = { event in
            if stopAfterFirst && sequenceLog.count > 1 { return false }
            var units = [UniChar](repeating: 0, count: 16)
            var length = 0
            event.keyboardGetUnicodeString(maxStringLength: units.count, actualStringLength: &length, unicodeString: &units)
            sequenceLog.append("KEYS:" + String(decoding: units.prefix(length), as: UTF16.self))
            return true
        }
        precondition(imgPaster.pasteImageThenText(image: capturedSnap, text: "看看这张图", delayMs: 0))
        precondition(sequenceLog == ["IMAGE", "KEYS:看看这张图"])
        try await Task.sleep(for: .milliseconds(120))
        precondition(comboPasteBoard.pasteboardItems?.first?.data(forType: .png) == fakePng)
        let longText = ClipboardTracker.combine(speech: "中文 English！", clipboard: String(repeating: "👩‍💻你好，abc\n", count: 100))
        sequenceLog.removeAll()
        precondition(imgPaster.pasteImageThenText(image: capturedSnap, text: longText, delayMs: 0))
        precondition(sequenceLog.first == "IMAGE" && sequenceLog.dropFirst().allSatisfy { $0.hasPrefix("KEYS:") })
        precondition(sequenceLog.dropFirst().map { $0.dropFirst(5) }.joined() == longText)
        sequenceLog.removeAll()
        stopAfterFirst = true
        precondition(!imgPaster.pasteImageThenText(image: capturedSnap, text: longText, delayMs: 0))
        precondition(sequenceLog.count == 2 && sequenceLog.last!.hasPrefix("KEYS:"))
        precondition(comboPasteBoard.pasteboardItems?.first?.data(forType: .png) == fakePng)
        print("PASS: Unicode keyboard events, multiline quotes, emoji and no replay after partial input")
        // Reverse clipboard sync helpers: translation skip rules, onUserCopy callback, and PNG conversion.
        precondition(ClipboardTracker.shouldSkipClipboardTranslation(text: "https://github.com/18230/SubPulse", target: .simplifiedChinese))
        precondition(ClipboardTracker.shouldSkipClipboardTranslation(text: "123456", target: .english))
        precondition(ClipboardTracker.shouldSkipClipboardTranslation(text: "Hello world", target: .english))
        precondition(!ClipboardTracker.shouldSkipClipboardTranslation(text: "Hello world", target: .simplifiedChinese))
        precondition(!ClipboardTracker.shouldSkipClipboardTranslation(text: "今天天气真不错", target: .english))
        var syncCallbackCount = 0
        imgTracker.onUserCopy = { _ in syncCallbackCount += 1 }
        imgBoard.clearContents()
        precondition(imgBoard.setString("sync-me", forType: .string))
        imgTracker.pollNow()
        precondition(syncCallbackCount == 1)
        // Internal write must NOT trigger onUserCopy.
        imgBoard.clearContents()
        precondition(imgBoard.setString("internal-paste", forType: .string))
        imgTracker.markInternalWrite(imgBoard.changeCount)
        imgTracker.pollNow()
        precondition(syncCallbackCount == 1)
        let previousChange = imgBoard.changeCount
        imgBoard.clearContents()
        precondition(imgBoard.setString("new user copy", forType: .string))
        imgTracker.markInternalWrite(previousChange)
        imgTracker.pollNow()
        imgTracker.pollNow()
        precondition(syncCallbackCount == 2)
        // insertClipboardText does not interfere with dictation utterance IDs.
        let clipInputBoard = NSPasteboard.withUniqueName()
        defer { clipInputBoard.releaseGlobally() }
        var clipInserted = ""
        let clipInput = VoiceInput(board: clipInputBoard, insert: { s in clipInserted = s; return .inserted })
        precondition(clipInput.commit("first", id: 1) == .inserted && clipInserted == "first")
        precondition(clipInput.insertClipboardText("lineA\nlineB") == .inserted && clipInserted == "lineA\nlineB")
        precondition(clipInput.commit("second", id: 2) == .inserted && clipInserted == "second")
        print("PASS: image clipboard detection, no-newline image->text paste, and restore")

        // AudioDucker guards: quiet skip, idempotent duck, manual override, device switch, restore.
        var fakeDevice: AudioDeviceID? = 100
        var fakeVol: Float = 0.80
        var setCalls: [Float] = []
        let ducker = AudioDucker(
            backend: AudioDucker.Backend(
                currentDeviceID: { fakeDevice },
                getVolume: { _ in fakeVol },
                setVolume: { _, v in fakeVol = v; setCalls.append(v); return true }
            ),
            factor: 0.25, minimumAudible: 0.12, duckDurationMs: 0, restoreDurationMs: 0
        )
        ducker.duck()
        precondition(ducker.isDucked && abs(fakeVol - 0.20) < 0.001)
        ducker.duck()
        precondition(ducker.isDucked && abs(fakeVol - 0.20) < 0.001)
        ducker.restore()
        precondition(!ducker.isDucked && abs(fakeVol - 0.80) < 0.001)
        // Manual adjustment during dictation must not be overwritten on restore.
        ducker.duck()
        fakeVol = 0.55
        ducker.restore()
        precondition(!ducker.isDucked && abs(fakeVol - 0.55) < 0.001)
        // Device change during dictation must not blast the new output device.
        ducker.duck()
        fakeDevice = 200
        let newDevVol: Float = 0.35
        fakeVol = newDevVol
        ducker.restore()
        precondition(!ducker.isDucked && abs(fakeVol - newDevVol) < 0.001)
        // Quiet volume below threshold is untouched.
        setCalls.removeAll()
        fakeDevice = 100
        fakeVol = 0.10
        ducker.duck()
        precondition(!ducker.isDucked && setCalls.isEmpty)
        print("PASS: audio ducker duck/restore, idempotency, manual & device guards")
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
            let originalAllowInput = settings.allowVoiceInput
            let mobileBoard = NSPasteboard.withUniqueName()
            defer { mobileBoard.releaseGlobally() }
            mobileBoard.clearContents()
            precondition(mobileBoard.setString("host clip note", forType: .string))
            let mobileTracker = ClipboardTracker(board: mobileBoard)
            let coordinator = SubtitleCoordinator(settings: settings, voiceInput: input, clipboardTracker: mobileTracker)
            let checkRoutes = CommandLine.arguments.contains("--routes")
            if checkRoutes {
                settings.isOverlayVisible = false
                settings.duckVolumeWhileDictating = false
            }
            coordinator.startMobile()
            defer {
                settings.allowVoiceInput = originalAllowInput
                coordinator.shutdown()
            }
            for _ in 0..<450 {
                if coordinator.mobileReady || !coordinator.mobileMode { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            guard coordinator.mobileReady else {
                print(coordinator.mobileMessage)
                throw CocoaError(.fileReadUnknown)
            }
            let root = URL(fileURLWithPath: env["SUBPULSE_PAIRING_DIR"]!)
            let identity = try Data(contentsOf: root.appendingPathComponent("mobile.json"))
            let credentials = try JSONDecoder().decode([String:String].self, from: identity)
            let token = env["SUBPULSE_TEST_DEVICE"]!
            let expected = SHA256.hash(data: Data((credentials["pin"]! + token).utf8))
                .map { String(format: "%02x", $0) }.joined()
            coordinator.onDeviceRequest = { [weak coordinator] in
                guard let device = coordinator?.pendingDevices.first(where: { $0.id == expected }) else { return }
                coordinator?.decideDevice(device, action: "allow")
            }
            print("Wi-Fi ready", coordinator.mobileHost)
            if checkRoutes {
                let client = Process()
                client.executableURL = settings.pythonExecutableURL
                client.arguments = ["-I", "-B", "Tests/mobile_smoke.py", coordinator.mobileHost]
                try client.run()
                for _ in 0..<900 {
                    try await Task.sleep(for: .milliseconds(30))
                    precondition(coordinator.overlayLine == nil && coordinator.history.isEmpty)
                    if !client.isRunning { break }
                }
                if client.isRunning { client.terminate(); preconditionFailure("test client timed out") }
                precondition(client.terminationStatus == 0)
                precondition(coordinator.overlayLine == nil && coordinator.history.isEmpty)
                precondition(coordinator.finalLine == nil && coordinator.draftLine == nil)
                print("PASS: phone captions stay on phone and cleanup")
                var returns = 0
                input.testReturn = {
                    precondition(target?.lowercased().contains("weather") == true || target?.contains("天气") == true)
                    returns += 1
                    return true
                }
                let originalBackend = settings.translationBackend
                defer { settings.translationBackend = originalBackend }
                for scenario in ["blocked", "cancel", "enabled", "no-translation", "missing-clip", "released-clip", "clipboard", "clipboard-return", "return-copy", "return-empty", "return-incomplete", "return-field", "translate-clip-return"] {
                    settings.translationBackend = scenario == "no-translation" ? .transcriptionOnly : originalBackend
                    target = ["no-translation", "missing-clip", "released-clip", "return-field", "return-empty", "return-incomplete", "clipboard", "clipboard-return", "translate-clip-return"].contains(scenario) ? "" : nil
                    let oldReturns = returns
                    let before = scratch.changeCount
                    coordinator.allowVoiceInput = scenario != "blocked"
                    let client = Process()
                    client.executableURL = settings.pythonExecutableURL
                    client.arguments = ["-I", "-B", "Tests/voice_smoke.py", coordinator.mobileHost, scenario]
                    try client.run()
                    for _ in 0..<800 {
                        try await Task.sleep(for: .milliseconds(30))
                        if !client.isRunning { break }
                        if scenario != "translate-clip-return", let line = coordinator.overlayLine {
                            precondition(line.originalText == line.translatedText)
                        }
                        precondition(coordinator.history.isEmpty)
                    }
                    if client.isRunning { client.terminate(); preconditionFailure("voice timeout") }
                    precondition(client.terminationStatus == 0)
                    precondition(returns - oldReturns == (["return-field", "clipboard-return", "translate-clip-return"].contains(scenario) ? 1 : 0))
                    if scenario == "no-translation" || scenario == "return-empty" || scenario == "return-incomplete" { precondition(target == "" && scratch.changeCount == before) }
                    if scenario == "clipboard" || scenario == "clipboard-return" {
                        precondition(target?.lowercased().contains("weather") == true)
                        precondition(target?.contains("> host clip note") == true)
                        if scenario == "clipboard-return" {
                            print("PASS: capsule finish_clipboard_return attaches host clipboard AND presses Return")
                        } else {
                            print("PASS: capsule finish_clipboard attaches host clipboard without Return")
                        }
                    }
                    if scenario == "translate-clip-return" {
                        precondition(target?.contains("天气") == true)
                        precondition(target?.contains("> host clip note") == true)
                        print("PASS: composable finish+clip+return+translate translates speech, keeps clipboard verbatim, and presses Return")
                    }
                    if scenario == "return-field" { precondition(target?.lowercased().contains("weather") == true) }
                    if scenario == "cancel" {
                        try await Task.sleep(for: .milliseconds(300))
                        precondition(scratch.changeCount == before)
                        print("PASS: cancellation after silence left the pasteboard intact")
                    }
                }
                print("PASS: one Return after insertion, none for empty speech, clipboard or cancellation")
                target = nil
                input.testReturn = nil
                let dictated = scratch.string(forType: .string)?.lowercased() ?? ""
                precondition(dictated.contains("weather") && dictated.contains("chinese") && !dictated.contains("天气"))
                precondition(dictated.components(separatedBy: "weather").count == 2)
                print("PASS: Mac opt-in, dictation only, clipboard, end-of-stream flush")
                let now = Date()
                precondition(coordinator.testMaintenance(at: now))
                precondition(coordinator.testMaintenance(at: now.addingTimeInterval(601)))
                coordinator.stopMobile()
                precondition(coordinator.testMaintenance(at: now))
                precondition(coordinator.testMaintenance(at: now.addingTimeInterval(599)))
                precondition(coordinator.testMaintenance(at: now.addingTimeInterval(601), resident: true))
                precondition(coordinator.testMaintenance(at: now.addingTimeInterval(602)))
                precondition(!coordinator.testMaintenance(at: now.addingTimeInterval(1203)))
                print("PASS: active mobile service and resident option prevent idle model release")
                precondition(!settings.isOverlayVisible)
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
