import Foundation

enum MiniMaxAdvisorError: LocalizedError {
    case missingAPIKey
    case invalidEndpoint
    case httpError(statusCode: Int, detail: String)
    case emptyResponse

    var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            return "请先保存您自己的 MiniMax API Key（将安全保存在系统 Keychain 中）。"
        case .invalidEndpoint:
            return "MiniMax API 接口地址无效，请检查 Base URL 设置。"
        case .httpError(let code, let detail):
            return "MiniMax 请求失败（HTTP \(code)）：\(detail)"
        case .emptyResponse:
            return "MiniMax 未返回有效的调色建议内容。"
        }
    }
}

/// 可选 MiniMax AI 智能调色助手：仅上传纯数值化环境光/RGB 比例与显示器文本上下文（绝不上传任何图像或照片）。
enum MiniMaxColorAdvisorService {
    private struct ChatCompletionRequest: Encodable {
        struct Message: Encodable {
            let role: String
            let content: String
        }
        let model: String
        let messages: [Message]
        let temperature: Double
    }

    private struct ChatCompletionResponse: Decodable {
        struct Choice: Decodable {
            struct Message: Decodable {
                let content: String?
            }
            let message: Message
        }
        let choices: [Choice]?
    }

    static func analyzeAndRecommend(
        preference: MiniMaxPreference,
        display: DisplayInfo,
        displayPreference: DisplayPreference,
        frontmostAppName: String?,
        ambientReading: AmbientLightReading?,
        solarLocation: SolarLocationPreference,
        userIntent: String,
        now: Date = Date()
    ) async throws -> AIColorRecommendation {
        guard let apiKey = KeychainStore.loadAPIKey(), !apiKey.isEmpty else {
            throw MiniMaxAdvisorError.missingAPIKey
        }
        guard let url = URL(string: preference.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme == "https" || url.scheme == "http" else {
            throw MiniMaxAdvisorError.invalidEndpoint
        }

        let currentKelvin = displayPreference.colorAdjustEnabled
            ? displayPreference.colorTemperatureKelvin
            : ColorTemperatureMath.neutralKelvin
        let currentGamma = displayPreference.colorAdjustEnabled
            ? displayPreference.gammaAdjust * displayPreference.imageAdjustment.gamma
            : displayPreference.imageAdjustment.gamma

        let userPrompt = MiniMaxColorProtocol.buildUserPrompt(
            displayName: display.name,
            nativeResolution: display.nativeSummary,
            currentBrightness: display.brightness,
            frontmostAppName: frontmostAppName,
            ambientReading: ambientReading,
            userIntent: userIntent,
            now: now,
            solarLocation: solarLocation,
            currentKelvin: currentKelvin,
            currentContrast: displayPreference.imageAdjustment.contrast,
            currentGamma: currentGamma
        )

        let body = ChatCompletionRequest(
            model: preference.modelName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? MiniMaxPreference.defaultModelName
                : preference.modelName.trimmingCharacters(in: .whitespacesAndNewlines),
            messages: [
                .init(role: "system", content: "你是专业的 macOS 显示器色彩工程与护眼顾问，只返回合法 JSON。"),
                .init(role: "user", content: userPrompt)
            ],
            temperature: 0.2
        )

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONEncoder().encode(body)

        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            let text = String(data: data, encoding: .utf8) ?? ""
            let preview = String(text.prefix(180)).trimmingCharacters(in: .whitespacesAndNewlines)
            throw MiniMaxAdvisorError.httpError(statusCode: http.statusCode, detail: preview.isEmpty ? "请检查 Key 与模型名称" : preview)
        }

        let decoded = try JSONDecoder().decode(ChatCompletionResponse.self, from: data)
        guard let content = decoded.choices?.first?.message.content, !content.isEmpty else {
            throw MiniMaxAdvisorError.emptyResponse
        }
        return try MiniMaxColorProtocol.parseRecommendation(fromAssistantContent: content)
    }
}
