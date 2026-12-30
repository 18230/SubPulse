import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
private final class HistoryUIState: ObservableObject {
    @Published var searchText = ""
    @Published var copiedId: UUID?
}

struct HistoryView: View {
    @ObservedObject var coordinator: SubtitleCoordinator
    @ObservedObject private var uiState = HistoryUIState()

    private var filtered: [SubtitleEntry] {
        let q = uiState.searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let reversed = coordinator.history.reversed()
        guard !q.isEmpty else { return Array(reversed) }
        return reversed.filter {
            $0.translatedText.lowercased().contains(q) ||
            $0.originalText.lowercased().contains(q)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                TextField("搜索刚才说过的话…", text: $uiState.searchText)
                    .textFieldStyle(.roundedBorder)

                Menu("导出") {
                    Button("导出 SRT 字幕…") { export(content: coordinator.exportSRT(), ext: "srt") }
                    Button("导出 Markdown 笔记…") { export(content: coordinator.exportMarkdown(), ext: "md") }
                }
                .disabled(coordinator.history.isEmpty)

                Button("清空") {
                    coordinator.clearHistory()
                }
                .disabled(coordinator.history.isEmpty)
            }
            .padding(12)

            Divider()

            if filtered.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "captions.bubble")
                        .font(.system(size: 32))
                        .foregroundStyle(.secondary)
                    Text(coordinator.history.isEmpty ? "暂无字幕记录，开始播放视频后会自动保存最近 200 句" : "没有匹配搜索词的字幕")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(filtered) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(item.formattedTime)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                            if !item.detectedLanguage.isEmpty {
                                Text(item.detectedLanguage)
                                    .font(.system(size: 10, weight: .medium))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1)
                                    .background(Color.accentColor.opacity(0.14), in: Capsule())
                            }
                            Spacer()
                            if item.latencyMs > 0 {
                                Text("\(item.latencyMs)ms")
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(.tertiary)
                            }
                            Button(uiState.copiedId == item.id ? "已复制" : "复制") {
                                copy(item)
                            }
                            .buttonStyle(.borderless)
                            .font(.system(size: 11))
                        }

                        Text(item.translatedText)
                            .font(.system(size: 14, weight: .medium))
                            .textSelection(.enabled)

                        if !item.originalText.isEmpty && item.originalText != item.translatedText {
                            Text(item.originalText)
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .frame(minWidth: 520, minHeight: 380)
    }

    private func copy(_ item: SubtitleEntry) {
        let content: String
        if !item.originalText.isEmpty && item.originalText != item.translatedText {
            content = "\(item.translatedText)\n\(item.originalText)"
        } else {
            content = item.translatedText
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(content, forType: .string)
        uiState.copiedId = item.id
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            if uiState.copiedId == item.id { uiState.copiedId = nil }
        }
    }

    private func export(content: String, ext: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "SubPulse-subtitles.\(ext)"
        panel.allowedContentTypes = [ext == "srt" ? .plainText : .text]
        if panel.runModal() == .OK, let url = panel.url {
            try? content.write(to: url, atomically: true, encoding: .utf8)
        }
    }
}

@MainActor
final class HistoryWindowController {
    private var window: NSWindow?
    private let coordinator: SubtitleCoordinator

    init(coordinator: SubtitleCoordinator) {
        self.coordinator = coordinator
    }

    func show() {
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let hosting = NSHostingView(rootView: HistoryView(coordinator: coordinator))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 580, height: 460),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "SubPulse · 字幕回看与导出"
        window.contentView = hosting
        window.center()
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.window = window
    }
}
