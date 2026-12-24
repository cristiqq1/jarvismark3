import Foundation

enum Provider: String, CaseIterable, Identifiable {
    case gemini, openai
    var id: String { rawValue }
    var defaultModel: String { self == .gemini ? "gemini-3.5-flash" : "gpt-4o-mini" }
}

struct AIReply: Decodable {
    let reply: String
    let intent: String
    let payload: String?
    let biometricRequired: Bool?
}

struct AIError: LocalizedError {
    let errorDescription: String?
}

@MainActor
final class NeuralRouter {
    private var history: [(role: String, text: String)] = []
    private let system = """
    You are JARVIS, a concise assistant. Answer in the user's language. Return ONLY JSON:
    {"reply":"...","intent":"none|torch_on|torch_off|battery|timer|open_url|search_web","payload":null,"biometricRequired":false}
    For timer, payload is seconds as a string. For open_url, a URL. For search_web, the query.
    """

    func ask(_ text: String, provider: Provider, model: String) async throws -> AIReply {
        let key = SecurityVault.read(provider.rawValue)
        guard !key.isEmpty else { throw AIError(errorDescription: "Lipsește cheia API (Config).") }
        let turns = history + [(role: "user", text: text)]
        let request = try makeRequest(turns, provider, model, key)

        var lastError: Error = AIError(errorDescription: "Eroare de rețea")
        for attempt in 0..<3 {
            try Task.checkCancellation()
            if attempt > 0 { try await Task.sleep(for: .seconds(1 << attempt)) }
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                if code == 429 || code >= 500 {
                    lastError = AIError(errorDescription: "Server: \(code)")
                    continue
                }
                guard code == 200 else { throw AIError(errorDescription: "API: \(code)") }
                let reply = try parse(data, provider)
                history = Array((turns + [(role: "assistant", text: reply.reply)]).suffix(12))
                return reply
            } catch let error as URLError where error.code != .cancelled {
                lastError = error
            }
        }
        throw lastError
    }

    private func makeRequest(_ turns: [(role: String, text: String)], _ provider: Provider,
                             _ model: String, _ key: String) throws -> URLRequest {
        let address: String
        let body: [String: Any]
        if provider == .gemini {
            address = "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent"
            body = ["systemInstruction": ["parts": [["text": system]]],
                    "contents": turns.map { ["role": $0.role == "user" ? "user" : "model",
                                             "parts": [["text": $0.text]]] as [String: Any] },
                    "generationConfig": ["responseMimeType": "application/json"]]
        } else {
            address = "https://api.openai.com/v1/chat/completions"
            body = ["model": model,
                    "messages": [["role": "system", "content": system]]
                        + turns.map { ["role": $0.role, "content": $0.text] },
                    "response_format": ["type": "json_object"]]
        }
        guard let url = URL(string: address) else { throw AIError(errorDescription: "Model invalid") }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if provider == .gemini {
            request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        } else {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    private func parse(_ data: Data, _ provider: Provider) throws -> AIReply {
        let root = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let text: String?
        if provider == .gemini {
            let content = (root?["candidates"] as? [[String: Any]])?.first?["content"] as? [String: Any]
            text = (content?["parts"] as? [[String: Any]])?.compactMap { $0["text"] as? String }.joined()
        } else {
            let message = (root?["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any]
            text = message?["content"] as? String
        }
        guard let text else { throw AIError(errorDescription: "Răspuns gol") }
        return try JSONDecoder().decode(AIReply.self, from: Data(text.utf8))
    }
}
