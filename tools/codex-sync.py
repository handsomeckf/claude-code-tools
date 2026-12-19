"""Import local Codex conversations into Claude Code on Windows (Python 3.9+)."""
import json
import os
import re
import sqlite3
import sys
import tempfile
import uuid
from collections import Counter
from datetime import datetime
from pathlib import Path

SKIP = ("<environment_context", "<codex_internal_context", "<external_codex_apps_",
        "<task-notification", "<command-name", "<command-message", "<local-command-",
        "<external_agent_tool_", "<subagent_notification", "<turn_aborted",
        "# AGENTS.md instructions", "<image>", "</image>")


def messages(stream, imported_at):
    # Some desktop rollouts contain response items only. Others duplicate them
    # as events. Prefer actual user items and use the completed turn for replies.
    pending = []
    event_users = []
    answer = None
    for line in stream:
        try:
            row = json.loads(line)
        except json.JSONDecodeError:
            if not line.endswith(b"\n"):
                break
            raise
        payload = row.get("payload", {})
        kind = payload.get("type")
        stamp = row["timestamp"]
        if imported_at and datetime.fromisoformat(stamp.replace("Z", "+00:00")).timestamp() < imported_at + 1:
            continue
        if row["type"] == "response_item" and kind == "message":
            role = payload.get("role")
            parts = [part["text"] for part in payload["content"]
                     if part.get("type") in ("input_text", "output_text")
                     and not part["text"].lstrip().startswith(SKIP)]
            text = "\n".join(parts).strip()
            if role == "user" and text:
                pending.append(("user", text, stamp))
            if role == "assistant" and payload.get("phase") == "final_answer" and text:
                answer = text
        elif row["type"] == "event_msg":
            if kind == "user_message":
                text = payload.get("message", "").strip()
                if text and not text.startswith(SKIP):
                    event_users.append(("user", text, stamp))
            elif kind == "agent_message" and payload.get("phase") in (None, "final_answer"):
                text = payload.get("message", "").strip()
                if text and not text.startswith(SKIP):
                    answer = text
            elif kind in ("task_complete", "turn_aborted", "task_started"):
                if (pending or event_users) and kind == "task_complete":
                    reply = payload.get("last_agent_message") or answer
                    if reply and not reply.lstrip().startswith(SKIP):
                        yield from pending or event_users
                        yield "assistant", reply, stamp
                event_users.clear()
                pending.clear()
                answer = None


def encode(record):
    return (json.dumps(record, ensure_ascii=False, separators=(",", ":")) + "\n").encode()


def transcript(turns, cwd, sid):
    title = "[Codex] " + " ".join(turns[0][1].split())[:72]
    yield encode(dict(type="custom-title", sessionId=sid, customTitle=title))
    yield encode(dict(type="ai-title", sessionId=sid, aiTitle=title))
    parent = None
    for index, (role, text, stamp) in enumerate(turns):
        key = str(uuid.uuid5(uuid.UUID(sid), str(index)))
        message = dict(role=role, content=text)
        if role == "assistant":
            message.update(id="msg_" + key.replace("-", ""), model="codex", type="message",
                           content=[dict(type="text", text=text)], stop_reason="end_turn",
                           stop_sequence=None, usage=dict(input_tokens=0, output_tokens=0))
        yield encode(dict(parentUuid=parent, isSidechain=False, userType="external",
                          cwd=cwd, sessionId=sid, type=role, message=message,
                          uuid=key, timestamp=stamp))
        parent = key


def sync_one(path, projects, imports, synced):
    with path.open("rb") as stream:
        first = json.loads(next(stream, b"{}"))
        if first.get("type") != "session_meta":
            return "skipped"
        meta = first["payload"]
        source = meta.get("source")
        if source == "subagent" or (isinstance(source, dict) and "subagent" in source):
            return "subagents"
        imported_at = imports.get(meta["id"])
        turns = list(messages(stream, imported_at))
    if not turns:
        return "mirrored" if imported_at else "empty"
    cwd = meta["cwd"]
    if not cwd:
        raise ValueError("Missing project directory")
    project = projects / re.sub(r"[^a-zA-Z0-9]", "-", cwd)
    project.mkdir(parents=True, exist_ok=True)
    modified = datetime.fromisoformat(turns[-1][2].replace("Z", "+00:00")).timestamp()
    # A continued Claude conversation is a separate branch. Never replace it.
    for branch in range(100):
        sid = str(uuid.uuid5(uuid.UUID(meta["id"]), "claude-code-sync/" + str(branch)))
        target = project / (sid + ".jsonl")
        content = b"".join(transcript(turns, cwd, sid))
        if target.exists():
            old = target.read_bytes()
            if old.startswith(content):
                synced[meta["id"]] = sid
                return "unchanged"
            if not old or not content.startswith(old):
                continue
            # Append only when the complete existing file is our exact prefix.
            with target.open("ab") as out:
                if out.tell() != len(old):
                    raise RuntimeError("Concurrent edit, retry sync")
                out.write(content[len(old):])
            os.utime(target, (modified, modified))
            synced[meta["id"]] = sid
            return "updated"
        with tempfile.NamedTemporaryFile(dir=project, delete=False) as out:
            temp = Path(out.name)
            out.write(content)
        try:
            os.utime(temp, (modified, modified))
            # Windows rename fails if another process already created the file.
            temp.rename(target)
        finally:
            temp.unlink(missing_ok=True)
        synced[meta["id"]] = sid
        return "branched" if branch else "created"
    raise RuntimeError("Too many branches")



def save_projects(codex, claude, synced):
    """Read the desktop sidebar without opening the database for writing."""

    databases = list(codex.glob("state_[0-9]*.sqlite"))
    if not databases:
        return
    db = max(databases, key=lambda path: int(path.stem.split("_")[1]))
    state_path = codex / ".codex-global-state.json"
    state = json.loads(state_path.read_text(encoding="utf-8")) if state_path.exists() else {}
    migrations = state.get("app-server-project-id-by-legacy-project-id-by-host", {})
    aliases = migrations.get("local:" + str(codex), {})
    assignments = state.get("thread-project-assignments", {})
    ungrouped = set(state.get("projectless-thread-ids", []))
    groups = {}
    roots = {}
    conn = sqlite3.connect(db.as_uri() + "?mode=ro", uri=True)
    try:
        for key, name, path in conn.execute(
                "SELECT p.id,p.name,r.path FROM projects p LEFT JOIN project_roots r "
                "ON p.id=r.project_id ORDER BY p.position,r.position"):
            groups.setdefault(key, dict(name=name, items=[]))
            if path:
                roots[os.path.normcase(path).rstrip("\\")] = key
        groups[None] = dict(name="未归入项目", items=[])
        rows = conn.execute(
            "SELECT id,project_id,cwd,name,title,updated_at,rollout_path FROM threads "
            "WHERE archived=0 AND source IN ('vscode','cli') ORDER BY updated_at DESC")
        for tid, key, cwd, name, title, updated, path in rows:
            legacy = assignments.get(tid, {}).get("projectId")
            key = key or aliases.get(legacy, legacy)
            if tid in ungrouped:
                key = None
            elif key not in groups or key is None:
                directory = os.path.normcase(cwd.removeprefix("\\\\?\\")).rstrip("\\")
                matches = [root for root in roots if directory == root or directory.startswith(root + "\\")]
                key = roots[max(matches, key=len)] if matches else None
            label = " ".join((name or title or "未命名会话").split())[:120]
            sid = synced.get(tid)
            status = "" if sid else ("未完成" if Path(path).is_file() else "仅索引")
            groups[key]["items"].append(dict(sid=sid, title=label, status=status, updated=updated))
    finally:
        conn.close()
    with tempfile.NamedTemporaryFile(dir=claude, delete=False) as out:
        temp = Path(out.name)
        out.write(encode(list(groups.values())))
    try:
        temp.replace(claude / "codex-projects.json")
    finally:
        temp.unlink(missing_ok=True)
    print(f"Codex 项目 {len(groups) - 1}，会话索引 {sum(len(g['items']) for g in groups.values())}")


def main():
    import msvcrt
    sys.stdout.reconfigure(encoding="utf-8")
    codex = Path(os.environ.get("CODEX_HOME") or Path.home() / ".codex")
    claude = Path(os.environ.get("CLAUDE_CONFIG_DIR") or Path.home() / ".claude")
    sessions = codex / "sessions"
    if not sessions.is_dir():
        sys.exit("Codex sessions directory missing")
    claude.mkdir(parents=True, exist_ok=True)
    # Prevent reimporting Claude's own history after a Claude -> Codex migration.
    synced = {}
    imports = {}
    index = codex / "external_agent_session_imports.json"
    if index.is_file():
        for record in json.loads(index.read_text(encoding="utf-8"))["records"]:
            if ".claude" in Path(record["source_path"]).parts:
                tid = record["imported_thread_id"]
                imports[tid] = int(record["imported_at"])
                source = Path(record["source_path"])
                if source.is_file():
                    synced[tid] = source.stem
    counts = Counter()
    with (claude / ".codex-sync.lock").open("a+b") as lock:
        msvcrt.locking(lock.fileno(), msvcrt.LK_NBLCK, 1)
        for path in sessions.rglob("rollout-*.jsonl"):
            try:
                counts[sync_one(path, claude / "projects", imports, synced)] += 1
            except (OSError, ValueError, KeyError, TypeError, RuntimeError, AttributeError) as error:
                counts["failed"] += 1
                print(path.name, type(error).__name__)
        try:
            save_projects(codex, claude, synced)
        except (OSError, ValueError, KeyError, TypeError, RuntimeError, AttributeError, sqlite3.Error) as error:
            print("项目索引同步失败", type(error).__name__)
            counts["failed"] += 1
    print("新增 {created}，更新 {updated}，续聊后另存 {branched}，已同步 {unchanged}，"
          "仅含原 Claude 历史 {mirrored}，无已完成对话 {empty}，跳过子代理 {subagents}，格式未知 {skipped}，失败 {failed}".format_map(counts))
    return int(bool(counts["failed"]))


if __name__ == "__main__":
    sys.exit(main())
