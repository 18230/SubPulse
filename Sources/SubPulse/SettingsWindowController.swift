import AppKit
import SwiftUI

struct SettingsView: View {
    @ObservedObject var coordinator: SubtitleCoordinator
    @ObservedObject var settings: SettingsStore

    var body: some View {
        TabView(selection: $coordinator.selectedSettingsTab) {
            cacheTab
                .tag(0)
                .tabItem { Label("模型管理", systemImage: "internaldrive") }

            mobileTab
                .tag(1)
                .tabItem { Label("手机连接", systemImage: "iphone.radiowaves.left.and.right") }

            engineTab
                .tag(2)
                .tabItem { Label("引擎与音频", systemImage: "waveform") }

            translationTab
                .tag(3)
                .tabItem { Label("翻译与术语", systemImage: "globe") }

            appearanceTab
                .tag(4)
                .tabItem { Label("悬浮条样式", systemImage: "captions.bubble") }

            diagnosticsTab
                .tag(5)
                .tabItem { Label("状态与测试", systemImage: "wrench.and.screwdriver") }
        }
        .frame(width: 620, height: 530)
        .padding(14)
    }

    private var cacheTab: some View {
        let items = coordinator.cacheItems
        let needed = coordinator.requiredModels.filter { id in !items.contains { $0.id == id && $0.ready } }
        let bytes = items.reduce(Int64(0)) { $0 + $1.bytes }
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("本地模型").font(.title3.bold())
                    Text("已下载 \(items.filter(\.ready).count) 个 · \(fileSize(bytes))")
                        .foregroundStyle(.secondary).font(.caption)
                }
                Spacer()
                if coordinator.cacheBusy { ProgressView().controlSize(.small) }
                Button("刷新") { coordinator.refreshCache() }
                    .disabled(coordinator.cacheBusy || coordinator.preparingModels)
                if needed.isEmpty {
                    Button(coordinator.isListening ? "停止实时翻译" : "开始实时翻译") {
                        coordinator.toggleListening()
                    }.buttonStyle(.borderedProminent)
                    .disabled(coordinator.preparingModels || coordinator.starting || coordinator.demoRunning)
                } else {
                    Button("下载所选模型（\(needed.count)）") { coordinator.downloadModels() }
                        .buttonStyle(.borderedProminent)
                        .disabled(items.isEmpty || coordinator.cacheBusy || coordinator.modelControlsLocked)
                }
            }
            if let id = coordinator.downloadingID {
                HStack {
                    VStack(alignment: .leading, spacing: 5) {
                        let current = coordinator.downloadBytes
                        let total = coordinator.downloadTotal
                        HStack {
                            Text("正在下载 " + (id.components(separatedBy: "/").last ?? id)).lineLimit(1)
                            Spacer()
                            if total > 0 {
                                Text("\(fileSize(current)) / \(fileSize(total))").monospacedDigit()
                            }
                        }.font(.callout)
                        if total > 0 { ProgressView(value: Double(min(current, total)), total: Double(total)) }
                        else { ProgressView().progressViewStyle(.linear) }
                    }
                    Button("取消") { coordinator.cancelDownload() }
                }
            } else if let message = coordinator.cacheError ?? coordinator.loadingMessage ?? coordinator.warningMessage {
                Text(message).foregroundStyle(.secondary).lineLimit(2)
            } else {
                Text("本地双语字幕需要一个语音模型和一个翻译模型。下载完成后可离线使用。")
                    .foregroundStyle(.secondary)
            }
            List {
                Section("语音识别 · Qwen3-ASR") {
                    ForEach(items.filter { ASRModelOption(rawValue: $0.id) != nil }) { modelRow($0) }
                }
                Section("翻译 · 腾讯混元") {
                    ForEach(items.filter { MTModelOption(rawValue: $0.id) != nil }) { modelRow($0) }
                }
            }.listStyle(.inset)
            Text("模型保存在本机，更新应用时会保留。已选和正在使用的模型不能删除。")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(12)
        .onAppear { coordinator.refreshCache() }
    }

    private func fileSize(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private func modelRow(_ item: ModelCacheItem) -> some View {
        let selected = coordinator.requiredModels.contains(item.id)
        let busy = coordinator.modelControlsLocked || coordinator.cacheBusy || coordinator.loadingMessage != nil
        return HStack(spacing: 10) {
            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(selected ? Color.accentColor : .secondary)
            Text(item.name).lineLimit(1)
            Spacer()
            if item.ready {
                Text(item.size).foregroundStyle(.secondary).monospacedDigit()
                if selected {
                    Text("已选用").foregroundStyle(Color.accentColor).frame(width: 96)
                } else {
                    Button("选用") { coordinator.selectModel(item.id) }.disabled(busy).frame(width: 96)
                }
                Button(role: .destructive) { confirmRemoval(item) } label: {
                    Image(systemName: "trash")
                }
                .help("删除本地模型").disabled(busy || coordinator.protects(item.id))
            } else {
                Text(item.bytes > 0 ? "未完成" : "未下载").foregroundStyle(.secondary)
                Button(selected ? "下载" : "下载并选用") { coordinator.downloadModels(selecting: item.id) }
                    .disabled(busy).frame(width: 96)
                Image(systemName: "trash").hidden().padding(.horizontal, 8)
            }
        }.buttonStyle(.bordered).padding(.vertical, 3)
    }

    private func confirmRemoval(_ item: ModelCacheItem) {
        let alert = NSAlert()
        alert.messageText = "删除本地模型？"
        alert.informativeText = "将删除 SubPulse 本地的 \(item.name)（\(item.size)）。下次使用该模型时需要重新下载。"
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "删除").hasDestructiveAction = true
        if alert.runModal() == .alertSecondButtonReturn { coordinator.refreshCache(removing: item.id) }
    }

    private var mobileTab: some View {
        Form {
            if !coordinator.pendingDevices.isEmpty {
                Section("设备授权") {
                    Text("请核对手机显示的编号。允许后，此设备可使用实时翻译、语音输入和剪贴板同步。")
                        .font(.caption).foregroundStyle(.secondary)
                    ForEach(coordinator.pendingDevices) { device in
                        HStack {
                            Text(verbatim: device.name + " · " + device.ip)
                            Text(device.code).monospaced().bold()
                            Spacer()
                            Button("拒绝") { coordinator.decideDevice(device, action: "deny") }
                            Button("允许") { coordinator.decideDevice(device, action: "allow") }
                                .buttonStyle(.borderedProminent)
                        }
                    }
                }
            }
            Section("局域网连接") {
                LabeledContent("服务状态") {
                    HStack(spacing: 6) {
                        Circle()
                            .fill((coordinator.mobileOnline || !coordinator.mobilePeerIP.isEmpty) ? Color.green : (coordinator.mobileMode ? Color.blue : Color.secondary))
                            .frame(width: 8, height: 8)
                        Text(coordinator.mobileMode ? (coordinator.mobileMessage.isEmpty ? "服务已开启，等待手机" : coordinator.mobileMessage) : "服务已关闭")
                    }
                }
                HStack {
                    Picker("局域网 IP", selection: $coordinator.mobileHost) {
                        if coordinator.mobileAddresses.isEmpty { Text("未连接局域网").tag("") }
                        ForEach(coordinator.mobileAddresses, id: \.self) { Text($0).tag($0) }
                    }
                    Button("刷新") { coordinator.refreshAddresses() }
                }
                .disabled(coordinator.mobileMode)
                Toggle("手机服务", isOn: Binding(
                    get: { coordinator.mobileMode },
                    set: { enabled in
                        settings.autoStartMobile = enabled
                        if enabled { coordinator.startMobile() }
                        else { coordinator.stopMobile() }
                    }
                ))
                .help("开启后局域网手机自动连接并支持实时翻译与语音输入，下次启动会记住此状态。")
                .disabled(!coordinator.mobileMode && (coordinator.preparingModels || coordinator.starting || coordinator.demoRunning || coordinator.mobileHost.isEmpty))
            }

            if coordinator.mobileReady {
                Section("已授权设备") {
                    if coordinator.trustedDevices.isEmpty {
                        Text("打开手机上的 SubPulse，在这里确认首次连接。").foregroundStyle(.secondary)
                    }
                    ForEach(coordinator.trustedDevices) { device in
                        HStack {
                            Text(verbatim: device.name)
                            Text(device.code).monospaced().foregroundStyle(.secondary)
                            Spacer()
                            Button("撤销授权", role: .destructive) { coordinator.decideDevice(device, action: "revoke") }
                        }
                    }
                }
            }

            Section("字幕与权限") {
                Picker("字幕显示", selection: Binding(
                    get: { settings.mobileDisplay }, set: { coordinator.setMobileDisplay($0) }
                )) {
                    ForEach(MobileDisplay.allCases, id: \.self) { destination in
                        Text(destination.title).tag(destination)
                    }
                }
                .pickerStyle(.segmented)
                .help("控制手机实时翻译字幕显示在手机还是电脑上。")

                TimelineView(.periodic(from: .now, by: 2)) { _ in
                    if VoiceInput.trusted {
                        LabeledContent("辅助功能权限") {
                            Text("已授权（有输入框直接输入，否则进剪贴板）")
                                .font(.caption)
                                .foregroundStyle(.green)
                        }
                    } else {
                        LabeledContent("辅助功能权限") {
                            HStack(spacing: 8) {
                                Text("未授权，当前仅复制到剪贴板")
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                                Button("打开设置") { VoiceInput.openPermissions() }
                            }
                        }
                    }
                }

                if !coordinator.lastInputDetail.isEmpty {
                    Text(coordinator.lastInputDetail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Toggle("说话时自动压低 Mac 音量", isOn: $settings.duckVolumeWhileDictating)
                    .help("手机按住语音输入期间临时降低系统输出音量，松手或断开后平滑恢复。")

                Toggle("语音附带剪贴板", isOn: $settings.clipboardVoiceCombo)
                    .help("开启后，开始说话前 15 秒内在 Mac 上复制的文字或图片会随语音一起输入。")

                Toggle("电脑剪贴板同步到手机（最新 10 条）", isOn: $settings.syncClipboardToPhone)
                    .help("开启后，在电脑上复制的文字与图片会自动同步到手机端「剪贴板」选项卡，供随时查看、复制或保存图片。")

                Toggle("同步剪贴板时自动翻译（仅文本）", isOn: $settings.translateSyncedClipboard)
                    .help("开启后，电脑与手机互相发送的文本会按全局目标语言在本地翻译；图片不翻译，同语种自动跳过。手机发回电脑时，有输入框直接输入，否则写入剪贴板。")

                Picker("语音标点", selection: $settings.dictationPunctuation) {
                    ForEach(DictationPunctuation.allCases, id: \.self) { style in
                        Text(style.title).tag(style)
                    }
                }
                .pickerStyle(.segmented)
                .help("简洁标点省略末尾句号，保留问号和感叹号。只影响语音输入。")

                Toggle("数字格式化", isOn: $settings.formatDictationNumbers)
                    .help("将明确的中文数字、日期、时间和金额转成阿拉伯数字，例如下午三点半转为下午3:30。")

                Toggle("口语整理", isOn: $settings.cleanDictationFillers)
                    .help("去除句子中独立的嗯、呃等停顿词，保留单独的回应和引用内容。")

                Toggle("语音输入时自动翻译", isOn: $settings.translateVoiceInput)
                    .help("开启后，手机语音输入会使用本地模型翻译为目标语言。关闭后只输入识别出的原文。")
            }

            Section("实时状态") {
                if coordinator.mobileOnline {
                    HStack {
                        Text(coordinator.isSpeechActive ? "正在识别人声" : (coordinator.mobileSource == .system ? "已连接 · 实时翻译" : "已连接 · 语音输入"))
                        Spacer()
                        ProgressView(value: Double(coordinator.audioLevel)).frame(width: 220)
                    }
                } else {
                    Text("同一局域网下，手机会自动发现电脑，首次连接时在电脑端授权即可。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { if !coordinator.mobileMode { coordinator.refreshAddresses() } }
    }

    private var engineTab: some View {
        Form {
            Section("语音识别模型（Apple MLX 本地免费）") {
                Picker("识别模型", selection: $settings.selectedModel) {
                    ForEach(ASRModelOption.allCases) { opt in
                        Text(opt.displayName).tag(opt)
                    }
                }
                .disabled(coordinator.modelControlsLocked)

                Picker("源语言", selection: $settings.sourceLanguage) {
                    ForEach(SourceLanguageOption.allCases) { opt in
                        Text(opt.displayName).tag(opt)
                    }
                }

                Picker("切句节奏", selection: $settings.latencyMode) {
                    ForEach(LatencyMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }

                Toggle("Silero 智能人声检测", isOn: $settings.smartVAD)
                Text("优先使用本地模型，仅在模型缺失或缓存不完整时下载。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("音频来源") {
                Picker("音频来源", selection: $settings.audioSource) {
                    ForEach(AudioSourceOption.allCases) { src in
                        Text(src.displayName).tag(src)
                    }
                }
                .disabled(coordinator.starting || coordinator.preparingModels || coordinator.mobileOnline)
                .onChange(of: settings.audioSource) { _, newValue in
                    coordinator.switchAudioSource(newValue)
                }

                HStack {
                    Text("实时音量")
                    ProgressView(value: Double(coordinator.audioLevel))
                    Text(coordinator.isSpeechActive ? "说话中" : "静音")
                        .font(.caption)
                        .foregroundStyle(coordinator.isSpeechActive ? .green : .secondary)
                        .frame(width: 48, alignment: .trailing)
                }

                Button("打开系统「录屏与系统录音」权限设置") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .font(.caption)
            }
        }
        .formStyle(.grouped)
    }

    private var translationTab: some View {
        Form {
            Section("翻译引擎") {
                Picker("翻译目标语言", selection: $settings.targetLanguage) {
                    ForEach(TargetLanguageOption.allCases) { opt in
                        Text(opt.displayName).tag(opt)
                    }
                }
                Text("电脑和手机字幕使用此目标语言。手机语音输入开启自动翻译后也使用此语言。同语种自动跳过翻译。")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Toggle("手机语音输入翻译为目标语言", isOn: $settings.translateVoiceInput)
                    .help("开启后，手机语音输入的语言与目标语言不同时，会自动用本地模型翻译后再显示在悬浮框并输入光标处。")

                Picker("翻译方式", selection: $settings.translationBackend) {
                    ForEach(TranslationBackend.allCases) { b in
                        Text(b.displayName).tag(b)
                    }
                }
                .disabled(coordinator.modelControlsLocked)
                .onChange(of: settings.translationBackend) { _, _ in
                    coordinator.changeTranslationBackend()
                }

                if settings.translationBackend == .localHyMT {
                    Picker("本地翻译模型", selection: $settings.selectedMTModel) {
                        ForEach(MTModelOption.allCases) { opt in
                            Text(opt.displayName).tag(opt)
                        }
                    }
                    .disabled(coordinator.modelControlsLocked)

                    Text("基于腾讯混元 HY-MT 开源专用翻译模型（支持 33+ 语种互译，特别擅长中英/中日/中韩及混说翻译成简体中文）。已缓存的模型离线加载，无需 API Key。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if settings.translationBackend == .openAICompatible {
                    TextField("Base URL", text: $settings.apiBaseURL, prompt: Text("https://api.siliconflow.cn/v1"))
                    SecureField("API Key", text: $settings.apiKey, prompt: Text("sk-...（本地 Ollama 可留空）"))
                    TextField("模型名称", text: $settings.apiModel, prompt: Text("Qwen/Qwen2.5-7B-Instruct"))
                    Text("自动携带前 2 句作为上下文参考，且不重复输出上文。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Section("自定义术语") {
                Text("每行一条，例如 SubPulse=字幕助手。原词用于提示语音识别，并替换译文中保留的原词。")
                    .font(.caption).foregroundStyle(.secondary)
                TextEditor(text: $settings.glossary).font(.body.monospaced()).frame(height: 96)
            }
        }
        .formStyle(.grouped)
    }

    private var appearanceTab: some View {
        Form {
            Section("悬浮字幕条") {
                Toggle("显示原始语言小字（双语对照）", isOn: $settings.showOriginalLine)
                Toggle("鼠标穿透锁定（解锁请点菜单栏图标）", isOn: $settings.clickThrough)
                Toggle("显示悬浮条", isOn: Binding(
                    get: { settings.isOverlayVisible }, set: { coordinator.setOverlayVisible($0) }
                ))

                HStack {
                    Text("中文字号")
                    Slider(value: $settings.overlayFontSize, in: 14...36, step: 1)
                    Text("\(Int(settings.overlayFontSize))pt")
                        .frame(width: 40, alignment: .trailing)
                }

                HStack {
                    Text("背景不透明度")
                    Slider(value: $settings.overlayOpacity, in: 0.0...0.95, step: 0.05)
                    Text("\(Int(settings.overlayOpacity * 100))%")
                        .frame(width: 40, alignment: .trailing)
                }

                HStack {
                    Text("悬浮条宽度")
                    Slider(value: $settings.overlayWidth, in: 460...1280, step: 20)
                    Text("\(Int(settings.overlayWidth))px")
                        .frame(width: 52, alignment: .trailing)
                }
            }
        }
        .formStyle(.grouped)
    }

    private var diagnosticsTab: some View {
        Form {
            Section("运行状态") {
                LabeledContent("引擎状态", value: coordinator.status.label)
                LabeledContent("最近识别耗时", value: coordinator.lastLatencyMs > 0 ? "\(coordinator.lastLatencyMs) ms" : "—")
                LabeledContent("最近翻译耗时", value: coordinator.lastMTLatencyMs > 0 ? "\(coordinator.lastMTLatencyMs) ms" : "—")
                LabeledContent("实时率 (RTF)", value: coordinator.lastRTF > 0 ? String(format: "%.3f（%.0fx 实时）", coordinator.lastRTF, 1.0 / max(0.001, coordinator.lastRTF)) : "—")

                HStack {
                    Button(coordinator.isListening ? "停止实时翻译" : "开始实时翻译") {
                        coordinator.toggleListening()
                    }
                    Button("运行英文语音演示测试") {
                        coordinator.runDemoTest()
                    }
                }
            }

            Section("引擎日志") {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(coordinator.statusLogLines.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                        }
                    }
                }
                .frame(height: 180)
            }
        }
        .formStyle(.grouped)
    }
}

@MainActor
final class SettingsWindowController {
    private var window: NSWindow?
    private let coordinator: SubtitleCoordinator
    private let settings: SettingsStore

    init(coordinator: SubtitleCoordinator, settings: SettingsStore) {
        self.coordinator = coordinator
        self.settings = settings
    }

    func show() {
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let hosting = NSHostingView(
            rootView: SettingsView(
                coordinator: coordinator,
                settings: settings
            )
        )
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 650, height: 570),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "SubPulse 设置"
        window.contentView = hosting
        window.center()
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.window = window
    }
}
