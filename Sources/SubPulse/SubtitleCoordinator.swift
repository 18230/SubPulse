import Foundation
import Combine
import AppKit
import AVFoundation

@MainActor
final class SubtitleCoordinator: ObservableObject {
    @Published private(set) var status: EngineStatus = .idle
    @Published private(set) var isListening: Bool = false
    @Published private(set) var finalLine: SubtitleEntry?
    @Published private(set) var draftLine: SubtitleEntry?
    @Published private(set) var history: [SubtitleEntry] = []
    @Published private(set) var warningMessage: String?
    @Published private(set) var lastLatencyMs: Int = 0
    @Published private(set) var lastMTLatencyMs: Int = 0
    @Published private(set) var lastRTF: Double = 0
    @Published private(set) var audioLevel: Float = 0
    @Published private(set) var isSpeechActive: Bool = false
    @Published private(set) var statusLogLines: [String] = []

    @Published private(set) var cacheItems: [ModelCacheItem] = []
    @Published private(set) var cacheBusy = false
    @Published private(set) var cacheError: String?
    @Published private(set) var loadingMessage: String?

    @Published private(set) var downloadingID: String?
    @Published private(set) var downloadBytes: Int64 = 0
    @Published private(set) var downloadTotal: Int64 = 0
    @Published private(set) var preparingModels = false
    private var downloader: ModelDownload?

    var requiredModels: [String] {
        [settings.selectedModel.rawValue] + (settings.translationBackend == .localHyMT ? [settings.selectedMTModel.rawValue] : [])
    }

    var missingRequiredModelNames: [String] {
        guard !cacheItems.isEmpty else { return [] }
        return requiredModels
            .filter { id in !cacheItems.contains(where: { $0.id == id && $0.ready }) }
            .map { $0.components(separatedBy: "/").last ?? $0 }
    }

    var modelControlsLocked: Bool { preparingModels || starting || demoRunning || isListening }

    func selectModel(_ id: String) {
        if let asr = ASRModelOption(rawValue: id) {
            settings.selectedModel = asr
        } else if let mt = MTModelOption(rawValue: id) {
            settings.selectedMTModel = mt
            settings.translationBackend = .localHyMT
        }
    }

    func downloadModels(selecting id: String? = nil) {
        guard !modelControlsLocked else { return }
        Task {
            do {
                try await prepareModels(id.map { [$0] } ?? requiredModels)
                if let id { selectModel(id) }
                status = .idle
                syncMobileModel()
            } catch {
                status = .idle
                cacheError = error is CancellationError ? "已取消下载，可重新下载。" : error.localizedDescription
            }
        }
    }

    func cancelDownload() { downloader?.cancel() }

    private func ensureModelsCached(_ ids: [String], revealSettings: Bool = true) async throws {
        try await readInventory()
        let missing = ids.filter { id in !cacheItems.contains(where: { $0.id == id && $0.ready }) }
        guard missing.isEmpty else {
            let names = missing.map { $0.components(separatedBy: "/").last ?? $0 }.joined(separator: "、")
            let msg = "缺少本地模型（\(names)），请在「模型管理」中手动下载。"
            cacheError = msg
            selectedSettingsTab = 0
            if revealSettings { onMissingModels?() }
            throw NSError(domain: "SubPulse.Cache", code: 2, userInfo: [
                NSLocalizedDescriptionKey: msg
            ])
        }
    }

    func openModelsDirectory() {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/SubPulse/Models", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(dir)
    }

    private func prepareModels(_ ids: [String]) async throws {
        guard !preparingModels else { throw CancellationError() }
        preparingModels = true
        defer { preparingModels = false; downloader = nil; downloadingID = nil }
        try await readInventory()
        for id in ids where !cacheItems.contains(where: { $0.id == id && $0.ready }) {
            let job = ModelDownload()
            downloader = job
            downloadingID = id
            downloadBytes = 0
            downloadTotal = 0
            let name = id.components(separatedBy: "/").last ?? id
            status = .loadingModel("正在下载 \(name)…")
            do {
                try await job.run(model: id, settings: settings) { [weak self] bytes, total in
                    self?.downloadBytes = bytes
                    self?.downloadTotal = total
                }
                try await readInventory()
                guard cacheItems.contains(where: { $0.id == id && $0.ready }) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
            } catch {
                cacheError = error is CancellationError ? "已取消下载" : error.localizedDescription
                throw error
            }
        }
    }

    private func readInventory() async throws {
        if !cacheBusy { refreshCache() }
        for _ in 0..<600 {
            if !cacheBusy { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        if cacheBusy || cacheError != nil {
            throw NSError(domain: "SubPulse.Cache", code: 1, userInfo: [
                NSLocalizedDescriptionKey: cacheError ?? "本地模型检查超时，请重试。"
            ])
        }
    }

    func protects(_ id: String) -> Bool {
        id == settings.selectedModel.rawValue || id == settings.selectedMTModel.rawValue ||
        id == currentLoadedModelId || id == currentLoadedMTModelId
    }

    func refreshCache(removing id: String? = nil) {
        guard !cacheBusy else { return }
        if let id, protects(id) { cacheError = "不能删除已选或已加载的模型"; return }
        do {
            try ensureBridgeReady()
            cacheBusy = true
            cacheError = nil
            asrBridge?.requestCache(selected: [settings.selectedModel.rawValue, settings.selectedMTModel.rawValue], remove: id)
        } catch { cacheError = error.localizedDescription }
    }

    let settings: SettingsStore
    let audioService = AudioCaptureService()
    let translationService = TranslationService()
    private var asrBridge: ASRBridge?

    private var detector: VoiceDetector?
    private var segmenter = SpeechSegmenter()
    private var queue = SpeechQueue()
    private var sequence = 0
    private var session = 0
    private var timelineBase = 0.0
    @Published private(set) var starting = false
    @Published private(set) var demoRunning = false
    private var draftCost = 0.0
    private var draftID: Int?
    private var latestDraft = 0
    private var translating: ASRTranscriptionOutput?
    private var cachedMT: (id: Int, text: String, context: String, targetLang: String, model: String, value: String)?
    private var cachedAPI: (id: Int, text: String, context: [String], targetLang: String, model: String, endpoint: String, value: String)?
    private var apiTasks: [Int: Task<Void, Never>] = [:]
    private let logQueue = DispatchQueue(label: "com.subpulse.logs", qos: .utility)

    private var levelCancellable: AnyCancellable?
    private var targetLangCancellable: AnyCancellable?
    private var mobileModelCancellable: AnyCancellable?
    private var translateVoiceCancellable: AnyCancellable?
    private var hotkeyCancellable: AnyCancellable?
    private let hotkeyMonitor = GlobalHotkeyMonitor()
    private var currentLoadedModelId: String?
    private var currentLoadedMTModelId: String?
    private var pendingMobileMTModel: String?
    private var desktopDictating = false
    private var desktopDictationPreparing = false
    private var desktopPausedForDictation = false
    private var phonePausedForDictation = false
    private var desktopAudioStoppedForDictation = false
    private var desktopNoticeTask: Task<Void, Never>?
    @Published private(set) var desktopDictationNotice: String?
    private var anyDictating: Bool { desktopDictating || isDictating }

    private var maintenance: AnyCancellable?
    private var idleSince: Date?
    private var boundHost: String?

    var connectionSummary: String {
        guard mobileMode else { return "手机服务未开启" }
        return (mobile?.lanReady == true ? "局域网已监听" : "局域网启动中") +
            (mobile?.webReady == true ? " · 网页进程运行中" : " · 网页进程未就绪") +
            (mobileOnline ? " · 音频已连接" : "")
    }

    var memorySummary: String {
        func resident(_ pid: Int32?) -> String {
            guard let pid else { return "—" }
            var info = proc_taskinfo()
            let size = Int32(MemoryLayout<proc_taskinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, size) == size else { return "—" }
            return ByteCountFormatter.string(fromByteCount: Int64(info.pti_resident_size), countStyle: .memory)
        }
        return "主程序 " + resident(getpid()) + " · 引擎 " + resident(asrBridge?.workerPID)
    }

    #if PIPELINE_TESTS
    func testMaintenance(at now: Date, resident: Bool = false) -> Bool {
        maintainServices(now: now, keepResident: resident)
        return asrBridge != nil && currentLoadedModelId != nil
    }
    #endif

    private func maintainServices(now: Date, keepResident: Bool = UserDefaults.standard.bool(forKey: "keepModelsResident")) {
        if mobileReady, let host = boundHost, !mobileOnline, !desktopDictating, !starting,
           pendingClipTranslations.isEmpty, !MobileBridge.addresses.contains(host) {
            refreshAddresses()
            if !mobileHost.isEmpty {
                stopMobile()
                startMobile(autoLaunched: true)
            }
        }
        // A listening mobile server promises immediate capture and needs its models.
        guard currentLoadedModelId != nil || currentLoadedMTModelId != nil,
              !keepResident,
              !modelControlsLocked, !mobileMode, !desktopDictating, !desktopDictationPreparing,
              !cacheBusy, loadingMessage == nil, queue.active == nil, !queue.hasFinal,
              translating == nil, apiTasks.isEmpty, pendingClipTranslations.isEmpty else {
            idleSince = nil
            return
        }
        guard let since = idleSince else { idleSince = now; return }
        guard now.timeIntervalSince(since) >= 600 else { return }
        idleSince = nil
        asrBridge?.stop()
        asrBridge = nil
        currentLoadedModelId = nil
        currentLoadedMTModelId = nil
        status = .idle
        appendLog("空闲 10 分钟，已释放本地模型")
    }

    init(settings: SettingsStore, voiceInput: VoiceInput? = nil, audioDucker: AudioDucker? = nil, clipboardTracker: ClipboardTracker? = nil) {
        self.voiceInput = voiceInput ?? VoiceInput()
        self.audioDucker = audioDucker ?? AudioDucker()
        self.clipboardTracker = clipboardTracker ?? ClipboardTracker()
        self.settings = settings
        maintenance = Timer.publish(every: 10, tolerance: 2, on: .main, in: .common)
            .autoconnect().sink { [weak self] now in self?.maintainServices(now: now) }
        self.voiceInput.onInternalBoardWrite = { [weak self] changeCount in
            self?.clipboardTracker.markInternalWrite(changeCount)
        }
        self.clipboardTracker.onUserCopy = { [weak self] item in
            self?.handleUserCopyForSync(item)
        }
        self.allowVoiceInput = settings.allowVoiceInput
        let addresses = MobileBridge.addresses
        self.mobileAddresses = addresses
        if addresses.contains(settings.lastMobileHost) {
            self.mobileHost = settings.lastMobileHost
        } else {
            self.mobileHost = addresses.first ?? ""
        }
        self.levelCancellable = audioService.$inputLevel
            .receive(on: DispatchQueue.main)
            .sink { [weak self] val in
                self?.audioLevel = val
            }
        self.targetLangCancellable = settings.$targetLanguage
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] lang in
                self?.mobile?.sendTargetLabel(lang.shortBadge)
            }
        self.mobileModelCancellable = settings.$selectedMTModel
            .combineLatest(settings.$translationBackend)
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.syncMobileModel() }
        self.translateVoiceCancellable = settings.$translateVoiceInput
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] enabled in
                self?.mobile?.sendTranslateEnabled(enabled)
            }
        self.hotkeyMonitor.onPress = { [weak self] in self?.startDesktopDictation() }
        self.hotkeyMonitor.onRelease = { [weak self] in self?.finishDesktopDictation() }
        self.hotkeyMonitor.onCancel = { [weak self] in self?.cancelDesktopDictation() }
        self.hotkeyMonitor.update(enabled: settings.desktopDictationEnabled, hotkey: settings.activeDesktopHotkey)
        self.hotkeyCancellable = settings.$desktopDictationEnabled
            .combineLatest(settings.$desktopDictationHotkey, settings.$customDesktopHotkey)
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] enabled, _, _ in
                guard let self else { return }
                self.hotkeyMonitor.update(enabled: enabled, hotkey: self.settings.activeDesktopHotkey)
            }

        audioService.onPCMChunk = { [weak self] chunk in
            self?.handleIncomingPCM(chunk)
        }
        audioService.onLog = { [weak self] msg in
            self?.appendLog(msg)
        }
        audioService.onError = { [weak self] msg in
            guard let self else { return }
            self.starting = false
            self.resetPipeline()
            self.appendLog("音频流错误: \(msg)")
            self.warningMessage = msg
            self.isListening = false
            self.status = .error(msg)
        }
    }

    @Published private(set) var mobileMode = false
    @Published private(set) var mobileOnline = false
    @Published var selectedSettingsTab = 0
    @Published private(set) var mobileReady = false
    @Published private(set) var webDiscoveryName = ""
    @Published private(set) var pendingDevices: [MobileBridge.Device] = []
    @Published private(set) var trustedDevices: [MobileBridge.Device] = []
    var onDeviceRequest: (() -> Void)?
    var onMissingModels: (() -> Void)?

    func decideDevice(_ device: MobileBridge.Device, action: String) {
        mobile?.decide(device, action: action)
    }

    @Published var mobileHost = "" {
        didSet {
            if !mobileHost.isEmpty && settings.lastMobileHost != mobileHost {
                settings.lastMobileHost = mobileHost
            }
        }
    }
    @Published var mobileAddresses = MobileBridge.addresses
    @Published private(set) var mobileMessage = ""
    @Published private(set) var mobilePeerIP = ""
    @Published private(set) var mobileSource: MobileBridge.Mode?
    @Published var allowVoiceInput = false {
        didSet {
            settings.allowVoiceInput = allowVoiceInput
            mobile?.allowInput(allowVoiceInput)
            if !allowVoiceInput { clipboardTracker.retainSnapshots(for: []) }
            if !allowVoiceInput && isDictating {
                audioDucker.restore()
                resetPipeline()
            }
        }
    }
    var isDictating: Bool { mobileSource == .dictation }
    @Published private(set) var lastInputDetail = ""
    private let voiceInput: VoiceInput
    private let audioDucker: AudioDucker
    private let clipboardTracker: ClipboardTracker
    private enum ComboKind { case text, image }
    private var pendingClipboard: ClipboardTracker.Item?
    private var comboKindThisSession: ComboKind?
    private enum ClipTranslateTarget { case toPhone, toMac }
    private var nextClipTranslateSeq = -1
    private var pendingClipTranslations: [Int: (id: Int64, text: String, target: ClipTranslateTarget, receipt: MobileBridge.Receipt?)] = [:]
    private var finishingInput = false
    private var correctingInput = false
    private var requestReturn = false
    private var requestClipboard = false
    private var requestTranslate = false
    private var returnTask: Task<Void, Never>?
    private var dictation = DictationBuffer()
    private var detectorDrain: Task<Void, Never>?
    private var stagedSpeech = ""
    private var returnText = ""
    private var stagedOriginal = ""
    private var stagedID = 0
    private var inputOverloaded = false
    private var integrity = DictationIntegrity()

    private func discardStagedInput() {
        asrBridge?.cancelCorrection()
        correctingInput = false
        detectorDrain?.cancel()
        detectorDrain = nil
        dictation = DictationBuffer()
        requestReturn = false
        requestClipboard = false
        pendingClipboard = nil
        requestTranslate = false
        returnTask?.cancel()
        returnTask = nil
        stagedSpeech = ""
        returnText = ""
        stagedOriginal = ""
        stagedID = 0
        inputOverloaded = false
        integrity = DictationIntegrity()
        finishingInput = false
    }

    private enum StreamOwner {
        case desktop
        case phoneCaption
        case phoneDictation
        var isPhone: Bool { self != .desktop }
    }

    private struct DesktopSnapshot {
        let queue: SpeechQueue
        let segmenter: SpeechSegmenter
        let draftLine: SubtitleEntry?
        let draftID: Int?
        let cachedMT: (id: Int, text: String, context: String, targetLang: String, model: String, value: String)?
        let cachedAPI: (id: Int, text: String, context: [String], targetLang: String, model: String, endpoint: String, value: String)?
    }

    private var seqOwner: [Int: StreamOwner] = [:]
    private var activeDesktopState: DesktopSnapshot?
    private var lastDictatedText = ""
    private var inputCounts = (inserted: 0, copied: 0, protected: 0, failed: 0)
    private var mobile: MobileBridge?
    private var mobileSeenExpiry: Task<Void, Never>?
    @Published private(set) var mobileLine: SubtitleEntry?
    @Published private(set) var pinnedLine: SubtitleEntry?
    private var mobileExpiry: Task<Void, Never>?
    private var mobileLineIsDictation = false
    @Published private(set) var mobileLineIsImage = false

    // Desktop and phone share the overlay bar, while phone audio stays out of Mac history/export.
    var overlayLine: SubtitleEntry? {
        if let pinnedLine { return pinnedLine }
        if mobileOnline {
            return isDictating ? mobileLine : (draftLine ?? finalLine)
        }
        if let mobileLine, !isListening {
            return mobileLineIsDictation ? mobileLine : nil
        }
        return draftLine ?? finalLine
    }

    var isLiveOverlayLine: Bool {
        guard pinnedLine == nil, desktopDictationNotice == nil else { return false }
        if mobileOnline { return !isDictating && (draftLine != nil || finalLine != nil) }
        if mobileLine != nil && !isListening { return false }
        return draftLine != nil || finalLine != nil
    }

    var previousOverlaySubtitleText: String? {
        guard isLiveOverlayLine else { return nil }
        let currentText = (draftLine ?? finalLine)?.translatedText
        let prevEntry: SubtitleEntry? = (draftLine != nil) ? finalLine : history.dropLast().last
        guard let prev = prevEntry?.translatedText.trimmingCharacters(in: .whitespacesAndNewlines),
              !prev.isEmpty, prev != currentText else { return nil }
        return prev
    }

    func setOverlayVisible(_ visible: Bool) {
        settings.isOverlayVisible = visible
    }

    func pinOverlay(text: String, original: String = "") {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        pinnedLine = SubtitleEntry(
            id: UUID(), timestamp: Date(),
            startOffsetSec: 0, endOffsetSec: 0,
            originalText: original, translatedText: trimmed,
            detectedLanguage: "", isFinal: true, latencyMs: 0
        )
        settings.isOverlayVisible = true
    }

    func unpinOverlay() {
        pinnedLine = nil
    }

    var isOverlayImageLine: Bool {
        pinnedLine == nil && mobileLineIsImage && mobileLine != nil
    }

    func copyOverlayText(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(trimmed, forType: .string)
        clipboardTracker.markInternalWrite(board.changeCount)
    }

    private func showClipboardOnOverlay(text: String, original: String = "", isImage: Bool = false) {
        guard !anyDictating, pinnedLine == nil else { return }
        mobileExpiry?.cancel()
        mobileExpiry = nil
        mobileLineIsDictation = true
        mobileLineIsImage = isImage
        let display = isImage ? "图片" : text
        mobileLine = SubtitleEntry(
            id: UUID(), timestamp: Date(),
            startOffsetSec: timelineBase, endOffsetSec: timelineBase,
            originalText: isImage ? "" : (original.isEmpty ? display : original),
            translatedText: display,
            detectedLanguage: "", isFinal: true, latencyMs: 0
        )
    }

    private func clearMobileLine() {
        mobileExpiry?.cancel()
        mobileExpiry = nil
        mobileLine = nil
        mobileLineIsDictation = false
        mobileLineIsImage = false
    }

    private func publishMobile(_ entry: SubtitleEntry, id: Int, sendToPhone: Bool = true) {
        guard desktopDictating || mobileOnline else { return }
        if !desktopDictating && sendToPhone { mobile?.send(entry, id: id) }
        mobileExpiry?.cancel()
        mobileExpiry = nil
        mobileLineIsDictation = anyDictating
        mobileLineIsImage = false
        mobileLine = entry
    }

    func refreshAddresses() {
        mobileAddresses = MobileBridge.addresses
        if !mobileAddresses.contains(mobileHost) { mobileHost = mobileAddresses.first ?? "" }
    }

    func autoStartMobileIfConfigured() {
        guard settings.autoStartMobile, !mobileMode, !modelControlsLocked else { return }
        refreshAddresses()
        guard !mobileHost.isEmpty, settings.translationBackend != .openAICompatible else { return }
        appendLog("启动时自动开启手机服务 (\(mobileHost))")
        startMobile(autoLaunched: true)
    }

    private func resetMobileSeenExpiry() {
        mobileSeenExpiry?.cancel()
        mobileSeenExpiry = Task { [weak self] in
            // Expire after 10s (2x the phone's 5s foreground heartbeat).
            do { try await Task.sleep(for: .milliseconds(10000)) }
            catch { return }
            guard let self, self.mobileMode, !self.mobileOnline else { return }
            self.mobilePeerIP = ""
            self.mobileMessage = "服务已开启，等待手机"
        }
    }

    func startMobile(reset: Bool = false, autoLaunched: Bool = false) {
        idleSince = nil
        guard !preparingModels, !starting, !demoRunning, !mobileMode, !mobileHost.isEmpty else { return }
        guard settings.translationBackend != .openAICompatible else {
            mobileMessage = "手机音频只在本机处理，请在「翻译与术语」选择本地翻译或仅转写。"
            return
        }
        starting = true
        mobileMode = true
        warningMessage = nil
        mobileMessage = "正在检查本地模型…"
        if !isListening { status = .starting }
        let token = session
        Task { [self] in
            defer { if token == session { starting = false } }
            do {
                try await ensureModelsCached(requiredModels, revealSettings: !autoLaunched)
                guard token == session, mobileMode else { return }
                reloadModelIfNeeded()
                reloadMTModelIfNeeded()
                for _ in 0..<600 {
                    guard token == session, mobileMode else { return }
                    if modelsReady { break }
                    if case .error(let message) = status { stopMobile(message); return }
                    try await Task.sleep(for: .milliseconds(100))
                }
                guard token == session, mobileMode else { return }
                guard modelsReady else { stopMobile("模型加载超时"); return }
                if settings.translationBackend == .localHyMT { asrBridge?.prepareDictation() }
                let server = MobileBridge()
                mobile = server
                server.onDiscoveryName = { [weak self] name in self?.webDiscoveryName = name }
                server.onDevices = { [weak self] requests, trusted in
                    guard let self else { return }
                    let showRequest = self.pendingDevices.isEmpty && !requests.isEmpty
                    self.pendingDevices = requests
                    self.trustedDevices = trusted
                    self.clipboardTracker.retainSnapshots(for: Set(trusted.map(\.id)))
                    if showRequest {
                        self.selectedSettingsTab = 1
                        self.onDeviceRequest?()
                    }
                }
                server.onRecovering = { [weak self] delay in
                    self?.mobileMessage = "局域网服务已退出，\(delay) 秒后自动重试"
                }
                server.onReady = { [weak self] in
                    guard let self else { return }
                    if !self.mobileReady { self.clipboardTracker.start() }
                    self.mobile?.sendTargetLabel(self.settings.targetLanguage.shortBadge)
                    self.mobile?.sendTranslateEnabled(self.settings.translateVoiceInput)
                    self.mobile?.allowInput(self.allowVoiceInput)
                    self.mobileReady = true
                    self.mobileMessage = self.mobilePeerIP.isEmpty ? "服务已开启，等待手机" : "手机已连接（\(self.mobilePeerIP)）"
                    self.starting = false
                    if !self.isListening { self.status = .ready(self.currentLoadedModelId.map { self.shortModelName($0) } ?? "就绪") }
                }
                server.onSeen = { [weak self] peer in
                    guard let self else { return }
                    self.mobilePeerIP = peer
                    if !self.mobileOnline {
                        self.mobileMessage = peer.isEmpty ? "手机已连接 · 待开始" : "手机已连接（\(peer)）"
                    }
                    self.resetMobileSeenExpiry()
                }
                server.onConnection = { [weak self] source in
                    guard let self else { return }
                    let keepPreview = self.isDictating && !self.lastDictatedText.isEmpty
                    let connected = source != nil
                    self.mobileOnline = connected
                    self.mobileSource = source
                    self.pcmChunkCounter = 0
                    self.audioLevel = 0
                    if self.desktopDictating {
                        if connected {
                            self.mobileSeenExpiry?.cancel()
                            if source != .dictation { self.phonePausedForDictation = true }
                            self.mobileMessage = source == .dictation ? "电脑正在语音输入" : "已连接 · 电脑语音输入中（已暂停）"
                        } else {
                            self.phonePausedForDictation = false
                            self.mobileMessage = self.mobilePeerIP.isEmpty ? "服务已开启，等待手机" : "手机已连接（\(self.mobilePeerIP)）"
                            if !self.mobilePeerIP.isEmpty { self.resetMobileSeenExpiry() }
                        }
                        return
                    }
                    if connected {
                        self.mobileSeenExpiry?.cancel()
                        if source == .dictation && self.allowVoiceInput {
                            if self.settings.duckVolumeWhileDictating { self.audioDucker.duck() }
                        } else {
                            self.audioDucker.restore()
                        }
                        if self.isListening {
                            self.resetVoiceInput(clearMobile: true)
                            // Preserve desktop subtitles, context, timeline, and in-flight API calls while phone takes priority.
                            self.snapshotDesktopIfNeeded()
                        } else {
                            self.resetPipeline(clearMobile: true)
                        }
                        if source == .dictation { self.voiceInput.rememberDictationTarget() }
                    } else {
                        self.audioDucker.restore()
                        self.resumeDesktop(clearMobile: !keepPreview)
                        self.syncMobileModel()
                    }
                    switch source {
                    case .dictation:
                        self.mobileMessage = "已连接 · 语音输入中"
                    case .mic:
                        self.mobileMessage = "已连接 · 麦克风"
                    case .system:
                        self.mobileMessage = "已连接 · 实时翻译中"
                    case nil:
                        self.mobileMessage = self.mobilePeerIP.isEmpty ? "服务已开启，等待手机" : "手机已连接（\(self.mobilePeerIP)）"
                        if !self.mobilePeerIP.isEmpty { self.resetMobileSeenExpiry() }
                    }
                    if connected || self.isListening {
                        if self.isListening && !connected && self.desktopAudioStoppedForDictation {
                            self.restartDesktopAudioIfNeeded()
                        } else {
                            self.status = .running
                            self.startDetector()
                        }
                    } else {
                        self.status = .ready(self.currentLoadedModelId.map { self.shortModelName($0) } ?? "就绪")
                    }
                }
                server.onCapture = { [weak self] device, id in
                    guard let self, self.allowVoiceInput else { return nil }
                    return self.clipboardTracker.capture(device: device, id: id)
                }
                server.onRelease = { [weak self] device, id in
                    _ = self?.clipboardTracker.take(device: device, id: id)
                }
                server.onOptions = { [weak self] options in
                    guard let self, !self.desktopDictating, self.isDictating, self.allowVoiceInput, !self.finishingInput else { return }
                    self.requestReturn = options.pressReturn
                    self.requestClipboard = options.attachClipboard
                    self.requestTranslate = options.translate
                    self.pendingClipboard = options.attachClipboard
                        ? self.clipboardTracker.take(device: options.device, id: options.snapshot) : nil
                }
                server.onFinish = { [weak self] in
                    guard let self, !self.desktopDictating else { return }
                    self.finishVoiceInput()
                }
                server.onAudio = { [weak self] frame in
                    guard let self, self.mobileOnline, !self.finishingInput,
                          !self.isDictating || self.allowVoiceInput else { return }
                    if self.pcmChunkCounter % 4 == 0 { self.audioLevel = min(1, frame.rms * 10) }
                    self.handleIncomingPCM(frame, fromPhone: true)
                }
                server.onClipPushText = { [weak self] id, text, receipt in
                    self?.handlePhoneClipboardText(id: id, raw: text, receipt: receipt)
                }
                server.onClipDeliverText = { [weak self] text, alreadyTranslated in
                    self?.handlePhoneClipboardText(id: 0, raw: text, skipTranslation: alreadyTranslated)
                }
                server.onClipPushImage = { [weak self] url, byteCount in
                    self?.handlePhoneClipboardImage(url: url, byteCount: byteCount) ?? .failed
                }
                server.onClipPin = { [weak self] text, original in
                    self?.pinOverlay(text: text, original: original)
                }
                server.onClipUnpin = { [weak self] in
                    self?.unpinOverlay()
                }
                server.onRemoteKey = { [weak self] raw in
                    guard let self else { return "电脑服务未就绪" }
                    return self.handleRemoteKey(raw)
                }
                server.onTranslateToggle = { [weak self] enabled in
                    guard let self, self.settings.translateVoiceInput != enabled else { return }
                    self.settings.translateVoiceInput = enabled
                }
                server.onFailure = { [weak self] message in self?.stopMobile(message) }
                server.canAcceptAudio = { [weak self] in
                    guard let self else { return false }
                    return !self.desktopDictating && !self.desktopDictationPreparing
                }
                boundHost = mobileHost
                try server.start(settings: settings, host: mobileHost, reset: reset, allowInput: allowVoiceInput)
            } catch {
                if token == session {
                    if autoLaunched, (error as NSError).domain == "SubPulse.Cache", (error as NSError).code == 2 {
                        stopMobile("")
                        mobileMessage = "缺少本地模型，请先在「模型管理」手动下载"
                    } else {
                        stopMobile(error.localizedDescription)
                    }
                }
            }
        }
    }

    private func snapshotDesktopIfNeeded() {
        if activeDesktopState == nil {
            activeDesktopState = DesktopSnapshot(
                queue: queue.suspended(),
                segmenter: segmenter,
                draftLine: draftLine,
                draftID: draftID,
                cachedMT: cachedMT,
                cachedAPI: cachedAPI
            )
        }
        stopDetector()
        switchSpeechQueue(to: SpeechQueue())
        segmenter = SpeechSegmenter()
        draftLine = nil
        draftID = nil
        isSpeechActive = false
    }

    private func restartDesktopAudioIfNeeded() {
        guard desktopAudioStoppedForDictation, isListening, !mobileOnline, !desktopDictating else { return }
        desktopAudioStoppedForDictation = false
        let token = session
        let source = settings.audioSource
        Task { @MainActor [weak self] in
            guard let self, self.session == token, self.isListening, !self.mobileOnline, !self.desktopDictating else { return }
            do {
                try await self.audioService.start(source: source)
                guard self.session == token, self.isListening, !self.mobileOnline, !self.desktopDictating else {
                    if !self.desktopDictating { self.audioService.stop() }
                    return
                }
                self.status = .running
                self.startDetector()
            } catch {
                guard self.session == token, !self.desktopDictating else { return }
                self.appendLog("恢复实时监听失败: \(error.localizedDescription)")
                self.status = .error(error.localizedDescription)
                self.warningMessage = error.localizedDescription
                self.isListening = false
            }
        }
    }

    private func resumeAfterDesktopDictation() {
        let resumePhone = phonePausedForDictation
        let resumeMac = desktopPausedForDictation
        phonePausedForDictation = false
        desktopPausedForDictation = false
        guard resumePhone || resumeMac else { return }
        if mobileOnline && !isDictating {
            stopDetector()
            switchSpeechQueue(to: SpeechQueue())
            segmenter = SpeechSegmenter()
            draftLine = nil
            draftID = nil
            isSpeechActive = false
            status = .running
            startDetector()
            return
        }
        if isListening && !mobileOnline {
            resumeDesktop(clearMobile: false)
            if desktopAudioStoppedForDictation {
                restartDesktopAudioIfNeeded()
            } else {
                status = .running
                startDetector()
            }
        } else if !isListening {
            activeDesktopState = nil
            desktopAudioStoppedForDictation = false
        }
    }

    private func resumeDesktop(clearMobile: Bool) {
        guard let saved = activeDesktopState, isListening else {
            resetPipeline(clearMobile: clearMobile)
            return
        }
        discardStagedInput()
        stopDetector()
        switchSpeechQueue(to: saved.queue)
        segmenter = saved.segmenter
        draftLine = saved.draftLine
        draftID = saved.draftID
        cachedMT = saved.cachedMT
        cachedAPI = saved.cachedAPI
        activeDesktopState = nil
        isSpeechActive = segmenter.active
        if clearMobile { clearMobileLine() }
        pump()
    }

    private func closeMobileService() {
        pendingClipTranslations.removeAll()
        clipboardTracker.stop()
        mobileSeenExpiry?.cancel()
        mobileSeenExpiry = nil
        mobile?.stop()
        mobile = nil
        boundHost = nil
        mobileReady = false
        webDiscoveryName = ""
        pendingDevices.removeAll()
        trustedDevices.removeAll()
        mobileMode = false
        mobileOnline = false
        phonePausedForDictation = false
        mobilePeerIP = ""
        mobileSource = nil
    }

    func stopMobile(_ message: String = "") {
        guard mobileMode else { return }
        if !isListening { cancelDownload() }
        let wasOnline = mobileOnline
        audioDucker.restore()
        closeMobileService()
        mobileMessage = message
        if wasOnline {
            resumeDesktop(clearMobile: true)
            audioLevel = 0
            if isListening { startDetector() }
        } else {
            discardStagedInput()
            clearMobileLine()
        }
        if !isListening {
            starting = false
            if !message.isEmpty { status = .error(message) }
            else if let loaded = currentLoadedModelId { status = .ready(shortModelName(loaded)) }
            else { status = .idle }
        }
    }

    func toggleListening() {
        idleSince = nil
        if isListening {
            stopListening()
        } else {
            Task { await startListening() }
        }
    }

    func startListening() async {
        idleSince = nil
        guard !modelControlsLocked else { return }
        starting = true
        if !mobileOnline { resetPipeline() }
        let token = session
        defer { if token == session { starting = false } }
        warningMessage = nil
        status = .starting
        pcmChunkCounter = 0
        appendLog("开始实时监听 (source=\(settings.audioSource.rawValue), model=\(settings.selectedModel.shortName), translate=\(settings.translationBackend.rawValue))")

        do {
            try await ensureModelsCached(requiredModels)
            guard token == session else { return }
            status = .starting
            try ensureBridgeReady()
            guard let bridge = asrBridge else { return }

            let modelId = settings.selectedModel.rawValue
            if currentLoadedModelId != modelId {
                try bridge.loadModel(modelId)
            }
            if settings.translationBackend == .localHyMT {
                let mtId = settings.selectedMTModel.rawValue
                if currentLoadedMTModelId != mtId {
                    try bridge.loadMTModel(mtId)
                }
            }

            try await audioService.start(source: settings.audioSource)
            guard token == session else { return }
            isListening = true
            startDetector()
            settings.isOverlayVisible = true
            appendLog("音频采集已启动，正在等待系统音频帧…")
            if case .loadingModel = status {
                // Keep loading indicator visible until loaded arrives
            } else {
                status = .running
            }

            // Watchdog: warn clearly if zero audio frames arrive within 3 seconds
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                guard let self, self.session == token, self.isListening, self.pcmChunkCounter == 0 else { return }
                let msg = "未收到音频帧（请确认正在播放声音且系统已授予 SubPulse 录屏与系统录音权限）"
                self.appendLog("警告: \(msg)")
                if self.warningMessage == nil {
                    self.warningMessage = msg
                }
            }
        } catch {
            guard token == session else { return }
            if error is CancellationError { status = .idle; return }
            appendLog("启动监听失败: \(error.localizedDescription)")
            status = .error(error.localizedDescription)
            warningMessage = error.localizedDescription
            isListening = false
        }
    }

    func stopListening() {
        desktopPausedForDictation = false
        desktopAudioStoppedForDictation = false
        activeDesktopState = nil
        if !desktopDictating {
            audioService.stop()
        }
        if !mobileOnline {
            drainDetector()
            if let tail = segmenter.flush() { enqueue(tail) }
            cancelDraft()
            isSpeechActive = false
            draftLine = nil
        }
        isListening = false
        if mobileOnline {
            status = .running
        } else if let loaded = currentLoadedModelId {
            status = .ready(shortModelName(loaded))
        } else {
            status = .idle
        }
    }

    func reloadModelIfNeeded() {
        let modelId = settings.selectedModel.rawValue
        guard currentLoadedModelId != modelId else { return }
        do {
            try ensureBridgeReady()
            try asrBridge?.loadModel(modelId)
        } catch {
            status = .error(error.localizedDescription)
            warningMessage = error.localizedDescription
        }
    }

    func changeTranslationBackend() {
        if !starting { resetPipeline() }
        if isListening { reloadMTModelIfNeeded() }
    }

    func reloadMTModelIfNeeded() {
        guard settings.translationBackend == .localHyMT else { return }
        let mtId = settings.selectedMTModel.rawValue
        guard currentLoadedMTModelId != mtId else { return }
        do {
            try ensureBridgeReady()
            try asrBridge?.loadMTModel(mtId)
        } catch {
            status = .error(error.localizedDescription)
            warningMessage = error.localizedDescription
        }
    }

    // A connected phone must finish its utterance before a model switch.
    // Selecting an uncached model never initiates a download here.
    private func syncMobileModel() {
        let model = settings.selectedMTModel.rawValue
        guard mobileMode, mobileReady, !mobileOnline, pendingMobileMTModel == nil,
              settings.translationBackend == .localHyMT,
              cacheItems.contains(where: { $0.id == model && $0.ready }) else { return }
        if currentLoadedMTModelId == model {
            asrBridge?.prepareDictation()
        } else {
            pendingMobileMTModel = model
            reloadMTModelIfNeeded()
            if case .error = status { pendingMobileMTModel = nil }
        }
    }

    func switchAudioSource(_ source: AudioSourceOption) {
        guard !mobileOnline else { return }
        settings.audioSource = source
        guard isListening || starting else { return }
        audioService.stop()
        isListening = false
        starting = false
        resetPipeline()
        Task { await startListening() }
    }

    func setHotkeyRecordingPaused(_ paused: Bool) {
        hotkeyMonitor.setPaused(paused)
    }

    func shutdown() {
        maintenance?.cancel()
        hotkeyMonitor.stop()
        desktopNoticeTask?.cancel()
        if desktopDictating {
            desktopDictating = false
            desktopDictationPreparing = false
            audioService.stop()
        }
        // Finish any in-progress volume ramp before the app exits.
        audioDucker.restore(immediately: true)
        closeMobileService()
        cancelDownload()
        resetPipeline()
        audioService.stop()
        asrBridge?.stop()
        asrBridge = nil
    }

    func clearHistory() {
        if !starting && !mobileOnline { resetPipeline() }
        history.removeAll()
        timelineBase = 0
        finalLine = nil
        draftLine = nil
    }

    func runDemoTest() {
        idleSince = nil
        guard !modelControlsLocked, !queue.hasFinal, apiTasks.isEmpty else {
            warningMessage = "请在监听和翻译结束后运行演示"
            return
        }
        resetPipeline()
        warningMessage = nil
        demoRunning = true
        let token = session
        Task {
            defer { if session == token { demoRunning = false } }
            do {
                try await ensureModelsCached(requiredModels)
                guard session == token else { return }
                try ensureBridgeReady()
                reloadModelIfNeeded()
                reloadMTModelIfNeeded()
                settings.isOverlayVisible = true
                let pcm = try await Task.detached { try Self.demoPCM() }.value
                for _ in 0..<180 {
                    guard token == session else { return }
                    if modelsReady {
                        enqueue(SpeechSegment(id: 1, start: 0, samples: pcm, isFinal: true))
                        return
                    }
                    try await Task.sleep(for: .milliseconds(500))
                }
                if token == session { warningMessage = "演示等待模型加载超时" }
            } catch {
                if token == session { warningMessage = "演示测试失败：\(error.localizedDescription)" }
            }
        }
    }

    nonisolated static func demoPCM() throws -> [Float] {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let say = Process()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = ["-v", "Samantha", "-o", url.path, "--file-format=WAVE", "--data-format=LEI16@16000",
                         "I think the real-time translation product we are building today is super useful for watching live streams."]
        try say.run()
        say.waitUntilExit()
        guard say.terminationStatus == 0 else { throw CocoaError(.fileReadUnknown) }
        let file = try AVAudioFile(forReading: url)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))
        else { throw CocoaError(.fileReadCorruptFile) }
        try file.read(into: buffer)
        guard let data = buffer.floatChannelData?[0], buffer.frameLength > 0 else { throw CocoaError(.fileReadCorruptFile) }
        return Array(UnsafeBufferPointer(start: data, count: Int(buffer.frameLength)))
    }

    func exportSRT() -> String {
        var lines: [String] = []
        for (idx, item) in history.enumerated() {
            lines.append("\(idx + 1)")
            lines.append("\(item.srtTimestamp(item.startOffsetSec)) --> \(item.srtTimestamp(item.endOffsetSec))")
            if !item.originalText.isEmpty && item.originalText != item.translatedText {
                lines.append(item.originalText)
            }
            lines.append(item.translatedText)
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    func exportMarkdown() -> String {
        var lines: [String] = ["# SubPulse 字幕记录", ""]
        for item in history {
            lines.append("- **[\(item.formattedTime)]** \(item.translatedText)")
            if !item.originalText.isEmpty && item.originalText != item.translatedText {
                lines.append("  > \(item.originalText)")
            }
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Private Bridge Setup

    private func ensureBridgeReady() throws {
        if let bridge = asrBridge {
            try bridge.startIfNeeded()
            return
        }

        let bridge = ASRBridge(
            pythonURL: settings.pythonExecutableURL,
            workerURL: settings.workerScriptURL
        )

        bridge.onCache = { [weak self] items, error in
            if let items { self?.cacheItems = items }
            self?.cacheError = error
            self?.cacheBusy = false
        }

        bridge.onReady = { [weak self] in
            self?.appendLog("ASR 进程已就绪")
        }

        bridge.onLoading = { [weak self] _, _, msg in
            self?.idleSince = nil
            self?.loadingMessage = msg
            self?.status = .loadingModel(msg)
            self?.appendLog(msg)
        }

        bridge.onLoaded = { [weak self] kind, modelId, elapsed in
            guard let self else { return }
            self.loadingMessage = nil
            if !self.cacheItems.isEmpty { self.refreshCache() }
            if kind == "mt" {
                self.currentLoadedMTModelId = modelId
                self.pendingMobileMTModel = nil
                self.syncMobileModel()
                self.appendLog("翻译模型加载完成：\(modelId)（\(String(format: "%.1f", elapsed))s）")
            } else {
                self.currentLoadedModelId = modelId
                self.appendLog("语音模型加载完成：\(modelId)（\(String(format: "%.1f", elapsed))s）")
            }

            if kind == "mt" && self.currentLoadedModelId == nil && !self.isListening {
                self.status = .ready(self.settings.selectedMTModel.shortName)
            } else if self.modelsReady {
                if self.isListening {
                    self.status = .running
                } else if let m = self.currentLoadedModelId {
                    self.status = .ready(self.shortModelName(m))
                }
            }
        }

        bridge.onResult = { [weak self] output in
            guard let self else { return }
            self.handleASRResult(output)
        }

        bridge.onTranslation = { [weak self] seq, text, ms in
            guard let self else { return }
            if seq < 0 {
                self.finishClipboardTranslation(seq, text)
                return
            }
            self.finishTranslation(seq, text, ms)
        }
        bridge.onError = { [weak self] seq, msg in
            guard let self else { return }
            if let seq, seq < 0 {
                if let pending = self.pendingClipTranslations.removeValue(forKey: seq) {
                    if pending.target == .toMac {
                        let result = self.voiceInput.insertClipboardText(pending.text)
                        pending.receipt?(result, nil)
                        self.appendLog("手机剪贴板翻译失败已回退原文: \(result.rawValue), \(msg)")
                    } else if self.mobileMode {
                        self.mobile?.sendClipboardText(text: pending.text)
                        self.appendLog("剪贴板翻译失败已回退原文: \(msg)")
                    }
                }
                return
            }
            if let seq {
                guard let active = self.queue.active, active.seq == seq else { return }
                if active.segment.isFinal && self.draftID == active.segment.id { self.cancelDraft() }
                if self.translating != nil {
                    self.finishTranslation(seq, "", 0, warning: msg)
                } else {
                    self.finishRequest(seq)
                }
            }
            if seq == nil {
                self.pendingMobileMTModel = nil
                self.loadingMessage = nil
                self.status = .error(msg)
                if self.cacheBusy { self.cacheBusy = false; self.cacheError = msg }
            }
            self.appendLog("引擎错误: \(msg)")
            self.warningMessage = msg
        }

        bridge.onLog = { [weak self] line in
            self?.appendLog(line)
        }

        bridge.onTerminated = { [weak self] code in
            guard let self else { return }
            self.appendLog("本地引擎已退出 (code \(code))")
            self.loadingMessage = nil
            if self.cacheBusy { self.cacheError = "引擎已退出"; self.cacheBusy = false }
            if self.mobileMode { self.stopMobile("本地推理引擎已退出") }
            self.currentLoadedModelId = nil
            self.currentLoadedMTModelId = nil
            self.pendingMobileMTModel = nil
            self.resetPipeline()
            if self.isListening || self.starting {
                self.starting = false
                self.status = .error("ASR 引擎意外退出 (code \(code))")
                self.isListening = false
                self.audioService.stop()
            } else if case .loadingModel = self.status {
                self.status = .idle
            }
        }

        self.asrBridge = bridge
        try bridge.startIfNeeded()
    }

    private var pcmChunkCounter = 0

    private var modelsReady: Bool {
        currentLoadedModelId == settings.selectedModel.rawValue &&
        (settings.translationBackend != .localHyMT || currentLoadedMTModelId == settings.selectedMTModel.rawValue)
    }

    private func stopDetector() {
        detector?.stop()
        detector = nil
        detectorFailed = false
    }

    private func resetVoiceInput(clearMobile: Bool) {
        if clearMobile { clearMobileLine() }
        voiceInput.reset()
        discardStagedInput()
        inputCounts = (0, 0, 0, 0)
        lastDictatedText = ""
        lastInputDetail = ""
        comboKindThisSession = nil
    }

    private func resetPipeline(clearMobile: Bool = true) {
        resetVoiceInput(clearMobile: clearMobile)
        activeDesktopState = nil
        desktopPausedForDictation = false
        phonePausedForDictation = false
        desktopAudioStoppedForDictation = false
        seqOwner.removeAll()
        stopDetector()
        session += 1
        if !mobileOnline { timelineBase = max(timelineBase + segmenter.time, history.last?.endOffsetSec ?? 0) }
        segmenter = SpeechSegmenter()
        queue = SpeechQueue()
        translating = nil
        cachedMT = nil
        cachedAPI = nil
        draftCost = 0
        demoRunning = false
        isSpeechActive = false
        cancelDraft()
        for task in apiTasks.values { task.cancel() }
        apiTasks.removeAll()
    }

    private func cancelDraft() {
        apiTasks.removeValue(forKey: latestDraft)?.cancel()
        latestDraft = 0
        draftLine = nil
        draftID = nil
    }

    private func setDesktopNotice(_ text: String?, autoClearSec: Double? = nil) {
        desktopNoticeTask?.cancel()
        desktopNoticeTask = nil
        desktopDictationNotice = text
        if let autoClearSec {
            desktopNoticeTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(autoClearSec))
                guard !Task.isCancelled else { return }
                self?.desktopDictationNotice = nil
            }
        }
    }

    func startDesktopDictation() {
        guard settings.desktopDictationEnabled, !desktopDictating, !finishingInput,
              !isDictating, !starting, !demoRunning, !preparingModels else { return }
        if !missingRequiredModelNames.isEmpty {
            let names = missingRequiredModelNames.joined(separator: "、")
            cacheError = "缺少本地模型（\(names)），请在「模型管理」中手动下载。"
            selectedSettingsTab = 0
            onMissingModels?()
            return
        }
        let micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        if micStatus == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
                Task { @MainActor [weak self] in
                    if !granted {
                        self?.setDesktopNotice("未获得麦克风权限，请在系统设置中授权", autoClearSec: 3.0)
                    }
                }
            }
            return
        }
        if micStatus != .authorized {
            setDesktopNotice("未获得麦克风权限，请在系统设置中授权", autoClearSec: 3.0)
            return
        }
        discardStagedInput()
        voiceInput.reset()
        inputCounts = (0, 0, 0, 0)
        comboKindThisSession = nil
        lastDictatedText = ""
        lastInputDetail = ""
        pendingClipboard = nil
        requestReturn = false
        requestClipboard = false
        requestTranslate = settings.translateVoiceInput
        if isListening {
            desktopPausedForDictation = true
            desktopAudioStoppedForDictation = true
            audioService.stop()
            snapshotDesktopIfNeeded()
        } else if mobileOnline && !isDictating {
            phonePausedForDictation = true
            stopDetector()
            switchSpeechQueue(to: SpeechQueue())
            segmenter = SpeechSegmenter()
            draftLine = nil
            draftID = nil
            isSpeechActive = false
        }
        idleSince = nil
        desktopDictating = true
        desktopDictationPreparing = true
        let token = session
        let badge = settings.targetLanguage.shortBadge
        let pausedLive = desktopPausedForDictation || phonePausedForDictation
        let activeMsg = requestTranslate
            ? (pausedLive ? "正在录音（已暂停翻译 · 译→\(badge) · 松开输入）" : "正在录音（译→\(badge) · 松开输入 · Esc 取消）")
            : (pausedLive ? "正在录音（已暂停翻译 · 松开输入 · Esc 取消）" : "正在录音（松开输入 · Esc 取消）")
        if settings.duckVolumeWhileDictating { audioDucker.duck() }
        Task { @MainActor [weak self] in
            guard let self, self.desktopDictating, token == self.session else { return }
            do {
                try await self.ensureModelsCached(self.requiredModels, revealSettings: true)
                guard self.desktopDictating, token == self.session else { return }
                try self.ensureBridgeReady()
                if !self.modelsReady {
                    self.setDesktopNotice("正在准备本地模型…")
                    self.reloadModelIfNeeded()
                    self.reloadMTModelIfNeeded()
                    for _ in 0..<300 {
                        guard self.desktopDictating, token == self.session else { return }
                        if self.modelsReady { break }
                        if case .error(let msg) = self.status {
                            self.cancelDesktopDictation(notice: "模型加载失败：\(msg)")
                            return
                        }
                        try await Task.sleep(for: .milliseconds(100))
                    }
                }
                guard self.desktopDictating, token == self.session, self.modelsReady else {
                    if self.desktopDictating { self.cancelDesktopDictation(notice: "模型加载超时") }
                    return
                }
                if self.settings.translationBackend == .localHyMT { self.asrBridge?.prepareDictation() }
                try await self.audioService.start(source: .microphone)
                guard self.desktopDictating, token == self.session else {
                    self.audioService.stop()
                    return
                }
                self.desktopDictationPreparing = false
                self.setDesktopNotice(activeMsg)
                self.startDetector()
            } catch {
                if self.desktopDictating && token == self.session {
                    self.cancelDesktopDictation(notice: error.localizedDescription)
                }
            }
        }
    }

    func finishDesktopDictation() {
        guard desktopDictating, !finishingInput else { return }
        if desktopDictationPreparing {
            cancelDesktopDictation(notice: "已取消（模型尚未就绪）")
            return
        }
        audioService.stop()
        finishingInput = true
        audioDucker.restore()
        setDesktopNotice("正在识别并输入…")
        if let detector, detector.hasPendingFrames {
            detectorDrain = Task { [weak self] in
                for _ in 0..<500 {
                    if !detector.hasPendingFrames { break }
                    try? await Task.sleep(for: .milliseconds(10))
                    if Task.isCancelled { return }
                }
                guard !Task.isCancelled, let self, self.finishingInput else { return }
                self.detectorDrain = nil
                self.finalizeDictationAudio()
            }
        } else {
            finalizeDictationAudio()
        }
    }

    func cancelDesktopDictation(notice: String? = "已取消语音输入") {
        guard desktopDictating || desktopDictationPreparing else { return }
        audioService.stop()
        audioDucker.restore()
        drainDetector()
        desktopDictating = false
        desktopDictationPreparing = false
        discardStagedInput()
        isSpeechActive = false
        if let notice { setDesktopNotice(notice, autoClearSec: 2.0) }
        resumeAfterDesktopDictation()
    }

    private func handleIncomingPCM(_ frame: AudioFrame, fromPhone: Bool = false) {
        if fromPhone {
            guard mobileOnline, !desktopDictating else { return }
        } else {
            guard (isListening && !mobileOnline && !desktopPausedForDictation) || desktopDictating else { return }
        }
        pcmChunkCounter += 1
        if pcmChunkCounter == 1 { appendLog("已收到首帧音频 PCM (\(frame.samples.count) samples)") }
        guard currentLoadedModelId != nil else { segmenter.skip(frame.samples.count); return }
        if settings.smartVAD && detector == nil && !detectorFailed { startDetector() }
        if !settings.smartVAD { drainDetector() }
        if let detector { detector.push(frame.samples, dictation: anyDictating) }
        else if anyDictating { processWithoutDetector(frame.samples) }
        else { processAudio(frame, probability: nil) }
    }

    private var detectorFailed = false

    private func startDetector() {
        guard settings.smartVAD, detector == nil else { return }
        let vad = VoiceDetector()
        detector = vad
        vad.onFrame = { [weak self] frame, probability in self?.processAudio(frame, probability: probability) }
        vad.onFailure = { [weak self] in
            self?.detectorFailed = true
            self?.drainDetector()
            self?.appendLog("Silero VAD 不可用，已回退音量检测。请运行 scripts/setup_engine.sh")
        }
        do {
            try vad.start(python: settings.pythonExecutableURL,
                          script: settings.workerScriptURL.deletingLastPathComponent().appendingPathComponent("vad_worker.py"))
            appendLog("已启动 Silero VAD")
        } catch { vad.onFailure?() }
    }

    private func drainDetector() {
        guard let vad = detector else { return }
        detector = nil
        processWithoutDetector(vad.stop())
    }

    private func processWithoutDetector(_ tail: [Float]) {
        for i in stride(from: 0, to: tail.count, by: 512) {
            processAudio(AudioFrame(Array(tail[i..<min(tail.count, i + 512)])), probability: nil)
        }
    }

    private func processAudio(_ frame: AudioFrame, probability: Double?) {
        let mode = settings.latencyMode
        // Only subtitles need draft recognition.
        let interval = queue.hasFinal ? Double.infinity : max(mode.draftRefreshIntervalSec, draftCost * 1.25)
        if anyDictating {
            if let segment = dictation.push(frame, probability: probability) {
                enqueue(segment)
            }
            if isSpeechActive != dictation.active { isSpeechActive = dictation.active }
            return
        }
        if let segment = segmenter.push(frame, mode: mode, draftInterval: interval, probability: probability) {
            enqueue(segment)
        }
        if isSpeechActive != segmenter.active { isSpeechActive = segmenter.active }
    }

    private func switchSpeechQueue(to next: SpeechQueue) {
        queue = next
        seqOwner.removeAll()
        translating = nil
        latestDraft = 0
        cachedMT = nil
        cachedAPI = nil
        draftCost = 0
    }

    private func enqueue(_ segment: SpeechSegment) {
        if segment.isFinal {
            apiTasks.removeValue(forKey: latestDraft)?.cancel()
            latestDraft = 0
        }
        if anyDictating && segment.isFinal { integrity.expect(segment.id) }
        // A five-minute batch can yield 19 segments before the first model response.
        if !queue.offer(segment, capacity: anyDictating ? 20 : SpeechQueue.maxPendingFinals) {
            warningMessage = "识别积压，已跳过过期音频"
            if anyDictating { inputOverloaded = true }
        }
        pump()
    }

    private func pump() {
        guard let bridge = asrBridge, let segment = queue.take(seq: sequence + 1) else { return }
        sequence += 1
        let owner: StreamOwner = desktopDictating ? .phoneDictation : (mobileOnline ? (isDictating ? .phoneDictation : .phoneCaption) : .desktop)
        seqOwner[sequence] = owner
        if !segment.isFinal {
            apiTasks.removeValue(forKey: latestDraft)?.cancel()
            latestDraft = sequence
        }
        let contextParts: [String]
        if owner == .phoneDictation {
            let userGlossary = Glossary(settings.glossary).prompt
            let combined = [userGlossary, DictationText.defaultASRContext].filter { !$0.isEmpty }.joined(separator: ", ")
            contextParts = [String(combined.prefix(200))]
        } else {
            contextParts = [Glossary(settings.glossary).prompt, owner.isPhone ? "" : String(history.last?.originalText.suffix(120) ?? "")]
        }
        bridge.transcribe(pcm: segment.samples, seq: sequence, utteranceId: segment.id,
                          isFinal: segment.isFinal, language: owner == .phoneDictation ? nil : settings.sourceLanguage.asrName,
                          context: contextParts.filter { !$0.isEmpty }.joined(separator: " "))
    }

    private func finishRequest(_ seq: Int) {
        guard queue.finish(seq) else { return }
        seqOwner.removeValue(forKey: seq)
        translating = nil
        pump()
        acknowledgeInputIfReady()
    }

    private func finishVoiceInput() {
        guard isDictating, allowVoiceInput, !finishingInput else { return }
        finishingInput = true
        audioDucker.restore()
        // Let Silero finish already-submitted frames before falling back to level-only detection.
        // Otherwise a quick release can treat a burst of noise as speech during detector startup.
        if let detector, detector.hasPendingFrames {
            detectorDrain = Task { [weak self] in
                for _ in 0..<500 {
                    if !detector.hasPendingFrames { break }
                    try? await Task.sleep(for: .milliseconds(10))
                    if Task.isCancelled { return }
                }
                guard !Task.isCancelled, let self, self.finishingInput else { return }
                self.detectorDrain = nil
                self.finalizeDictationAudio()
            }
        } else {
            finalizeDictationAudio()
        }
    }

    private func finalizeDictationAudio() {
        drainDetector()
        if let tail = dictation.flush() { enqueue(tail) }
        isSpeechActive = false
        acknowledgeInputIfReady()
    }

    private func dictationOutcome(for result: VoiceInput.Result) -> String {
        switch result {
        case .inserted: return "inserted"
        case .copied: return "copied"
        case .protected: return "protected"
        case .failed: return "failed"
        }
    }

    private func dictationSummaryOutcome() -> String {
        if inputCounts.failed > 0 { return "failed" }
        if inputCounts.inserted > 0 { return "inserted" }
        if inputCounts.copied > 0 { return "copied" }
        if inputCounts.protected > 0 { return "protected" }
        return "empty"
    }

    private func dictationSummary() -> String {
        let total = inputCounts.inserted + inputCounts.copied + inputCounts.protected + inputCounts.failed
        guard total > 0 else { return "未识别到语音" }
        var parts: [String] = []
        if inputCounts.inserted > 0 {
            parts.append(inputCounts.inserted == 1 && total == 1 ? VoiceInput.Result.inserted.rawValue : "已输入 \(inputCounts.inserted) 句")
        }
        if inputCounts.copied > 0 {
            parts.append(inputCounts.copied == 1 && total == 1 ? VoiceInput.Result.copied.rawValue : "\(inputCounts.copied) 句已复制到剪贴板")
        }
        if inputCounts.protected > 0 {
            parts.append(inputCounts.protected == 1 && total == 1 ? VoiceInput.Result.protected.rawValue : "跳过 \(inputCounts.protected) 处密码框")
        }
        if inputCounts.failed > 0 {
            parts.append(inputCounts.failed == 1 && total == 1 ? VoiceInput.Result.failed.rawValue : "\(inputCounts.failed) 句写入剪贴板失败")
        }
        let base = parts.joined(separator: "，")
        switch comboKindThisSession {
        case .text: return base + "（已附带剪贴板）"
        case .image: return base + "（已附带图片）"
        case nil: return requestClipboard ? base + "（未附带剪贴板）" : base
        }
    }

    private func acknowledgeInputIfReady() {
        let phoneSession = !desktopDictating && isDictating && allowVoiceInput
        guard finishingInput, !correctingInput, detectorDrain == nil, (desktopDictating || phoneSession),
              !queue.hasFinal, queue.active == nil else { return }
        if inputOverloaded {
            if desktopDictating {
                desktopDictating = false
                desktopDictationPreparing = false
                setDesktopNotice("语音处理积压，本次未输入，请重试", autoClearSec: 2.6)
                discardStagedInput()
                resumeAfterDesktopDictation()
            } else {
                mobile?.inputStatus("语音处理积压，本次未输入，请重试", outcome: "failed", done: true)
                discardStagedInput()
            }
            return
        }
        if integrity.translationFallback {
            let message = "翻译失败，已保留原文，未输入或回车"
            lastDictatedText = stagedOriginal
            mobileMessage = message
            if desktopDictating {
                desktopDictating = false
                desktopDictationPreparing = false
                setDesktopNotice(message, autoClearSec: 2.8)
                discardStagedInput()
                resumeAfterDesktopDictation()
            } else {
                mobile?.inputStatus(message, text: stagedOriginal, outcome: "failed", done: true)
                discardStagedInput()
            }
            return
        }
        guard integrity.complete else {
            if desktopDictating {
                desktopDictating = false
                desktopDictationPreparing = false
                setDesktopNotice("语音识别不完整，未输入，请重试", autoClearSec: 2.6)
                discardStagedInput()
                resumeAfterDesktopDictation()
            } else {
                clearMobileLine()
                mobile?.inputStatus("语音识别不完整，未输入或回车，请重试", outcome: "failed", done: true)
                discardStagedInput()
            }
            return
        }
        // Only a complete, ordinary hold-to-talk request can enter the scorer.
        // Translation, captions and the separate clipboard snapshot bypass it.
        let model = settings.selectedMTModel.rawValue
        guard !requestTranslate, stagedOriginal == stagedSpeech, settings.translationBackend == .localHyMT,
              let bridge = asrBridge, bridge.dictationModel == model,
              DictationText.canCorrect(stagedSpeech) else {
            finishStagedInput(nil)
            return
        }
        correctingInput = true
        bridge.correctDictation(stagedSpeech, model: model) { [weak self] candidate in
            guard let self, self.correctingInput, self.finishingInput,
                  (self.desktopDictating || (self.mobileOnline && self.isDictating && self.allowVoiceInput)) else { return }
            self.correctingInput = false
            self.finishStagedInput(self.settings.selectedMTModel.rawValue == model ? candidate : nil)
        }
    }

    private func finishStagedInput(_ candidate: String?) {
        finishingInput = false
        let punctuation = settings.dictationPunctuation
        let plain = !requestTranslate && stagedOriginal == stagedSpeech
        let speech = plain ? DictationText.validated(candidate, for: stagedSpeech) : stagedSpeech
        var display = DictationText.prepare(speech, numbers: settings.formatDictationNumbers,
                                            fillers: settings.cleanDictationFillers, plain: plain)
        if plain { display = DictationText.technicalSpacing(display) }
        stagedSpeech = punctuation.format(display)
        if var line = mobileLine {
            line.originalText = plain ? stagedSpeech : punctuation.format(
                DictationText.prepare(stagedOriginal, numbers: settings.formatDictationNumbers,
                                      fillers: settings.cleanDictationFillers))
            line.translatedText = stagedSpeech
            line.isFinal = true
            mobileLine = line
        }
        if requestReturn && !stagedSpeech.isEmpty && voiceInput.dictationTargetChanged {
            discardStagedInput()
            mobile?.inputStatus("输入框已切换，本次未输入或回车", outcome: "failed", done: true)
            return
        }
        if !stagedSpeech.isEmpty {
            commitStagedInput(stagedSpeech, id: stagedID)
        }
        if requestReturn && inputCounts.inserted == 1 && (!requestClipboard || comboKindThisSession != nil) {
            let text = returnText
            let image = comboKindThisSession == .image
            returnTask = Task { [weak self, voiceInput] in
                let sent = await voiceInput.pressReturnAfterInsertion(text, image: image)
                guard !Task.isCancelled, let self, self.isDictating, self.allowVoiceInput else { return }
                self.completeDictation(sent ? " · 已回车" : " · 未回车")
            }
            return
        }
        completeDictation(requestReturn ? " · 未回车" : "")
    }

    private func completeDictation(_ suffix: String) {
        let summary = dictationSummary() + suffix
        let wasDesktop = desktopDictating
        desktopDictating = false
        desktopDictationPreparing = false
        let echoed = lastDictatedText
        discardStagedInput()
        if wasDesktop {
            if !echoed.isEmpty {
                setDesktopNotice(nil)
            } else {
                setDesktopNotice(summary, autoClearSec: 2.0)
            }
            resumeAfterDesktopDictation()
        } else {
            mobileMessage = summary
            mobile?.inputStatus(summary, text: echoed.isEmpty ? nil : echoed, outcome: dictationSummaryOutcome(), done: true)
        }
    }

    private func relevant(_ output: ASRTranscriptionOutput) -> Bool {
        let owner = seqOwner[output.seq] ?? .desktop
        if output.isFinal { return true }
        let activeStream = owner.isPhone ? mobileOnline : (isListening && !mobileOnline)
        return activeStream && segmenter.active && output.utteranceId == segmenter.id &&
            latestDraft == output.seq && !queue.hasFinal
    }

    private func handleASRResult(_ output: ASRTranscriptionOutput) {
        guard let active = queue.active, active.seq == output.seq else { return }
        let owner = seqOwner[output.seq] ?? (mobileOnline ? (isDictating ? .phoneDictation : .phoneCaption) : .desktop)
        let text = output.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard relevant(output), !text.isEmpty else {
            if output.isFinal && draftID == output.utteranceId && !owner.isPhone { cancelDraft() }
            finishRequest(output.seq)
            return
        }
        if !output.isFinal && owner != .phoneDictation && (!owner.isPhone || mobileOnline) {
            segmenter.updateHint(id: output.utteranceId, text: text, end: active.segment.end)
        }
        lastLatencyMs = output.elapsedMs
        if output.audioSec > 0.1 { lastRTF = Double(output.elapsedMs) / 1000 / output.audioSec }
        if owner == .phoneDictation {
            guard desktopDictating || (mobileOnline && allowVoiceInput) else { finishRequest(output.seq); return }
            let target = settings.targetLanguage
            if requestTranslate && !target.matches(detectedLanguage: output.language, text: text) {
                guard settings.translationBackend == .localHyMT, let model = currentLoadedMTModelId,
                      let asrBridge else {
                    integrity.translationFallback = true
                    stageDictationResult(output, text: text, translatedText: text, segment: active.segment, mtMs: 0)
                    finishRequest(output.seq)
                    return
                }
                translating = output
                let targetName = target.promptName
                if let cachedMT, cachedMT.id == output.utteranceId, cachedMT.text == text,
                   cachedMT.model == model, cachedMT.context.isEmpty, cachedMT.targetLang == targetName {
                    finishTranslation(output.seq, cachedMT.value, 0)
                } else {
                    asrBridge.translate(seq: output.seq, text: text, context: "", targetLang: targetName, sourceLang: output.language)
                }
                return
            }
            stageDictationResult(output, text: text, translatedText: text, segment: active.segment, mtMs: 0)
            finishRequest(output.seq)
            return
        }
        if output.isFinal && !owner.isPhone { appendLog("识别[\(output.language)](\(output.elapsedMs)ms): \(text)") }
        let target = settings.targetLanguage
        if target.matches(detectedLanguage: output.language, text: text) {
            publish(output, active.segment, text, 0, nil, owner: owner)
            finishRequest(output.seq)
            return
        }
        let context = owner.isPhone ? [] : history.suffix(2).map(\.originalText)
        let backend = settings.translationBackend
        if backend == .localHyMT, let model = currentLoadedMTModelId {
            translating = output
            let hint = context.joined(separator: " ")
            let targetName = target.promptName
            if let cachedMT, cachedMT.id == output.utteranceId, cachedMT.text == text,
               cachedMT.model == model, cachedMT.context == hint, cachedMT.targetLang == targetName {
                finishTranslation(output.seq, cachedMT.value, 0)
            } else {
                asrBridge?.translate(seq: output.seq, text: text, context: hint, targetLang: targetName, sourceLang: output.language)
            }
            return
        }
        if !owner.isPhone && backend == .openAICompatible {
            let model = settings.apiModel
            let endpoint = settings.apiBaseURL
            let targetName = target.promptName
            if let cachedAPI, cachedAPI.id == output.utteranceId, cachedAPI.text == text,
               cachedAPI.context == context, cachedAPI.targetLang == targetName,
               cachedAPI.model == model, cachedAPI.endpoint == endpoint {
                publish(output, active.segment, cachedAPI.value, 0, nil, owner: owner)
                finishRequest(output.seq)
                return
            }
            let token = session
            let started = ProcessInfo.processInfo.systemUptime
            apiTasks[output.seq] = Task { [weak self] in
                guard let self else { return }
                defer { self.apiTasks[output.seq] = nil }
                guard !Task.isCancelled, self.settings.translationBackend == backend else { return }
                let (value, warning) = await self.translationService.translateWithOpenAICompatible(
                    text: text, previousContext: context, settings: self.settings, detectedLanguage: output.language)
                guard !Task.isCancelled, token == self.session, self.settings.translationBackend == backend,
                      output.isFinal || self.relevant(output) else { return }
                if warning == nil, !value.isEmpty {
                    self.cachedAPI = (output.utteranceId, text, context, targetName, model, endpoint, value)
                }
                let ms = Int((ProcessInfo.processInfo.systemUptime - started) * 1000)
                self.publish(output, active.segment, value, ms, warning, owner: owner)
            }
        } else {
            publish(output, active.segment, text, 0, backend == .localHyMT ? "本地翻译模型尚未就绪" : nil, owner: owner)
        }
        finishRequest(output.seq)
    }

    private func stageDictationResult(
        _ output: ASRTranscriptionOutput,
        text: String,
        translatedText: String,
        segment: SpeechSegment,
        mtMs: Int
    ) {
        let trimmed = translatedText.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayText = trimmed.isEmpty || trimmed == text
            ? text
            : Glossary(settings.glossary).apply(trimmed)
        guard (desktopDictating || (mobileOnline && isDictating && allowVoiceInput)), !inputOverloaded else { return }
        guard integrity.accept(output.utteranceId, text: text) else { return }
        stagedID = output.utteranceId
        stagedOriginal += VoiceInput.separator(stagedOriginal.last, text.first) + text
        stagedSpeech += VoiceInput.separator(stagedSpeech.last, displayText.first) + displayText
        let entry = SubtitleEntry(
            id: UUID(), timestamp: Date(),
            startOffsetSec: timelineBase + segment.start,
            endOffsetSec: timelineBase + segment.end,
            originalText: stagedOriginal, translatedText: stagedSpeech,
            detectedLanguage: output.language, isFinal: true,
            latencyMs: output.elapsedMs + mtMs
        )
        publishMobile(entry, id: output.utteranceId, sendToPhone: false)
    }

    // A pause finalizes a recognition segment, never the user's hold-to-talk gesture.
    private func commitStagedInput(_ displayText: String, id: Int) {
        returnText = displayText
        var resultOptional: VoiceInput.Result?
        var suffix = ""
        var logExtra = ""
        if let pending = pendingClipboard {
            pendingClipboard = nil
            switch pending {
            case .text(let quote):
                let combined = ClipboardTracker.combine(speech: displayText, clipboard: quote)
                let comboApplied = combined != displayText
                if comboApplied {
                    comboKindThisSession = .text
                    suffix = "（已附带剪贴板）"
                    logExtra = ", combo=text, clip_chars=\(quote.count)"
                }
                returnText = combined
                resultOptional = voiceInput.commit(combined, id: id, preserveNewlines: comboApplied)
            case .image(let snapshot, let byteCount):
                resultOptional = voiceInput.commitWithImage(displayText, image: snapshot, id: id)
                if resultOptional == .inserted {
                    comboKindThisSession = .image
                    suffix = "（已附带图片）"
                    logExtra = ", combo=image, img_bytes=\(byteCount)"
                } else {
                    logExtra = ", combo=image_skipped, img_bytes=\(byteCount)"
                }
            }
        } else {
            resultOptional = voiceInput.commit(displayText, id: id)
        }
        guard let result = resultOptional else { return }
        switch result {
        case .inserted: inputCounts.inserted += 1
        case .copied: inputCounts.copied += 1
        case .protected: inputCounts.protected += 1
        case .failed: inputCounts.failed += 1
        }
        if let diagnostic = voiceInput.lastDiagnostic {
            lastInputDetail = Self.inputDetailMessage(diagnostic) + suffix
            appendLog(diagnostic.logSummary + logExtra)
        }
        lastDictatedText = displayText
        let statusMessage = result.rawValue + suffix
        mobileMessage = statusMessage
        mobile?.inputStatus(statusMessage, text: displayText, outcome: dictationOutcome(for: result))
    }

    private func handleRemoteKey(_ raw: String) -> String? {
        guard allowVoiceInput, let key = VoiceInput.RemoteKey(rawValue: raw) else { return "请先在电脑端允许语音输入" }
        guard !isDictating else { return "语音输入进行中，请稍后重试" }
        let res = voiceInput.sendRemoteKey(key)
        appendLog("手机遥控按键: key=\(raw), ok=\(res.ok), reason=\(res.message)")
        if res.ok { return nil }
        switch res.message {
        case "ax_not_trusted": return "请在电脑端开启辅助功能权限"
        case "secure_field": return "无法操作受保护的输入框"
        default: return "按键未执行，请检查电脑输入框"
        }
    }

    private func handleUserCopyForSync(_ item: ClipboardTracker.Item) {
        guard mobileMode, mobile != nil else { return }
        switch item {
        case .text(let raw):
            guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            let text = ClipboardText.preview(raw)
            let target = settings.targetLanguage
            if settings.translateSyncedClipboard,
               settings.translationBackend == .localHyMT,
               currentLoadedMTModelId != nil,
               !ClipboardTracker.shouldSkipClipboardTranslation(text: text, target: target),
               let bridge = asrBridge {
                let seq = nextClipTranslateSeq
                nextClipTranslateSeq -= 1
                pendingClipTranslations[seq] = (0, text, .toPhone, nil)
                bridge.translate(seq: seq, text: text, context: "", targetLang: target.promptName, sourceLang: "")
                return
            }
            mobile?.sendClipboardText(text: text)
            showClipboardOnOverlay(text: text)
            appendLog("剪贴板已同步到手机: kind=text, chars=\(text.count), translated=false")
        case .image(let snapshot, _):
            showClipboardOnOverlay(text: "", isImage: true)
            Task { @MainActor [weak self] in
                guard let converted = await Task.detached(priority: .utility, operation: {
                    ClipboardTracker.pngData(from: snapshot)
                }).value else { return }
                guard let self, self.mobileMode else { return }
                self.mobile?.sendClipboardImage(pngData: converted.data, width: converted.width, height: converted.height)
                self.appendLog("剪贴板已同步到手机: kind=image, bytes=\(converted.data.count), size=\(converted.width)x\(converted.height)")
            }
        }
    }

    private func handlePhoneClipboardText(id: Int64, raw: String, skipTranslation: Bool = false, receipt: MobileBridge.Receipt? = nil) {
        guard ClipboardText.fits(raw) else { receipt?(.failed, nil); return }
        let text = raw
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { receipt?(.failed, nil); return }
        let target = settings.targetLanguage
        if !skipTranslation,
           settings.translateSyncedClipboard,
           settings.translationBackend == .localHyMT,
           currentLoadedMTModelId != nil,
           !ClipboardTracker.shouldSkipClipboardTranslation(text: text, target: target),
           let bridge = asrBridge {
            let seq = nextClipTranslateSeq
            nextClipTranslateSeq -= 1
            pendingClipTranslations[seq] = (id, text, .toMac, receipt)
            bridge.translate(seq: seq, text: text, context: "", targetLang: target.promptName, sourceLang: "")
            return
        }
        let result = voiceInput.insertClipboardText(text)
        receipt?(result, nil)
        showClipboardOnOverlay(text: text)
        appendLog("已接收手机剪贴板: \(result.rawValue), kind=text, chars=\(text.count), translated=\(skipTranslation)")
    }

    private func handlePhoneClipboardImage(url: URL, byteCount: Int) -> VoiceInput.Result {
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return .failed }
        let result = voiceInput.insertClipboardImage(data)
        showClipboardOnOverlay(text: "", isImage: true)
        appendLog("已接收手机剪贴板: \(result.rawValue), kind=image, bytes=\(byteCount > 0 ? byteCount : data.count)")
        return result
    }

    private func finishClipboardTranslation(_ seq: Int, _ translated: String) {
        guard let pending = pendingClipTranslations.removeValue(forKey: seq) else { return }
        let original = pending.text
        let trimmed = translated.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalText = trimmed.isEmpty || trimmed == original ? original : Glossary(settings.glossary).apply(trimmed)
        let didTranslate = finalText != original
        if pending.target == .toMac {
            let result = voiceInput.insertClipboardText(finalText)
            showClipboardOnOverlay(text: finalText, original: didTranslate ? original : "")
            pending.receipt?(result, didTranslate ? finalText : nil)
            if pending.receipt == nil && didTranslate && pending.id > 0 {
                mobile?.updateClipboardItem(id: pending.id, text: finalText, original: original, translated: true)
            }
            appendLog("已接收手机剪贴板: \(result.rawValue), kind=text, chars=\(finalText.count), translated=\(didTranslate)")
            return
        }
        guard mobileMode else { return }
        mobile?.sendClipboardText(text: finalText, original: didTranslate ? original : nil, translated: didTranslate)
        showClipboardOnOverlay(text: finalText, original: didTranslate ? original : "")
        appendLog("剪贴板已同步到手机: kind=text, chars=\(finalText.count), translated=\(didTranslate)")
    }

    private func finishTranslation(_ seq: Int, _ value: String, _ ms: Int, warning: String? = nil) {
        guard let active = queue.active, active.seq == seq, let output = translating else { return }
        let owner = seqOwner[seq] ?? (mobileOnline ? .phoneCaption : .desktop)
        let targetName = settings.targetLanguage.promptName
        defer { finishRequest(seq) }
        if !value.isEmpty, let model = currentLoadedMTModelId {
            cachedMT = (output.utteranceId, output.text.trimmingCharacters(in: .whitespacesAndNewlines),
                        owner.isPhone ? "" : history.suffix(2).map(\.originalText).joined(separator: " "),
                        targetName, model, value)
        }
        if owner == .phoneDictation {
            let rawText = output.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let translated = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if translated.isEmpty || translated == rawText || warning != nil { integrity.translationFallback = true }
            stageDictationResult(output, text: rawText, translatedText: value.isEmpty ? rawText : value, segment: active.segment, mtMs: ms)
            return
        }
        if relevant(output) { publish(output, active.segment, value, ms, warning, owner: owner) }
    }

    private func publish(_ output: ASRTranscriptionOutput, _ segment: SpeechSegment,
                         _ translation: String, _ ms: Int, _ warning: String?, owner: StreamOwner = .desktop) {
        let display = translation.isEmpty || settings.translationBackend == .transcriptionOnly
            ? output.text : Glossary(settings.glossary).apply(translation)
        let entry = SubtitleEntry(id: UUID(), timestamp: Date(), startOffsetSec: timelineBase + segment.start,
                                  endOffsetSec: timelineBase + segment.end, originalText: output.text,
                                  translatedText: display, detectedLanguage: output.language,
                                  isFinal: output.isFinal, latencyMs: output.elapsedMs + ms)
        if owner.isPhone {
            if !entry.isFinal { draftCost = 0.5 * draftCost + 0.5 * Double(entry.latencyMs) / 1000 }
            publishMobile(entry, id: segment.id)
            lastMTLatencyMs = ms
            return
        }
        if output.isFinal {
            if draftID == segment.id { draftLine = nil; draftID = nil }
            appendLog("译文(\(ms)ms): \(display)")
            // API requests may finish in reverse order. Preserve the audio timeline.
            guard history.record(entry) else { return }
            finalLine = entry
        } else {
            draftCost = 0.5 * draftCost + 0.5 * Double(entry.latencyMs) / 1000
            if draftID == segment.id, let old = draftLine,
               old.translatedText.hasPrefix(display), display.count < old.translatedText.count { return }
            draftID = segment.id
            if draftLine?.translatedText != display || draftLine?.originalText != output.text { draftLine = entry }
        }
        lastMTLatencyMs = ms
        warningMessage = warning
    }

    #if PIPELINE_TESTS
    // Exercise the live path without opening a microphone or screen capture session.
    func replay(_ samples: [Float]) async throws {
        precondition(modelsReady && !isListening)
        resetPipeline()
        isListening = true
        for offset in stride(from: 0, to: samples.count, by: 320) {
            handleIncomingPCM(AudioFrame(Array(samples[offset..<min(offset + 320, samples.count)])))
            try await Task.sleep(for: .milliseconds(20))
        }
        stopListening()
    }
    #endif

    private static func inputDetailMessage(_ diagnostic: VoiceInput.Diagnostic) -> String {
        switch diagnostic.reason {
        case "ax_not_trusted":
            return "未获得辅助功能权限，已复制到剪贴板（重编或更新应用后请在系统设置重新勾选 SubPulse）"
        case "no_focused_element", "not_editable", "control_disabled":
            return "当前光标不在输入框内，已复制到剪贴板，可按 ⌘V 粘贴"
        case "image_combo_not_editable":
            return "当前光标不在输入框内，已保留剪贴板图片，请先点进输入框后再说"
        case "secure_field":
            return "检测到密码框，已跳过输入与复制"
        case "insert_failed":
            return "无法向当前控件写入，已复制到剪贴板"
        default:
            return diagnostic.result == .inserted ? "已直接输入到光标所在输入框" : ""
        }
    }

    private func shortModelName(_ full: String) -> String {
        ASRModelOption(rawValue: full)?.shortName ?? full.components(separatedBy: "/").last ?? full
    }

    private func appendLog(_ line: String) {
        let formatted = "[\(timestampString())] \(line)"
        statusLogLines.append(formatted)
        if statusLogLines.count > 60 {
            statusLogLines.removeFirst(statusLogLines.count - 60)
        }
        logQueue.async { Self.writeLog(formatted) }
    }

    nonisolated private static func writeLog(_ formatted: String) {
        let logURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/SubPulse.log")
        let data = (formatted + "\n").data(using: .utf8) ?? Data()
        if FileManager.default.fileExists(atPath: logURL.path),
           let handle = try? FileHandle(forWritingTo: logURL) {
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
            try? handle.close()
        } else {
            try? FileManager.default.createDirectory(
                at: logURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try? data.write(to: logURL)
        }
    }

    private func timestampString() -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f.string(from: Date())
    }
}
