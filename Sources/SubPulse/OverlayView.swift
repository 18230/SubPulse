import SwiftUI
import AppKit

/// Native AppKit drag surface placed behind SwiftUI content so borderless panels
/// drag reliably on the very first click even when another app is active.
struct WindowDragArea: NSViewRepresentable {
    var enabled: Bool

    func makeNSView(context: Context) -> DragRegionNSView {
        let view = DragRegionNSView()
        view.isDragEnabled = enabled
        return view
    }

    func updateNSView(_ nsView: DragRegionNSView, context: Context) {
        nsView.isDragEnabled = enabled
    }
}

final class DragRegionNSView: NSView {
    var isDragEnabled: Bool = true {
        didSet { window?.invalidateCursorRects(for: self) }
    }

    override var mouseDownCanMoveWindow: Bool { isDragEnabled }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        return isDragEnabled
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if isDragEnabled {
            addCursorRect(bounds, cursor: .openHand)
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard isDragEnabled, let window = self.window else {
            super.mouseDown(with: event)
            return
        }
        NSCursor.closedHand.push()
        defer { NSCursor.pop() }
        window.performDrag(with: event)
    }
}

private extension OverlayFontOption {
    func swiftUIFont(size: CGFloat, emphasized: Bool) -> Font {
        if let name = postScriptName, NSFont(name: name, size: size) != nil {
            return .custom(name, size: size)
        }
        return .system(size: size, weight: emphasized ? .medium : .regular)
    }
}

private enum OverlayLink {
    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    static func extractURL(from text: String) -> URL? {
        guard let detector else { return nil }
        let ns = text as NSString
        let matches = detector.matches(in: text, range: NSRange(location: 0, length: ns.length))
        for match in matches {
            guard let url = match.url,
                  let scheme = url.scheme?.lowercased(),
                  (scheme == "http" || scheme == "https"),
                  let host = url.host, !host.isEmpty else { continue }
            return url
        }
        return nil
    }
}

@MainActor
private final class OverlayUIState: ObservableObject {
    @Published var isHovering = false
    @Published var hoveredButton: String?
    @Published var justCopied = false
    @Published var frozenLine: SubtitleEntry?
    @Published var frozenPreviousText: String?
    private var resetCopyTask: Task<Void, Never>?

    func flashCopied() {
        justCopied = true
        resetCopyTask?.cancel()
        resetCopyTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1200))
            guard !Task.isCancelled else { return }
            self?.justCopied = false
        }
    }

    func clearFreeze() {
        frozenLine = nil
        frozenPreviousText = nil
    }
}

struct OverlayView: View {
    @ObservedObject var coordinator: SubtitleCoordinator
    @ObservedObject var settings: SettingsStore
    @ObservedObject private var uiState = OverlayUIState()

    var onOpenHistory: () -> Void
    var onOpenSettings: () -> Void
    var onToggleLock: () -> Void
    var onClose: () -> Void
    var onHeightChange: ((CGFloat) -> Void)?

    private let pillCornerRadius: CGFloat = 12

    private var showTopBar: Bool {
        !settings.clickThrough && uiState.isHovering
    }

    // Narrow symmetrical padding keeps nearly the full bar width usable (~46 Chinese chars/line at 720px).
    // Hover controls float above the top-right corner with a dark circular backdrop so center text never shifts.
    private let contentSidePadding: CGFloat = 22

    private func displayLineText(_ text: String, hasURL: Bool) -> String {
        guard hasURL, text.count > 44 else { return text }
        return String(text.prefix(43)) + "…"
    }

    private func overlayIconButton(
        symbol: String,
        label: String,
        tint: Color = Color.white.opacity(0.92),
        alignTrailing: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 20, height: 20)
                .background(Color.black.opacity(uiState.hoveredButton == label ? 0.82 : 0.62), in: Circle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside {
                uiState.hoveredButton = label
            } else if uiState.hoveredButton == label {
                uiState.hoveredButton = nil
            }
        }
        .overlay(alignment: alignTrailing ? .topTrailing : .top) {
            if uiState.hoveredButton == label {
                Text(label)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.95))
                    .fixedSize()
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.black.opacity(0.78), in: Capsule())
                    .offset(y: 22)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .zIndex(uiState.hoveredButton == label ? 10 : 0)
    }

    private var isFrozen: Bool {
        uiState.isHovering && !settings.clickThrough && coordinator.isLiveOverlayLine && uiState.frozenLine != nil
    }

    private var displayedLine: SubtitleEntry? {
        if isFrozen { return uiState.frozenLine }
        return coordinator.overlayLine
    }

    private var displayedPreviousText: String? {
        if isFrozen { return uiState.frozenPreviousText }
        return coordinator.previousOverlaySubtitleText
    }

    var body: some View {
        // Keep the overlay bar always visible unless explicitly hidden by the user.
        // Single clean rounded bar; controls fade in INSIDE the top corners on hover
        // without pushing text down or adding any extra floating bar outside.
        VStack(spacing: 2) {
            if coordinator.desktopDictationNotice == nil, let line = displayedLine {
                if coordinator.isOverlayImageLine {
                    HStack(spacing: 6) {
                        Image(systemName: "photo")
                            .font(.system(size: settings.overlayFontSize, weight: .medium))
                            .foregroundStyle(Color(white: 0.90))
                        Text("图片")
                            .font(settings.overlayFont.swiftUIFont(size: settings.overlayFontSize, emphasized: true))
                            .tracking(0.25)
                            .foregroundStyle(Color.white)
                    }
                    .shadow(color: .black.opacity(0.65), radius: 1.2, x: 0, y: 1)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 11)
                    .allowsHitTesting(false)
                } else {
                    let linkURL = line.isFinal
                        ? (OverlayLink.extractURL(from: line.translatedText) ?? OverlayLink.extractURL(from: line.originalText))
                        : nil
                    VStack(spacing: 2) {
                        if let prevText = displayedPreviousText {
                            Text(prevText)
                                .font(settings.overlayFont.swiftUIFont(size: max(11, settings.overlayFontSize - 1.5), emphasized: false))
                                .tracking(0.15)
                                .foregroundStyle(Color.white.opacity(0.62))
                                .lineLimit(1)
                                .truncationMode(.head)
                                .multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)
                                .shadow(color: .black.opacity(0.55), radius: 1.0, x: 0, y: 1)
                                .allowsHitTesting(false)
                        }

                        if settings.showOriginalLine, !line.originalText.isEmpty, line.originalText != line.translatedText {
                            Text(line.originalText)
                                .font(settings.overlayFont.swiftUIFont(size: max(11, settings.overlayFontSize * 0.58), emphasized: false))
                                .italic(!line.isFinal)
                                .foregroundStyle(!line.isFinal ? Color(white: 0.85) : Color.white)
                                .lineLimit(1)
                                .truncationMode(.head)
                                .multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)
                                .shadow(color: .black.opacity(0.55), radius: 1.0, x: 0, y: 1)
                                .allowsHitTesting(false)
                        }

                        if !line.isFinal {
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(Color(red: 0.35, green: 0.85, blue: 1.0))
                                    .frame(width: 5.5, height: 5.5)
                                Text(line.translatedText)
                                    .font(settings.overlayFont.swiftUIFont(size: max(14, settings.overlayFontSize * 0.92), emphasized: false))
                                    .tracking(0.2)
                                    .italic()
                                    .foregroundStyle(Color(white: 0.92))
                                    .lineLimit(1)
                                    .truncationMode(.head)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .shadow(color: .black.opacity(0.60), radius: 1.2, x: 0, y: 1)
                            }
                            .allowsHitTesting(false)
                        } else {
                            HStack(spacing: 6) {
                                Text(displayLineText(line.translatedText, hasURL: linkURL != nil))
                                    .font(settings.overlayFont.swiftUIFont(size: settings.overlayFontSize, emphasized: true))
                                    .tracking(0.25)
                                    .foregroundStyle(Color.white)
                                    .lineLimit(linkURL != nil ? 1 : 2)
                                    .truncationMode(.tail)
                                    .multilineTextAlignment(.center)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .shadow(color: .black.opacity(0.65), radius: 1.2, x: 0, y: 1)
                                    .allowsHitTesting(false)

                                if let linkURL, !settings.clickThrough {
                                    let arrowSize = max(12, settings.overlayFontSize * 0.92)
                                    Button(action: { NSWorkspace.shared.open(linkURL) }) {
                                        Image(systemName: "arrow.up.right.square")
                                            .font(.system(size: arrowSize, weight: .medium))
                                            .foregroundStyle(Color(red: 0.38, green: 0.90, blue: 0.72))
                                            .shadow(color: .black.opacity(0.95), radius: 2, x: 0, y: 1)
                                    }
                                    .buttonStyle(.plain)
                                    .onHover { inside in
                                        if inside {
                                            uiState.hoveredButton = "打开链接"
                                        } else if uiState.hoveredButton == "打开链接" {
                                            uiState.hoveredButton = nil
                                        }
                                    }
                                    .overlay(alignment: .top) {
                                        if uiState.hoveredButton == "打开链接" {
                                            Text("打开链接")
                                                .font(.system(size: 10, weight: .medium))
                                                .foregroundStyle(Color.white.opacity(0.95))
                                                .fixedSize()
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 1.5)
                                                .background(Color.black.opacity(0.78), in: Capsule())
                                                .offset(y: arrowSize + 2)
                                                .allowsHitTesting(false)
                                                .transition(.opacity)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, contentSidePadding)
                    .padding(.vertical, 11)
                }
            } else {
                HStack(spacing: 8) {
                    Circle()
                        .fill(statusDotColor)
                        .frame(width: 7, height: 7)

                    Text(placeholderTitle)
                        .font(settings.overlayFont.swiftUIFont(size: max(13, settings.overlayFontSize * 0.72), emphasized: true))
                        .tracking(0.2)
                        .foregroundStyle(isMissingModels ? Color(red: 1.0, green: 0.88, blue: 0.35) : Color.white)
                        .lineLimit(1)
                        .shadow(color: .black.opacity(0.60), radius: 1.2, x: 0, y: 1)

                    if isMissingModels && !settings.clickThrough {
                        Button(action: {
                            coordinator.selectedSettingsTab = 0
                            onOpenSettings()
                        }) {
                            Text("去下载")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Color.black.opacity(0.9))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 3)
                                .background(Color(red: 1.0, green: 0.86, blue: 0.35), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .help("打开设置「模型管理」手动下载模型")
                    } else if !settings.clickThrough && coordinator.downloadingID == nil && coordinator.desktopDictationNotice == nil {
                        Text("· 可直接拖动调整位置")
                            .font(.system(size: 11, weight: .regular))
                            .foregroundStyle(Color(white: 0.80))
                            .lineLimit(1)
                            .shadow(color: .black.opacity(0.85), radius: 1.5, x: 0, y: 1)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 11)
                .allowsHitTesting(isMissingModels && !settings.clickThrough)
            }

            if !coordinator.mobileMode, !isMissingModels || coordinator.overlayLine != nil,
               let warn = coordinator.warningMessage, !warn.isEmpty {
                Text(warn)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Color(red: 1.0, green: 0.88, blue: 0.35))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 4)
                    .shadow(color: .black.opacity(0.95), radius: 2, x: 0, y: 1)
                    .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 58)
        .background(
            ZStack {
                // Pure rounded background — opacity slider ONLY affects this fill, never the text
                RoundedRectangle(cornerRadius: pillCornerRadius, style: .continuous)
                    .fill(Color.black.opacity(settings.overlayOpacity))
                    .allowsHitTesting(false)

                if !settings.clickThrough {
                    WindowDragArea(enabled: true)
                }
            }
        )
        .overlay(alignment: .topLeading) {
            if isFrozen {
                HStack(spacing: 3) {
                    Image(systemName: "pause.fill")
                        .font(.system(size: 8, weight: .bold))
                    Text("已定格")
                        .font(.system(size: 9.5, weight: .medium))
                }
                .foregroundStyle(Color.white.opacity(0.92))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.black.opacity(0.62), in: Capsule())
                .padding(.top, 5)
                .padding(.leading, 7)
                .allowsHitTesting(false)
                .transition(.opacity)
            } else if coordinator.desktopDictationNotice == nil,
                      coordinator.isListening, coordinator.mobileOnline, !coordinator.isDictating,
                      displayedLine != nil {
                HStack(spacing: 3) {
                    Circle()
                        .fill(Color.orange)
                        .frame(width: 5, height: 5)
                    Text("手机实时翻译占用中")
                        .font(.system(size: 9.5, weight: .medium))
                }
                .foregroundStyle(Color(red: 1.0, green: 0.90, blue: 0.55))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.black.opacity(0.62), in: Capsule())
                .padding(.top, 5)
                .padding(.leading, 7)
                .allowsHitTesting(false)
                .transition(.opacity)
            }
        }
        .overlay(alignment: .topTrailing) {
            // Compact icon-only controls with tooltip pill directly beneath the hovered icon.
            HStack(spacing: 3) {
                if coordinator.desktopDictationNotice == nil,
                   !coordinator.isOverlayImageLine,
                   let line = displayedLine,
                   !line.translatedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    overlayIconButton(
                        symbol: uiState.justCopied ? "checkmark" : "doc.on.doc",
                        label: uiState.justCopied ? "已复制" : "复制",
                        tint: uiState.justCopied ? Color(red: 0.35, green: 0.92, blue: 0.65) : Color.white.opacity(0.92)
                    ) {
                        coordinator.copyOverlayText(line.translatedText)
                        uiState.flashCopied()
                        uiState.hoveredButton = "已复制"
                    }
                }

                if coordinator.pinnedLine != nil {
                    overlayIconButton(symbol: "pin.slash", label: "取消置顶") {
                        coordinator.unpinOverlay()
                    }
                }

                overlayIconButton(symbol: "clock.arrow.circlepath", label: "历史", action: onOpenHistory)
                overlayIconButton(symbol: "slider.horizontal.3", label: "设置", action: onOpenSettings)
                overlayIconButton(symbol: "lock.open", label: "锁定", action: onToggleLock)
                overlayIconButton(symbol: "xmark", label: "隐藏", alignTrailing: true, action: onClose)
            }
            .padding(.top, 5)
            .padding(.trailing, 7)
            .opacity(showTopBar ? 1.0 : 0.0)
            .allowsHitTesting(showTopBar)
            .animation(.easeInOut(duration: 0.14), value: showTopBar)
            .animation(.easeInOut(duration: 0.10), value: uiState.hoveredButton)
        }
        .clipShape(RoundedRectangle(cornerRadius: pillCornerRadius, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: pillCornerRadius, style: .continuous))
        .background(
            GeometryReader { geo in
                Color.clear
                    .onAppear { onHeightChange?(geo.size.height) }
                    .onChange(of: geo.size.height) { _, newHeight in
                        onHeightChange?(newHeight)
                    }
            }
        )
        .onHover { hovering in
            uiState.isHovering = hovering
            if hovering {
                if !settings.clickThrough && coordinator.isLiveOverlayLine {
                    uiState.frozenLine = coordinator.overlayLine
                    uiState.frozenPreviousText = coordinator.previousOverlaySubtitleText
                }
            } else {
                uiState.hoveredButton = nil
                uiState.clearFreeze()
            }
        }
        .onChange(of: coordinator.isLiveOverlayLine) { _, isLive in
            if !isLive { uiState.clearFreeze() }
        }
        .onChange(of: settings.clickThrough) { _, locked in
            if locked {
                uiState.isHovering = false
                uiState.hoveredButton = nil
                uiState.clearFreeze()
            }
        }
        .animation(.easeInOut(duration: displayedLine?.isFinal == true ? 0.15 : 0.10),
                   value: displayedLine?.id)
    }

    private var isMissingModels: Bool {
        coordinator.downloadingID == nil && !coordinator.missingRequiredModelNames.isEmpty
    }

    private var statusDotColor: Color {
        if let notice = coordinator.desktopDictationNotice {
            if notice.contains("正在录音") { return Color(red: 0.24, green: 0.90, blue: 0.56) }
            if notice.contains("正在识别") || notice.contains("准备") { return .orange }
            return Color.white
        }
        if coordinator.downloadingID != nil || isMissingModels { return .orange }
        if case .error = coordinator.status { return .red }
        if case .loadingModel = coordinator.status { return .orange }
        if coordinator.isListening && coordinator.mobileOnline && !coordinator.isDictating {
            return .orange
        }
        if coordinator.isListening {
            return coordinator.isSpeechActive
                ? Color(red: 0.24, green: 0.90, blue: 0.56)
                : Color(red: 0.35, green: 0.82, blue: 1.0)
        }
        return Color.white
    }

    private var placeholderTitle: String {
        if let notice = coordinator.desktopDictationNotice {
            return notice
        }
        if let id = coordinator.downloadingID {
            let name = id.components(separatedBy: "/").last ?? id
            if coordinator.downloadTotal > 0 {
                let pct = Int(min(100, Double(coordinator.downloadBytes) / Double(coordinator.downloadTotal) * 100))
                return "正在下载模型 \(name)（\(pct)%）"
            }
            return "正在下载模型 \(name)…"
        }
        if isMissingModels {
            return "尚未下载本地模型，请先在「模型管理」手动下载"
        }
        if coordinator.isListening && coordinator.mobileOnline && !coordinator.isDictating {
            return "手机实时翻译占用中 · 已暂停电脑监听"
        }
        if coordinator.isListening {
            return coordinator.isSpeechActive ? "正在识别语音…" : "正在监听\(settings.audioSource.displayName)…"
        }
        if coordinator.mobileMode {
            // Never show phone connection status in the floating overlay.
            return "SubPulse"
        }
        switch coordinator.status {
        case .idle:
            return "SubPulse 已就绪 · 点击菜单栏开始实时翻译"
        case .starting:
            return "正在启动本地语音引擎…"
        case .loadingModel(let msg):
            return msg
        case .ready(let model):
            return "模型 \(model) 就绪 · 等待播放声音"
        case .running:
            return coordinator.isSpeechActive ? "正在识别语音…" : "正在监听\(settings.audioSource.displayName)…"
        case .error:
            return "启动遇到问题，请打开设置查看"
        }
    }
}
