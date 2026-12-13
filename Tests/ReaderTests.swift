import Foundation

private func readerResponse(_ request: URLRequest, _ json: String, status: Int = 200,
                            headers: [String: String] = [:]) -> (Data, URLResponse) {
    let url = request.url!
    precondition(url.host == "api.x.com" && url.scheme == "https" && request.httpMethod == "GET")
    precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer mock-secret")
    precondition(!url.absoluteString.contains("mock-secret"))
    return (Data(json.utf8), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)!)
}

private func readerQuery(_ request: URLRequest) -> [String: String] {
    let pairs = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!
    return Dictionary(uniqueKeysWithValues: pairs.map { ($0.name, $0.value ?? "") })
}

private func expectReadError(_ block: () async throws -> Void) async throws -> XReadError {
    do {
        try await block()
        preconditionFailure("XReader 应报告错误")
    } catch let error as XReadError {
        precondition(!error.localizedDescription.contains("mock-secret"))
        return error
    }
}

func runReaderTests() async throws {
    let start = ISO8601DateFormatter().date(from: "2025-01-01T00:00:00Z")!
    let reader = XReader(token: " mock-secret\n") { request in
        let q = readerQuery(request)
        if request.url!.path == "/2/users/by/username/Example" {
            precondition(q["user.fields"] == "protected")
            return readerResponse(request, #"{"data":{"id":"100","protected":false}}"#)
        }
        precondition(request.url!.path == "/2/users/100/tweets")
        precondition(q["exclude"] == "replies,retweets" && q["max_results"] == "100")
        precondition(q["tweet.fields"]?.contains("note_tweet") == true)
        if let id = q["since_id"] {
            precondition(id == "9" && q["start_time"] == nil)
            return readerResponse(request, """
            {"includes":{"users":[{"id":"100","username":"NewName","protected":false}]},"data":[{"id":"10","text":"新帖","created_at":"2025-01-01T00:00:01Z"},
                     {"id":"9","text":"重复","created_at":"2025-01-01T00:00:00Z"}],"meta":{"result_count":2}}
            """)
        }
        precondition(q["start_time"] == "2025-01-01T00:00:00Z")
        if let page = q["pagination_token"] {
            precondition(page == "page2")
            return readerResponse(request, """
            {"data":[{"id":"9","text":"原帖","created_at":"2025-01-01T00:00:00Z"},
                     {"id":"8","text":"旧帖","created_at":"2024-12-31T23:59:59Z"}],"meta":{"result_count":2}}
            """)
        }
        return readerResponse(request, """
        {"data":[{"id":"12","text":"略","created_at":"2025-01-01T00:00:02.420Z","possibly_sensitive":true,
                  "note_tweet":{"text":"完整长文"},"referenced_tweets":[{"type":"quoted"}]},
                 {"id":"11","text":"回","created_at":"2025-01-01T00:00:01Z","referenced_tweets":[{"type":"replied_to"}]},
                 {"id":"10","text":"转","created_at":"2025-01-01T00:00:01Z","referenced_tweets":[{"type":"retweeted"}]},
                 {"id":"9","text":"原帖","created_at":"2025-01-01T00:00:00Z"}],
         "meta":{"result_count":4,"next_token":"page2"}}
        """)
    }
    let uid = try await reader.resolve(" @Example ")
    precondition(uid == "100")
    let page = try await reader.posts(userID: uid, sinceID: nil, start: start)
    precondition(page.map(\.id) == ["9", "12"] && page.last?.text == "完整长文" && page.last?.sensitive == true)
    let next = try await reader.posts(userID: uid, sinceID: "9", start: Date())
    precondition(next.map(\.id) == ["10"] && next[0].currentHandle == "NewName")
    _ = try await expectReadError { _ = try await reader.resolve("a/b") }
    _ = try await expectReadError { _ = try await reader.posts(userID: "100", sinceID: "-1", start: start) }

    let alternate = XReader(token: "mock-secret") { request in
        if readerQuery(request)["tweet.fields"] != nil {
            return readerResponse(request, #"{"detail":"unknown tweet.fields"}"#, status: 400)
        }
        precondition(readerQuery(request)["post.fields"]?.contains("note_post") == true)
        return readerResponse(request, """
        {"data":[{"id":"100","text":"略","created_at":"2025-01-01T00:00:02Z","note_post":{"text":"长文"}}]}
        """)
    }
    let postPage = try await alternate.posts(userID: uid, sinceID: nil, start: start)
    precondition(postPage.first?.text == "长文")
    let defaultsOnly = XReader(token: "mock-secret") { request in
        if readerQuery(request)["tweet.fields"] != nil {
            return readerResponse(request, #"{"data":[{"id":"1","text":"原帖"}]}"#)
        }
        return readerResponse(request, #"{"data":[{"id":"1","text":"原帖","created_at":"2025-01-01T00:00:02Z"}]}"#)
    }
    let recovered = try await defaultsOnly.posts(userID: uid, sinceID: nil, start: start)
    precondition(recovered.first?.id == "1")
    let empty = XReader(token: "mock-secret") { readerResponse($0, #"{"meta":{"result_count":0}}"#) }
    let noPosts = try await empty.posts(userID: uid, sinceID: nil, start: start)
    precondition(noPosts.isEmpty)
    for status in [401, 402, 403, 404, 429, 503] {
        let failing = XReader(token: "mock-secret") {
            readerResponse($0, #"{"detail":"mock-secret"}"#, status: status, headers: ["Retry-After":"42"])
        }
        let error = try await expectReadError { _ = try await failing.resolve("Example") }
        precondition(error.retryAfter == (status == 429 ? 42 : nil))
    }
    let limited = XReader(token: "mock-secret") { readerResponse($0, #"{"retry_after":51}"#, status: 429) }
    let limit = try await expectReadError { _ = try await limited.resolve("Example") }
    precondition(limit.retryAfter == 51)
    for response in [#"{"data":{"id":"1","protected":true}}"#, #"{"errors":[{"title":"Not Found Error"}]}"#] {
        let failing = XReader(token: "mock-secret") { readerResponse($0, response) }
        _ = try await expectReadError { _ = try await failing.resolve("Example") }
    }
    for response in ["{}", "null", #"{"data":[{"id":"5","text":"缺少时间"}]}"#,
                     #"{"data":[],"errors":[{"type":"example"}]}"#,
                     #"{"meta":{"next_token":"repeat","result_count":0}}"#] {
        let failing = XReader(token: "mock-secret") { readerResponse($0, response) }
        _ = try await expectReadError { _ = try await failing.posts(userID: uid, sinceID: nil, start: start) }
    }
    let backlog = XReader(token: "mock-secret") { request in
        let n = Int(readerQuery(request)["pagination_token"] ?? "0")!
        precondition(n < 5)
        return readerResponse(request, #"{"meta":{"next_token":"\#(n + 1)","result_count":0}}"#)
    }
    let backlogError = try await expectReadError { _ = try await backlog.posts(userID: uid, sinceID: nil, start: start) }
    precondition(backlogError.message.contains("5 页"))
}
