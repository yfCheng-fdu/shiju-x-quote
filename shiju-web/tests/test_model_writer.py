import asyncio
import json

import httpx
import pytest

from local_writer import weight
from model_writer import ModelError, ModelWriter, checked_draft

SOURCE = "把注册步骤简化后，注册时间从 60 秒缩短到 25 秒。"
PRAISE = "把注册耗时放在一起对照，变化很直观。"
SUMMARY = "简化注册流程后，注册时间从 60 秒缩短到 25 秒。"
VALID = json.dumps(dict(evidence="注册时间", praise=PRAISE, summary=SUMMARY), ensure_ascii=False)


def client(handler):
    def on_request(request):
        assert request.url.scheme == "http" and request.url.host == "127.0.0.1" and request.url.port == 11434
        assert not request.url.query and "Authorization" not in request.headers
        return handler(request)
    return ModelWriter(httpx.MockTransport(on_request))


def test_local_model_discovery_and_structured_output():
    def handle(request):
        if request.url.path == "/api/tags":
            assert request.method == "GET"
            return httpx.Response(200, json={"models": [
                {"name": "qwen3:4b"}, {"name": "qwen3:4b"}, {"model": "gemma3:4b"},
                {"name": "sneaky", "remote_model": "qwen3"},
                {"name": "sneaky2", "remote_host": "https://example.org"},
                {"name": "qwen3:CLOUD"}, {"name": "embed", "capabilities": ["embedding"]},
            ]})
        assert request.method == "POST"
        body = json.loads(request.content)
        if request.url.path == "/api/show":
            assert body == {"model": "qwen3:4b"}
            return httpx.Response(200, json={"model_info": {"general.architecture": "qwen3"}})
        assert request.url.path == "/api/chat"
        assert body["model"] == "qwen3:4b" and body["stream"] is False and "tools" not in body
        assert body["format"]["required"] == ["evidence", "praise", "summary"]
        assert len(body["messages"]) == 2 and body["messages"][0]["role"] == "system"
        assert body["messages"][1] == {"role": "user", "content": SOURCE}
        assert b"Sample" not in request.content
        return httpx.Response(200, json={"done": True, "done_reason": "stop",
                                       "message": {"role": "assistant", "content": VALID}})

    model = client(handle)
    assert asyncio.run(model.models()) == ["gemma3:4b", "qwen3:4b"]
    draft = asyncio.run(model.draft("qwen3:4b", "Sample", SOURCE, -(2**63)))
    assert draft == f"@Sample {PRAISE}\n{SUMMARY}" and weight(draft) <= 280


@pytest.mark.parametrize("field", ["remote_model", "remote_host"])
def test_cloud_aliases_do_not_receive_post_text(field):
    def handle(request):
        assert request.url.path == "/api/show"
        return httpx.Response(200, json={field: "remote", "model_info": {"arch": "qwen"}})
    with pytest.raises(ModelError, match="未发送正文"):
        asyncio.run(client(handle).draft("alias", "Sample", SOURCE, 1))


def test_reject_explicit_cloud_name_and_redirects():
    def unexpected(_request):
        pytest.fail("Cloud model initiated a request")
    with pytest.raises(ModelError):
        asyncio.run(client(unexpected).draft("qwen:cloud", "Sample", SOURCE, 1))
    model = client(lambda request: httpx.Response(307, headers={"location": "https://example.com"}))
    with pytest.raises(ModelError):
        asyncio.run(model.models())


@pytest.mark.parametrize("invalid", [
    "", "{}", VALID.replace("注册时间", "原文没有"), VALID.replace("25", "2"), VALID.replace("25", "25%"),
    VALID.replace("25", "三百"), VALID.replace(PRAISE, "對照前後的資料，改變很明顯。"),
    VALID.replace(PRAISE, "English sentence only."),
] + [VALID.replace(SUMMARY, SUMMARY + suffix) for suffix in [
    "@spam", "＠spam", "https://example.com", "t.co/abcdef", "\u202e", "超" * 130,
]])
def test_draft_safety_validation(invalid):
    with pytest.raises(ModelError):
        checked_draft(invalid, "Sample", SOURCE)
