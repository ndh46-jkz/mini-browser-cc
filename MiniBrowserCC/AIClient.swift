import Foundation

struct AIRequestPayload {
    let provider: AIProvider
    let model: String
    let system: String
    let prompt: String
    let maxTokens: Int
}

struct AIResponsePayload {
    let text: String
    let usage: [String: Any]?
}

enum AIClientError: LocalizedError {
    case missingAPIKey(String)
    case invalidURL
    case httpError(Int, String)
    case malformedResponse

    var errorDescription: String? {
        switch self {
        case .missingAPIKey(let name):
            return "Chưa nhập API key cho \(name) trong Cài đặt MiniCC."
        case .invalidURL:
            return "URL API không hợp lệ."
        case .httpError(let code, let body):
            return "Lỗi HTTP \(code): \(body.prefix(240))"
        case .malformedResponse:
            return "Phản hồi AI không đúng định dạng mong đợi."
        }
    }
}

final class AIClient {
    static let shared = AIClient()
    private init() {}

    func execute(_ req: AIRequestPayload, completion: @escaping (Result<AIResponsePayload, Error>) -> Void) {
        guard let apiKey = KeychainStore.shared.getKey(for: req.provider), !apiKey.isEmpty else {
            completion(.failure(AIClientError.missingAPIKey(req.provider.displayName)))
            return
        }

        switch req.provider {
        case .openrouter:
            callOpenRouter(req, apiKey: apiKey, completion: completion)
        case .googleAIStudio:
            callGoogleAIStudio(req, apiKey: apiKey, completion: completion)
        }
    }

    private func callOpenRouter(_ req: AIRequestPayload, apiKey: String, completion: @escaping (Result<AIResponsePayload, Error>) -> Void) {
        guard let url = URL(string: "https://openrouter.ai/api/v1/chat/completions") else {
            completion(.failure(AIClientError.invalidURL))
            return
        }
        var request = URLRequest(url: url, timeoutInterval: 85)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")

        var messages: [[String: String]] = []
        if !req.system.isEmpty {
            messages.append(["role": "system", "content": req.system])
        }
        messages.append(["role": "user", "content": req.prompt])

        let body: [String: Any] = [
            "model": req.model.isEmpty ? "x-ai/grok-4-fast" : req.model,
            "messages": messages,
            "max_tokens": req.maxTokens
        ]
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)

        URLSession.shared.dataTask(with: request) { data, response, error in
            if let error = error {
                completion(.failure(error))
                return
            }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard let data = data else {
                completion(.failure(AIClientError.malformedResponse))
                return
            }
            guard (200...299).contains(status) else {
                let raw = String(data: data, encoding: .utf8) ?? ""
                completion(.failure(AIClientError.httpError(status, raw)))
                return
            }
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let choices = json["choices"] as? [[String: Any]],
                  let message = choices.first?["message"] as? [String: Any],
                  let text = message["content"] as? String else {
                completion(.failure(AIClientError.malformedResponse))
                return
            }
            completion(.success(AIResponsePayload(text: text, usage: json["usage"] as? [String: Any])))
        }.resume()
    }

    private func callGoogleAIStudio(_ req: AIRequestPayload, apiKey: String, completion: @escaping (Result<AIResponsePayload, Error>) -> Void) {
        let rawModel = req.model.trimmingCharacters(in: .whitespacesAndNewlines)
        let allowedModelChars = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        let model = rawModel.isEmpty ? "gemini-2.5-flash" : rawModel
        guard model.unicodeScalars.allSatisfy({ allowedModelChars.contains($0) }),
              let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent") else {
            completion(.failure(AIClientError.invalidURL))
            return
        }
        var request = URLRequest(url: url, timeoutInterval: 85)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")

        var body: [String: Any] = [
            "contents": [
                ["role": "user", "parts": [["text": req.prompt]]]
            ],
            "generationConfig": [
                "maxOutputTokens": req.maxTokens
            ]
        ]
        if !req.system.isEmpty {
            body["systemInstruction"] = ["parts": [["text": req.system]]]
        }
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)

        URLSession.shared.dataTask(with: request) { data, response, error in
            if let error = error {
                completion(.failure(error))
                return
            }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard let data = data else {
                completion(.failure(AIClientError.malformedResponse))
                return
            }
            guard (200...299).contains(status) else {
                let raw = String(data: data, encoding: .utf8) ?? ""
                completion(.failure(AIClientError.httpError(status, raw)))
                return
            }
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let candidates = json["candidates"] as? [[String: Any]],
                  let content = candidates.first?["content"] as? [String: Any],
                  let parts = content["parts"] as? [[String: Any]],
                  let text = parts.compactMap({ $0["text"] as? String }).first else {
                completion(.failure(AIClientError.malformedResponse))
                return
            }
            completion(.success(AIResponsePayload(text: text, usage: json["usageMetadata"] as? [String: Any])))
        }.resume()
    }
}