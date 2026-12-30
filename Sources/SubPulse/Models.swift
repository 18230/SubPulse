import Foundation
import CoreGraphics

enum MobileDisplay: String, CaseIterable {
    case phone, mac, both

    var title: String {
        switch self {
        case .phone: return "仅手机显示"
        case .mac: return "仅电脑显示"
        case .both: return "手机和电脑同时显示"
        }
    }
    var showsMac: Bool { self != .phone }
    var showsPhone: Bool { self != .mac }
}

enum ASRModelOption: String, CaseIterable, Identifiable, Codable {
    case qwen06b4bit = "mlx-community/Qwen3-ASR-0.6B-4bit"
    case qwen06b8bit = "mlx-community/Qwen3-ASR-0.6B-8bit"
    case qwen17b4bit = "mlx-community/Qwen3-ASR-1.7B-4bit"
    case qwen17b8bit = "mlx-community/Qwen3-ASR-1.7B-8bit"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .qwen06b4bit: return "Qwen3-ASR 0.6B (4-bit · 极速 ~0.7GB)"
        case .qwen06b8bit: return "Qwen3-ASR 0.6B (8-bit · 轻量 ~1.0GB)"
        case .qwen17b4bit: return "Qwen3-ASR 1.7B (4-bit · 均衡 ~1.6GB)"
        case .qwen17b8bit: return "Qwen3-ASR 1.7B (8-bit · 最准 ~2.5GB)"
        }
    }

    var shortName: String {
        switch self {
        case .qwen06b4bit: return "0.6B-4bit"
        case .qwen06b8bit: return "0.6B-8bit"
        case .qwen17b4bit: return "1.7B-4bit"
        case .qwen17b8bit: return "1.7B-8bit"
        }
    }
}

enum SourceLanguageOption: String, CaseIterable, Identifiable, Codable {
    case auto = "auto"
    case english = "en"
    case japanese = "ja"
    case korean = "ko"
    case french = "fr"
    case german = "de"
    case spanish = "es"
    case chinese = "zh"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .auto: return "自动检测"
        case .english: return "英语 (English)"
        case .japanese: return "日语 (日本語)"
        case .korean: return "韩语 (한국어)"
        case .french: return "法语 (Français)"
        case .german: return "德语 (Deutsch)"
        case .spanish: return "西班牙语 (Español)"
        case .chinese: return "中文（仅转写）"
        }
    }

    var asrName: String? {
        switch self {
        case .auto: return nil
        case .english: return "English"
        case .japanese: return "Japanese"
        case .korean: return "Korean"
        case .french: return "French"
        case .german: return "German"
        case .spanish: return "Spanish"
        case .chinese: return "Chinese"
        }
    }

    var localeIdentifier: String? {
        switch self {
        case .auto: return nil
        case .english: return "en"
        case .japanese: return "ja"
        case .korean: return "ko"
        case .french: return "fr"
        case .german: return "de"
        case .spanish: return "es"
        case .chinese: return "zh-Hans"
        }
    }

    static func inferLocaleIdentifier(from asrLanguage: String?) -> String {
        guard let raw = asrLanguage?.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) else {
            return "en"
        }
        if raw.contains("japan") || raw == "ja" { return "ja" }
        if raw.contains("korean") || raw == "ko" { return "ko" }
        if raw.contains("french") || raw == "fr" { return "fr" }
        if raw.contains("german") || raw == "de" { return "de" }
        if raw.contains("spanish") || raw == "es" { return "es" }
        if raw.contains("russian") || raw == "ru" { return "ru" }
        if raw.contains("chinese") || raw.contains("cantonese") || raw.contains("mandarin") || raw == "zh" { return "zh-Hans" }
        return "en"
    }
}

enum LatencyMode: String, CaseIterable, Identifiable, Codable {
    case lowLatency = "low_latency"
    case smooth = "smooth"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .lowLatency: return "低延迟（直播/游戏）"
        case .smooth: return "流畅模式（课程/电影）"
        }
    }

    var shortName: String {
        switch self {
        case .lowLatency: return "低延迟"
        case .smooth: return "流畅"
        }
    }

    /// Pause duration in seconds required to finalize a sentence.
    var pauseSilenceSec: Double {
        switch self {
        case .lowLatency: return 0.50
        case .smooth: return 0.85
        }
    }

    var hardLimit: Double { self == .lowLatency ? 6.0 : 9.0 }

    /// Prefer the next short pause after this point.
    var maxUtteranceSec: Double {
        switch self {
        case .lowLatency: return 3.8
        case .smooth: return 6.5
        }
    }

    /// Minimum interval between draft preview refreshes (prevents flickering).
    var draftRefreshIntervalSec: Double {
        switch self {
        case .lowLatency: return 0.65
        case .smooth: return 1.05
        }
    }

    /// Minimum audio duration before firing the first draft.
    var minDraftAudioSec: Double {
        switch self {
        case .lowLatency: return 0.85
        case .smooth: return 1.3
        }
    }
}

enum AudioSourceOption: String, CaseIterable, Identifiable, Codable {
    case systemAudio = "system"
    case microphone = "mic"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .systemAudio: return "系统声音"
        case .microphone: return "麦克风"
        }
    }
}

enum MTModelOption: String, CaseIterable, Identifiable, Codable {
    case hymt2_18b_4bit = "mlx-community/Hy-MT2-1.8B-4bit"
    case hymt2_18b_8bit = "mlx-community/Hy-MT2-1.8B-8bit"
    case hymt15_7b_4bit = "mlx-community/HY-MT1.5-7B-4bit"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .hymt2_18b_4bit: return "腾讯 Hy-MT2 1.8B (4-bit · 极速 ~1.0GB)"
        case .hymt2_18b_8bit: return "腾讯 Hy-MT2 1.8B (8-bit · 均衡 ~1.9GB)"
        case .hymt15_7b_4bit: return "腾讯 HY-MT1.5 7B (4-bit · 高质 ~4.2GB)"
        }
    }

    var shortName: String {
        switch self {
        case .hymt2_18b_4bit: return "Hy-MT2-1.8B-4bit"
        case .hymt2_18b_8bit: return "Hy-MT2-1.8B-8bit"
        case .hymt15_7b_4bit: return "HY-MT1.5-7B-4bit"
        }
    }
}

enum TranslationBackend: String, CaseIterable, Identifiable, Codable {
    case localHyMT = "local_hymt"
    case openAICompatible = "openai_compatible"
    case transcriptionOnly = "none"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .localHyMT: return "腾讯 HY-MT 本地离线（免费 · 33+语种 · 免配置）"
        case .openAICompatible: return "OpenAI 兼容 LLM API（自定义云端/Ollama）"
        case .transcriptionOnly: return "仅显示原文（不翻译）"
        }
    }
}

struct SubtitleEntry: Identifiable, Equatable {
    let id: UUID
    let timestamp: Date
    let startOffsetSec: TimeInterval
    let endOffsetSec: TimeInterval
    var originalText: String
    var translatedText: String
    var detectedLanguage: String
    var isFinal: Bool
    var latencyMs: Int

    var formattedTime: String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f.string(from: timestamp)
    }

    func srtTimestamp(_ seconds: TimeInterval) -> String {
        let totalMs = max(0, Int((seconds * 1000).rounded()))
        let hours = totalMs / 3_600_000
        let mins = (totalMs % 3_600_000) / 60_000
        let secs = (totalMs % 60_000) / 1000
        let ms = totalMs % 1000
        return String(format: "%02d:%02d:%02d,%03d", hours, mins, secs, ms)
    }
}

enum EngineStatus: Equatable {
    case idle
    case starting
    case loadingModel(String)
    case ready(String)
    case running
    case error(String)

    var label: String {
        switch self {
        case .idle: return "未启动"
        case .starting: return "启动引擎中…"
        case .loadingModel(let msg): return msg
        case .ready(let model): return "就绪（\(model)）"
        case .running: return "实时监听中"
        case .error(let err): return "出错：\(err)"
        }
    }

    var isBusy: Bool {
        switch self {
        case .starting, .loadingModel: return true
        default: return false
        }
    }
}

extension String {
    /// Heuristic to detect predominantly Chinese text so we skip redundant zh->zh translation.
    var isMostlyChinese: Bool {
        if unicodeScalars.contains(where: { (0x3041...0x30FF).contains($0.value) || (0xAC00...0xD7A3).contains($0.value) }) { return false }
        let scalars = unicodeScalars.filter { !$0.properties.isWhitespace && !CharacterSet.punctuationCharacters.contains($0) }
        guard !scalars.isEmpty else { return false }
        let cjkCount = scalars.filter { (0x4E00...0x9FFF).contains($0.value) }.count
        return Double(cjkCount) / Double(scalars.count) >= 0.45
    }
}
