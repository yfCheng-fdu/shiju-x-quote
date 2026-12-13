import asyncio
from datetime import timedelta
from pathlib import Path
from tempfile import TemporaryDirectory

import httpx

from app import create_app
from editor import EditorService
from workspace import Disk, Entry, utc_now

CLIENT_HEADERS = {"X-Shiju-Client": "local"}


class MemoryCredential:
    def __init__(self):
        self.value = None

    def load(self):
        return self.value

    def save(self, value):
        self.value = value.strip()

    def delete(self):
        self.value = None


def request_client(app):
    return httpx.AsyncClient(transport=httpx.ASGITransport(app=app), base_url="http://127.0.0.1:8765", headers=CLIENT_HEADERS)


def test_browser_api_draft_account_settings_and_security(tmp_path):
    async def scenario():
        service = EditorService(Disk(tmp_path), MemoryCredential())
        app = create_app(service)
        async with app.router.lifespan_context(app), request_client(app) as browser:
            page = await browser.get("/")
            assert page.status_code == 200 and "粘贴原帖" in page.text
            assert "sha256-" in page.headers["Content-Security-Policy"]
            assert (await browser.get("/api/state", headers={"Host": "attacker.invalid"})).status_code == 400
            assert (await browser.post("/api/token", json={"token": "bad"},
                                       headers={"Origin": "https://attacker.invalid"})).status_code == 403
            assert (await browser.delete("/api/token", headers={"X-Shiju-Client": ""})).status_code == 403
            bad = await browser.post("/api/token", json={"token": "should-not-echo", "wrong": "private"})
            assert bad.status_code == 422 and "should-not-echo" not in bad.text

            before = (await browser.get("/api/state")).json()
            assert before["pending"] == 0 and len(before["entries"]) == 3
            payload = {"address": "https://x.com/writer/status/1234567890123456789",
                       "text": "我们把报名表从 12 项减到了 4 项，完成率从 42% 提高到 68%。"}
            entry = (await browser.post("/api/entries", json=payload)).json()
            assert entry["link"] == payload["address"] and entry["mayCopy"]
            assert (await browser.post("/api/entries", json=payload)).json()["id"] == entry["id"]
            route = "/api/entries/" + entry["id"]
            rewrote = (await browser.post(route + "/rewrite", json={})).json()
            assert rewrote["draft"] != entry["draft"] and rewrote["previous"] == entry["draft"]
            undone = (await browser.post(route + "/rewrite", json={"undo": True})).json()
            assert undone["draft"] == entry["draft"] and undone["previous"] is None
            assert (await browser.patch(route, json={"draft": "stale", "expectedDraft": "old"})).status_code == 409
            updated = (await browser.patch(route, json={"draft": "@writer 自定义评论", "expectedDraft": entry["draft"],
                                                       "archived": True})).json()
            assert updated["mode"] == "已编辑" and updated["archived"]
            assert (await browser.delete(route)).status_code == 204
            assert (await browser.delete(route)).status_code == 404

            added = (await browser.post("/api/accounts", json={"handles": "@author,https://x.com/Author @other"})).json()
            assert [row["handle"] for row in added["accounts"]] == ["author", "other"]
            assert (await browser.patch("/api/settings", json={"enabled": True})).status_code == 400
            assert (await browser.post("/api/token", json={"token": "mock-secret"})).status_code == 204
            result = (await browser.patch("/api/settings", json={"showDemos": False, "interval": 15})).json()
            assert result["hasToken"] and not result["entries"] and result["interval"] == 15
            assert "mock-secret" not in str(result) and "mock-secret" not in service.disk.file.read_text()
            assert (await browser.delete("/api/accounts/" + added["accounts"][0]["id"])).status_code == 200
            assert (await browser.delete("/api/token")).status_code == 204
            assert not (await browser.get("/api/state")).json()["hasToken"]

    asyncio.run(scenario())


def test_sync_advances_cursor_then_honors_rate_limit_and_expires(tmp_path):
    sent = []

    def transport(request):
        assert request.headers["authorization"] == "Bearer mock-secret"
        if request.url.path.endswith("/by/username/author"):
            return httpx.Response(200, json={"data": {"id": "100", "protected": False}})
        since = request.url.params.get("since_id")
        sent.append(since)
        if since:
            return httpx.Response(429, headers={"Retry-After": "42"})
        return httpx.Response(200, json={"data": [
            {"id": "9100000000000000123", "created_at": (utc_now() + timedelta(seconds=1)).isoformat(),
             "text": "我们把报名表从 12 项减到了 4 项，完成率从 42% 提高到 68%。"},
        ], "meta": {"result_count": 1}})

    async def scenario():
        service = EditorService(Disk(tmp_path), MemoryCredential(), x_transport=httpx.MockTransport(transport))
        await service.start()
        service.add_accounts("@author")
        await service.save_token("mock-secret")
        service.settings(enabled=True)
        await service.sync_task
        assert service.workspace.accounts[0].sinceID == "9100000000000000123"
        assert service.public()["pending"] == 1
        assert service.schedule_sync()
        await service.sync_task
        assert service.workspace.nextAllowed > utc_now()
        assert not service.schedule_sync()
        assert service.workspace.accounts[0].sinceID == "9100000000000000123"
        assert sent == [None, "9100000000000000123"]
        state = service._copy()
        feed = next(item for item in state.entries if item.origin == "feed")
        feed.received = utc_now() - timedelta(hours=25)
        feed.archived = True
        state.entries.append(Entry.make("pasted", "sample", None, "一条手动粘贴的帖子",
                                        received=feed.received))
        service._save(state)
        await service.tick()
        assert all(item.origin != "feed" for item in service.workspace.entries)
        assert any(item.origin == "pasted" for item in service.workspace.entries)
        await service.stop()
    asyncio.run(scenario())


def test_model_result_preserves_manual_draft_and_does_not_receive_sensitive_post(tmp_path):
    class Writer:
        def __init__(self):
            self.started = asyncio.Event()
            self.release = asyncio.Event()

        async def draft(self, model, author, text, version):
            assert model == "qwen3:4b" and author == "sample" and version == 0
            assert "注册" in text
            self.started.set()
            await self.release.wait()
            return "这个结果没有覆盖手写草稿。"

    async def scenario():
        writer = Writer()
        service = EditorService(Disk(tmp_path), MemoryCredential(), model_writer=writer)
        await service.start()
        service.settings(local_model="qwen3:4b")
        report = service.add_entry("sample", "把注册步骤简化后，注册时间从 60 秒缩短到 25 秒。")
        await writer.started.wait()
        sensitive = service.add_entry("sample", "我的父亲昨晚去世了。")
        assert sensitive.warning and sensitive.id not in service.generating
        service.patch_entry(report.id, draft="@sample 手写草稿", expected=report.draft)
        writer.release.set()
        await service.model_task
        assert service._entry(service.workspace, report.id).draft == "@sample 手写草稿"
        assert not service.generating
        await service.stop()
    asyncio.run(scenario())


def test_invalid_disk_is_read_only():
    with TemporaryDirectory() as folder:
        disk = Disk(Path(folder))
        disk.file.write_text("corrupted", encoding="utf-8")

        async def scenario():
            service = EditorService(disk, MemoryCredential())
            app = create_app(service)
            async with app.router.lifespan_context(app), request_client(app) as browser:
                assert (await browser.get("/api/state")).json()["saveProblem"]
                assert (await browser.post("/api/entries", json={"address": "sample", "text": "test"})).status_code == 503

        asyncio.run(scenario())
        assert disk.file.read_text() == "corrupted"
