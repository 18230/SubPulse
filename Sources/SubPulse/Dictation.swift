import Foundation

/// A hold has its own sample clock. Subtitle latency and punctuation hints never end it.
struct DictationBuffer {
    private static let rate = 16_000
    private var clock = 0
    private var start = 0
    private var preRoll: [Float] = []
    private var audio: [Float] = []
    private var silence = 0
    private var strong = 0
    private var run = 0
    private var longestRun = 0
    private var noise: Float = 0.003
    private(set) var id = 0
    var active: Bool { !audio.isEmpty }
    // Multiple confident, audible frames are required. A click or a loud VAD tail alone is insufficient.
    private var confirmed: Bool { strong >= 2048 && longestRun >= 1536 }

    mutating func push(_ frame: AudioFrame, probability: Double?) -> SpeechSegment? {
        let count = frame.samples.count
        guard count > 0 else { return nil }
        clock += count
        let level = frame.rms
        let threshold = max(0.008, min(0.025, noise * 2.5))
        let clear = probability.map { $0 >= 0.77 && level >= threshold }
            ?? (level >= max(0.014, threshold * 1.4))
        let voiced = probability.map { $0 >= (active ? 0.36 : 0.62) && level >= 0.0025 }
            ?? (level >= threshold)

        if !active {
            if !voiced {
                noise = 0.95 * noise + 0.05 * min(level, 0.012)
                preRoll.append(contentsOf: frame.samples)
                if preRoll.count > 4000 { preRoll.removeFirst(preRoll.count - 4000) }
                return nil
            }
            id += 1
            audio = preRoll
            preRoll = []
            start = clock - count - audio.count
        }
        run = clear ? run + count : 0
        longestRun = max(longestRun, run)
        if clear { strong += count }
        // Collapse a thinking pause in place, preserving quiet consonants at both ends.
        // Silence alone can never close a phrase or grow the working buffer indefinitely.
        audio.append(contentsOf: frame.samples)
        if voiced {
            silence = 0
        } else {
            silence += count
            let edge = 1920
            if silence > 2 * edge {
                audio.removeSubrange((audio.count - silence + edge)..<(audio.count - edge))
                silence = 2 * edge
            }
        }
        // Prefer a natural break near the ASR context limit. Only actual audio fills it.
        if audio.count >= 20 * Self.rate || (audio.count >= 16 * Self.rate && silence >= 3200) {
            return flush()
        }
        return nil
    }

    mutating func flush() -> SpeechSegment? {
        defer {
            preRoll = []; audio = []; silence = 0
            strong = 0; run = 0; longestRun = 0
        }
        guard confirmed else { return nil }
        if silence > 3200 { audio.removeLast(silence - 3200) }
        return SpeechSegment(id: id, start: Double(start) / Double(Self.rate), samples: audio, isFinal: true)
    }

}

/// Only confirmed speech enters the queue. A missing, duplicate, empty or out-of-order
/// final result must never turn into a partial paste or a Return key.
struct DictationIntegrity {
    private var expected: [Int] = []
    private var accepted = 0
    private var invalid = false
    var translationFallback = false

    mutating func expect(_ id: Int) {
        if id <= (expected.last ?? 0) { invalid = true }
        expected.append(id)
    }

    mutating func accept(_ id: Int, text: String) -> Bool {
        guard !invalid, accepted < expected.count, id == expected[accepted],
              text.contains(where: { $0.isLetter || $0.isNumber }) else {
            invalid = true
            return false
        }
        accepted += 1
        return true
    }

    var complete: Bool {
        !invalid && accepted == expected.count && !(translationFallback && expected.count > 1)
    }
}

enum DictationPunctuation: String, CaseIterable {
    case smart, concise, none
    var title: String {
        switch self {
        case .smart: return "智能标点"
        case .concise: return "简洁标点"
        case .none: return "无标点"
        }
    }

    /// Format only recognized/translated speech. Clipboard attachments are composed later.
    func format(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.contains(where: { $0.isLetter || $0.isNumber }) else { return "" }
        // A segment can end mid-construction. Repair the boundary only when the
        // following clause supplies a missing complement; keep full sentence breaks.
        let joins = [
            (#"(?:我想让你|能不能帮我|麻烦你帮我|我想请你|我希望你|我打算|请帮我|我准备|能不能把|帮我把|我想把|可不可以帮我)"#, #"\p{sc=Han}"#),
            (#"(?:优化一下|修改一下|检查一下|看一下|帮我看看|帮我查一下)"#, #"[这那][个件份段条些款]"#),
            (#"(?:需要把|记得把|可以把|先把|请把|能把|再把|能否将|准备将|麻烦把|请将|需要将)"#, #"[\p{sc=Han}A-Za-z0-9]"#),
            (#"(?:我|我们|你|你们|大家)(?:希望|需要|打算|能不能|可不可以|想要|想请|正在|想)"#, #"(?:把|请|让|去|在|先|再|继续|检查|修改|调整|确认|讨论|安排|完成|优化)"#),
            (#"(?:这|那|哪)(?:个|份|段|项|条|些|张|台)"#, #"(?:项目|计划|消息|图片|文件|问题|设备|录音|视频|功能|内容|代码|时间|版本|方案)"#)
        ]
        for (head, continuation) in joins {
            text = text.replacingOccurrences(of: "(\(head))[，。]\\s*(?=\(continuation))",
                                             with: "$1", options: .regularExpression)
        }
        text = text.replacingOccurrences(of: #"[，、]+(?=[，。！？；])"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"。{2,}"#, with: "。", options: .regularExpression)
        if self != .none {
            // Repair direct questions without changing embedded questions or quoted text.
            text = text.replacingOccurrences(of: #"([\p{sc=Han}A-Za-z0-9][吗呢])(?:。|，?$)"#,
                                             with: "$1？", options: .regularExpression)
        }
        switch self {
        case .smart:
            if text.range(of: #"\p{sc=Han}$"#, options: .regularExpression) != nil { text += "。" }
            return text
        case .concise:
            // Leave meaningful internal punctuation, questions, exclamations and abbreviations intact.
            if text.range(of: #"(?:[A-Za-z]\.){2,}$"#, options: .regularExpression) != nil { return text }
            return text.replacingOccurrences(of: #"[。，,\.]+$"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
        case .none:
            // Strip prose separators, not decimal points, web addresses, times or apostrophes.
            let chars = Array(text)
            var result = ""
            for (index, ch) in chars.enumerated() {
                let left = index > 0 ? chars[index - 1] : " "
                let right = index + 1 < chars.count ? chars[index + 1] : " "
                let token = left.isASCII && right.isASCII && !left.isWhitespace && !right.isWhitespace
                if token && (".:?".contains(ch) || (ch == "," && left.isNumber && right.isNumber)) {
                    result.append(ch)
                } else if "。，、？！；：…「」『』“”‘’【】（）《》.,?!;:\"()".contains(ch) {
                    if token && left.isLetter && right.isLetter { result.append(" ") }
                } else {
                    result.append(ch)
                }
            }
            return result.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
    }
}
