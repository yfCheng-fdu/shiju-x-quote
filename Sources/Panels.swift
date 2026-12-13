import SwiftUI

struct SheetTitle: View {
    var title: String
    var subtitle: String
    var body: some View {
        VStack(alignment:.leading,spacing:8) {
            Text(title).font(.system(size:22,weight:.bold))
            Text(subtitle).font(.system(size:13)).lineSpacing(4).foregroundStyle(Color.softInk).fixedSize(horizontal:false,vertical:true)
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
}
extension View {
    func field() -> some View {
        self.textFieldStyle(.plain).padding(.horizontal,12).frame(height:39)
            .background(Color.white,in:RoundedRectangle(cornerRadius:9))
            .overlay(RoundedRectangle(cornerRadius:9).strokeBorder(Color.faint))
    }
    func panel() -> some View {
        self.padding(27).frame(width:548).background(Color.paper)
    }
}
struct PastePost: View {
    @ObservedObject var editor: Editor
    @State private var address = ""
    @State private var text = ""
    @State private var problem = ""
    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            SheetTitle(title:"粘贴原帖",subtitle:"把作者和原文一起填进来。使用原帖链接，审阅后就能直接打开对应帖子。")
            TextField("https://x.com/用户名/status/帖子编号 或 @用户名", text:$address).field()
            VStack(alignment:.leading,spacing:8) {
                Text("原帖正文").fontWeight(.medium)
                TextEditor(text:$text).font(.system(size:14)).scrollContentBackground(.hidden).padding(9).frame(height:167)
                    .background(Color.white,in:RoundedRectangle(cornerRadius:10))
                    .overlay(RoundedRectangle(cornerRadius:10).strokeBorder(Color.faint))
            }
            if !problem.isEmpty { Text(problem).foregroundStyle(Color.amber) }
            HStack {
                Text(editor.state.localModel.isEmpty ? "本地提炼 · 无需 X 凭据" : "使用本机模型").foregroundStyle(Color.softInk)
                Spacer()
                Button("取消") { editor.sheet = nil }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle())
                Button("生成草稿") {
                    do { try editor.addText(address:address,text:text); editor.sheet = nil }
                    catch { problem = error.localizedDescription }
                }.keyboardShortcut(.return,modifiers:.command).buttonStyle(ActionStyle(strong:true)).disabled(address.isEmpty || text.isEmpty)
            }
        }.panel()
    }
}

struct Subscriptions: View {
    @ObservedObject var editor: Editor
    @State private var newHandle = ""
    @State private var errorText = ""
    @State private var showPreferences = false
    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            SheetTitle(title:"订阅账号",subtitle:"收取公开账号新发的原创和引用帖。首次开启从当前时间开始，暂停后再开启会接着上次进度检查。")
            HStack(spacing:9) {
                TextField("@用户名或主页链接，多个账号用空格分开",text:$newHandle).field().onSubmit { add() }
                Button("添加") { add() }.buttonStyle(ActionStyle(strong:true)).disabled(newHandle.isEmpty)
            }
            if !errorText.isEmpty { Text(errorText).foregroundStyle(Color.amber) }
            ScrollView {
                if editor.state.accounts.isEmpty {
                    VStack(spacing:11) {
                        Image(systemName:"person.crop.circle.badge.plus").font(.title)
                        Text("添加第一个想关注的作者")
                    }.foregroundStyle(Color.softInk).frame(maxWidth:.infinity).frame(height:125)
                } else {
                    LazyVStack(spacing:13) {
                        ForEach(editor.state.accounts) { a in
                            HStack(spacing:12) {
                                Lettermark(handle:a.handle)
                                VStack(alignment:.leading,spacing:4) {
                                    Text("@"+a.handle).font(.headline)
                                    Text(a.error ?? a.checked.map { "上次检查 · "+$0.formatted(date:.abbreviated,time:.shortened) } ?? "等待首次检查")
                                        .font(.caption).foregroundStyle(a.error == nil ? Color.softInk : Color.amber).fixedSize(horizontal:false,vertical:true)
                                }
                                Spacer()
                                Button("移除") { editor.removeAccount(a.id) }.buttonStyle(.plain).foregroundStyle(Color.softInk)
                                    .help("停止订阅，保留已有草稿")
                            }
                        }
                    }.padding(13)
                }
            }.frame(height:155).background(Color.white,in:RoundedRectangle(cornerRadius:10))
            HStack {
                Toggle("自动检查",isOn:Binding(get:{editor.state.enabled},set:{editor.setEnabled($0)}))
                    .toggleStyle(.switch).disabled(editor.state.accounts.isEmpty || !editor.hasToken)
                Spacer()
                Picker("间隔",selection:Binding(get:{editor.state.interval},set:{editor.state.interval=$0; editor.persist()})) {
                    ForEach([1,5,15,30,60],id:\.self) { minutes in Text("\(minutes) 分钟").tag(minutes) }
                }.frame(width:147)
            }
            Text(editor.hasToken ? "X API 读取帖子和作者资料按用量计费。请保持应用运行，电脑休眠期间不会检查。自动收取的原文和草稿在本地保留 24 小时。" : "在设置里保存 X Bearer Token 后可开启检查。X API 按用量计费。关闭自动检查时只保存账号。")
                .foregroundStyle(Color.softInk).font(.system(size:12)).lineSpacing(4).fixedSize(horizontal:false,vertical:true)
            HStack {
                Button { showPreferences = true } label: { Label("设置读取凭据",systemImage:"key") }.buttonStyle(.plain).foregroundStyle(Color.pine)
                Spacer()
                if editor.state.enabled {
                    Button(editor.syncing ? "检查中…" : "立即检查") { editor.sync() }
                        .buttonStyle(ActionStyle()).disabled(editor.syncing || (editor.state.nextAllowed ?? .distantPast) > Date())
                }
                Button("完成") { editor.sheet = nil }.keyboardShortcut(.cancelAction).buttonStyle(ActionStyle(strong:true))
            }
        }.panel().sheet(isPresented:$showPreferences) { Preferences(editor:editor).preferredColorScheme(.light).tint(.pine) }
    }
    func add() {
        do { try editor.addAccounts(newHandle); newHandle = ""; errorText = "" }
        catch { errorText = error.localizedDescription }
    }
}

struct Preferences: View {
    @ObservedObject var editor: Editor
    @Environment(\.dismiss) var dismiss
    @State private var token = ""
    @State private var tokenNote = ""
    @State private var modelNote = ""
    @State private var models: [String] = []
    @State private var loading = false
    @State private var confirmErase = false
    var hasDemos: Bool { editor.state.entries.contains { $0.origin == .demo } }
    var body: some View {
        VStack(alignment:.leading,spacing:17) {
            SheetTitle(title:"设置",subtitle:"凭据保存在这台 Mac 的钥匙串里。应用只读取公开帖子，不会登录你的发帖账号。")
            VStack(alignment:.leading,spacing:11) {
                HStack {
                    Text("X API 读取凭据").font(.headline)
                    if editor.hasToken { Stamp(text:"已保存") }
                    Spacer()
                    Link("开发者控制台 ↗",destination:URL(string:"https://console.x.com")!)
                }
                HStack {
                    SecureField(editor.hasToken ? "填入新 Bearer Token 可替换" : "粘贴 X Bearer Token",text:$token).field()
                    Button("保存凭据") {
                        do { try editor.setToken(token); token = ""; tokenNote = "已保存在钥匙串，授权将在检查新帖时验证。" }
                        catch { tokenNote = error.localizedDescription }
                    }.buttonStyle(ActionStyle()).disabled(token.isEmpty)
                }
                HStack {
                    Text(tokenNote.isEmpty ? "粘贴、编辑和复制文案都不需要凭据。" : tokenNote).font(.caption).foregroundStyle(Color.softInk)
                    Spacer()
                    if editor.hasToken { Button("移除凭据") { confirmErase = true }.buttonStyle(.plain).foregroundStyle(Color.amber) }
                }
            }
            Divider()
            VStack(alignment:.leading,spacing:11) {
                HStack {
                    Text("写作方式").font(.headline)
                    Spacer()
                    Link("了解 Ollama ↗",destination:URL(string:"https://ollama.com/download/mac")!)
                }
                HStack {
                    Picker("",selection:Binding(get:{ editor.state.localModel },set:{ editor.state.localModel = $0; editor.persist() })) {
                        Text("本地提炼").tag("")
                        ForEach(Array(Set(models + [editor.state.localModel])).filter{ !$0.isEmpty }.sorted(),id:\.self) { value in
                            Text(value).tag(value)
                        }
                    }.labelsHidden().frame(maxWidth:.infinity)
                    Button(loading ? "正在查找…" : "查找本机模型") {
                        loading = true
                        Task {
                            defer { loading = false }
                            do {
                                models = try await ModelWriter.models()
                                modelNote = models.isEmpty ? "未发现模型，请在 Ollama 下载本机对话模型。" : "已找到 \(models.count) 个本机模型，请在列表中选择。"
                            } catch { modelNote = error.localizedDescription }
                        }
                    }.buttonStyle(ActionStyle(compact:true)).disabled(loading)
                }
                Text("本地提炼会提取原文重点，保留原文语言。选择本机 Ollama 模型后，新草稿会尝试生成中文赞语和摘要。旧稿可点「换一版」。")
                    .font(.system(size:12)).lineSpacing(4).foregroundStyle(Color.softInk).fixedSize(horizontal:false,vertical:true)
                if !modelNote.isEmpty { Text(modelNote).font(.caption).foregroundStyle(Color.amber) }
            }
            Divider()
            HStack {
                Toggle("展示示例草稿",isOn:Binding(get:{hasDemos},set:{ editor.showDemos($0) }))
                Spacer()
                Button("完成") { dismiss() }.buttonStyle(ActionStyle(strong:true)).keyboardShortcut(.cancelAction)
            }
        }.panel().alert("从钥匙串移除读取凭据？",isPresented:$confirmErase) {
            Button("取消",role:.cancel) {}
            Button("移除",role:.destructive) {
                do { try editor.eraseToken(); tokenNote = "已移除凭据，自动检查已关闭。" }
                catch { tokenNote = error.localizedDescription }
            }
        }
    }
}
