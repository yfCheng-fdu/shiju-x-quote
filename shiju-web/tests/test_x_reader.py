import asyncio
from datetime import datetime, timezone

import httpx
import pytest

from x_reader import XReadError, XReader

START = datetime(2025, 1, 1, tzinfo=timezone.utc)


def post(number, text="原帖", time="2025-01-01T00:00:00Z", **extra):
    return {"id": str(number), "text": text, "created_at": time, **extra}


def run(handler, operation):
    def transport(request):
        assert request.url.host == "api.x.com" and request.url.scheme == "https" and request.method == "GET"
        assert request.headers["Authorization"] == "Bearer mock-secret"
        assert "mock-secret" not in str(request.url)
        return handler(request)

    async def execute():
        async with httpx.AsyncClient(transport=httpx.MockTransport(transport)) as client:
            return await operation(XReader(" mock-secret\n", client))

    return asyncio.run(execute())


def test_resolve_and_paginate_filter_and_deduplicate_public_posts():
    def handle(request):
        q = request.url.params
        if request.url.path.endswith("/by/username/Example"):
            assert q["user.fields"] == "protected"
            return httpx.Response(200, json={"data": {"id": "100", "protected": False}})
        assert request.url.path == "/2/users/100/tweets"
        assert q["exclude"] == "replies,retweets" and q["max_results"] == "100"
        assert "note_tweet" in q["tweet.fields"]
        if q.get("since_id"):
            assert q["since_id"] == "9" and "start_time" not in q
            return httpx.Response(200, json={
                "includes": {"users": [{"id": "100", "username": "NewName", "protected": False}]},
                "data": [post(10, "新帖"), post(9, "重复")], "meta": {"result_count": 2},
            })
        assert q["start_time"] == "2025-01-01T00:00:00Z"
        if q.get("pagination_token"):
            assert q["pagination_token"] == "page2"
            return httpx.Response(200, json={"data": [post(9), post(8, "旧帖", "2024-12-31T23:59:59Z")],
                                             "meta": {"result_count": 2}})
        return httpx.Response(200, json={
            "data": [post(12, "略", "2025-01-01T00:00:02.420Z", possibly_sensitive=True,
                          note_tweet={"text": "完整长文"}, referenced_tweets=[{"type": "quoted"}]),
                     post(11, referenced_tweets=[{"type": "replied_to"}]),
                     post(10, referenced_tweets=[{"type": "retweeted"}]), post(9)],
            "meta": {"result_count": 4, "next_token": "page2"},
        })

    async def operation(reader):
        uid = await reader.resolve(" @Example ")
        assert uid == "100"
        page = await reader.posts(uid, None, START)
        assert [item.id for item in page] == ["9", "12"]
        assert page[-1].text == "完整长文" and page[-1].sensitive
        following = await reader.posts(uid, "9", datetime.now(timezone.utc))
        assert [item.id for item in following] == ["10"] and following[0].current_handle == "NewName"
        with pytest.raises(XReadError):
            await reader.resolve("a/b")
        with pytest.raises(XReadError):
            await reader.posts(uid, "-1", START)

    run(handle, operation)


@pytest.mark.parametrize("legacy", [httpx.Response(400), httpx.Response(200, json={"data": [{"id": "1", "text": "原帖"}]})])
def test_legacy_field_fallback_even_when_ignored(legacy):
    def handle(request):
        if "tweet.fields" in request.url.params:
            return legacy
        assert "note_post" in request.url.params["post.fields"]
        return httpx.Response(200, json={"data": [post(100, "略", note_post={"text": "长文"})]})
    assert run(handle, lambda reader: reader.posts("100", None, START))[0].text == "长文"


def test_empty_result():
    assert run(lambda r: httpx.Response(200, json={"meta": {"result_count": 0}}),
               lambda reader: reader.posts("100", None, START)) == []


@pytest.mark.parametrize("status", [401, 402, 403, 404, 429, 503, 307])
def test_errors_and_rate_limit_hide_bearer_token(status):
    with pytest.raises(XReadError) as error:
        run(lambda r: httpx.Response(status, json={"detail": "mock-secret"}, headers={
            "Retry-After": "42", "location": "https://example.org/redirect",
        }), lambda reader: reader.resolve("Example"))
    assert "mock-secret" not in str(error.value)
    assert error.value.retry_after == (42 if status == 429 else None)


def test_json_rate_limit_fallback():
    with pytest.raises(XReadError) as error:
        run(lambda r: httpx.Response(429, json={"retry_after": 51}), lambda reader: reader.resolve("Example"))
    assert error.value.retry_after == 51


@pytest.mark.parametrize("payload", [{"data": {"id": "1", "protected": True}}, {"errors": [{"title": "Not Found"}]}])
def test_only_public_users(payload):
    with pytest.raises(XReadError):
        run(lambda r: httpx.Response(200, json=payload), lambda reader: reader.resolve("Example"))


@pytest.mark.parametrize("payload", [
    {}, None, {"data": [{"id": "5", "text": "缺少时间"}]}, {"data": [], "errors": [{"type": "example"}]},
    {"meta": {"next_token": "repeat", "result_count": 0}}, {"data": [post(1)], "meta": {"result_count": 2}},
])
def test_incomplete_pages_abort_whole_batch(payload):
    with pytest.raises(XReadError):
        run(lambda r: httpx.Response(200, json=payload), lambda reader: reader.posts("100", None, START))


def test_reject_more_than_five_pages():
    def handle(request):
        page = int(request.url.params.get("pagination_token", "0"))
        assert page < 5
        return httpx.Response(200, json={"meta": {"result_count": 0, "next_token": str(page + 1)}})
    with pytest.raises(XReadError, match="5 页"):
        run(handle, lambda reader: reader.posts("100", None, START))
