import json
from datetime import datetime, timedelta, timezone
from uuid import uuid4

import pytest

from workspace import Disk, Entry, Issue, PostAddress, SourceAccount, Workspace
from x_reader import XPost


def test_x_address_parsing():
    url = "https://x.com/real_writer/status/9100000000000000123?s=46"
    address = PostAddress.parse(url)
    assert address.handle == "real_writer" and address.postID == "9100000000000000123"
    assert PostAddress.parse("twitter.com/real_writer/status/9100000000000000123/photo/1") == address
    assert PostAddress.parse("@real_writer") == PostAddress.parse("https://x.com/real_writer")


@pytest.mark.parametrize("raw", [
    "", "https://x.com.evil.com/x/status/1", "http://x.com/name", "https://x.com/home",
    "https://x.com/i/status/123", "@ok@bad", "1234567890123456", "https://x.com/name/status/bad",
    "https://other@x.com/name", "https://x.com:9999/name", "https://x.com/name/status/0001",
])
def test_reject_non_post_addresses(raw):
    assert PostAddress.parse(raw) is None


def test_ingest_dedupe_long_ids_security_and_expiration(tmp_path):
    now = datetime(2025, 1, 1, tzinfo=timezone.utc)
    account = SourceAccount(handle="real_writer", start=now - timedelta(seconds=100))
    workspace = Workspace(accounts=[account], entries=[])
    old = XPost("9100000000000000119", "添加前的旧帖", now - timedelta(seconds=120))
    good = XPost("9100000000000000123", "我们把报名表从 12 项减到了 4 项，完成率从 42% 提高到 68%。先问活动报名真正需要的信息，其他资料等到现场再补。", now)
    sensitive = XPost("9100000000000000124", "疑似敏感内容", now, sensitive=True)
    new = workspace.ingest([sensitive, good, old, good], workspace.accounts[0], now)
    assert len(new) == 2 and workspace.accounts[0].sinceID == sensitive.id
    assert workspace.entries[0].warning and not workspace.entries[0].may_copy
    item = workspace.entries[1]
    assert item.link == "https://x.com/real_writer/status/9100000000000000123"
    assert item.draft.startswith("@real_writer ") and item.may_copy
    assert "完成率从 42% 提高到 68%" in item.draft and "现场再补" not in item.draft
    assert not workspace.ingest([good, sensitive], workspace.accounts[0], now)

    disk = Disk(tmp_path)
    disk.save(workspace)
    reloaded = disk.load()
    assert len(reloaded.entries) == 2
    assert not reloaded.ingest([good, sensitive], reloaded.accounts[0], now)
    assert "token" not in disk.file.read_text().lower()
    reloaded.entries.append(Entry.make("pasted", "sample", None, "一条手动粘贴的帖子"))
    assert reloaded.expire(now + timedelta(hours=24))
    assert [entry.origin for entry in reloaded.entries] == ["pasted"]
    assert not reloaded.ingest([sensitive], reloaded.accounts[0], now)
    assert all(entry.may_copy and not entry.link for entry in Entry.demos())


def test_read_and_write_swift_dates_and_old_entry_shape(tmp_path):
    disk = Disk(tmp_path)
    old = {
        "accounts": [{"id": str(uuid4()).upper(), "handle": "sample", "start": 42.5}],
        "entries": [{"id": str(uuid4()).upper(), "origin": "pasted", "handle": "sample", "text": "旧草稿",
                     "draft": "@sample 旧草稿", "created": 0, "received": 1, "archived": True}],
        "interval": 15, "enabled": False, "localModel": "", "nextAllowed": 55,
    }
    disk.file.write_text(json.dumps(old), encoding="utf-8")
    state = disk.load()
    assert state.entries[0].created == datetime(2001, 1, 1, tzinfo=timezone.utc)
    assert state.entries[0].version == 0 and state.entries[0].archived
    assert state.entries[0].public()["created"] == "2001-01-01T00:00:00Z"
    disk.save(state)
    serialized = json.loads(disk.file.read_bytes())
    assert serialized["accounts"][0]["start"] == 42.5
    assert serialized["entries"][0]["created"] == 0
    assert serialized["nextAllowed"] == 55


def test_external_modification_does_not_overwrite_workspace(tmp_path):
    disk = Disk(tmp_path)
    state = disk.load()
    disk.save(state)
    state = disk.load()
    disk.file.write_text("changed externally", encoding="utf-8")
    with pytest.raises(Issue, match="其它进程"):
        disk.save(state)
    assert disk.file.read_text() == "changed externally"
    assert list(tmp_path.iterdir()) == [disk.file]
