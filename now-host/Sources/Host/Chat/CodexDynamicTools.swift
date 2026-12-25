import Foundation

enum CodexDynamicTools {
    static func definitions(_ session: ChatToolSession) throws -> [[String: Any]] {
        try session.descriptors.map { tool in
            ["type": "function", "name": tool.name, "description": tool.description,
             "inputSchema": try CodexJSON.object(tool.inputSchemaJSON)]
        }
    }

    static func call(_ params: [String: Any]) -> ChatToolCall? {
        guard let id = params["callId"] as? String, !id.isEmpty,
              let name = params["tool"] as? String, !name.isEmpty,
              params["namespace"] == nil || params["namespace"] is NSNull,
              let args = params["arguments"] as? [String: Any],
              let data = try? CodexJSON.data(args) else { return nil }
        return ChatToolCall(id: id, name: name, argumentsJSON: String(decoding: data, as: UTF8.self))
    }

    static func response(_ content: ChatContent) -> [String: Any] {
        guard case .toolResult(_, let text, let image, let failed) = content else {
            return ["success": false, "errorMessage": "No tool result"]
        }
        var items = [["type": "inputText", "text": text]]
        if let image {
            items.append(["type": "inputImage", "imageUrl": "data:image/png;base64," + image.base64EncodedString()])
        }
        return ["success": !failed, "contentItems": items]
    }
}
