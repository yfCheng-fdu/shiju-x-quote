"""Read public timelines through X API v2 without posting or following redirects."""

from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
from email.utils import parsedate_to_datetime
import math
import re

import httpx
from pydantic import BaseModel, ValidationError

from local_writer import HANDLE
from workspace import utc_now


class XReadError(Exception):
    def __init__(self, message: str, retry_after: float | None = None):
        super().__init__(message)
        self.retry_after = retry_after


class _LegacyFieldsRejected(Exception):
    pass


@dataclass(frozen=True)
class XPost:
    id: str
    text: str
    created_at: datetime
    sensitive: bool = False
    current_handle: str | None = None


class _User(BaseModel):
    id: str
    protected: bool | None = None
    username: str | None = None


class _Lookup(BaseModel):
    data: _User | None = None
    errors: list[dict] | None = None


class _Text(BaseModel):
    text: str | None = None


class _Reference(BaseModel):
    type: str


class _Entry(BaseModel):
    id: str
    text: str
    created_at: str | None = None
    possibly_sensitive: bool | None = None
    note_tweet: _Text | None = None
    note_post: _Text | None = None
    referenced_tweets: list[_Reference] | None = None
    referenced_posts: list[_Reference] | None = None


class _Meta(BaseModel):
    next_token: str | None = None
    result_count: int | None = None


class _Includes(BaseModel):
    users: list[_User] | None = None


class _Page(BaseModel):
    data: list[_Entry] | None = None
    meta: _Meta | None = None
    includes: _Includes | None = None
    errors: list[dict] | None = None


def _valid_id(value: str) -> bool:
    return re.fullmatch(r"[1-9][0-9]{0,18}", value) is not None


def _rate_delay(response: httpx.Response) -> float:
    def number(value):
        try:
            return float(value)
        except (TypeError, ValueError, OverflowError):
            return None

    retry_header = response.headers.get("Retry-After")
    delay = number(retry_header)
    now = utc_now()
    if delay is None and retry_header:
        try:
            delay = (parsedate_to_datetime(retry_header) - now).total_seconds()
        except (TypeError, ValueError, OverflowError):
            pass
    if delay is None:
        try:
            data = response.json()
            delay = number(data.get("retry_after")) if isinstance(data, dict) else None
        except ValueError:
            pass
    if delay is None:
        reset = number(response.headers.get("x-rate-limit-reset"))
        if reset is not None:
            delay = reset - now.timestamp()
    # A nonsensical delay must not overflow a persisted timestamp.
    if delay is None or not math.isfinite(delay):
        return 900
    return min(max(1, math.ceil(delay)), 86400 * 365)


class XReader:
    BASE_URL = "https://api.x.com"
    LIMIT = 5

    def __init__(self, token: str, client: httpx.AsyncClient):
        self.token = token.strip()
        self.client = client

    async def _get(self, path: str, params: dict[str, str], model):
        if not re.fullmatch(r"[\x21-\x7e]+", self.token):
            raise XReadError("请检查 X Bearer Token，粘贴时请去掉空格和换行。")
        try:
            response = await self.client.get(
                self.BASE_URL + path, params=params, headers={"Authorization": f"Bearer {self.token}"},
                follow_redirects=False, timeout=20,
            )
        except httpx.RequestError as exc:
            raise XReadError("无法连接 X，请检查网络后重试。") from exc
        status = response.status_code
        if status == 200:
            try:
                return model.model_validate_json(response.content)
            except ValidationError as exc:
                raise XReadError("无法识别 X 返回的数据，已保留原进度。") from exc
        if status == 400 and "tweet.fields" in params:
            raise _LegacyFieldsRejected()
        if status == 429:
            raise XReadError("X API 已限流，请稍后再试。", retry_after=_rate_delay(response))
        messages = {
            400: "X 拒绝了查询参数，请检查用户名、同步时间和 API 设置。",
            401: "X 授权失败，请检查 Bearer Token 是否有效。",
            402: "X API 余额或用量额度不足，请查看开发者控制台。",
            403: "X 拒绝访问，请检查应用读取权限及账号是否公开。",
            404: "找不到 X 账号，请核对用户名。",
        }
        raise XReadError(messages.get(status, f"X 请求失败（HTTP {status}），请稍后重试。"))

    async def resolve(self, handle: str) -> str:
        name = handle.strip().removeprefix("@")
        if not HANDLE.fullmatch(name):
            raise XReadError("请填写有效的 X 用户名，只能包含英文字母、数字和下划线。")
        result = await self._get(f"/2/users/by/username/{name}", {"user.fields": "protected"}, _Lookup)
        if not result.data or not _valid_id(result.data.id) or result.errors:
            raise XReadError("找不到这个 X 账号，或账号暂时不可访问。请核对用户名。")
        if result.data.protected:
            raise XReadError("这个账号已设为私密，只支持读取公开帖子。")
        return result.data.id

    async def posts(self, user_id: str, since_id: str | None, start: datetime) -> list[XPost]:
        if not _valid_id(user_id) or (since_id is not None and not _valid_id(since_id)):
            raise XReadError("账号或帖子 ID 无效。")
        params = {
            "exclude": "replies,retweets",
            "max_results": "100",
            "expansions": "author_id",
            "user.fields": "username,protected",
        }
        if since_id is not None:
            params["since_id"] = since_id
        else:
            from_time = min(start, utc_now() - timedelta(seconds=15))
            params["start_time"] = from_time.astimezone(timezone.utc).isoformat(timespec="seconds").replace("+00:00", "Z")

        path = f"/2/users/{user_id}/tweets"
        found: dict[int, XPost] = {}
        tokens: set[str] = set()
        next_token = None
        use_post_fields = False
        for _ in range(self.LIMIT):
            query = params.copy()
            if next_token is not None:
                query["pagination_token"] = next_token
            legacy = {"tweet.fields": "created_at,possibly_sensitive,note_tweet,referenced_tweets"}
            current = {"post.fields": "created_at,possibly_sensitive,note_post"}
            try:
                page = await self._get(path, query | (current if use_post_fields else legacy), _Page)
                if not use_post_fields and not page.errors and page.data and all(item.created_at is None for item in page.data):
                    raise _LegacyFieldsRejected()
            except _LegacyFieldsRejected:
                use_post_fields = True
                page = await self._get(path, query | current, _Page)

            if page.errors:
                raise XReadError("X 只返回了部分内容，已保留原进度，请稍后重试。")
            users = (page.includes.users or []) if page.includes else []
            author = next((item for item in users if item.id == user_id), None)
            if author and author.protected:
                raise XReadError("作者已将账号设为私密，未收取新帖。")
            handle = author.username if author and author.username and HANDLE.fullmatch(author.username) else None
            entries = page.data or []
            count = page.meta.result_count if page.meta else None
            if (page.data is None and count != 0) or (count is not None and count != len(entries)):
                raise XReadError("X 返回的帖子列表不完整，已保留原进度。")
            for item in entries:
                try:
                    date = datetime.fromisoformat((item.created_at or "").replace("Z", "+00:00"))
                    if date.tzinfo is None or not _valid_id(item.id):
                        raise ValueError()
                except ValueError as exc:
                    raise XReadError("X 返回的帖子缺少有效 ID 或发布时间，已保留原进度。") from exc
                number = int(item.id)
                if (since_id is not None and number <= int(since_id)) or (since_id is None and date < start):
                    continue
                refs = item.referenced_tweets or item.referenced_posts or []
                if any(ref.type in {"retweeted", "reposted", "replied_to"} for ref in refs):
                    continue
                note = next((part.text for part in (item.note_tweet, item.note_post) if part and part.text), None)
                found[number] = XPost(item.id, note or item.text, date, bool(item.possibly_sensitive), handle)

            next_token = page.meta.next_token if page.meta else None
            if next_token is None:
                return [found[number] for number in sorted(found)]
            if not next_token or next_token in tokens:
                raise XReadError("X 返回的分页标记异常，已保留原进度。")
            tokens.add(next_token)
        raise XReadError("积压超过 5 页，已保留原进度。请核对 X 原帖，如只需后续新帖，可重新添加账号。")
