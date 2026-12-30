import Foundation
import CryptoKit

enum GrokBotBridgeError: LocalizedError, Equatable {
    case missingWebhookURL(String)
    case invalidWebhookURL
    case missingSigningSecret(String)
    case httpError(Int, String)

    var errorDescription: String? {
        switch self {
        case .missingWebhookURL(let path):
            return "Grok Bot webhook URL file not found at \(path)."
        case .invalidWebhookURL:
            return "Grok Bot webhook URL is invalid."
        case .missingSigningSecret(let path):
            return "Grok Bot webhook signing secret not found at \(path)."
        case .httpError(let status, let body):
            return "Grok Bot webhook returned HTTP \(status)\(body.isEmpty ? "" : ": \(body)")."
        }
    }
}

/// Secure HMAC-SHA256 bridge for coordinating with Grok Bot alongside AIcad's internal AI.
enum GrokBotBridge {
    static var defaultWebhookURLPath: String {
        NSHomeDirectory() + "/.ssh/aicad_grokbot_webhook.url"
    }

    static var defaultSigningSecretPath: String {
        NSHomeDirectory() + "/.ssh/aicad_grokbot_webhook.secret"
    }

    /// Computes Stripe-style HMAC-SHA256 signature header: "t=<unix>,v1=<64-char lowercase hex>".
    /// Never logs or prints the secret.
    static func signatureHeader(for body: String, secret: String, timestamp: Int) -> String {
        let signedPayload = "\(timestamp).\(body)"
        let key = SymmetricKey(data: Data(secret.utf8))
        let mac = HMAC<SHA256>.authenticationCode(for: Data(signedPayload.utf8), using: key)
        let hex = mac.map { String(format: "%02x", $0) }.joined()
        return "t=\(timestamp),v1=\(hex)"
    }

    /// Builds a compact JSON payload describing the active AIcad project, tab, model, pins, and recent chat.
    static func buildPayloadJSON(
        projectPath: String?,
        projectName: String,
        activeTab: String,
        tabNames: [String],
        prompt: String,
        scadCode: String,
        pins: [[String: Any]],
        recentMessages: [[String: Any]]
    ) throws -> (data: Data, string: String) {
        let trimmedSCAD = scadCode.count > 16_000 ? String(scadCode.prefix(16_000)) + "\n// ... (truncated)" : scadCode
        let payload: [String: Any] = [
            "source": "AIcad",
            "projectPath": projectPath ?? "",
            "projectName": projectName,
            "activeTab": activeTab,
            "tabNames": tabNames,
            "prompt": prompt,
            "scadCode": trimmedSCAD,
            "pins": pins,
            "recentMessages": recentMessages
        ]
        let data = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        let str = String(decoding: data, as: UTF8.self)
        return (data, str)
    }

    /// POSTs the signed payload asynchronously off @MainActor and returns the HTTP status code.
    static func send(
        payloadData: Data,
        payloadString: String,
        webhookURL: URL,
        secret: String,
        timestamp: Int? = nil
    ) async throws -> Int {
        let ts = timestamp ?? Int(Date().timeIntervalSince1970)
        let sigHeader = signatureHeader(for: payloadString, secret: secret, timestamp: ts)

        var request = URLRequest(url: webhookURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(sigHeader, forHTTPHeaderField: "X-AIcad-Signature")
        request.httpBody = payloadData

        let (respData, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(status) else {
            let preview = String(decoding: respData.prefix(240), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            throw GrokBotBridgeError.httpError(status, preview)
        }
        return status
    }

    /// Reads credentials from ~/.ssh/aicad_grokbot_webhook.{url,secret} and fires the signed webhook.
    static func sendUsingDefaultCredentials(
        projectPath: String?,
        projectName: String,
        activeTab: String,
        tabNames: [String],
        prompt: String,
        scadCode: String,
        pins: [[String: Any]],
        recentMessages: [[String: Any]]
    ) async throws -> Int {
        let urlPath = defaultWebhookURLPath
        let secretPath = defaultSigningSecretPath

        guard let rawURL = try? String(contentsOfFile: urlPath, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !rawURL.isEmpty else {
            throw GrokBotBridgeError.missingWebhookURL(urlPath)
        }
        guard let url = URL(string: rawURL), url.scheme != nil else {
            throw GrokBotBridgeError.invalidWebhookURL
        }
        guard let secret = try? String(contentsOfFile: secretPath, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !secret.isEmpty else {
            throw GrokBotBridgeError.missingSigningSecret(secretPath)
        }

        let built = try buildPayloadJSON(
            projectPath: projectPath,
            projectName: projectName,
            activeTab: activeTab,
            tabNames: tabNames,
            prompt: prompt,
            scadCode: scadCode,
            pins: pins,
            recentMessages: recentMessages
        )
        return try await send(payloadData: built.data, payloadString: built.string, webhookURL: url, secret: secret)
    }
}
