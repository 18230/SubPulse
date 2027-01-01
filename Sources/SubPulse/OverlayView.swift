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

@MainActor
private final class OverlayUIState: ObservableObject {
    @Published var isHovering = false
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

    var body: some View {
        // Keep the overlay bar always visible unless explicitly hidden by the user.
        // Single clean rounded bar; controls fade in INSIDE the top corners on hover
        // without pushing text down or adding any extra floating bar outside.
        VStack(spacing: 2) {
            if coordinator.desktopDictationNotice == nil, let line = coordinator.overlayLine {
                VStack(spacing: 2) {
                    if settings.showOriginalLine, !line.originalText.isEmpty, line.originalText != line.translatedText {
                        Text(line.originalText)
                            .font(.system(size: max(11, settings.overlayFontSize * 0.58), weight: .regular))
                            .italic(!line.isFinal)
                            .foregroundStyle(!line.isFinal ? Color(white: 0.85) : Color.white)
                            .lineLimit(1)
                            .truncationMode(.head)
                            .multilineTextAlignment(.center)
                            .shadow(color: .black.opacity(0.95), radius: 2, x: 0, y: 1)
                    }

                    if !line.isFinal {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(Color(red: 0.35, green: 0.85, blue: 1.0))
                                .frame(width: 5.5, height: 5.5)
                            Text(line.translatedText)
                                .font(.system(size: max(14, settings.overlayFontSize * 0.92), weight: .medium))
                                .italic()
                                .foregroundStyle(Color(white: 0.92))
                                .lineLimit(1)
                                .truncationMode(.head)
                                .shadow(color: .black.opacity(0.95), radius: 2.5, x: 0, y: 1)
                        }
                    } else {
                        Text(line.translatedText)
                            .font(.system(size: settings.overlayFontSize, weight: .semibold))
                            .foregroundStyle(Color.white)
                            .lineLimit(2)
                            .multilineTextAlignment(.center)
                            .shadow(color: .black.opacity(0.95), radius: 3, x: 0, y: 1)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 8)
                .allowsHitTesting(false)
            } else {
                HStack(spacing: 8) {
                    Circle()
                        .fill(statusDotColor)
                        .frame(width: 7, height: 7)

                    Text(placeholderTitle)
                        .font(.system(size: max(13, settings.overlayFontSize * 0.72), weight: .medium))
                        .foregroundStyle(isMissingModels ? Color(red: 1.0, green: 0.88, blue: 0.35) : Color.white)
                        .lineLimit(1)
                        .shadow(color: .black.opacity(0.9), radius: 2, x: 0, y: 1)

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
                .padding(.vertical, 9)
                .allowsHitTesting(isMissingModels && !settings.clickThrough)
            }

            if !coordinator.mobileMode, !isMissingModels || coordinator.overlayLine != nil,
               let warn = coordinator.warningMessage, !warn.isEmpty {
                Text(warn)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Color(red: 1.0, green: 0.88, blue: 0.35))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 4)
                    .shadow(color: .black.opacity(0.95), radius: 2, x: 0, y: 1)
                    .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 48)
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
        .overlay(alignment: .topTrailing) {
            // Compact icon-only controls inside top-right corner on hover
            HStack(spacing: 3) {
                if coordinator.pinnedLine != nil {
                    Button(action: { coordinator.unpinOverlay() }) {
                        Image(systemName: "pin.slash")
                            .font(.system(size: 10, weight: .semibold))
                            .frame(width: 20, height: 20)
                            .background(Color.black.opacity(0.45), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .help("取消置顶内容")
                }

                Button(action: onOpenHistory) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 10, weight: .medium))
                        .frame(width: 20, height: 20)
                        .background(Color.black.opacity(0.45), in: Circle())
                }
                .buttonStyle(.plain)
                .help("回看历史字幕")

                Button(action: onOpenSettings) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 10, weight: .medium))
                        .frame(width: 20, height: 20)
                        .background(Color.black.opacity(0.45), in: Circle())
                }
                .buttonStyle(.plain)
                .help("设置")

                Button(action: onToggleLock) {
                    Image(systemName: "lock.open")
                        .font(.system(size: 10, weight: .semibold))
                        .frame(width: 20, height: 20)
                        .background(Color.black.opacity(0.45), in: Circle())
                }
                .buttonStyle(.plain)
                .help("开启鼠标穿透锁定（可在菜单栏解锁）")

                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .frame(width: 20, height: 20)
                        .background(Color.black.opacity(0.45), in: Circle())
                }
                .buttonStyle(.plain)
                .help(coordinator.mobileMode ? "隐藏电脑悬浮条，手机服务继续运行" : "停止监听并关闭悬浮条（可在菜单栏重新打开）")
            }
            .foregroundStyle(Color.white.opacity(0.92))
            .padding(.top, 5)
            .padding(.trailing, 7)
            .opacity(showTopBar ? 1.0 : 0.0)
            .allowsHitTesting(showTopBar)
            .animation(.easeInOut(duration: 0.14), value: showTopBar)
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
        }
        .animation(.easeInOut(duration: coordinator.overlayLine?.isFinal == true ? 0.15 : 0.10),
                   value: coordinator.overlayLine?.id)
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
