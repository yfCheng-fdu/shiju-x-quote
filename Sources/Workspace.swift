import Foundation
import Security

struct PostAddress: Equatable {
    let handle: String
    let postID: String?

    init?(_ value: String) {
        let raw = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let handleValue: String
        var number: String?
        if raw.contains("/") {
            let full = raw.contains("://") ? raw : "https://" + raw
            guard let url = URL(string: full), url.scheme == "https", url.user == nil, url.port == nil,
                  let host = url.host?.lowercased(), ["x.com","www.x.com","twitter.com","www.twitter.com","mobile.twitter.com","mobile.x.com"].contains(host) else { return nil }
            let parts = url.path.split(separator:"/").map(String.init)
            guard let first = parts.first else { return nil }
            handleValue = first
            if parts.count > 1 {
                guard parts.count >= 3, ["status","statuses"].contains(parts[1]),
                      parts[2].range(of: #"^[1-9][0-9]{0,19}$"#, options:.regularExpression) != nil else { return nil }
                number = parts[2]
            }
        } else {
            handleValue = raw.first == "@" || raw.first == "＠" ? String(raw.dropFirst()) : raw
        }
        guard handleValue.range(of:#"^[A-Za-z0-9_]{1,15}$"#, options:.regularExpression) != nil,
              !["i","home","settings","messages","explore","search","notifications","intent","compose","share"].contains(handleValue.lowercased()) else { return nil }
        handle = handleValue
        postID = number
    }
}

struct SourceAccount: Identifiable, Codable {
    var id = UUID()
    var handle: String
    var userID: String?
    var sinceID: String?
    var start: Date?
    var checked: Date?
    var error: String?
}

struct Entry: Codable, Identifiable {
    enum Origin: String, Codable { case demo, pasted, feed }
    var id = UUID()
    let origin: Origin
    let handle: String
    let postID: String?
    let text: String
    let created: Date
    var received = Date()
    var draft: String
    var warning: String?
    var excerptOnlyProblem = false
    var archived = false
    var version = 0
    var mode = "本地提炼"
    var previous: String?
    var link: URL? {
        guard origin != .demo, let number = postID else { return nil }
        return URL(string: "https://x.com/\(handle)/status/\(number)")
    }
    var mayCopy: Bool {
        let clean = draft.trimmingCharacters(in:.whitespacesAndNewlines)
        return !clean.isEmpty && clean != "@"+handle && LocalWriter.weight(clean) <= 280
    }
    static func make(_ origin: Origin, handle: String, postID: String?, text: String, created: Date = Date(), sensitive: Bool = false) -> Entry {
        let warning = sensitive ? "X 将此帖标为敏感内容。请先核对原帖，再自行撰写。" : LocalWriter.warning(text)
        return Entry(origin: origin, handle: handle, postID: postID, text: text, created: created,
                     draft: warning == nil ? LocalWriter.draft(handle: handle, text: text, variant: 0) : "@\(handle) ",
                     warning: warning, excerptOnlyProblem: warning != nil && !sensitive && LocalWriter.safetyWarning(text) == nil, mode: warning == nil ? "本地提炼" : "手动撰写")
    }
    static func demos() -> [Entry] {
        let data = [
            ("fieldnotes_lab", "做新手引导时，我们把 6 页功能介绍换成了一个小任务。用户打开应用，先亲手做出一张自己的卡片，再决定是否注册。\n\n两周后，首次完成创作的比例从 32% 提到了 51%。", "把改版前后的数据摆在一起，特别有说服力。\n\n用一次动手做卡片，替代 6 页功能介绍，注册也放到体验之后。两周内，新用户首次完成创作的比例从 32% 升到了 51%。"),
            ("slow_city_log", "沿着同一条街走了三次，清晨、午后、傍晚各一次。早上摊贩借树荫摆摊，午后孩子们坐在树下吃冰，傍晚邻居搬着凳子来聊天。画街道地图时，我决定把树荫也标出来。", "同一条街走三次，这个观察角度真好。\n\n树荫下的人从早到晚换了几拨，摆摊、吃冰、聊天，各有各的用处。作者决定把树荫也画进街道地图。"),
            ("tinybuild_log", "We replaced a weekly status meeting with a shared page. Every Friday we write down what changed, what is blocked, and one decision we need. We still meet if there is something to decide.", "保留开会的条件，这个细节很实用。\n\n团队把每周例会改成一页共享记录，周五写下进展、卡点和需要拍板的事。有决定要做时，再约到一起聊。")
        ]
        return data.enumerated().map { index, item in
            Entry(origin:.demo, handle:item.0, postID:nil, text:item.1, created:Date().addingTimeInterval(-Double([8,36,93][index]*60)), draft:"@\(item.0) \(item.2)", mode:"示例文案")
        }
    }
}

struct Workspace: Codable {
    var accounts: [SourceAccount] = []
    var entries = Entry.demos()
    var interval = 5
    var enabled = false
    var localModel = ""
    var nextAllowed: Date?

    mutating func expire(at now: Date = Date()) {
        entries.removeAll { $0.origin == .feed && now.timeIntervalSince($0.received) >= 86400 }
    }
    // Never convert X's 64-bit decimal IDs to floating point.
    mutating func ingest(_ posts: [XPost], for account: UUID, now: Date = Date()) -> [UUID] {
        guard let idx = accounts.firstIndex(where: { $0.id == account }) else { return [] }
        var added: [UUID] = []
        var newest = UInt64(accounts[idx].sinceID ?? "0") ?? 0
        var ids = Set(entries.compactMap(\.postID))
        for post in posts.sorted(by: { (UInt64($0.id) ?? 0) < (UInt64($1.id) ?? 0) }) {
            guard let id = UInt64(post.id), id > newest else { continue }
            newest = id
            guard post.createdAt >= (accounts[idx].start ?? .distantPast), ids.insert(post.id).inserted else { continue }
            if let current = post.currentHandle { accounts[idx].handle = current }
            let entry = Entry.make(.feed, handle:accounts[idx].handle, postID:post.id, text:post.text, created:post.createdAt, sensitive:post.sensitive)
            entries.insert(entry, at:0)
            added.append(entry.id)
        }
        if newest > 0 { accounts[idx].sinceID = String(newest) }
        accounts[idx].checked = now
        accounts[idx].error = nil
        return added
    }
}

struct Issue: LocalizedError {
    let errorDescription: String?
    init(_ s: String) { errorDescription = s }
}

struct Disk {
    var folder: URL = FileManager.default.urls(for:.applicationSupportDirectory, in:.userDomainMask)[0].appendingPathComponent("ShijuQuote", isDirectory:true)
    var file: URL { folder.appendingPathComponent("workspace.json") }
    func load() throws -> Workspace {
        guard FileManager.default.fileExists(atPath:file.path) else { return Workspace() }
        return try JSONDecoder().decode(Workspace.self, from:Data(contentsOf:file))
    }
    func save(_ state: Workspace) throws {
        try FileManager.default.createDirectory(at:folder, withIntermediateDirectories:true, attributes:[.posixPermissions:0o700])
        try JSONEncoder().encode(state).write(to:file, options:.atomic)
        try FileManager.default.setAttributes([.posixPermissions:0o600], ofItemAtPath:file.path)
    }
}

enum Credential {
    private static var base: [String:Any] {
        [kSecClass as String:kSecClassGenericPassword,
         kSecAttrService as String:"local.shiju.quote.x",
         kSecAttrAccount as String:"X API Bearer Token"]
    }
    static func get() throws -> String? {
        var request = base
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary,&result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw Issue("无法读取钥匙串，请检查访问权限。") }
        return String(data:data, encoding:.utf8)
    }
    static func set(_ token: String) throws {
        let data = Data(token.utf8)
        var status = SecItemUpdate(base as CFDictionary,[kSecValueData as String:data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = base
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(item as CFDictionary,nil)
        }
        guard status == errSecSuccess else { throw Issue("无法保存到钥匙串，请检查钥匙串权限。") }
    }
    static func remove() throws {
        let status = SecItemDelete(base as CFDictionary)
        if status != errSecSuccess && status != errSecItemNotFound { throw Issue("移除凭据失败，请检查钥匙串权限。") }
    }
}
