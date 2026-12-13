import Foundation

func runWorkspaceTests() throws {
    let url = "https://x.com/real_writer/status/9100000000000000123?s=46"
    let address = PostAddress(url)!
    precondition(address.handle == "real_writer" && address.postID == "9100000000000000123")
    precondition(PostAddress("twitter.com/real_writer/status/9100000000000000123/photo/1") == address)
    precondition(PostAddress("@real_writer") == PostAddress("https://x.com/real_writer"))
    for raw in ["", "https://x.com.evil.com/x/status/1", "http://x.com/name", "https://x.com/home", "https://x.com/i/status/123", "@ok@bad", "1234567890123456", "https://x.com/name/status/bad"] { precondition(PostAddress(raw) == nil) }
    let start = Date().addingTimeInterval(-100)
    let account = SourceAccount(handle:address.handle,start:start)
    var workspace = Workspace(accounts:[account],entries:[])
    let old = XPost(id:"9100000000000000119",text:"添加前的旧帖", createdAt:start.addingTimeInterval(-20),sensitive:false)
    let p = XPost(id:address.postID!,text:"我们把报名表从 12 项减到了 4 项，完成率从 42% 提高到 68%。先问活动报名真正需要的信息，其他资料等到现场再补。",createdAt:Date(),sensitive:false)
    let q = XPost(id:"9100000000000000124",text:"疑似敏感内容",createdAt:Date(),sensitive:true)
    let added = workspace.ingest([q,p,old,p],for:account.id)
    precondition(added.count == 2 && workspace.accounts[0].sinceID == q.id)
    precondition(workspace.entries[0].warning != nil && !workspace.entries[0].mayCopy)
    precondition(workspace.entries[1].link?.absoluteString == url.components(separatedBy:"?")[0])
    precondition(workspace.entries[1].draft.hasPrefix("@real_writer ") && workspace.entries[1].mayCopy)
    precondition(workspace.entries[1].draft.contains("完成率从 42% 提高到 68%") && !workspace.entries[1].draft.contains("现场再补"))
    print("试写结果\n" + workspace.entries[1].draft)
    precondition(workspace.ingest([p,q],for:account.id).isEmpty)
    let disk = Disk(folder:FileManager.default.temporaryDirectory.appendingPathComponent("shiju-"+UUID().uuidString))
    defer { try? FileManager.default.removeItem(at:disk.folder) }
    try disk.save(workspace)
    var second = try disk.load()
    precondition(second.entries.count == 2 && second.ingest([p,q],for:account.id).isEmpty)
    let data = try String(contentsOf:disk.file,encoding:.utf8)
    precondition(!data.contains("token") && !data.contains("Token"))
    second.entries.append(Entry.make(.pasted,handle:"sample",postID:nil,text:"一条手动粘贴的帖子"))
    second.expire(at:Date().addingTimeInterval(86401))
    precondition(second.entries.count == 1 && second.entries[0].origin == .pasted)
    precondition(second.ingest([q],for:account.id).isEmpty)
    precondition(Entry.demos().allSatisfy { $0.mayCopy && $0.link == nil })
}

@main struct Checks {
    static func main() async throws {
        try runWriterTests()
        try await runReaderTests()
        try await runModelTests()
        try runWorkspaceTests()
        print("PASS · 离线写作、模拟 X 时间线、模拟本机模型、存储与去重")
    }
}
