import Foundation
import Security
import WorklogCore

/// The API key for the optional Claude note drafting, kept in the login keychain (never in settings.json).
enum APIKeyStore {
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "local.worklog.app",
        kSecAttrAccount as String: "anthropic-api-key",
    ]

    static func load() -> String {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    static func save(_ key: String) {
        SecItemDelete(query as CFDictionary)
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var q = query
        q[kSecValueData as String] = Data(trimmed.utf8)
        SecItemAdd(q as CFDictionary, nil)
    }
}

/// Optional: drafts a customer note with Claude. This is the only code in Worklog that makes a
/// network request, and it only runs when the user turned the setting on and pressed Send after
/// seeing the exact text. The text goes to api.anthropic.com and nowhere else.
enum NoteDrafter {
    struct Failure: LocalizedError {
        var message: String
        var errorDescription: String? { message }
    }

    static let endpoint = URL(string: "https://api.anthropic.com/v1/messages")!

    static func draft(prompt: String, model: String, apiKey: String) async throws -> String {
        guard !apiKey.isEmpty else { throw Failure(message: "Add an Anthropic API key in Settings → Notes.") }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 120
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        var body: [String: JSONValue] = [
            "model": .string(model),
            "max_tokens": 16000,
            "output_config": ["effort": "low"],
            "messages": [["role": "user", "content": .string(prompt)]],
        ]
        // On the models that support it, let the API hand a declined request to its fallback model.
        if ["claude-opus-5", "claude-fable-5", "claude-sonnet-5-5"].contains(where: model.hasPrefix) {
            request.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
            body["fallbacks"] = "default"
        }
        request.httpBody = Data(JSONValue.object(body).text().utf8)

        let (data, response) = try await URLSession.shared.data(for: request)
        let json = (try? JSONDecoder().decode(JSONValue.self, from: data)) ?? .null
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            throw Failure(message: json["error"]?["message"]?.stringValue ?? "The request failed (HTTP \(status)).")
        }
        if json["stop_reason"]?.stringValue == "refusal" { throw Failure(message: "The model declined to draft this note.") }
        let text = (json["content"]?.arrayValue ?? [])
            .filter { $0["type"]?.stringValue == "text" }.compactMap { $0["text"]?.stringValue }.joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw Failure(message: "The model returned no text.") }
        return text
    }
}
