import AppKit
import Combine

@MainActor
final class StatusBarController: NSObject {
    private let statusItem: NSStatusItem
    private let coordinator: SubtitleCoordinator
    private let settings: SettingsStore
    private var cancellables: Set<AnyCancellable> = []

    var onOpenHistory: (() -> Void)?
    var onOpenSettings: (() -> Void)?
    var onQuit: (() -> Void)?

    init(coordinator: SubtitleCoordinator, settings: SettingsStore) {
        self.coordinator = coordinator
        self.settings = settings
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()

        updateIcon(listening: false)
        rebuildMenu()

        coordinator.$isListening
            .receive(on: DispatchQueue.main)
            .sink { [weak self] listening in
                self?.updateIcon(listening: listening)
                self?.rebuildMenu()
            }
            .store(in: &cancellables)

        coordinator.$status
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.rebuildMenu()
            }
            .store(in: &cancellables)

        settings.$clickThrough
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.rebuildMenu()
            }
            .store(in: &cancellables)

        settings.$latencyMode
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.rebuildMenu()
            }
            .store(in: &cancellables)

        settings.$targetLanguage
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.rebuildMenu()
            }
            .store(in: &cancellables)

        settings.$isOverlayVisible
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.rebuildMenu()
            }
            .store(in: &cancellables)
    }

    private func updateIcon(listening: Bool) {
        guard let button = statusItem.button else { return }
        let symbol = listening ? "captions.bubble.fill" : "captions.bubble"
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "SubPulse")
        image?.isTemplate = true
        button.image = image
        button.toolTip = listening ? "SubPulse 实时翻译中" : "SubPulse 实时双语字幕"
    }

    private func rebuildMenu() {
        let menu = NSMenu()

        let header = NSMenuItem(title: "SubPulse · \(coordinator.status.label)", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())

        let toggleListen = NSMenuItem(
            title: coordinator.isListening ? "停止实时翻译" : "开始实时翻译",
            action: #selector(toggleListening),
            keyEquivalent: ""
        )
        toggleListen.target = self
        menu.addItem(toggleListen)

        let lockItem = NSMenuItem(
            title: settings.clickThrough ? "解锁悬浮条拖动" : "开启鼠标穿透锁定",
            action: #selector(toggleLock),
            keyEquivalent: ""
        )
        lockItem.target = self
        menu.addItem(lockItem)

        let overlayItem = NSMenuItem(
            title: settings.isOverlayVisible ? "隐藏悬浮字幕条" : "显示悬浮字幕条",
            action: #selector(toggleOverlay),
            keyEquivalent: ""
        )
        overlayItem.target = self
        menu.addItem(overlayItem)

        menu.addItem(.separator())

        let modeMenu = NSMenu()
        for mode in LatencyMode.allCases {
            let item = NSMenuItem(title: mode.displayName, action: #selector(selectMode(_:)), keyEquivalent: "")
            item.representedObject = mode.rawValue
            item.target = self
            item.state = (settings.latencyMode == mode) ? .on : .off
            modeMenu.addItem(item)
        }
        let modeRoot = NSMenuItem(title: "切句模式：\(settings.latencyMode.shortName)", action: nil, keyEquivalent: "")
        modeRoot.submenu = modeMenu
        menu.addItem(modeRoot)

        let langMenu = NSMenu()
        for lang in TargetLanguageOption.quickMenuItems {
            let item = NSMenuItem(title: lang.displayName, action: #selector(selectTargetLanguage(_:)), keyEquivalent: "")
            item.representedObject = lang.rawValue
            item.target = self
            item.state = (settings.targetLanguage == lang) ? .on : .off
            langMenu.addItem(item)
        }
        let langRoot = NSMenuItem(title: "目标语言：\(settings.targetLanguage.promptName)", action: nil, keyEquivalent: "")
        langRoot.submenu = langMenu
        menu.addItem(langRoot)

        let historyItem = NSMenuItem(title: "回看历史字幕 / 导出…", action: #selector(openHistory), keyEquivalent: "")
        historyItem.target = self
        menu.addItem(historyItem)

        let demoItem = NSMenuItem(title: "运行演示测试音频", action: #selector(runDemo), keyEquivalent: "")
        demoItem.target = self
        menu.addItem(demoItem)

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(title: "设置…", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        let quitItem = NSMenuItem(title: "退出 SubPulse", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
    }

    @objc private func toggleListening() { coordinator.toggleListening() }
    @objc private func toggleLock() { settings.clickThrough.toggle() }
    @objc private func toggleOverlay() { coordinator.setOverlayVisible(!settings.isOverlayVisible) }
    @objc private func openHistory() { onOpenHistory?() }
    @objc private func openSettings() { onOpenSettings?() }
    @objc private func runDemo() { coordinator.runDemoTest() }
    @objc private func quitApp() { onQuit?() }

    @objc private func selectMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let mode = LatencyMode(rawValue: raw) else { return }
        settings.latencyMode = mode
    }

    @objc private func selectTargetLanguage(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let lang = TargetLanguageOption(rawValue: raw) else { return }
        settings.targetLanguage = lang
    }
}
