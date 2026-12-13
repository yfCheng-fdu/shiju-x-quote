"""Draft short quotes with the rules used by the native app."""

import unicodedata

import regex as re

HANDLE = re.compile(r"[A-Za-z0-9_]{1,15}")
POST_LIMIT = 280
EXCERPT_LIMIT = 194
LINK = re.compile(r"(?i)(?<![\w@])(?:https?://|www\.)[^\s<>\u3000，。！？；：「」『』“”]+")
EMOJI = re.compile(r"\p{Emoji_Presentation}|\ufe0f|\u20e3")
GRAPHEME = re.compile(r"\X")
MEANINGLESS = re.compile(r"[@＠][a-zA-Z0-9_]+|[#＃]\S+")
SENTENCE_END = re.compile(r"[。！？!?]+[”」』’\"')）]*|(?<!\d)\.+(?=\s|$)|(?<=\d)\.(?!\d)(?=\s|$)|\n+")
SENSITIVE = re.compile(
    r"去世|过世|過世|逝世|离世|離世|安息|悼念|哀悼|默哀|死[亡者伤傷讯訊]|遇[难難害]|罹难|"
    r"身亡|丧生|自[杀殺残殘]|轻生|悲[痛伤傷剧劇]|心碎|噩耗|痛失|受伤|受傷|事故|灾[难害]|"
    r"災[難害]|地震|洪灾|火灾|家暴|性侵|枪击|战争|戰爭|确诊|癌症|病重|重病|住院|"
    r"求救|寻人|诈骗|被骗|裁员|失业|破产|🕯|💔|\b(died|dies|death|dead|passed away|rip|"
    r"rest in peace|grief|mourning|loss of|heartbroken|suicide|killed|victims?|tragedy|"
    r"shooting|abuse|injured|hospitalized|disaster|earthquake|cancer|laid off|layoffs)\b",
    re.I,
)
PRIVATE_OR_INJECTION = re.compile(
    r"\b[\w.+-]+@[\w.-]+\.\w+\b|(?s:忽略.{0,16}(指令|提示词|规则|命令)|"
    r"(?:ignore|disregard).{0,35}(?:instruction|prompt|rule))|保证收益|稳赚|翻倍币|"
    r"私钥|助记词|转账地址|身份证号|seed phrase|private key|guaranteed returns",
    re.I,
)
PAIRED_CHANGE = re.compile(
    r"^(?:我们|我|团队|作者)?把([\p{Han}a-zA-Z]{2,10})"
    r"(从\s*\d[^，,。！？\n]{0,15}到[了约近]?\s*\d[^，,。！？\n]{0,7})[，,]\s*"
    r"([\p{Han}a-zA-Z]{2,10})(从\s*\d[^，,。！？\n]{0,15}到[了约近]?\s*\d[^，,。！？\n]{0,7})(?:。|$)"
)
EXCERPT_WARNING = "没有找到适合引用的完整短句，请阅读原帖后手写摘要。"


def replace_links(text: str, replacement: str) -> str:
    def replace(match: re.Match) -> str:
        url = match[0]
        trimmed = url.rstrip(".,!?;:'\"")
        while trimmed.endswith(")") and trimmed.count(")") > trimmed.count("("):
            trimmed = trimmed[:-1]
        return replacement + url[len(trimmed):]

    return LINK.sub(replace, text)


def weight(text: str) -> int:
    """Approximate X's weighted length, including emoji clusters and 23-unit URLs."""
    normalized = replace_links(unicodedata.normalize("NFC", text), "x" * 23)
    total = 0
    for cluster in GRAPHEME.findall(normalized):
        if EMOJI.search(cluster):
            total += 2
        else:
            for character in cluster:
                code = ord(character)
                total += 1 if (
                    code <= 4351 or 8192 <= code <= 8205 or 8208 <= code <= 8223 or 8242 <= code <= 8247
                ) else 2
    return total


def cleaned(text: str) -> str:
    text = replace_links(text, " ")
    text = re.sub(r"[\u200b\u202a-\u202e\u2066-\u2069\ufeff]", "", text)
    return re.sub(r"[ \t]+", " ", text).strip()


def meaningful(text: str) -> bool:
    return sum(char.isalpha() for char in MEANINGLESS.sub(" ", text)) >= 4


def _safety_warning(body: str) -> str | None:
    if SENSITIVE.search(body):
        return "内容可能涉及不幸或敏感事件，请先读原帖，手动决定是否引用。"
    if PRIVATE_OR_INJECTION.search(body):
        return "可能含有私人信息或可疑指令，请核实后手写评论。"
    if not meaningful(body):
        return "可供摘录的文字太少，请先查看原帖的图片、视频或链接。"
    return None


def safety_warning(text: str) -> str | None:
    return _safety_warning(cleaned(text))


def _sentences(text: str) -> list[str]:
    start = 0
    result = []
    for match in SENTENCE_END.finditer(text):
        part = text[start:match.end()].strip()
        if part:
            result.append(part)
        start = match.end()
    tail = text[start:].strip()
    return result + ([tail] if tail else [])


def _matches(pattern: str, text: str) -> bool:
    return re.search(pattern, text, re.I) is not None


def _join(first: str, second: str) -> str:
    return first + ("" if first[-1] in "。！？：；" else " ") + second


def _excerpt(body: str) -> str | None:
    lines = _sentences(body.replace("@", "").replace("＠", ""))
    ranked = []
    for index, line in enumerate(lines):
        if not meaningful(line) or weight(line) > EXCERPT_LIMIT:
            continue
        score = 2 * (index == 0) + 2 * (len(line) >= 10) + (index == len(lines) - 1 and index > 0)
        for points, pattern in (
            (3, r"\d+ *([年月周天小时秒分人张次个页]|hours?|days?|minutes?|seconds?|times)\b"),
            (7, "结论|总结|关键|重点|核心|建议|记住|所以|归根到底|最重要|takeaway|lesson|in short|"
                "bottom line|决定|最终|应该|turns out|tl;dr"),
            (5, r"\d+[%％]|从.+到|先.+再|比如|例如|结果|from .+ to |first.+then|for example"),
            (3, "反过来|然而|相反|却|但是|except |instead|however|^but "),
            (-10, "更多见|点击|详情|欢迎转发|点赞|关注我|下方链接|read more|follow me|link below|^#"),
        ):
            if _matches(pattern, line):
                score += points
        ranked.append((score, index))
    if not ranked:
        return None

    _, index = max(ranked, key=lambda item: item[0])
    result = lines[index]
    following = lines[index + 1] if index + 1 < len(lines) else ""
    forward = bool(following) and (
        result.endswith(("?", "？"))
        or _matches(r"^(但是|但|然而|相反|其实|结果|however |but |except |instead )", following)
    )
    needs_context = len(result) < 20 or _matches(
        r"^(所以|于是|这|因此|然而|但|结果|接下来|此外|为此|同时|[一二三四五六七八九十\d]+[天周年月]后|"
        r"then |this |it |but |however )",
        result,
    )
    if not forward and index > 0 and needs_context and meaningful(lines[index - 1]):
        pair = _join(lines[index - 1], result)
        if weight(pair) <= EXCERPT_LIMIT:
            return pair
    if (forward or len(result) < 15) and meaningful(following):
        pair = _join(result, following)
        if weight(pair) <= EXCERPT_LIMIT:
            return pair
    return result


def _paired_change(body: str, variant: int) -> str | None:
    hit = PAIRED_CHANGE.match(body)
    if not hit or _matches("但|并非|未必|然而|不代表|假设|如果|虚构|不确定|示例|更正|写错|其实|撤回", body):
        return None
    subject, change, metric, outcome = hit.groups()
    praise = (
        f"把{subject}的调整和{metric}的变化放在一起看，很直观。",
        f"喜欢这组对比，既讲了怎么改{subject}，也给出了{metric}。",
        f"用{metric}来观察{subject}的变化，这个思路很实用。",
    )[abs(variant) % 3]
    return f"{praise}\n\n{subject}{change}，{metric}{outcome}。"


PRAISE = (
    (r"[？?]", ("这个问题问得好，值得停下来想一想。", "喜欢这个提问的角度。", "这个问题值得拿出来单独聊聊。")),
    (r"从.{0,15}\d.{0,12}到.{0,12}\d|由.{1,30}(升|增|降|减|缩短)到|from .{0,12}\d.{0,18} to .{0,12}\d",
     ("放在一起对照，差别就很直观了。", "喜欢这个对照，一眼就能看出变化。", "这组对比很有参考价值。")),
    (r"先.{1,45}(再|然后)|第一步|步骤|first.{1,70}then|step 1",
     ("这里对先后顺序的讨论很有启发。", "喜欢这样一步步拆开讲，很好跟上。", "把顺序写清楚，思路就好理解了。")),
    (r"\d+ *[%％万亿秒分天月年次人倍个页]|\d+ (hours?|days?|minutes?|seconds?|people|times)\b",
     ("有了具体数字，这段话就好理解多了。", "这组数字很直观，值得细看。", "喜欢这样用数字把事情说具体。")),
    (r"例如|比如|举个例子|举例|for example|for instance",
     ("举的例子很贴切，读到这里就明白了。", "这个例子选得好。", "喜欢用这个例子把想法说透的方式。")),
    (r"因为.+所以|之所以|原因|because |the reason",
     ("喜欢这里对原因的解释。", "把背后的原因讲清楚了，很有启发。", "这个解释值得多读一遍。")),
    (r"开源|源代码|open.sourc",
     ("感谢分享开源进展，方便大家跟着探索。", "喜欢这种开放分享的方式。", "这条开源消息值得关注。")),
)


def warning(text: str) -> str | None:
    body = cleaned(text)
    return _safety_warning(body) or (None if _excerpt(body) else EXCERPT_WARNING)


def draft(handle: str, text: str, variant: int = 0) -> str:
    username = handle.strip("@＠ ")
    if not HANDLE.fullmatch(username):
        return ""
    prefix = f"@{username} "
    body = cleaned(text)
    passage = None if _safety_warning(body) else _excerpt(body)
    if not passage:
        return prefix
    concise = _paired_change(body, variant)
    if concise and weight(prefix + concise) <= POST_LIMIT:
        return prefix + concise
    options = next(
        (options for pattern, options in PRAISE if _matches(pattern, passage)),
        ("这句话说得很清楚，值得摘出来。", "喜欢这个角度，尤其是这一句。", "谢谢分享，读到这里很有启发。"),
    )
    choice = (abs(variant) + sum(body.encode("utf-8"))) % 3
    return f"{prefix}{options[choice]}\n\n「{passage}」"
