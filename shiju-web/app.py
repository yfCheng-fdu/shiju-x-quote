"""Serve the local API and the browser UI."""

import asyncio
import base64
from contextlib import asynccontextmanager, suppress
from hashlib import sha256
from pathlib import Path
from typing import Literal
from uuid import UUID

from fastapi import FastAPI, Request, Response
from fastapi.exceptions import RequestValidationError
from fastapi.responses import HTMLResponse, JSONResponse
from pydantic import BaseModel, ConfigDict, Field, SecretStr
from starlette.middleware.trustedhost import TrustedHostMiddleware

from editor import EditorService
from model_writer import ModelError
from workspace import Credential, Disk, Issue


class Form(BaseModel):
    model_config = ConfigDict(extra="forbid")


class PasteForm(Form):
    address: str = Field(min_length=1, max_length=2048)
    text: str = Field(min_length=1, max_length=30000)


class EditForm(Form):
    draft: str | None = Field(default=None, max_length=30000)
    archived: bool | None = None
    expectedDraft: str | None = Field(default=None, max_length=30000)


class RewriteForm(Form):
    undo: bool = False


class AccountForm(Form):
    handles: str = Field(min_length=1, max_length=4096)


class TokenForm(Form):
    token: SecretStr = Field(min_length=1, max_length=4096)


class SettingsForm(Form):
    enabled: bool | None = None
    interval: Literal[1, 5, 15, 30, 60] | None = None
    localModel: str | None = Field(default=None, max_length=200)
    showDemos: bool | None = None


def create_app(service: EditorService | None = None) -> FastAPI:
    service = service or EditorService(Disk.default(), Credential())

    @asynccontextmanager
    async def lifespan(_app):
        await service.start()
        task = asyncio.create_task(service.scheduler())
        try:
            yield
        finally:
            task.cancel()
            with suppress(asyncio.CancelledError):
                await task
            await service.stop()

    app = FastAPI(lifespan=lifespan, docs_url=None, redoc_url=None, openapi_url=None)
    app.add_middleware(TrustedHostMiddleware, allowed_hosts=["127.0.0.1", "localhost"])

    @app.middleware("http")
    async def protect_local_requests(request: Request, call_next):
        if request.url.path.startswith("/api/"):
            origin = request.headers.get("origin")
            same_site = request.headers.get("sec-fetch-site")
            if (origin is not None and origin != f"http://{request.headers.get('host')}"
                    or same_site == "cross-site"):
                return JSONResponse({"detail": "请在拾句本地页面中访问。"}, status_code=403)
            if request.method not in {"GET", "HEAD"} and request.headers.get("x-shiju-client") != "local":
                return JSONResponse({"detail": "缺少拾句本地客户端请求头。"}, status_code=403)
        response = await call_next(request)
        response.headers["X-Content-Type-Options"] = "nosniff"
        response.headers["X-Frame-Options"] = "DENY"
        response.headers["Referrer-Policy"] = "no-referrer"
        response.headers["Cache-Control"] = "no-store"
        return response

    @app.exception_handler(Issue)
    async def service_error(_request, exc: Issue):
        return JSONResponse({"detail": str(exc)}, status_code=exc.status)

    @app.exception_handler(ModelError)
    async def model_error(_request, exc: ModelError):
        return JSONResponse({"detail": str(exc)}, status_code=502)

    @app.exception_handler(RequestValidationError)
    async def input_error(_request, _exc):
        # Do not echo validation input. A malformed credential must not appear in a response.
        return JSONResponse({"detail": "输入格式或长度不符合要求。"}, status_code=422)

    @app.get("/", response_class=HTMLResponse)
    async def index():
        html = (Path(__file__).parent / "static" / "index.html").read_text(encoding="utf-8")
        script = html.split("<script>", 1)[1].split("</script>", 1)[0]
        # The browser normalizes CRLF to LF before hashing the inline script.
        digest = base64.b64encode(sha256(script.encode()).digest()).decode()
        headers = {
            "Content-Security-Policy": (
                f"default-src 'none'; script-src 'sha256-{digest}'; style-src 'unsafe-inline'; "
                "connect-src 'self'; img-src data:; frame-ancestors 'none'; base-uri 'none'; form-action 'self'"
            )
        }
        return HTMLResponse(html, headers=headers)

    @app.get("/api/state")
    async def get_state():
        return service.public()

    @app.post("/api/entries", status_code=201)
    async def add_entry(payload: PasteForm):
        return service.add_entry(payload.address, payload.text).public()

    @app.patch("/api/entries/{entry_id}")
    async def edit_entry(entry_id: UUID, payload: EditForm):
        return service.patch_entry(entry_id, draft=payload.draft, archived=payload.archived,
                                   expected=payload.expectedDraft).public()

    @app.delete("/api/entries/{entry_id}", status_code=204)
    async def delete_entry(entry_id: UUID):
        service.delete_entry(entry_id)
        return Response(status_code=204)

    @app.post("/api/entries/{entry_id}/rewrite")
    async def rewrite_entry(entry_id: UUID, payload: RewriteForm):
        return service.rewrite(entry_id, undo=payload.undo).public()

    @app.post("/api/accounts", status_code=201)
    async def add_accounts(payload: AccountForm):
        service.add_accounts(payload.handles)
        return service.public()

    @app.delete("/api/accounts/{account_id}")
    async def remove_account(account_id: UUID):
        service.remove_account(account_id)
        return service.public()

    @app.patch("/api/settings")
    async def settings(payload: SettingsForm):
        service.settings(enabled=payload.enabled, interval=payload.interval,
                         local_model=payload.localModel, show_demos=payload.showDemos)
        return service.public()

    @app.post("/api/token", status_code=204)
    async def save_token(payload: TokenForm):
        await service.save_token(payload.token.get_secret_value())
        return Response(status_code=204)

    @app.delete("/api/token", status_code=204)
    async def erase_token():
        await service.erase_token()
        return Response(status_code=204)

    @app.get("/api/ollama/models")
    async def ollama_models():
        return {"models": await service.model_writer.models()}

    @app.post("/api/sync", status_code=202)
    async def sync():
        if not service.schedule_sync():
            state = service.public()
            if not state["enabled"]:
                raise Issue("请先开启自动检查。", 409)
            if state["syncing"]:
                raise Issue("正在检查新帖。", 409)
            raise Issue("X API 已限流，请在等待时间结束后重试。", 429)
        return service.public()

    return app


app = create_app()
