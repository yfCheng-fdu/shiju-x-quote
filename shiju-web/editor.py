"""Own the workspace, scheduled reads, and single-file draft generation queue."""

import asyncio
from collections import deque
from contextlib import suppress
from datetime import timedelta
import re
from uuid import UUID

import httpx
from pydantic import ValidationError

import local_writer
from model_writer import ModelError, ModelWriter, valid_model
from workspace import Credential, Disk, Entry, Issue, PostAddress, SourceAccount, Workspace, utc_now
from x_reader import XReadError, XReader


class EditorService:
    def __init__(self, disk: Disk, credential: Credential, *, x_transport=None, model_writer=None):
        self.disk = disk
        self.credential = credential
        self.x_transport = x_transport
        self.model_writer = model_writer or ModelWriter()
        self.workspace = Workspace()
        self.save_problem: str | None = None
        self.credential_problem: str | None = None
        self.read_only = False
        self.has_token = False
        self.syncing = False
        self.next_sync = utc_now()
        self.sync_epoch = 0
        self.notice: str | None = None
        self.notice_id = 0
        self.generating: set[UUID] = set()
        self.queue: deque[UUID] = deque()
        self.sync_task: asyncio.Task | None = None
        self.model_task: asyncio.Task | None = None
        self.credential_lock = asyncio.Lock()

    async def start(self):
        try:
            self.workspace = self.disk.load()
        except (OSError, ValidationError):
            self.read_only = True
            self.save_problem = "无法读取本机草稿，已暂停保存以保护原文件。请检查 workspace.json。"
        try:
            self.has_token = bool(await asyncio.to_thread(self.credential.load))
        except Issue as exc:
            self.credential_problem = str(exc)
        if not self.read_only:
            state = self._copy()
            changed = state.expire(utc_now())
            if state.enabled and (not self.has_token or not state.accounts):
                state.enabled = False
                changed = True
            if changed or not self.disk.file.exists():
                with suppress(Issue):
                    self._save(state)

    async def stop(self):
        tasks = [task for task in (self.model_task, self.sync_task) if task is not None]
        for task in tasks:
            task.cancel()
        if tasks:
            await asyncio.gather(*tasks, return_exceptions=True)

    def _copy(self):
        return self.workspace.model_copy(deep=True)

    def _save(self, state: Workspace):
        if self.read_only:
            raise Issue(self.save_problem or "当前无法写入工作区。", 503)
        try:
            self.disk.save(state)
        except Issue as exc:
            self.save_problem = str(exc)
            self.read_only = True
            raise
        except OSError as exc:
            self.save_problem = "保存失败，请检查本机磁盘空间和文件权限。"
            raise Issue(self.save_problem, 503) from exc
        self.workspace = state
        self.save_problem = None

    def flash(self, message: str):
        self.notice, self.notice_id = message, self.notice_id + 1

    def public(self) -> dict:
        entries = self.workspace.entries
        return {
            "entries": [entry.public() for entry in entries],
            "accounts": [account.model_dump(mode="json") for account in self.workspace.accounts],
            "interval": self.workspace.interval,
            "enabled": self.workspace.enabled and self.has_token and not self.read_only,
            "localModel": self.workspace.localModel,
            "nextAllowed": self.workspace.nextAllowed,
            "pending": sum(not entry.archived and entry.origin != "demo" for entry in entries),
            "showDemos": any(entry.origin == "demo" for entry in entries),
            "hasToken": self.has_token,
            "syncing": self.syncing,
            "generating": sorted(map(str, self.generating)),
            "saveProblem": self.save_problem,
            "credentialProblem": self.credential_problem,
            "notice": self.notice,
            "noticeId": self.notice_id,
        }

    async def tick(self):
        if self.read_only:
            return
        state = self._copy()
        if state.expire(utc_now()):
            self._save(state)
        if self.next_sync <= utc_now():
            self.schedule_sync()

    async def scheduler(self):
        while True:
            try:
                await self.tick()
            except Issue as exc:
                self.flash(str(exc))
            await asyncio.sleep(15)

    def _entry(self, state: Workspace, entry_id: UUID) -> Entry:
        entry = next((item for item in state.entries if item.id == entry_id), None)
        if entry is None:
            raise Issue("找不到这份草稿。", 404)
        return entry

    def _account(self, state: Workspace, account_id: UUID) -> SourceAccount | None:
        return next((item for item in state.accounts if item.id == account_id), None)

    def add_entry(self, address: str, text: str) -> Entry:
        parsed = PostAddress.parse(address)
        if not parsed:
            raise Issue("请填入 @用户名或带作者用户名的 X 原帖链接。")
        text = text.strip()
        if not text or len(text) > 30000:
            raise Issue("请输入 1 到 30,000 个字符的原帖正文。")
        if parsed.postID:
            existing = next((item for item in self.workspace.entries if item.postID == parsed.postID), None)
            if existing:
                self.flash("这条原帖已有草稿，已为你打开")
                return existing
        state = self._copy()
        entry = Entry.make("pasted", parsed.handle, parsed.postID, text)
        state.entries.insert(0, entry)
        self._save(state)
        self._enqueue([entry.id])
        return entry

    def patch_entry(self, entry_id: UUID, *, draft=None, archived=None, expected=None) -> Entry:
        state = self._copy()
        entry = self._entry(state, entry_id)
        # Preserve deliberate edits when two tabs or a background model touch the same draft.
        if expected is not None and expected != entry.draft:
            raise Issue("这份草稿已更新。请复制你当前的文字后重新打开草稿。", 409)
        if draft is not None and draft != entry.draft:
            entry.draft, entry.mode = draft, "已编辑"
        if archived is not None:
            entry.archived = archived
        self._save(state)
        if archived is not None:
            self.flash("已归档" if archived else "已移回待审阅")
        return entry

    def delete_entry(self, entry_id: UUID):
        state = self._copy()
        state.entries.remove(self._entry(state, entry_id))
        self._save(state)

    def rewrite(self, entry_id: UUID, *, undo: bool = False) -> Entry:
        state = self._copy()
        entry = self._entry(state, entry_id)
        if undo:
            if entry.previous is None:
                raise Issue("没有可撤回的改写。", 409)
            entry.draft, entry.previous, entry.mode = entry.previous, None, "已编辑"
        else:
            if entry_id in self.generating:
                raise Issue("这份草稿正在改写，请稍等。", 409)
            if entry.warning and not (entry.excerptOnlyProblem and state.localModel):
                raise Issue("请先核对原帖，再自行撰写。")
            entry.previous = entry.draft
            entry.version += 1
            entry.warning = local_writer.warning(entry.text)
            entry.draft = local_writer.draft(entry.handle, entry.text, entry.version)
            entry.mode = "手动撰写" if entry.warning else "本地提炼"
        self._save(state)
        if not undo:
            self._enqueue([entry.id])
        return entry

    def add_accounts(self, value: str):
        state = self._copy()
        handles = {account.handle.lower() for account in state.accounts}
        added = []
        for raw in filter(None, re.split(r"[\s,，、;；]+", value)):
            parsed = PostAddress.parse(raw)
            if not parsed or parsed.postID:
                raise Issue("请检查账号，仅支持 X 用户名和主页链接。")
            if parsed.handle.lower() not in handles:
                handles.add(parsed.handle.lower())
                added.append(SourceAccount(handle=parsed.handle, start=utc_now() if state.enabled else None))
        if not added:
            raise Issue("请输入尚未添加的账号。")
        state.accounts.extend(added)
        self._save(state)
        if self.syncing and self.workspace.enabled:
            self.next_sync = utc_now()
        else:
            self.schedule_sync()

    def remove_account(self, account_id: UUID):
        state = self._copy()
        account = self._account(state, account_id)
        if account is None:
            raise Issue("找不到这个订阅账号。", 404)
        state.accounts.remove(account)
        if not state.accounts:
            state.enabled = False
        self._save(state)
        if not state.enabled:
            self._cancel_sync()

    def settings(self, *, enabled=None, interval=None, local_model=None, show_demos=None):
        state = self._copy()
        started = enabled is True and not state.enabled
        paused = enabled is False and state.enabled
        if enabled is True:
            if not self.has_token or not state.accounts:
                raise Issue("请先添加订阅账号并保存 X 读取凭据。")
            now = utc_now()
            for account in state.accounts:
                if account.start is None:
                    account.start = now
        if enabled is not None:
            state.enabled = enabled
        if interval is not None:
            state.interval = interval
        if local_model is not None:
            if local_model and not valid_model(local_model):
                raise Issue("请选择已下载的本机模型。")
            state.localModel = local_model
        if show_demos is not None:
            present = any(entry.origin == "demo" for entry in state.entries)
            if show_demos and not present:
                state.entries.extend(Entry.demos())
            if not show_demos and present:
                state.entries = [item for item in state.entries if item.origin != "demo"]
        self._save(state)
        if paused:
            self._cancel_sync()
        if started:
            self.schedule_sync()
        elif interval is not None and self.workspace.enabled:
            self.next_sync = utc_now() + timedelta(minutes=interval)

    async def save_token(self, token: str):
        async with self.credential_lock:
            await asyncio.to_thread(self.credential.save, token)
            self.has_token = True
            self.credential_problem = None
            self.flash("已保存到系统凭据库")
            if self.syncing:
                self._cancel_sync()
            if self.workspace.enabled:
                self.next_sync = utc_now()

    async def erase_token(self):
        async with self.credential_lock:
            await asyncio.to_thread(self.credential.delete)
            self.has_token = False
            self.credential_problem = None
            self._cancel_sync()
            if not self.read_only and self.workspace.enabled:
                self.settings(enabled=False)
            self.flash("已移除凭据，自动检查已关闭")

    def _cancel_sync(self):
        self.sync_epoch += 1
        if self.sync_task and not self.sync_task.done() and self.sync_task is not asyncio.current_task():
            self.sync_task.cancel()

    def schedule_sync(self) -> bool:
        now = utc_now()
        if (self.read_only or self.syncing or not self.workspace.enabled or not self.has_token
                or (self.workspace.nextAllowed and self.workspace.nextAllowed > now)):
            return False
        self.syncing = True
        self.next_sync = now + timedelta(minutes=self.workspace.interval)
        self.sync_task = asyncio.create_task(self._sync(self.sync_epoch))
        # A task cancelled before first execution does not run its own finally block.
        self.sync_task.add_done_callback(self._sync_finished)
        return True

    def _sync_finished(self, task):
        if task is self.sync_task:
            self.syncing = False

    async def _sync(self, epoch: int):
        try:
            token = await asyncio.to_thread(self.credential.load)
            if not token:
                self.has_token = False
                self.settings(enabled=False)
                self.flash("请在设置中检查 X 读取凭据。")
                return
            source_ids = [account.id for account in self.workspace.accounts]
            added = []
            async with httpx.AsyncClient(transport=self.x_transport, follow_redirects=False) as client:
                reader = XReader(token, client)
                for account_id in source_ids:
                    source = self._account(self.workspace, account_id)
                    if epoch != self.sync_epoch or not self.workspace.enabled:
                        break
                    if not source or not source.start:
                        continue
                    try:
                        uid = source.userID or await reader.resolve(source.handle)
                        state = self._copy()
                        account = self._account(state, account_id)
                        if not account or epoch != self.sync_epoch:
                            continue
                        if not account.userID:
                            account.userID = uid
                            self._save(state)
                        posts = await reader.posts(uid, source.sinceID, source.start)
                        state = self._copy()
                        account = self._account(state, account_id)
                        if account and epoch == self.sync_epoch:
                            ids = state.ingest(posts, account, utc_now())
                            state.nextAllowed = None
                            self._save(state)
                            added.extend(ids)
                    except XReadError as exc:
                        state = self._copy()
                        account = self._account(state, account_id)
                        if not account or epoch != self.sync_epoch:
                            continue
                        account.error = str(exc)
                        if exc.retry_after is not None:
                            state.nextAllowed = utc_now() + timedelta(seconds=exc.retry_after)
                            self.next_sync = state.nextAllowed
                        self._save(state)
                        if exc.retry_after is not None:
                            break
            if added:
                self.flash(f"收到 {len(added)} 条新帖，已放入待审阅")
                self._enqueue(added)
        except Issue as exc:
            self.flash(str(exc))

    def _enqueue(self, entry_ids: list[UUID]):
        if not self.workspace.localModel:
            return
        entries = {entry.id: entry for entry in self.workspace.entries}
        for entry_id in entry_ids:
            entry = entries.get(entry_id)
            if entry and entry_id not in self.generating and (entry.warning is None or entry.excerptOnlyProblem):
                self.generating.add(entry_id)
                self.queue.append(entry_id)
        if self.queue and (not self.model_task or self.model_task.done()):
            self.model_task = asyncio.create_task(self._write_drafts())

    async def _write_drafts(self):
        while self.queue:
            entry_id = self.queue.popleft()
            try:
                entry = self._entry(self.workspace, entry_id)
                model = self.workspace.localModel
                if not model or entry.archived or entry.mode == "已编辑":
                    continue
                result = await self.model_writer.draft(model, entry.handle, entry.text, entry.version)
                if model != self.workspace.localModel:
                    continue
                state = self._copy()
                current = self._entry(state, entry_id)
                if not current.archived and current.mode != "已编辑" and current.draft == entry.draft and current.version == entry.version:
                    current.draft, current.mode, current.warning = result, "本机模型", None
                    self._save(state)
            except ModelError as exc:
                self.flash(f"{exc} 已保留本地提炼。")
            except Issue as exc:
                if exc.status != 404:
                    self.flash(str(exc))
            finally:
                self.generating.discard(entry_id)
