import Foundation
import CoreGraphics

enum TargetLanguageOption: String, CaseIterable, Identifiable, Codable {
    case simplifiedChinese = "zh-Hans"
    case traditionalChinese = "zh-Hant"
    case english = "en"
    case japanese = "ja"
    case korean = "ko"
    case french = "fr"
    case german = "de"
    case spanish = "es"
    case portuguese = "pt"
    case russian = "ru"
    case italian = "it"
    case arabic = "ar"
    case turkish = "tr"
    case thai = "th"
    case vietnamese = "vi"
    case malay = "ms"
    case indonesian = "id"
    case filipino = "tl"
    case hindi = "hi"
    case polish = "pl"
    case czech = "cs"
    case dutch = "nl"
    case ukrainian = "uk"
    case persian = "fa"
    case hebrew = "he"
    case khmer = "km"
    case burmese = "my"
    case bengali = "bn"
    case tamil = "ta"
    case telugu = "te"
    case marathi = "mr"
    case urdu = "ur"
    case gujarati = "gu"
    case cantonese = "yue"

    var id: String { rawValue }

    var shortBadge: String {
        switch self {
        case .simplifiedChinese: return "中文"
        case .traditionalChinese: return "繁中"
        case .cantonese: return "粤语"
        case .english: return "EN"
        case .japanese: return "JA"
        case .korean: return "KO"
        default: return promptName
        }
    }

    var promptName: String {
        switch self {
        case .simplifiedChinese: return "简体中文"
        case .traditionalChinese: return "繁体中文"
        case .english: return "英语"
        case .japanese: return "日语"
        case .korean: return "韩语"
        case .french: return "法语"
        case .german: return "德语"
        case .spanish: return "西班牙语"
        case .portuguese: return "葡萄牙语"
        case .russian: return "俄语"
        case .italian: return "意大利语"
        case .arabic: return "阿拉伯语"
        case .turkish: return "土耳其语"
        case .thai: return "泰语"
        case .vietnamese: return "越南语"
        case .malay: return "马来语"
        case .indonesian: return "印尼语"
        case .filipino: return "菲律宾语"
        case .hindi: return "印地语"
        case .polish: return "波兰语"
        case .czech: return "捷克语"
        case .dutch: return "荷兰语"
        case .ukrainian: return "乌克兰语"
        case .persian: return "波斯语"
        case .hebrew: return "希伯来语"
        case .khmer: return "高棉语"
        case .burmese: return "缅甸语"
        case .bengali: return "孟加拉语"
        case .tamil: return "泰米尔语"
        case .telugu: return "泰卢固语"
        case .marathi: return "马拉地语"
        case .urdu: return "乌尔都语"
        case .gujarati: return "古吉拉特语"
        case .cantonese: return "粤语"
        }
    }

    var displayName: String {
        switch self {
        case .simplifiedChinese: return "简体中文"
        case .traditionalChinese: return "繁體中文"
        case .english: return "英语 (English)"
        case .japanese: return "日语 (日本語)"
        case .korean: return "韩语 (한국어)"
        case .french: return "法语 (Français)"
        case .german: return "德语 (Deutsch)"
        case .spanish: return "西班牙语 (Español)"
        case .portuguese: return "葡萄牙语 (Português)"
        case .russian: return "俄语 (Русский)"
        case .italian: return "意大利语 (Italiano)"
        case .arabic: return "阿拉伯语 (العربية)"
        case .turkish: return "土耳其语 (Türkçe)"
        case .thai: return "泰语 (ไทย)"
        case .vietnamese: return "越南语 (Tiếng Việt)"
        case .malay: return "马来语 (Bahasa Melayu)"
        case .indonesian: return "印尼语 (Bahasa Indonesia)"
        case .filipino: return "菲律宾语 (Filipino)"
        case .hindi: return "印地语 (हिन्दी)"
        case .polish: return "波兰语 (Polski)"
        case .czech: return "捷克语 (Čeština)"
        case .dutch: return "荷兰语 (Nederlands)"
        case .ukrainian: return "乌克兰语 (Українська)"
        case .persian: return "波斯语 (فارسی)"
        case .hebrew: return "希伯来语 (עברית)"
        case .khmer: return "高棉语 (ភាសាខ្មែរ)"
        case .burmese: return "缅甸语 (မြန်မာ)"
        case .bengali: return "孟加拉语 (বাংলা)"
        case .tamil: return "泰米尔语 (தமிழ்)"
        case .telugu: return "泰卢固语 (తెలుగు)"
        case .marathi: return "马拉地语 (मराठी)"
        case .urdu: return "乌尔都语 (اردو)"
        case .gujarati: return "古吉拉特语 (ગુજરાતી)"
        case .cantonese: return "粤语 (粵語)"
        }
    }

    static let quickMenuItems: [TargetLanguageOption] = [
        .simplifiedChinese, .traditionalChinese, .english, .japanese, .korean,
        .french, .german, .spanish, .portuguese, .russian, .italian, .cantonese
    ]

    /// Canonical ASR language name for skip-translation matching (nil for Traditional Chinese so zh-Hans converts to zh-Hant).
    var canonicalSourceName: String? {
        switch self {
        case .simplifiedChinese: return "chinese"
        case .traditionalChinese: return nil
        case .english: return "english"
        case .japanese: return "japanese"
        case .korean: return "korean"
        case .french: return "french"
        case .german: return "german"
        case .spanish: return "spanish"
        case .portuguese: return "portuguese"
        case .russian: return "russian"
        case .italian: return "italian"
        case .arabic: return "arabic"
        case .turkish: return "turkish"
        case .thai: return "thai"
        case .vietnamese: return "vietnamese"
        case .malay: return "malay"
        case .indonesian: return "indonesian"
        case .filipino: return "filipino"
        case .hindi: return "hindi"
        case .polish: return "polish"
        case .czech: return "czech"
        case .dutch: return "dutch"
        case .ukrainian: return "ukrainian"
        case .persian: return "persian"
        case .hebrew: return "hebrew"
        case .khmer: return "khmer"
        case .burmese: return "burmese"
        case .bengali: return "bengali"
        case .tamil: return "tamil"
        case .telugu: return "telugu"
        case .marathi: return "marathi"
        case .urdu: return "urdu"
        case .gujarati: return "gujarati"
        case .cantonese: return "cantonese"
        }
    }

    static func canonicalLanguage(_ raw: String?) -> String? {
        let key = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty, key != "auto" else { return nil }
        switch key {
        case "zh", "zh-cn", "zh-hans", "chinese", "mandarin", "中文", "简体中文": return "chinese"
        case "yue", "cantonese", "粤语", "粵語": return "cantonese"
        case "en", "english", "英语": return "english"
        case "ja", "jp", "japanese", "日语": return "japanese"
        case "ko", "kr", "korean", "韩语": return "korean"
        case "fr", "french", "法语": return "french"
        case "de", "german", "德语": return "german"
        case "es", "spanish", "西班牙语": return "spanish"
        case "pt", "portuguese", "葡萄牙语": return "portuguese"
        case "ru", "russian", "俄语": return "russian"
        case "it", "italian", "意大利语": return "italian"
        case "ar", "arabic", "阿拉伯语": return "arabic"
        case "tr", "turkish", "土耳其语": return "turkish"
        case "th", "thai", "泰语": return "thai"
        case "vi", "vietnamese", "越南语": return "vietnamese"
        case "ms", "malay", "马来语": return "malay"
        case "id", "indonesian", "印尼语": return "indonesian"
        case "tl", "fil", "filipino", "tagalog", "菲律宾语": return "filipino"
        case "hi", "hindi", "印地语": return "hindi"
        case "pl", "polish", "波兰语": return "polish"
        case "cs", "czech", "捷克语": return "czech"
        case "nl", "dutch", "荷兰语": return "dutch"
        case "uk", "ukrainian", "乌克兰语": return "ukrainian"
        case "fa", "persian", "farsi", "波斯语": return "persian"
        case "he", "iw", "hebrew", "希伯来语": return "hebrew"
        case "km", "khmer", "高棉语": return "khmer"
        case "my", "burmese", "缅甸语": return "burmese"
        case "bn", "bengali", "孟加拉语": return "bengali"
        case "ta", "tamil", "泰米尔语": return "tamil"
        case "te", "telugu", "泰卢固语": return "telugu"
        case "mr", "marathi", "马拉地语": return "marathi"
        case "ur", "urdu", "乌尔都语": return "urdu"
        case "gu", "gujarati", "古吉拉特语": return "gujarati"
        default: return key
        }
    }

    func matches(detectedLanguage: String, text: String) -> Bool {
        guard let targetCanonical = canonicalSourceName else { return false }
        if let detected = Self.canonicalLanguage(detectedLanguage) {
            return detected == targetCanonical
        }
        return self == .simplifiedChinese && text.isMostlyChinese
    }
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

enum OverlayFontOption: String, CaseIterable, Identifiable, Codable {
    case system = "system"
    case hiragino = "hiragino"
    case yuanti = "yuanti"
    case lantinghei = "lantinghei"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .system: return "苹方（系统默认）"
        case .hiragino: return "冬青黑体"
        case .yuanti: return "圆体"
        case .lantinghei: return "兰亭黑"
        }
    }

    var postScriptName: String? {
        switch self {
        case .system: return nil
        case .hiragino: return "HiraginoSansGB-W3"
        case .yuanti: return "STYuanti-SC-Regular"
        case .lantinghei: return "FZLTZHK--GBK1-0"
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

struct CustomHotkey: Codable, Equatable {
    let keyCode: UInt16
    let isModifierOnly: Bool
    let modifierMask: UInt
    let displayName: String

    static let rightOption = CustomHotkey(keyCode: 61, isModifierOnly: true, modifierMask: 0x0000_0040, displayName: "右 Option (⌥)")
    static let rightCommand = CustomHotkey(keyCode: 54, isModifierOnly: true, modifierMask: 0x0000_0010, displayName: "右 Command (⌘)")
    static let optionSpace = CustomHotkey(keyCode: 49, isModifierOnly: false, modifierMask: 1 << 19, displayName: "Option + Space")
}

enum DesktopDictationHotkey: String, CaseIterable, Identifiable, Codable {
    case rightOption = "right_option"
    case rightCommand = "right_command"
    case optionSpace = "option_space"
    case custom = "custom"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .rightOption: return "按住右 Option (⌥)"
        case .rightCommand: return "按住右 Command (⌘)"
        case .optionSpace: return "按住 Option + Space"
        case .custom: return "自定义热键"
        }
    }

    var presetHotkey: CustomHotkey? {
        switch self {
        case .rightOption: return .rightOption
        case .rightCommand: return .rightCommand
        case .optionSpace: return .optionSpace
        case .custom: return nil
        }
    }
}

enum ModelDownloadSource: String, CaseIterable, Identifiable, Codable {
    case official = "official"
    case hfMirror = "hf-mirror"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .official: return "官方源（Hugging Face）"
        case .hfMirror: return "国内镜像（hf-mirror.com）"
        }
    }

    var endpoint: String? {
        switch self {
        case .official: return nil
        case .hfMirror: return "https://hf-mirror.com"
        }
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
