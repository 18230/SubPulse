import Foundation
import CoreGraphics
import SwiftUI

@MainActor
final class SettingsStore: ObservableObject {
    private let defaults: UserDefaults
    private let keyStore: TranslationKeyStore
    @Published private(set) var apiKeyWarning: String?

    @Published var smartVAD: Bool {
        didSet { defaults.set(smartVAD, forKey: "smartVAD") }
    }
    @Published var glossary: String {
        didSet { defaults.set(glossary, forKey: "glossary") }
    }
    @Published var selectedModel: ASRModelOption {
        didSet { save(selectedModel.rawValue, for: .model) }
    }

    @Published var selectedMTModel: MTModelOption {
        didSet { save(selectedMTModel.rawValue, for: .mtModel) }
    }

    @Published var sourceLanguage: SourceLanguageOption {
        didSet { save(sourceLanguage.rawValue, for: .sourceLang) }
    }

    @Published var targetLanguage: TargetLanguageOption {
        didSet { save(targetLanguage.rawValue, for: .targetLang) }
    }

    @Published var formatDictationNumbers: Bool {
        didSet { save(formatDictationNumbers, for: .formatDictationNumbers) }
    }

    @Published var cleanDictationFillers: Bool {
        didSet { save(cleanDictationFillers, for: .cleanDictationFillers) }
    }

    @Published var dictationPunctuation: DictationPunctuation {
        didSet { save(dictationPunctuation.rawValue, for: .dictationPunctuation) }
    }

    @Published var duckVolumeWhileDictating: Bool {
        didSet { save(duckVolumeWhileDictating, for: .duckVolumeWhileDictating) }
    }

    @Published var translateSyncedClipboard: Bool {
        didSet { save(translateSyncedClipboard, for: .translateSyncedClipboard) }
    }

    @Published var latencyMode: LatencyMode {
        didSet { save(latencyMode.rawValue, for: .latencyMode) }
    }

    @Published var audioSource: AudioSourceOption {
        didSet { save(audioSource.rawValue, for: .audioSource) }
    }

    @Published var translationBackend: TranslationBackend {
        didSet { save(translationBackend.rawValue, for: .translationBackend) }
    }

    @Published var apiBaseURL: String {
        didSet { save(apiBaseURL, for: .apiBaseURL) }
    }

    @Published var apiKey: String {
        didSet {
            guard apiKey != oldValue || apiKeyWarning != nil else { return }
            do {
                try keyStore.write(apiKey)
                defaults.removeObject(forKey: "apiKey")
                apiKeyWarning = nil
            } catch {
                apiKeyWarning = "钥匙串更新失败，本次更改仅在当前会话生效。"
            }
        }
    }

    @Published var apiModel: String {
        didSet { save(apiModel, for: .apiModel) }
    }

    @Published var showOriginalLine: Bool {
        didSet { save(showOriginalLine, for: .showOriginalLine) }
    }

    @Published var clickThrough: Bool {
        didSet { save(clickThrough, for: .clickThrough) }
    }

    @Published var overlayFont: OverlayFontOption {
        didSet { save(overlayFont.rawValue, for: .overlayFont) }
    }

    @Published var overlayFontSize: Double {
        didSet { save(overlayFontSize, for: .overlayFontSize) }
    }

    @Published var overlayOpacity: Double {
        didSet { save(overlayOpacity, for: .overlayOpacity) }
    }

    @Published var overlayWidth: Double {
        didSet { save(overlayWidth, for: .overlayWidth) }
    }

    @Published var overlayOriginX: Double? {
        didSet {
            if let v = overlayOriginX {
                defaults.set(v, forKey: Key.overlayOriginX.rawValue)
            } else {
                defaults.removeObject(forKey: Key.overlayOriginX.rawValue)
            }
        }
    }

    @Published var overlayOriginY: Double? {
        didSet {
            if let v = overlayOriginY {
                defaults.set(v, forKey: Key.overlayOriginY.rawValue)
            } else {
                defaults.removeObject(forKey: Key.overlayOriginY.rawValue)
            }
        }
    }

    @Published var allowVoiceInput: Bool {
        didSet { save(allowVoiceInput, for: .allowVoiceInput) }
    }

    @Published var lastMobileHost: String {
        didSet { save(lastMobileHost, for: .lastMobileHost) }
    }

    @Published var autoStartMobile: Bool {
        didSet { save(autoStartMobile, for: .autoStartMobile) }
    }

    @Published var modelDownloadSource: ModelDownloadSource {
        didSet { save(modelDownloadSource.rawValue, for: .modelDownloadSource) }
    }

    @Published var desktopDictationEnabled: Bool {
        didSet { save(desktopDictationEnabled, for: .desktopDictationEnabled) }
    }

    @Published var desktopDictationHotkey: DesktopDictationHotkey {
        didSet { save(desktopDictationHotkey.rawValue, for: .desktopDictationHotkey) }
    }

    @Published var customDesktopHotkey: CustomHotkey? {
        didSet {
            if let customDesktopHotkey, let data = try? JSONEncoder().encode(customDesktopHotkey) {
                defaults.set(data, forKey: Key.customDesktopHotkey.rawValue)
            } else {
                defaults.removeObject(forKey: Key.customDesktopHotkey.rawValue)
            }
        }
    }

    var activeDesktopHotkey: CustomHotkey {
        desktopDictationHotkey == .custom ? (customDesktopHotkey ?? .rightOption) : (desktopDictationHotkey.presetHotkey ?? .rightOption)
    }

    @Published var translateVoiceInput: Bool {
        didSet { save(translateVoiceInput, for: .translateVoiceInput) }
    }

    @Published var isOverlayVisible: Bool = true

    private enum Key: String {
        case model, mtModel, sourceLang, targetLang, latencyMode, audioSource
        case formatDictationNumbers, cleanDictationFillers
        case duckVolumeWhileDictating, dictationPunctuation
        case translateSyncedClipboard
        case translationBackend, apiBaseURL, apiModel
        case showOriginalLine, clickThrough
        case allowVoiceInput, lastMobileHost, autoStartMobile, modelDownloadSource
        case desktopDictationEnabled, desktopDictationHotkey, customDesktopHotkey, translateVoiceInput
        case overlayFont, overlayFontSize, overlayOpacity, overlayWidth
        case overlayOriginX, overlayOriginY
    }

    init(defaults: UserDefaults = .standard, keyStore: TranslationKeyStore = .appStore()) {
        self.defaults = defaults
        self.keyStore = keyStore
        self.smartVAD = defaults.object(forKey: "smartVAD") as? Bool ?? true
        self.glossary = defaults.string(forKey: "glossary") ?? ""
        self.allowVoiceInput = defaults.object(forKey: Key.allowVoiceInput.rawValue) as? Bool ?? true
        self.lastMobileHost = defaults.string(forKey: Key.lastMobileHost.rawValue) ?? ""
        self.autoStartMobile = defaults.object(forKey: Key.autoStartMobile.rawValue) as? Bool ?? true
        self.modelDownloadSource = ModelDownloadSource(rawValue: defaults.string(forKey: Key.modelDownloadSource.rawValue) ?? "") ?? .official
        self.desktopDictationEnabled = defaults.object(forKey: Key.desktopDictationEnabled.rawValue) as? Bool ?? false
        self.desktopDictationHotkey = DesktopDictationHotkey(rawValue: defaults.string(forKey: Key.desktopDictationHotkey.rawValue) ?? "") ?? .rightOption
        if let data = defaults.data(forKey: Key.customDesktopHotkey.rawValue),
           let decoded = try? JSONDecoder().decode(CustomHotkey.self, from: data) {
            self.customDesktopHotkey = decoded
        } else {
            self.customDesktopHotkey = nil
        }
        self.translateVoiceInput = defaults.object(forKey: Key.translateVoiceInput.rawValue) as? Bool ?? false
        self.selectedModel = ASRModelOption(rawValue: defaults.string(forKey: Key.model.rawValue) ?? "") ?? .qwen06b4bit
        self.selectedMTModel = MTModelOption(rawValue: defaults.string(forKey: Key.mtModel.rawValue) ?? "") ?? .hymt2_18b_4bit
        self.sourceLanguage = SourceLanguageOption(rawValue: defaults.string(forKey: Key.sourceLang.rawValue) ?? "") ?? .auto
        self.targetLanguage = TargetLanguageOption(rawValue: defaults.string(forKey: Key.targetLang.rawValue) ?? "") ?? .simplifiedChinese
        self.formatDictationNumbers = defaults.object(forKey: Key.formatDictationNumbers.rawValue) as? Bool ?? true
        self.cleanDictationFillers = defaults.object(forKey: Key.cleanDictationFillers.rawValue) as? Bool ?? false
        self.dictationPunctuation = DictationPunctuation(rawValue: defaults.string(forKey: Key.dictationPunctuation.rawValue) ?? "") ?? .concise
        self.duckVolumeWhileDictating = defaults.object(forKey: Key.duckVolumeWhileDictating.rawValue) as? Bool ?? true
        self.translateSyncedClipboard = defaults.object(forKey: Key.translateSyncedClipboard.rawValue) as? Bool ?? false
        self.latencyMode = LatencyMode(rawValue: defaults.string(forKey: Key.latencyMode.rawValue) ?? "") ?? .lowLatency
        self.audioSource = AudioSourceOption(rawValue: defaults.string(forKey: Key.audioSource.rawValue) ?? "") ?? .systemAudio
        self.translationBackend = TranslationBackend(rawValue: defaults.string(forKey: Key.translationBackend.rawValue) ?? "") ?? .localHyMT
        self.apiBaseURL = defaults.string(forKey: Key.apiBaseURL.rawValue) ?? "https://api.siliconflow.cn/v1"
        let credential = keyStore.restore(from: defaults)
        self.apiKey = credential.key
        self.apiKeyWarning = credential.warning
        self.apiModel = defaults.string(forKey: Key.apiModel.rawValue) ?? "Qwen/Qwen2.5-7B-Instruct"
        self.showOriginalLine = defaults.object(forKey: Key.showOriginalLine.rawValue) as? Bool ?? true
        self.clickThrough = defaults.object(forKey: Key.clickThrough.rawValue) as? Bool ?? false
        self.overlayFont = OverlayFontOption(rawValue: defaults.string(forKey: Key.overlayFont.rawValue) ?? "") ?? .system
        self.overlayFontSize = defaults.object(forKey: Key.overlayFontSize.rawValue) as? Double ?? 14
        self.overlayOpacity = defaults.object(forKey: Key.overlayOpacity.rawValue) as? Double ?? 0.72
        self.overlayWidth = defaults.object(forKey: Key.overlayWidth.rawValue) as? Double ?? 760
        self.overlayOriginX = defaults.object(forKey: Key.overlayOriginX.rawValue) as? Double
        self.overlayOriginY = defaults.object(forKey: Key.overlayOriginY.rawValue) as? Double
    }

    private func save(_ value: Any, for key: Key) {
        defaults.set(value, forKey: key.rawValue)
    }

    // Installed apps use only bundle-relative paths, including when moved or renamed.
    private var runtimeURL: URL {
        #if PIPELINE_TESTS
        if let path = ProcessInfo.processInfo.environment["SUBPULSE_TEST_RUNTIME"] {
            return URL(fileURLWithPath: path)
        }
        #endif
        if Bundle.main.bundleURL.pathExtension == "app" {
            return Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/Runtime")
        }
        return URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("engine")
    }

    var pythonExecutableURL: URL {
        if runtimeURL.lastPathComponent == "engine" {
            return runtimeURL.appendingPathComponent(".venv/bin/python")
        }
        return runtimeURL.appendingPathComponent("bin/python3.13")
    }

    var workerScriptURL: URL { runtimeURL.appendingPathComponent("asr_worker.py") }
}
