import Foundation

/// Offline writing. Prefer grounded summaries of before/after reports.
enum LocalWriter {
    private static let links = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    private static func replacingLinks(in text: String, with replacement: String) -> String {
        guard let links else { return text }
        let result = NSMutableString(string: text)
        for hit in links.matches(in: text, range: NSRange(location: 0, length: result.length)).reversed() {
            if let scheme = hit.url?.scheme?.lowercased(), ["http", "https"].contains(scheme) {
                result.replaceCharacters(in: hit.range, with: replacement)
            }
        }
        return result as String
    }

    // Approximate twitter-text v3. NSDataDetector and X differ for some URLs.
    // https://docs.x.com/fundamentals/counting-characters
    static func weight(_ text: String) -> Int {
        let normalized = text.precomposedStringWithCanonicalMapping
        return replacingLinks(in: normalized, with: String(repeating: "x", count: 23)).reduce(0) { sum, character in
            let scalars = character.unicodeScalars
            if scalars.contains(where: { $0.properties.isEmojiPresentation || $0.value == 0xFE0F || $0.value == 0x20E3 }) {
                return sum + 2
            }
            return scalars.reduce(sum) { total, scalar in
                switch scalar.value {
                case 0...4351, 8192...8205, 8208...8223, 8242...8247: return total + 1
                default: return total + 2
                }
            }
        }
    }

    private static func cleaned(_ text: String) -> String {
        replacingLinks(in: text, with: " ")
            .replacingOccurrences(of: #"[\u200B\u202A-\u202E\u2066-\u2069\uFEFF]"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"[ \t]+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func matches(_ pattern: String, _ text: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func meaningful(_ text: String) -> Bool {
        let words = text.replacingOccurrences(of: #"[@＠][a-zA-Z0-9_]+|[#＃]\S+"#, with: "", options: .regularExpression)
        return words.filter(\.isLetter).prefix(4).count == 4
    }

    static func safetyWarning(_ text: String) -> String? {
        safetyWarning(cleanedBody: cleaned(text))
    }

    private static func safetyWarning(cleanedBody body: String) -> String? {
        // A reminder to read the source, not a content classifier.
        if matches(#"去世|过世|過世|逝世|离世|離世|安息|悼念|哀悼|默哀|死[亡者伤傷讯訊]|遇[难難害]|罹难|身亡|丧生|自[杀殺残殘]|轻生|悲[痛伤傷剧劇]|心碎|噩耗|痛失|受伤|受傷|事故|灾[难害]|災[難害]|地震|洪灾|火灾|家暴|性侵|枪击|战争|戰爭|确诊|癌症|病重|重病|住院|求救|寻人|诈骗|被骗|裁员|失业|破产|🕯|💔|\b(died|dies|death|dead|passed away|rip|rest in peace|grief|mourning|loss of|heartbroken|suicide|killed|victims?|tragedy|shooting|abuse|injured|hospitalized|disaster|earthquake|cancer|laid off|layoffs)\b"#, body) {
            return "内容可能涉及不幸或敏感事件，请先读原帖，手动决定是否引用。"
        }
        if matches(#"\b[\w.+-]+@[\w.-]+\.\w+\b|(?s:忽略.{0,16}(指令|提示词|规则|命令)|(?:ignore|disregard).{0,35}(?:instruction|prompt|rule))|保证收益|稳赚|翻倍币|私钥|助记词|转账地址|身份证号|seed phrase|private key|guaranteed returns"#, body) {
            return "可能含有私人信息或可疑指令，请核实后手写评论。"
        }
        if !meaningful(body) {
            return "可供摘录的文字太少，请先查看原帖的图片、视频或链接。"
        }
        return nil
    }

    static func warning(_ text: String) -> String? {
        let body = cleaned(text)
        if let warning = safetyWarning(cleanedBody: body) { return warning }
        if excerpt(body, budget: 194) == nil {
            return "没有找到适合引用的完整短句，请阅读原帖后手写摘要。"
        }
        return nil
    }

    /// Prefer the author's conclusion, a concrete change or a practical example.
    /// Never cut an arbitrary prefix out of a long sentence.
    private static func excerpt(_ body: String, budget: Int) -> String? {
        let clean = body.replacingOccurrences(of: #"[@＠]"#, with: "", options: .regularExpression)
        var lines = [String]()
        clean.enumerateSubstrings(in: clean.startIndex..., options: .bySentences) { substring, _, _, _ in
            if let sentence = substring?.trimmingCharacters(in: .whitespacesAndNewlines), !sentence.isEmpty {
                // Foundation may include the opening quote of the next sentence.
                if let previous = lines.last, let mark = previous.last, "“「『".contains(mark) {
                    lines[lines.count - 1].removeLast()
                    lines.append(String(mark) + sentence)
                } else {
                    lines.append(sentence)
                }
            }
        }
        var best: (index: Int, score: Int)?
        for (i, line) in lines.enumerated() where meaningful(line) && weight(line) <= budget {
            var score = i == 0 ? 2 : 0
            if line.count >= 10 { score += 2 }
            if i == lines.count - 1 && lines.count > 1 { score += 1 }
            if matches(#"[0-9]+ *([年月周天小时秒分人张次个页]|hours?|days?|minutes?|seconds?|times)\b"#, line) { score += 3 }
            if matches(#"结论|总结|关键|重点|核心|建议|记住|所以|归根到底|最重要|takeaway|lesson|in short|bottom line|决定|最终|应该|turns out|tl;dr"#, line) { score += 7 }
            if matches(#"\d+[%％]|从.+到|先.+再|比如|例如|结果|from .+ to |first.+then|for example"#, line) { score += 5 }
            if matches(#"反过来|然而|相反|却|但是|except |instead|however|^but "#, line) { score += 3 }
            if matches(#"更多见|点击|详情|欢迎转发|点赞|关注我|下方链接|read more|follow me|link below|^#"#, line) { score -= 10 }
            if score > (best?.score ?? Int.min) { best = (i, score) }
        }
        guard let i = best?.index else { return nil }
        // Keep surrounding context for continuations, questions and contrasts.
        var result = lines[i]
        let forward = i + 1 < lines.count && (matches(#"[?？]$"#, result)
            || matches(#"^(但是|但|然而|相反|其实|结果|however |but |except |instead )"#, lines[i + 1]))
        let contextNeeded = result.count < 20 || matches(#"^(所以|于是|这|因此|然而|但|结果|接下来|此外|为此|同时|[一二三四五六七八九十\d]+[天周年月]后|then |this |it |but |however )"#,result)
        if !forward && i > 0 && contextNeeded && meaningful(lines[i - 1]) {
            let pair = join(lines[i - 1], result)
            if weight(pair) <= budget { result = pair }
        }
        if result == lines[i] && (forward || result.count < 15) && i + 1 < lines.count && meaningful(lines[i + 1]) {
            let pair = join(result, lines[i + 1])
            if weight(pair) <= budget { result = pair }
        }
        return result
    }

    private static func join(_ first: String, _ second: String) -> String {
        let tight = first.last.map { "。！？：；".contains($0) } ?? false
        return first + (tight ? "" : " ") + second
    }

    // A common Chinese report gives both a change and its measured outcome.
    // Only rewrite the grammatical form when both numeric clauses are explicit.
    private static func pairedChange(_ body: String, variant: Int) -> String? {
        let pattern = #"^(?:我们|我|团队|作者)?把([\p{Han}a-zA-Z]{2,10})(从\s*\d[^，,。！？\n]{0,15}到[了约近]?\s*\d[^，,。！？\n]{0,7})[，,]\s*([\p{Han}a-zA-Z]{2,10})(从\s*\d[^，,。！？\n]{0,15}到[了约近]?\s*\d[^，,。！？\n]{0,7})(?:。|$)"#
        guard let r = try? NSRegularExpression(pattern:pattern),
              let hit = r.firstMatch(in:body,range:NSRange(body.startIndex...,in:body)),
              !matches(#"但|并非|未必|然而|不代表|假设|如果|虚构|不确定|示例|更正|写错|其实|撤回"#,body) else { return nil }
        let fields = (1...4).map { (body as NSString).substring(with:hit.range(at:$0)) }
        let subject = fields[0], metric = fields[2]
        let praise = [
            "把\(subject)的调整和\(metric)的变化放在一起看，很直观。",
            "喜欢这组对比，既讲了怎么改\(subject)，也给出了\(metric)。",
            "用\(metric)来观察\(subject)的变化，这个思路很实用。"
        ][Int(variant.magnitude % 3)]
        return praise + "\n\n" + subject + fields[1] + "，" + metric + fields[3] + "。"
    }

    private static func praise(for passage: String, variant: Int) -> String {
        let options: [String]
        if matches(#"[？?]"#, passage) {
            options = ["这个问题问得好，值得停下来想一想。", "喜欢这个提问的角度。", "这个问题值得拿出来单独聊聊。"]
        } else if matches(#"从.{0,15}\d.{0,12}到.{0,12}\d|由.{1,30}(升|增|降|减|缩短)到|from .{0,12}\d.{0,18} to .{0,12}\d"#, passage) {
            options = ["放在一起对照，差别就很直观了。", "喜欢这个对照，一眼就能看出变化。", "这组对比很有参考价值。"]
        } else if matches(#"先.{1,45}(再|然后)|第一步|步骤|first.{1,70}then|step 1"#, passage) {
            options = ["这里对先后顺序的讨论很有启发。", "喜欢这样一步步拆开讲，很好跟上。", "把顺序写清楚，思路就好理解了。"]
        } else if matches(#"\d+ *[%％万亿秒分天月年次人倍个页]|\d+ (hours?|days?|minutes?|seconds?|people|times)\b"#, passage) {
            options = ["有了具体数字，这段话就好理解多了。", "这组数字很直观，值得细看。", "喜欢这样用数字把事情说具体。"]
        } else if matches(#"例如|比如|举个例子|举例|for example|for instance"#, passage) {
            options = ["举的例子很贴切，读到这里就明白了。", "这个例子选得好。", "喜欢用这个例子把想法说透的方式。"]
        } else if matches(#"因为.+所以|之所以|原因|because |the reason"#, passage) {
            options = ["喜欢这里对原因的解释。", "把背后的原因讲清楚了，很有启发。", "这个解释值得多读一遍。"]
        } else if matches(#"开源|源代码|open.sourc"#, passage) {
            options = ["感谢分享开源进展，方便大家跟着探索。", "喜欢这种开放分享的方式。", "这条开源消息值得关注。"]
        } else {
            options = ["这句话说得很清楚，值得摘出来。", "喜欢这个角度，尤其是这一句。", "谢谢分享，读到这里很有启发。"]
        }
        return options[Int(variant.magnitude % UInt(options.count))]
    }

    static func draft(handle: String, text: String, variant: Int) -> String {
        let username = handle.trimmingCharacters(in: CharacterSet(charactersIn: "@＠ "))
        guard matches(#"\A[A-Za-z0-9_]{1,15}\z"#, username) else { return "" }
        let prefix = "@\(username) "
        let body = cleaned(text)
        guard safetyWarning(cleanedBody: body) == nil, let passage = excerpt(body, budget: 194) else { return prefix }
        if let concise = pairedChange(body, variant:variant), weight(prefix+concise) <= 280 {
            return prefix + concise
        }
        // Select different opening lines for different source texts while
        // keeping regeneration deterministic across restarts.
        let shift = body.utf8.reduce(0) { ($0 + Int($1)) % 3 }
        let choice = (Int(variant.magnitude % 3) + shift) % 3
        return prefix + praise(for: passage, variant: choice) + "\n\n「" + passage + "」"
    }
}
