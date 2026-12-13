import Foundation

struct XPost: Sendable {
    let id: String
    let text: String
    let createdAt: Date
    let sensitive: Bool
    var currentHandle: String? = nil
}

struct XReadError: LocalizedError {
    let message: String
    let retryAfter: TimeInterval?
    var errorDescription: String? { message }

    init(_ message: String, retryAfter: TimeInterval? = nil) {
        self.message = message
        self.retryAfter = retryAfter
    }
}

/// 只读客户端。固定主机，不跟随重定向，不把凭据写到 URL、缓存或错误信息里。
struct XReader: Sendable {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)
    private let token: String
    private let transport: Transport

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 30
        return URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }()

    init(token: String) {
        self.init(token: token) { try await Self.session.data(for: $0) }
    }

    init(token: String, transport: @escaping Transport) {
        self.token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        self.transport = transport
    }

    private struct Issue: Decodable { let type: String? }
    private struct RateLimit: Decodable { let retry_after: TimeInterval? }
    private struct User: Decodable { let id: String; let protected: Bool?; let username: String? }
    private struct Lookup: Decodable { let data: User?; let errors: [Issue]? }
    private struct Note: Decodable { let text: String? }
    private struct Reference: Decodable { let type: String }
    private struct Entry: Decodable {
        let id: String
        let text: String
        let created_at: String?
        let possibly_sensitive: Bool?
        let note_tweet: Note?
        let note_post: Note?
        let referenced_tweets: [Reference]?
        let referenced_posts: [Reference]?
    }
    private struct Meta: Decodable { let next_token: String?; let result_count: Int? }
    private struct Includes: Decodable { let users: [User]? }
    private struct Page: Decodable { let includes: Includes?; let data: [Entry]?; let meta: Meta?; let errors: [Issue]? }

    private func validID(_ id: String) -> Bool {
        (1...19).contains(id.utf8.count) && id.utf8.allSatisfy { (48...57).contains($0) }
    }

    func resolve(_ handle: String) async throws -> String {
        var name = handle.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.hasPrefix("@") { name.removeFirst() }
        guard name.range(of: #"^[A-Za-z0-9_]{1,15}$"#, options: .regularExpression) != nil else {
            throw XReadError("请填写有效的 X 用户名，只能包含英文字母、数字和下划线。")
        }
        let result: Lookup = try await get("/2/users/by/username/\(name)", [
            URLQueryItem(name: "user.fields", value: "protected")
        ])
        guard let user = result.data, validID(user.id), result.errors?.isEmpty != false else {
            throw XReadError("找不到这个 X 账号，或账号暂时不可访问。请核对用户名。")
        }
        guard user.protected != true else { throw XReadError("这个账号已设为私密，只支持读取公开帖子。") }
        return user.id
    }

    /// 全部分页都成功才返回，按数字 ID 从小到大排列。发生错误时调用方应保留原游标。
    func posts(userID: String, sinceID: String?, start: Date) async throws -> [XPost] {
        guard validID(userID), sinceID.map(validID) ?? true else { throw XReadError("账号或帖子 ID 无效。") }
        let seconds = ISO8601DateFormatter()
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var query = [
            URLQueryItem(name: "exclude", value: "replies,retweets"),
            URLQueryItem(name: "max_results", value: "100"),
            URLQueryItem(name: "expansions", value: "author_id"),
            URLQueryItem(name: "user.fields", value: "username,protected")
        ]
        if let sinceID {
            query.append(URLQueryItem(name: "since_id", value: sinceID))
        } else {
            // 刚添加账号时给服务端留出时间差，本地用精确的开始时间再筛一次。
            let from = min(start, Date().addingTimeInterval(-15))
            query.append(URLQueryItem(name: "start_time", value: seconds.string(from: from)))
        }
        var found = [UInt64: XPost]()
        var tokens = Set<String>()
        var next: String?
        var usePostFields = false
        let path = "/2/users/\(userID)/tweets"
        let lowerBound = sinceID.flatMap(UInt64.init)
        for _ in 0..<5 {
            var items = query
            if let next { items.append(URLQueryItem(name: "pagination_token", value: next)) }
            // 兼容时间线集成指南的 tweet.fields 与新端点参考的 post.fields。
            let current = URLQueryItem(name: "post.fields", value: "created_at,possibly_sensitive,note_post")
            let legacy = URLQueryItem(name: "tweet.fields", value: "created_at,possibly_sensitive,note_tweet,referenced_tweets")
            var page: Page
            do {
                page = try await get(path, items + [usePostFields ? current : legacy])
                // 个别版本会忽略未知字段并仅返回默认数据，此时也尝试另一种命名。
                if !usePostFields, page.errors?.isEmpty != false, let entries = page.data,
                   !entries.isEmpty, entries.allSatisfy({ $0.created_at == nil }) {
                    throw FieldError.unsupported
                }
            } catch FieldError.unsupported {
                usePostFields = true
                page = try await get(path, items + [current])
            }
            guard page.errors?.isEmpty != false else {
                throw XReadError("X 只返回了部分内容，已保留原进度，请稍后重试。")
            }
            let author = page.includes?.users?.first { $0.id == userID }
            if author?.protected == true { throw XReadError("作者已将账号设为私密，未收取新帖。") }
            let handle = author?.username.flatMap { $0.range(of:#"^[A-Za-z0-9_]{1,15}$"#, options:.regularExpression) == nil ? nil : $0 }
            let entries = page.data ?? []
            guard (page.data != nil || page.meta?.result_count == 0),
                  (page.meta?.result_count ?? entries.count) == entries.count else {
                throw XReadError("X 返回的帖子列表不完整，已保留原进度。")
            }
            for entry in entries {
                guard validID(entry.id), let number = UInt64(entry.id),
                      let timestamp = entry.created_at,
                      let date = fractional.date(from: timestamp) ?? seconds.date(from: timestamp) else {
                    throw XReadError("X 返回的帖子缺少有效 ID 或发布时间，已保留原进度。")
                }
                if let lowerBound {
                    if number <= lowerBound { continue }
                } else if date < start { continue }
                let references = entry.referenced_tweets ?? entry.referenced_posts ?? []
                if references.contains(where: { ["retweeted", "reposted", "replied_to"].contains($0.type) }) { continue }
                let note = entry.note_tweet?.text ?? entry.note_post?.text ?? ""
                found[number] = XPost(id: entry.id, text: note.isEmpty ? entry.text : note,
                                      createdAt: date, sensitive: entry.possibly_sensitive ?? false, currentHandle:handle)
            }
            guard let token = page.meta?.next_token else {
                return found.sorted { $0.key < $1.key }.map(\.value)
            }
            guard !token.isEmpty, tokens.insert(token).inserted else {
                throw XReadError("X 返回的分页标记异常，已保留原进度。")
            }
            next = token
        }
        throw XReadError("积压超过 5 页，已保留原进度。请核对 X 原帖，如只需后续新帖，可重新添加账号。")
    }

    private enum FieldError: Error { case unsupported }
    private func get<T: Decodable>(_ path: String, _ query: [URLQueryItem]) async throws -> T {
        guard !token.isEmpty, token.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw XReadError("请检查 X Bearer Token，粘贴时请去掉空格和换行。")
        }
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = "api.x.com"
        parts.path = path
        parts.queryItems = query
        guard let url = parts.url else { throw XReadError("无法生成 X 查询地址。") }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        try Task.checkCancellation()
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await transport(request)
        } catch {
            if Task.isCancelled || error is CancellationError { throw CancellationError() }
            throw XReadError("无法连接 X，请检查网络后重试。")
        }
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw XReadError("X 没有返回有效响应。") }
        switch http.statusCode {
        case 200:
            guard let result = try? JSONDecoder().decode(T.self, from: data) else {
                throw XReadError("无法识别 X 返回的数据，已保留原进度。")
            }
            return result
        case 400:
            if query.contains(where: { $0.name == "tweet.fields" }) {
                throw FieldError.unsupported
            }
            throw XReadError("X 拒绝了查询参数，请检查用户名、同步时间和 API 设置。")
        case 401: throw XReadError("X 授权失败，请检查 Bearer Token 是否有效。")
        case 402: throw XReadError("X API 余额或用量额度不足，请查看开发者控制台。")
        case 403: throw XReadError("X 拒绝访问，请检查应用读取权限及账号是否公开。")
        case 404: throw XReadError("找不到 X 账号，请核对用户名。")
        case 429:
            let retry = http.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init)
            let details = try? JSONDecoder().decode(RateLimit.self, from: data)
            let reset = http.value(forHTTPHeaderField: "x-rate-limit-reset").flatMap(TimeInterval.init)
            let delay = retry ?? details?.retry_after ?? reset.map { $0 - Date().timeIntervalSince1970 } ?? 900
            throw XReadError("X API 已限流，请稍后再试。", retryAfter: delay.isFinite ? max(1, ceil(delay)) : 900)
        default:
            throw XReadError("X 请求失败（HTTP \(http.statusCode)），请稍后重试。")
        }
    }
}
