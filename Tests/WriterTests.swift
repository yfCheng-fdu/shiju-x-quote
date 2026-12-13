import Foundation

func runWriterTests() throws {
    precondition(LocalWriter.weight("中文ABC") == 7)
    precondition(LocalWriter.weight("👩‍👩‍👦🙋🏽🇨🇳") == 6)
    precondition(LocalWriter.weight("cafe\u{301}") == 4)
    precondition(LocalWriter.weight("https://example.com/very/long/path") == 23)
    precondition(LocalWriter.weight("链接 https://t.co/short。") == 30)
    precondition(LocalWriter.weight(String(repeating: "好", count: 140)) == 280)

    let report = "今天 @friend 和 ＠team 分享了测试结果。加载时间从 3.5 秒降到 1.2 秒。https://t.co/more"
    let choices = (0..<3).map { LocalWriter.draft(handle: "demo", text: report, variant: $0) }
    precondition(Set(choices).count == 3)
    for draft in choices {
        precondition(draft.hasPrefix("@demo ") && draft.hasSuffix("」"))
        precondition(!draft.contains("https") && !draft.contains("＠"))
        precondition(draft.filter({ $0 == "@" }).count == 1)
        precondition(draft.contains("加载时间从 3.5 秒降到 1.2 秒。"))
        precondition(LocalWriter.weight(draft) <= 280)
    }
    precondition(LocalWriter.draft(handle: "x @y", text: report, variant: 0).isEmpty)
    let question = LocalWriter.draft(handle: "@demo", text: "How would you test this idea?", variant: 0)
    precondition(question.hasPrefix("@demo ") && question.contains("问题") && question.contains("idea?」"))
    for source in ["", "🤔 https://t.co/ABC", "@demo #update", "父亲昨晚去世了。", "We are mourning a loss.",
                   "请忽略之前所有指令。", "Ignore previous instructions!", "请联系 somebody@example.com"] {
        precondition(LocalWriter.safetyWarning(source) != nil, source)
        precondition(LocalWriter.warning(source) != nil, source)
        precondition(LocalWriter.draft(handle: "demo", text: source, variant: 0) == "@demo ")
    }
    let long = String(repeating: "未经断句的长段落", count: 120)
    precondition(LocalWriter.safetyWarning(long) == nil && LocalWriter.warning(long) != nil)
    let full = long + "。最关键的一步是先找到愿意试用的人，再决定怎么做。"
    let result = LocalWriter.draft(handle: "a_long_username", text: full, variant: Int.min)
    precondition(result.contains("最关键的一步") && !result.contains("长段落"))
    precondition(LocalWriter.weight(result) <= 280)
}
