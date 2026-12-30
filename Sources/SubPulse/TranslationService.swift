import Foundation

/// Handles optional OpenAI-compatible LLM translation when the user opts out of
/// the default local MLX Tencent HY-MT translator.
@MainActor
final class TranslationService {
    private let urlSession: URLSession

    init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 10
        cfg.timeoutIntervalForResource = 15
        self.urlSession = URLSession(configuration: cfg)
    }

    func translateWithOpenAICompatible(
        text: String,
        previousContext: [String],
        settings: SettingsStore,
        detectedLanguage: String = ""
    ) async -> (translated: String, warning: String?) {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return ("", nil) }
        let target = settings.targetLanguage
        if target.matches(detectedLanguage: detectedLanguage.isEmpty ? (settings.sourceLanguage.asrName ?? "") : detectedLanguage, text: cleaned) {
            return (cleaned, nil)
        }

        let base = settings.apiBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let isLocalhost = base.contains("localhost") || base.contains("127.0.0.1")
        let key = settings.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !isLocalhost && key.isEmpty {
            return ("", "尚未填写 LLM API Key（请在设置填写，或切回腾讯 HY-MT 本地离线翻译）")
        }
        guard !base.isEmpty, let url = URL(string: "\(base)/chat/completions") else {
            return ("", "LLM API 地址无效")
        }

        let systemPrompt = """
        你是一个实时视频双语字幕翻译引擎。请把用户的“当前句子”自然、简洁、准确地翻译成\(target.promptName)口语字幕。
        要求：
        1. 只输出“当前句子”的\(target.promptName)译文，不要解释、不要加引号、不要重复上文。
        2. 如果输入只是半句话，请按自然语序给出流畅的临时译文。
        """

        var userContent = ""
        let recent = previousContext.suffix(2).filter { !$0.isEmpty }
        if !recent.isEmpty {
            userContent += "上文参考（不要翻译或输出）：\n\(recent.joined(separator: " "))\n\n"
        }
        userContent += "当前句子：\n\(cleaned)"

        let body: [String: Any] = [
            "model": settings.apiModel,
            "temperature": 0.2,
            "max_tokens": 180,
            "messages": [
                ["role": "system", "content": systemPrompt],
                ["role": "user", "content": userContent]
            ]
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !key.isEmpty {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)

        do {
            let (data, response) = try await urlSession.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                let code = (response as? HTTPURLResponse)?.statusCode ?? -1
                return ("", "LLM API 返回 HTTP \(code)")
            }
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let choices = json["choices"] as? [[String: Any]],
                  let first = choices.first,
                  let message = first["message"] as? [String: Any],
                  let content = message["content"] as? String else {
                return ("", "LLM API 响应解析失败")
            }
            return (content.trimmingCharacters(in: .whitespacesAndNewlines), nil)
        } catch {
            return ("", "LLM 翻译请求失败: \(error.localizedDescription)")
        }
    }
}
