import AppKit
import SwiftUI

@MainActor
final class Editor: ObservableObject {
    @Published var state = Workspace()
    @Published var selection: UUID?
    @Published var archived = false
    @Published var syncing = false
    @Published var hasToken = false
    @Published var notice: String?
    @Published var saveProblem: String?
    @Published var generating: Set<UUID> = []
    @Published var sheet: Panel?
    enum Panel: String, Identifiable { case paste, accounts, settings; var id: Self { self } }
    private let disk = Disk()
    private var canWrite = false
    private var timer: Timer?
    private var next = Date.distantPast
    private var noticeTask: Task<Void,Never>?
    private var modelQueue: [UUID] = []
    private var processing = false

    var pending: Int { state.entries.filter { !$0.archived && $0.origin != .demo }.count }
    var visible: [Entry] {
        let all = state.entries.filter { $0.archived == archived }
        return all.filter { $0.origin != .demo }.sorted { $0.created > $1.created } + all.filter { $0.origin == .demo }
    }
    var selected: Entry? { state.entries.first { $0.id == selection } }
    var latest: Date? { state.accounts.compactMap(\.checked).max() }
    var problem: String? {
        if let d = state.nextAllowed, d > Date() { return "已限流，\(d.formatted(date:.omitted,time:.shortened)) 后重试" }
        return state.accounts.first(where:{ $0.error != nil }).map { "@\($0.handle) 检查失败" }
    }
    var pollLabel: String {
        if syncing { return "正在检查新帖…" }
        if !state.enabled { return "自动检查已关闭" }
        if let problem { return problem }
        if let latest { return "\(latest.formatted(date:.omitted,time:.shortened)) 已检查 · 每 \(state.interval) 分钟" }
        return "每 \(state.interval) 分钟检查"
    }

    init() {
        do {
            state = try disk.load()
            state.expire()
            canWrite = true
        } catch {
            saveProblem = "无法读取本机草稿，已暂停保存以保护原文件。请检查 workspace.json。"
            state = Workspace()
        }
        do { hasToken = try Credential.get() != nil }
        catch { flash(error.localizedDescription) }
        if !hasToken { state.enabled = false }
        selection = visible.first?.id
        persist()
        timer = Timer.scheduledTimer(withTimeInterval:15, repeats:true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        tick()
    }
    func tick() {
        let count = state.entries.count
        state.expire()
        if state.entries.count != count { repairSelection(); persist() }
        if state.enabled && next <= Date() { sync() }
    }
    func persist() {
        guard canWrite else { return }
        do { try disk.save(state); saveProblem = nil }
        catch { saveProblem = "保存失败，请检查本机磁盘空间和文件权限。" }
        NSApp?.dockTile.badgeLabel = pending > 0 ? String(pending) : nil
    }
    func flash(_ message: String) {
        noticeTask?.cancel()
        notice = message
        noticeTask = Task {
            do { try await Task.sleep(for:.seconds(4)) } catch { return }
            notice = nil
        }
    }
    func repairSelection() {
        if !visible.contains(where:{ $0.id == selection }) { selection = visible.first?.id }
    }
    func changeTab(_ value: Bool) { archived = value; repairSelection() }
    func edit(_ id: UUID, _ update: (inout Entry) -> Void) {
        guard let i = state.entries.firstIndex(where: { $0.id == id }) else { return }
        update(&state.entries[i])
        persist()
    }
    func archive(_ e: Entry) {
        edit(e.id) { $0.archived.toggle() }
        repairSelection()
        flash(e.archived ? "已移回待审阅" : "已归档，未在 X 发布任何内容")
    }
    func delete(_ e: Entry) {
        state.entries.removeAll { $0.id == e.id }
        repairSelection()
        persist()
    }
    func showDemos(_ show: Bool) {
        state.entries.removeAll { $0.origin == .demo }
        if show { state.entries += Entry.demos() }
        repairSelection()
        persist()
    }
    func addText(address: String, text: String) throws {
        guard let a = PostAddress(address) else { throw Issue("请填入 @用户名或带作者用户名的 X 原帖链接。") }
        let content = text.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !content.isEmpty, content.count <= 30000 else { throw Issue("请输入 1 到 30,000 个字符的原帖正文。") }
        if let id = a.postID, let existing = state.entries.first(where: { $0.postID == id }) {
            archived = existing.archived
            selection = existing.id
            flash("这条原帖已有草稿，已为你打开")
            return
        }
        let e = Entry.make(.pasted, handle:a.handle, postID:a.postID, text:content)
        state.entries.insert(e, at:0)
        archived = false
        selection = e.id
        persist()
        enqueue([e.id])
    }

    func setToken(_ input: String) throws {
        let token = input.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !token.isEmpty, token.utf8.allSatisfy({ (33...126).contains($0) }) else { throw Issue("请只粘贴 Bearer Token 本身。") }
        try Credential.set(token)
        hasToken = true
    }
    func eraseToken() throws {
        try Credential.remove()
        hasToken = false
        setEnabled(false)
    }
    func addAccounts(_ input: String) throws {
        let list = input.components(separatedBy: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn:",，、;；"))).filter { !$0.isEmpty }
        var handles = Set(state.accounts.map { $0.handle.lowercased() })
        var added = [SourceAccount]()
        for raw in list {
            guard let item = PostAddress(raw) else { throw Issue("请检查「\(raw.prefix(30))」，仅支持 X 用户名和主页链接。") }
            if handles.insert(item.handle.lowercased()).inserted { added.append(SourceAccount(handle:item.handle, start:state.enabled ? Date() : nil)) }
        }
        guard !added.isEmpty else { throw Issue("请输入尚未添加的账号。") }
        state.accounts += added
        persist()
        if state.enabled { sync() }
    }
    func removeAccount(_ id: UUID) {
        state.accounts.removeAll { $0.id == id }
        if state.accounts.isEmpty { state.enabled = false }
        persist()
    }
    func setEnabled(_ value: Bool) {
        state.enabled = value && hasToken && !state.accounts.isEmpty && canWrite
        if state.enabled {
            let now = Date()
            for index in state.accounts.indices where state.accounts[index].start == nil {
                state.accounts[index].start = now
            }
        }
        persist()
        if state.enabled { sync() }
    }
    func sync() {
        guard state.enabled && !syncing, state.nextAllowed ?? .distantPast <= Date() else { return }
        syncing = true
        state.nextAllowed = nil
        Task {
            defer {
                syncing = false
                next = Date().addingTimeInterval(Double(state.interval * 60))
                persist()
            }
            guard let token = try? Credential.get() else {
                state.enabled = false
                flash("请在设置中检查 X 读取凭据。")
                return
            }
            let client = XReader(token:token)
            var newIDs = [UUID]()
            for source in state.accounts {
                guard state.enabled else { break }
                guard let start = source.start, state.accounts.contains(where: { $0.id == source.id }) else { continue }
                do {
                    let uid: String
                    if let value = source.userID { uid = value }
                    else {
                        uid = try await client.resolve(source.handle)
                        guard state.enabled, let i = state.accounts.firstIndex(where: { $0.id == source.id }) else { continue }
                        state.accounts[i].userID = uid
                        persist()
                    }
                    let posts = try await client.posts(userID:uid, sinceID:source.sinceID, start:start)
                    guard state.enabled else { break }
                    newIDs += state.ingest(posts, for:source.id)
                    persist()
                } catch {
                    guard let i = state.accounts.firstIndex(where: { $0.id == source.id }) else { continue }
                    state.accounts[i].error = error.localizedDescription
                    if let retry = (error as? XReadError)?.retryAfter {
                        state.nextAllowed = Date().addingTimeInterval(retry)
                        break
                    }
                }
            }
            if !newIDs.isEmpty {
                if !archived && (selected == nil || selected?.origin == .demo) { selection = visible.first?.id }
                flash("收到 \(newIDs.count) 条新帖，已放入待审阅")
                enqueue(newIDs)
            }
        }
    }

    func rewrite(_ e: Entry) {
        guard e.warning == nil || e.excerptOnlyProblem, !generating.contains(e.id) else { return }
        edit(e.id) { entry in
            entry.version += 1
            entry.previous = entry.draft
            entry.draft = LocalWriter.draft(handle:e.handle, text:e.text, variant:entry.version)
            entry.mode = "本地提炼"
        }
        enqueue([e.id])
    }
    func changeText(_ e: Entry, to text: String) {
        if e.draft == text { return }
        edit(e.id) { entry in
            entry.draft = text
            entry.mode = "已编辑"
        }
    }
    // Only one local model call at a time. Preserve user edits made during inference.
    private func enqueue(_ ids: [UUID]) {
        guard !state.localModel.isEmpty else { return }
        for id in ids {
            if let entry = state.entries.first(where:{ $0.id == id }), (entry.warning == nil || entry.excerptOnlyProblem), generating.insert(id).inserted {
                modelQueue.append(id)
            }
        }
        guard !processing else { return }
        processing = true
        Task {
            defer { processing = false }
            while !modelQueue.isEmpty {
                let id = modelQueue.removeFirst()
                defer { generating.remove(id) }
                let model = state.localModel
                guard !model.isEmpty, let e = state.entries.first(where:{ $0.id == id }), !e.archived, e.mode != "已编辑" else { continue }
                do {
                    let result = try await ModelWriter.draft(model:model, handle:e.handle, text:e.text, variant:e.version)
                    guard model == state.localModel else { continue }
                    edit(id) { current in
                        guard current.draft == e.draft, current.mode != "已编辑", !current.archived else { return }
                        current.draft = result
                        current.mode = "本机模型"
                        current.warning = nil
                    }
                } catch {
                    flash(error.localizedDescription + " 已保留本地提炼。")
                }
            }
        }
    }

    func copy(_ entry: Entry, open: Bool) {
        guard entry.mayCopy else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        guard pasteboard.setString(entry.draft, forType:.string) else { flash("复制失败，请选中文案手动复制。"); return }
        if open, let url = entry.link {
            let opened = NSWorkspace.shared.open(url)
            flash(opened ? "已复制，请在原帖选择「转帖 → 引用」并粘贴" : "文案已复制，原帖未能打开。")
        } else { flash("已复制文案") }
    }
}
