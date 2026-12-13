import Foundation

private func modelResponse(_ request: URLRequest, _ object: [String: Any], status: Int = 200) throws -> (Data, URLResponse) {
    let url = request.url!
    precondition(url.scheme == "http" && url.host == "127.0.0.1" && url.port == 11434)
    precondition(url.query == nil && request.value(forHTTPHeaderField: "Authorization") == nil)
    let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
    return (try JSONSerialization.data(withJSONObject: object), response)
}

private func expectModelFailure(_ run: () async throws -> Void) async throws {
    do {
        try await run()
        preconditionFailure("应拒绝不安全或无法核对的模型输出")
    } catch let failure as ModelWriter.Failure {
        precondition(!failure.localizedDescription.isEmpty)
    }
}

func runModelTests() async throws {
    let models = try await ModelWriter.models { request in
        precondition(request.httpMethod == "GET" && request.url!.path == "/api/tags")
        return try modelResponse(request, ["models": [
            ["name": "qwen3:4b"], ["name": "qwen3:4b"], ["model": "gemma3:4b"],
            ["name": "sneaky", "remote_model": "qwen3"],
            ["name": "sneaky2", "remote_host": "https://example.org"],
            ["name": "qwen3:CLOUD"], ["name": "embed", "capabilities": ["embedding"]]
        ]])
    }
    precondition(models == ["gemma3:4b", "qwen3:4b"])

    let text = "把注册步骤简化后，注册时间从 60 秒缩短到 25 秒。"
    let praise = "把注册耗时放在一起对照，变化很直观。"
    let summary = "简化注册流程后，注册时间从 60 秒缩短到 25 秒。"
    let valid = #"{"evidence":"注册时间","praise":"\#(praise)","summary":"\#(summary)"}"#
    let draft = try await ModelWriter.draft(model: "qwen3:4b", handle: "Sample", text: text, variant: .min) { request in
        precondition(request.httpMethod == "POST")
        let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
        precondition(body["model"] as? String == "qwen3:4b")
        if request.url!.path == "/api/show" {
            precondition(body.count == 1)
            return try modelResponse(request, ["model_info": ["general.architecture": "qwen3"]])
        }
        precondition(request.url!.path == "/api/chat")
        let messages = body["messages"] as! [[String: String]]
        precondition(messages.count == 2 && messages[0]["role"] == "system")
        precondition(messages[1] == ["role": "user", "content": text])
        precondition(!String(decoding: request.httpBody!, as: UTF8.self).contains("Sample"))
        precondition(body["format"] is [String: Any] && body["stream"] as? Bool == false && body["tools"] == nil)
        return try modelResponse(request, ["done": true, "done_reason": "stop",
            "message": ["role": "assistant", "content": valid]])
    }
    precondition(draft == "@Sample \(praise)\n\(summary)" && LocalWriter.weight(draft) <= 280)

    for field in ["remote_model", "remote_host"] {
        try await expectModelFailure {
            _ = try await ModelWriter.draft(model: "alias", handle: "Sample", text: text, variant: 1) { request in
                precondition(request.url!.path == "/api/show")
                return try modelResponse(request, [field: "remote", "model_info": ["a": "b"]])
            }
        }
    }
    try await expectModelFailure {
        _ = try await ModelWriter.draft(model: "qwen:cloud", handle: "Sample", text: text, variant: 1) { _ in
            preconditionFailure("云模型不能发起请求")
        }
    }
    try await expectModelFailure {
        _ = try await ModelWriter.models { try modelResponse($0, ["models": []], status: 307) }
    }
    for bad in ["", "{}", valid.replacingOccurrences(of: "注册时间", with: "原文没有"),
                valid.replacingOccurrences(of: "25", with: "2"),
                valid.replacingOccurrences(of: "25", with: "25%"),
                valid.replacingOccurrences(of: "25", with: "三百"),
                valid.replacingOccurrences(of: praise, with: "對照前後的資料，改變很明顯。"),
                valid.replacingOccurrences(of: praise, with: "English sentence only.")] +
               ["@spam", "＠spam", "https://example.com", "t.co/abcdef", "\u{202E}", String(repeating: "超", count: 130)]
                .map({ valid.replacingOccurrences(of: summary, with: summary + $0) }) {
        try await expectModelFailure {
            _ = try ModelWriter.checkedDraft(bad, handle: "Sample", text: text)
        }
    }
}
