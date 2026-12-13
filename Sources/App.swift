import AppKit
import SwiftUI

extension Color {
    static let pine = Color(red:0.055, green:0.37, blue:0.30)
    static let darkPine = Color(red:0.059, green:0.245, blue:0.208)
    static let ink = Color(red:0.105,green:0.155,blue:0.155)
    static let softInk = Color(red:0.345,green:0.40,blue:0.397)
    static let faint = Color(red:0.87,green:0.89,blue:0.88)
    static let pane = Color(red:0.953,green:0.959,blue:0.952)
    static let mint = Color(red:0.891,green:0.942,blue:0.913)
    static let paper = Color(red:0.988,green:0.989,blue:0.982)
    static let amber = Color(red:0.63,green:0.348,blue:0.10)
}
struct ActionStyle: ButtonStyle {
    var strong = false
    var compact = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size:compact ? 12 : 13,weight:.medium))
            .foregroundStyle(strong ? Color.white : Color.ink)
            .padding(.horizontal,compact ? 11 : 16).frame(height:compact ? 31 : 39)
            .background(strong ? Color.pine : .white, in:RoundedRectangle(cornerRadius:9))
            .overlay(RoundedRectangle(cornerRadius:9).strokeBorder(strong ? .clear : Color.faint))
            .contentShape(Rectangle())
            .opacity(enabled ? (configuration.isPressed ? 0.72 : 1) : 0.42)
    }
}
struct Stamp: View {
    var text: String
    var accent: Color = .pine
    var body: some View {
        Text(text).font(.system(size:11, weight:.medium)).foregroundStyle(accent)
            .padding(.horizontal,8).padding(.vertical,4)
            .background(accent.opacity(0.085),in:RoundedRectangle(cornerRadius:6))
    }
}
struct Lettermark: View {
    let handle: String
    var size: CGFloat = 35
    var body: some View {
        let tones: [Color] = [.pine, Color(red:0.32,green:0.32,blue:0.61),.amber, Color(red:0.14,green:0.37,blue:0.54)]
        let palette = ["fieldnotes_lab":0,"slow_city_log":2,"tinybuild_log":1]
        let tone = tones[palette[handle] ?? handle.utf8.reduce(0,{ ($0+Int($1))%tones.count })]
        let parts = handle.split(separator:"_")
        let letters = parts.count > 1 ? parts.prefix(2).compactMap(\.first).map(String.init).joined() : String(handle.prefix(2))
        Text(letters.uppercased()).font(.system(size:size * 0.35,weight:.bold, design:.rounded))
            .frame(width:size,height:size).foregroundStyle(tone).background(tone.opacity(0.115),in:Circle())
    }
}
struct DraftRow: View {
    var e: Entry
    var active: Bool
    @State private var over = false
    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack(spacing:8) {
                Lettermark(handle:e.handle,size:29)
                Text("@"+e.handle).font(.system(size:13,weight:.semibold)).lineLimit(1)
                Spacer(minLength:2)
                if e.origin == .demo { Text("示例").font(.system(size:11)).foregroundStyle(Color.softInk) }
                else { Text(e.created,format:.dateTime.hour().minute()).font(.caption).foregroundStyle(Color.softInk) }
            }
            Text(e.text.replacingOccurrences(of:"\n",with:" ")).font(.system(size:13)).lineSpacing(4)
                .foregroundStyle(active ? Color.darkPine : Color.softInk).lineLimit(2).multilineTextAlignment(.leading)
                .frame(maxWidth:.infinity,alignment:.topLeading)
        }
        .padding(14)
        .background(active ? Color.mint : (over ? Color.white.opacity(0.74) : .clear),in:RoundedRectangle(cornerRadius:13))
        .overlay(RoundedRectangle(cornerRadius:13).strokeBorder(active ? Color.pine.opacity(0.21) : .clear))
        .contentShape(Rectangle()).onHover { over = $0 }
    }
}
struct Rail: View {
    @ObservedObject var editor: Editor
    var body: some View {
        VStack(spacing:0) {
            HStack(spacing:10) {
                Image(systemName:"quote.closing").font(.system(size:19,weight:.bold)).foregroundStyle(.white)
                    .frame(width:37,height:37).background(Color.pine,in:RoundedRectangle(cornerRadius:11))
                Text("拾句").font(.system(size:22,weight:.bold))
                Text("X 引用助手").font(.system(size:12,weight:.medium)).foregroundStyle(Color.softInk).padding(.top,4)
                Spacer()
            }.padding(.horizontal,22).padding(.top,42).padding(.bottom,23)
            HStack(spacing:3) {
                ForEach([false,true],id:\.self) { archive in
                    let count = editor.state.entries.filter { $0.archived == archive }.count
                    Button { editor.changeTab(archive) } label: {
                        HStack(spacing:6) {
                            Text(archive ? "已归档" : "待审阅")
                            if count > 0 { Text(String(count)).font(.system(size:12,weight:.medium,design:.rounded)) }
                        }.font(.system(size:13,weight:.medium))
                            .foregroundStyle(archive == editor.archived ? Color.ink : Color.softInk)
                            .frame(maxWidth:.infinity).frame(height:31)
                            .background(archive == editor.archived ? Color.white : .clear,in:RoundedRectangle(cornerRadius:8))
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }.padding(3).background(Color.ink.opacity(0.055),in:RoundedRectangle(cornerRadius:11)).padding(.horizontal,17)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing:5) {
                        ForEach(editor.visible) { e in
                            Button { editor.selection = e.id } label: { DraftRow(e:e,active:e.id == editor.selection) }
                                .buttonStyle(.plain).id(e.id)
                        }
                    }.padding(.horizontal,14).padding(.vertical,13)
                }.onChange(of:editor.selection) { _, id in
                    if let id { proxy.scrollTo(id) }
                }
            }
            Divider().padding(.horizontal,20)
            VStack(spacing:15) {
                Button { editor.sheet = .accounts } label: {
                    HStack(spacing:10) {
                        Image(systemName:"person.2").frame(width:22)
                        Text("订阅账号").fontWeight(.medium)
                        Spacer()
                        if !editor.state.accounts.isEmpty { Text("\(editor.state.accounts.count)").foregroundStyle(Color.softInk) }
                        Image(systemName:"plus").font(.system(size:12,weight:.medium))
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
                HStack(spacing:10) {
                    Button { editor.sheet = .settings } label: {
                        Image(systemName:"gearshape").font(.system(size:16)).frame(width:22,height:24)
                    }.buttonStyle(.plain).help("设置")
                    Button { editor.sheet = .accounts } label: {
                        HStack(spacing:6) {
                            Circle().fill(editor.state.enabled ? (editor.problem != nil ? Color.amber : Color.pine) : Color.softInk.opacity(0.55)).frame(width:7,height:7)
                            Text(editor.pollLabel).lineLimit(1).font(.system(size:12)).foregroundStyle(Color.softInk)
                        }
                    }.buttonStyle(.plain)
                    Spacer()
                    Button { editor.sync() } label: {
                        Image(systemName:"arrow.clockwise").frame(width:15,height:22)
                    }.buttonStyle(.plain).help("立即检查新帖").disabled(!editor.state.enabled || editor.syncing)
                }
            }.font(.system(size:14)).padding(.horizontal,24).padding(.vertical,21)
        }.frame(width:281).background(Color.pane.ignoresSafeArea())
    }
}

struct Composer: View {
    @ObservedObject var editor: Editor
    let e: Entry
    @State private var deleting = false
    @State private var expanded = false
    @FocusState private var focused: Bool
    var count: Int { LocalWriter.weight(e.draft) }
    var body: some View {
        VStack(spacing:0) {
            ScrollView {
                VStack(alignment:.leading,spacing:21) {
                    HStack {
                        Text("引用草稿").font(.system(size:25,weight:.bold))
                        Stamp(text:e.origin == .demo ? "示例" : (e.origin == .feed ? "自动收取" : "手动添加"),accent:e.origin == .demo ? .amber : .pine)
                        Spacer()
                        Button { editor.sheet = .paste } label: { Label("粘贴原帖",systemImage:"plus") }
                            .buttonStyle(ActionStyle(compact:true)).keyboardShortcut("n",modifiers:.command)
                    }
                    original
                    writing
                    if let warning = e.warning {
                        Label(warning,systemImage:"exclamationmark.triangle").foregroundStyle(Color.amber)
                            .font(.system(size:13)).fixedSize(horizontal:false, vertical:true)
                    } else if e.origin == .demo {
                        Label("示例仅供试用。粘贴真实原帖链接与正文后，即可复制文案并打开原帖。",systemImage:"info.circle")
                            .font(.system(size:12)).foregroundStyle(Color.softInk).fixedSize(horizontal:false,vertical:true)
                    } else if e.link == nil {
                        Label("这份草稿没有原帖链接。复制后请自行前往原帖选择「引用」。",systemImage:"info.circle").font(.system(size:12)).foregroundStyle(Color.softInk)
                    } else {
                        Label("复制后，在原帖点击转帖图标，选「引用」，粘贴并核对后发布。",systemImage:"arrowshape.turn.up.right")
                            .font(.system(size:12)).foregroundStyle(Color.softInk)
                    }
                }.padding(.horizontal,34).padding(.top,41).padding(.bottom,24)
            }
            Divider()
            footer
        }.frame(maxWidth:.infinity,maxHeight:.infinity)
            .alert("删除这份草稿？",isPresented:$deleting) {
                Button("取消",role:.cancel) {}
                Button("删除",role:.destructive) { editor.delete(e) }
            } message:{ Text("将同时清除本机保存的原文和草稿，无法恢复。") }
    }
    var original: some View {
        VStack(alignment:.leading,spacing:13) {
            HStack(spacing:11) {
                Lettermark(handle:e.handle,size:37)
                VStack(alignment:.leading,spacing:3) {
                    Text("@"+e.handle).font(.system(size:15,weight:.semibold))
                    Text(e.origin == .demo ? "虚构原帖" : (e.origin == .pasted ? "粘贴于 " : "发布于 ") + e.created.formatted(date:.abbreviated,time:.shortened))
                        .font(.system(size:12)).foregroundStyle(Color.softInk)
                }
                Spacer()
                if let link = e.link {
                    Link(destination:link) { Label("查看原帖",systemImage:"arrow.up.right") }.foregroundStyle(Color.pine)
                } else {
                    Image(systemName:"text.quote").font(.system(size:19)).foregroundStyle(Color.softInk.opacity(0.6))
                }
            }
            Text(verbatim:e.text.isEmpty ? "原帖没有可读取的文字。" : e.text).font(.system(size:15))
                .lineSpacing(6).lineLimit(expanded || e.text.count <= 110 && e.text.filter({ $0 == "\n" }).count < 4 ? nil : 5).fixedSize(horizontal:false,vertical:true).textSelection(.enabled)
                .frame(maxWidth:.infinity,alignment:.leading)
            if e.text.count > 110 || e.text.split(separator:"\n",omittingEmptySubsequences:false).count > 4 {
                Button(expanded ? "收起原帖" : "查看全文") { expanded.toggle() }.buttonStyle(.plain).foregroundStyle(Color.pine)
            }
        }.padding(20).background(Color.white,in:RoundedRectangle(cornerRadius:16))
            .overlay(RoundedRectangle(cornerRadius:16).strokeBorder(Color.faint))
    }
    var writing: some View {
        VStack(alignment:.leading,spacing:0) {
            HStack(spacing:9) {
                Image(systemName:"pencil.line").font(.system(size:17,weight:.semibold)).foregroundStyle(Color.pine)
                Text("我的引用").font(.system(size:15,weight:.semibold))
                Spacer()
                if let old = e.previous {
                    Button("撤回改写") { editor.edit(e.id) { $0.draft = old; $0.previous = nil; $0.mode = "已编辑" } }
                        .buttonStyle(.plain).foregroundStyle(Color.softInk)
                }
                if editor.generating.contains(e.id) {
                    ProgressView().controlSize(.small)
                    Text("正在撰写").font(.caption)
                } else if e.warning == nil || (e.excerptOnlyProblem && !editor.state.localModel.isEmpty) {
                    Button { editor.rewrite(e) } label: { Label("换一版",systemImage:"arrow.triangle.2.circlepath") }
                        .buttonStyle(.plain).foregroundStyle(Color.pine).help("生成另一个版本，可撤回")
                }
            }.padding(.horizontal,20).padding(.top,18)
            TextEditor(text:Binding(get:{ e.draft },set:{ editor.changeText(e,to:$0) }))
                .font(.system(size:16)).lineSpacing(6).scrollContentBackground(.hidden).focused($focused)
                .frame(minHeight:132,idealHeight:146,maxHeight:215).padding(.horizontal,15).padding(.vertical,14)
            HStack {
                Stamp(text:e.mode)
                if !e.draft.hasPrefix("@"+e.handle) {
                    Button("补上 @作者") { editor.changeText(e,to:"@"+e.handle+" "+e.draft) }.buttonStyle(.plain).foregroundStyle(Color.pine)
                }
                Spacer()
                Text(count > 280 ? "请缩短文案" : "预计长度").font(.system(size:12))
                Text("\(count) / 280").font(.system(size:12,weight:.semibold,design:.rounded)).monospacedDigit()
            }.foregroundStyle(count > 280 ? Color.red : Color.softInk).padding(.horizontal,20).padding(.bottom,16)
        }.background(Color.white,in:RoundedRectangle(cornerRadius:16))
            .overlay(RoundedRectangle(cornerRadius:16).strokeBorder(Color.pine.opacity(focused ? 0.78 : 0.32),lineWidth:focused ? 1.6 : 1))
    }
    var footer: some View {
        HStack(spacing:11) {
            Button { editor.archive(e) } label: { Label(e.archived ? "移回待审阅" : "归档",systemImage:e.archived ? "tray.and.arrow.up" : "archivebox") }
                .buttonStyle(.plain).foregroundStyle(Color.softInk)
            Button { deleting = true } label: { Image(systemName:"trash").frame(width:25,height:30) }
                .buttonStyle(.plain).foregroundStyle(Color.softInk).help("删除草稿")
            Spacer()
            Button { editor.copy(e,open:false) } label: { Label("复制文案",systemImage:"doc.on.doc") }
                .buttonStyle(ActionStyle(strong:e.link == nil)).disabled(!e.mayCopy)
            if e.link != nil {
                Button { editor.copy(e,open:true) } label: { Label("复制并打开原帖",systemImage:"arrow.up.right") }
                    .buttonStyle(ActionStyle(strong:true)).disabled(!e.mayCopy)
            }
        }.padding(.horizontal,34).padding(.vertical,19).background(Color.white)
    }
}

struct Home: View {
    @ObservedObject var editor: Editor
    var body: some View {
        HStack(spacing:0) {
            Rail(editor:editor)
            Divider()
            VStack(spacing:0) {
                if let message = editor.saveProblem { Text(message).foregroundStyle(Color.red).padding(.top,30) }
                if let e = editor.selected { Composer(editor:editor,e:e).id(e.id) }
                else {
                    VStack(spacing:17) {
                        Image(systemName:editor.archived ? "archivebox" : "tray").font(.system(size:35)).foregroundStyle(Color.pine)
                        Text(editor.archived ? "还没有归档" : "没有待审阅的草稿").font(.title2.bold())
                        Text(editor.archived ? "审阅后点「归档」，就能在这里找到它。" : "粘贴一条原帖，或订阅账号来接收新帖。").foregroundStyle(Color.softInk)
                        HStack {
                            Button("订阅账号") { editor.sheet = .accounts }.buttonStyle(ActionStyle())
                            Button("粘贴原帖") { editor.sheet = .paste }.buttonStyle(ActionStyle(strong:true)).keyboardShortcut("n")
                        }
                    }.frame(maxWidth:.infinity,maxHeight:.infinity)
                }
            }.background(Color.paper.ignoresSafeArea())
        }
        .overlay(alignment:.bottom) {
            if let notice = editor.notice {
                Text(notice).foregroundStyle(.white).font(.system(size:13,weight:.medium))
                    .padding(.horizontal,19).padding(.vertical,11).background(Color.darkPine,in:Capsule())
                    .padding(.bottom,90).allowsHitTesting(false)
            }
        }
        .foregroundStyle(Color.ink).tint(.pine)
        .sheet(item:$editor.sheet) { panel in
            Group {
                switch panel {
                case .accounts: Subscriptions(editor:editor)
                case .settings: Preferences(editor:editor)
                case .paste: PastePost(editor:editor)
                }
            }.tint(.pine).foregroundStyle(Color.ink).preferredColorScheme(.light)
        }
        .frame(minWidth:900,minHeight:660).preferredColorScheme(.light)
    }
}

@main
struct ShijuApp: App {
    @StateObject var editor = Editor()
    var body: some Scene {
        Window("拾句 · X 引用助手",id:"workspace") { Home(editor:editor) }
            .defaultSize(width:1020,height:750).windowStyle(.hiddenTitleBar)
            .commands {
                CommandGroup(replacing:.appSettings) {
                    Button("设置…") { editor.sheet = .settings }.keyboardShortcut(",")
                }
            }
    }
}
