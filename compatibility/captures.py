"""Extract one synthetic session from each supported CLI storage format."""
import json
import shutil
import sqlite3


def one(files):
    items = list(files)
    if len(items) != 1:
        raise ValueError(f"Expected one matching session file, found {items!r}")
    return items[0]


def capture_pi(home, dest):
    root = home / ".pi/agent/sessions"
    session = one(root.rglob("*.jsonl"))
    with session.open() as handle:
        session_id = json.loads(handle.readline())["id"]
    shutil.copytree(root, dest / "pi")
    return session_id


def capture_grok(home, dest):
    root = home / ".grok/sessions"
    log = one(root.glob("*/*/events.jsonl"))
    target = dest / "grok/sessions" / log.parent.relative_to(root)
    target.mkdir(parents=True)
    for entry in ("events.jsonl", "summary.json"):
        if (log.parent / entry).is_file():
            shutil.copy2(log.parent / entry, target / entry)
    return log.parent.name


def opencode_sessions(db):
    tables = {t[0] for t in db.execute("SELECT name FROM sqlite_master WHERE type='table'")}
    has_v2 = "session_v2" in tables and db.execute("SELECT 1 FROM session_v2 LIMIT 1").fetchone()
    table = "session_v2" if has_v2 else "session"
    return db.execute(f"SELECT id FROM {table} WHERE parent_id IS NULL").fetchall()


def capture_database(source, target, sessions):
    with sqlite3.connect(f"file:{source}?mode=ro", uri=True) as src, sqlite3.connect(target) as db:
        src.backup(db)
        # A standalone fixture travels without WAL sidecars. Normalize the
        # test copy only so a read-only macOS connection can open it.
        db.execute("PRAGMA journal_mode=DELETE").fetchone()
        return one(sessions(db))[0]


def capture_codex(home, dest):
    source = home / ".codex/state_5.sqlite"
    target = dest / "codex/state_5.sqlite"
    target.parent.mkdir()
    shutil.copytree(source.parent / "sessions", target.parent / "sessions")
    return capture_database(source, target, lambda db: db.execute(
        "SELECT id FROM threads WHERE archived=0").fetchall())


def capture_opencode(home, dest):
    source = home / ".local/share/opencode/opencode.db"
    return capture_database(source, dest / "opencode.db", opencode_sessions)
