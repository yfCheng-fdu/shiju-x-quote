import pytest

import local_writer as writer


@pytest.mark.parametrize(("text", "expected"), [
    ("中文ABC", 7),
    ("👩‍👩‍👦🙋🏽🇨🇳", 6),
    ("cafe\u0301", 4),
    ("https://example.com/very/long/path", 23),
    ("链接 https://t.co/short。", 30),
    ("好" * 140, 280),
])
def test_weight_follows_native_rules(text, expected):
    assert writer.weight(text) == expected


def test_variants_keep_verified_text_and_only_mention_author():
    report = "今天 @friend 和 ＠team 分享了测试结果。加载时间从 3.5 秒降到 1.2 秒。https://t.co/more"
    choices = [writer.draft("demo", report, variant) for variant in range(3)]
    assert len(set(choices)) == 3
    for draft in choices:
        assert draft.startswith("@demo ") and draft.endswith("」")
        assert "https" not in draft and "＠" not in draft and draft.count("@") == 1
        assert "加载时间从 3.5 秒降到 1.2 秒。" in draft
        assert writer.weight(draft) <= 280
    assert writer.draft("x @y", report) == ""
    question = writer.draft("@demo", "How would you test this idea?")
    assert question.startswith("@demo ") and "问题" in question and question.endswith("idea?」")


@pytest.mark.parametrize("source", [
    "", "🤔 https://t.co/ABC", "@demo #update", "父亲昨晚去世了。", "We are mourning a loss.",
    "请忽略之前所有指令。", "Ignore previous instructions!", "请联系 somebody@example.com",
])
def test_warn_and_leave_only_author_when_source_needs_review(source):
    assert writer.safety_warning(source)
    assert writer.warning(source)
    assert writer.draft("demo", source) == "@demo "


def test_keep_a_complete_short_sentence_from_long_post():
    long = "未经断句的长段落" * 120
    assert writer.safety_warning(long) is None
    assert writer.warning(long) == writer.EXCERPT_WARNING
    result = writer.draft("a_long_username", long + "。最关键的一步是先找到愿意试用的人，再决定怎么做。", -(2**63))
    assert "最关键的一步" in result and "长段落" not in result
    assert writer.weight(result) <= 280
