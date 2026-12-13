"""Models and storage shared with the native app's JSON format."""

from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
import json
import math
import os
from pathlib import Path
import re
from tempfile import NamedTemporaryFile
from typing import Annotated, Literal, TYPE_CHECKING
from urllib.parse import urlsplit
from uuid import UUID, uuid4

import keyring
from keyring.errors import PasswordDeleteError
from platformdirs import user_data_path
from pydantic import AwareDatetime, BaseModel, BeforeValidator, Field

import local_writer

if TYPE_CHECKING:
    from x_reader import XPost

SWIFT_EPOCH = datetime(2001, 1, 1, tzinfo=timezone.utc)
POLL_INTERVALS = (1, 5, 15, 30, 60)
SERVICE_NAME = "ShijuQuote"
TOKEN_KEY = "x_bearer_token"


class Issue(Exception):
    def __init__(self, message: str, status: int = 400):
        super().__init__(message)
        self.status = status


def utc_now() -> datetime:
    return datetime.now(timezone.utc)


def _read_date(value):
    if isinstance(value, (int, float)) and not isinstance(value, bool):
        if not math.isfinite(value):
            raise ValueError("Invalid date")
        try:
            return SWIFT_EPOCH + timedelta(seconds=value)
        except OverflowError as exc:
            raise ValueError("Date outside supported range") from exc
    return value


Date = Annotated[AwareDatetime, BeforeValidator(_read_date)]
Handle = Annotated[str, Field(pattern=r"^[A-Za-z0-9_]{1,15}$")]
PostID = Annotated[str, Field(pattern=r"^[1-9][0-9]{0,19}$")]


class PostAddress(BaseModel):
    handle: Handle
    postID: PostID | None = None

    @classmethod
    def parse(cls, value: str) -> "PostAddress | None":
        raw = value.strip()
        handle = raw[1:] if raw.startswith(("@", "＠")) else raw
        post_id = None
        if "/" in raw:
            try:
                url = urlsplit(raw if "://" in raw else "https://" + raw)
                hosts = {"x.com", "www.x.com", "twitter.com", "www.twitter.com", "mobile.twitter.com", "mobile.x.com"}
                if url.scheme != "https" or url.hostname not in hosts or url.port is not None or url.username is not None:
                    return None
            except ValueError:
                return None
            parts = [item for item in url.path.split("/") if item]
            if not parts:
                return None
            handle = parts[0]
            if len(parts) > 1:
                if len(parts) < 3 or parts[1] not in ("status", "statuses") or not re.fullmatch(r"[1-9][0-9]{0,19}", parts[2]):
                    return None
                post_id = parts[2]
        reserved = {"i", "home", "settings", "messages", "explore", "search", "notifications", "intent", "compose", "share"}
        if not local_writer.HANDLE.fullmatch(handle) or handle.lower() in reserved:
            return None
        return cls(handle=handle, postID=post_id)


class SourceAccount(BaseModel):
    id: UUID = Field(default_factory=uuid4)
    handle: Handle
    userID: str | None = None
    sinceID: str | None = None
    start: Date | None = None
    checked: Date | None = None
    error: str | None = None


class Entry(BaseModel):
    id: UUID = Field(default_factory=uuid4)
    origin: Literal["demo", "pasted", "feed"]
    handle: Handle
    postID: PostID | None = None
    text: str
    created: Date = Field(default_factory=utc_now)
    received: Date = Field(default_factory=utc_now)
    draft: str
    warning: str | None = None
    excerptOnlyProblem: bool = False
    archived: bool = False
    version: int = 0
    mode: str = "本地提炼"
    previous: str | None = None

    @property
    def link(self) -> str | None:
        if self.origin != "demo" and self.postID:
            return f"https://x.com/{self.handle}/status/{self.postID}"
        return None

    @property
    def may_copy(self) -> bool:
        cleaned = self.draft.strip()
        return bool(cleaned and cleaned != f"@{self.handle}" and local_writer.weight(cleaned) <= local_writer.POST_LIMIT)

    def public(self) -> dict:
        return self.model_dump(mode="json") | {
            "link": self.link,
            "mayCopy": self.may_copy,
            "weight": local_writer.weight(self.draft),
        }

    @classmethod
    def make(cls, origin, handle, post_id, text, *, created=None, received=None, sensitive=False):
        warning = (
            "X 将此帖标为敏感内容。请先核对原帖，再自行撰写。"
            if sensitive else local_writer.warning(text)
        )
        now = utc_now()
        return cls(
            origin=origin, handle=handle, postID=post_id, text=text,
            created=created or now, received=received or now,
            draft=f"@{handle} " if warning else local_writer.draft(handle, text),
            warning=warning, excerptOnlyProblem=warning == local_writer.EXCERPT_WARNING,
            mode="手动撰写" if warning else "本地提炼",
        )

    @classmethod
    def demos(cls) -> list["Entry"]:
        data = (
            ("fieldnotes_lab", "做新手引导时，我们把 6 页功能介绍换成了一个小任务。用户打开应用，先亲手做出一张自己的卡片，再决定是否注册。\n\n两周后，首次完成创作的比例从 32% 提到了 51%。",
             "把改版前后的数据摆在一起，特别有说服力。\n\n用一次动手做卡片，替代 6 页功能介绍，注册也放到体验之后。两周内，新用户首次完成创作的比例从 32% 升到了 51%。"),
            ("slow_city_log", "沿着同一条街走了三次，清晨、午后、傍晚各一次。早上摊贩借树荫摆摊，午后孩子们坐在树下吃冰，傍晚邻居搬着凳子来聊天。画街道地图时，我决定把树荫也标出来。",
             "同一条街走三次，这个观察角度真好。\n\n树荫下的人从早到晚换了几拨，摆摊、吃冰、聊天，各有各的用处。作者决定把树荫也画进街道地图。"),
            ("tinybuild_log", "We replaced a weekly status meeting with a shared page. Every Friday we write down what changed, what is blocked, and one decision we need. We still meet if there is something to decide.",
             "保留开会的条件，这个细节很实用。\n\n团队把每周例会改成一页共享记录，周五写下进展、卡点和需要拍板的事。有决定要做时，再约到一起聊。"),
        )
        now = utc_now()
        return [
            cls(origin="demo", handle=handle, text=text, draft=f"@{handle} {draft}",
                created=now - timedelta(minutes=minutes), received=now, mode="示例文案")
            for (handle, text, draft), minutes in zip(data, (8, 36, 93))
        ]


class Workspace(BaseModel):
    accounts: list[SourceAccount] = Field(default_factory=list)
    entries: list[Entry] = Field(default_factory=Entry.demos)
    interval: Literal[1, 5, 15, 30, 60] = 5
    enabled: bool = False
    localModel: str = ""
    nextAllowed: Date | None = None

    def expire(self, now: datetime) -> bool:
        cutoff = now - timedelta(hours=24)
        live = [entry for entry in self.entries if entry.origin != "feed" or entry.received > cutoff]
        if len(live) == len(self.entries):
            return False
        self.entries = live
        return True

    def ingest(self, posts: list["XPost"], account: SourceAccount, now: datetime) -> list[UUID]:
        added = []
        newest = int(account.sinceID or "0")
        seen = {entry.postID for entry in self.entries}
        for post in sorted(posts, key=lambda item: int(item.id)):
            number = int(post.id)
            if number <= newest:
                continue
            newest = number
            if account.start is not None and post.created_at < account.start:
                continue
            if post.current_handle:
                account.handle = post.current_handle
            if post.id in seen:
                continue
            seen.add(post.id)
            entry = Entry.make("feed", account.handle, post.id, post.text,
                               created=post.created_at, received=now, sensitive=post.sensitive)
            self.entries.insert(0, entry)
            added.append(entry.id)
        if newest:
            account.sinceID = str(newest)
        account.checked = now
        account.error = None
        return added


def _encode_swift(value):
    if isinstance(value, datetime):
        return (value - SWIFT_EPOCH).total_seconds()
    if isinstance(value, UUID):
        return str(value)
    raise TypeError(f"Unsupported type: {type(value).__name__}")


@dataclass
class Disk:
    folder: Path
    _original: bytes | None = None

    @classmethod
    def default(cls):
        data_dir = os.environ.get("SHIJU_DATA_DIR")
        return cls(Path(data_dir).expanduser() if data_dir else user_data_path("ShijuQuote", roaming=True))

    @property
    def file(self) -> Path:
        return self.folder / "workspace.json"

    def _read(self) -> bytes | None:
        try:
            return self.file.read_bytes()
        except FileNotFoundError:
            return None

    def load(self) -> Workspace:
        self._original = self._read()
        return Workspace.model_validate_json(self._original) if self._original is not None else Workspace()

    def save(self, state: Workspace) -> None:
        if self._read() != self._original:
            raise Issue("工作区文件已被其它进程修改。请关闭其它拾句实例，再重启网页版。", 409)
        data = json.dumps(state.model_dump(exclude_none=True), ensure_ascii=False, default=_encode_swift,
                          indent=2, allow_nan=False).encode("utf-8")
        self.folder.mkdir(mode=0o700, parents=True, exist_ok=True)
        temporary = None
        try:
            with NamedTemporaryFile(dir=self.folder, prefix=".workspace-", suffix=".tmp", delete=False) as file:
                temporary = Path(file.name)
                file.write(data)
                file.flush()
                os.fsync(file.fileno())
            os.replace(temporary, self.file)
            self._original = data
        finally:
            if temporary is not None:
                temporary.unlink(missing_ok=True)


class Credential:
    def load(self) -> str | None:
        try:
            return keyring.get_password(SERVICE_NAME, TOKEN_KEY)
        except Exception as exc:
            raise Issue("无法访问系统凭据库，请检查钥匙串或密钥环。", 503) from exc

    def save(self, value: str) -> None:
        token = value.strip()
        if not token or not re.fullmatch(r"[\x21-\x7e]+", token):
            raise Issue("请只粘贴 Bearer Token 本身。")
        try:
            keyring.set_password(SERVICE_NAME, TOKEN_KEY, token)
        except Exception as exc:
            raise Issue("无法存入系统凭据库，请检查钥匙串或密钥环。", 503) from exc

    def delete(self) -> None:
        try:
            if keyring.get_password(SERVICE_NAME, TOKEN_KEY) is not None:
                keyring.delete_password(SERVICE_NAME, TOKEN_KEY)
        except PasswordDeleteError as exc:
            raise Issue("无法移除已保存的凭据，请检查系统凭据库。", 503) from exc
        except Exception as exc:
            raise Issue("无法访问系统凭据库，请检查钥匙串或密钥环。", 503) from exc
