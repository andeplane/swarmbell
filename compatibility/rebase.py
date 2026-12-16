"""Relocate only absolute Codex rollout paths in synthetic Docker captures."""
import json
from pathlib import Path
import sqlite3
import sys


def relocate(folder):
    root = Path(folder).resolve()
    checks = json.loads((root / "checks.json").read_text())
    for phase in ("active", "finished"):
        if "codex" not in checks[phase]:
            continue
        relocate_phase(root, phase)


def relocate_phase(root, phase):
    codex = root / phase / "codex"
    db_file = codex / "state_5.sqlite"
    if not db_file.is_file() or not db_file.resolve().is_relative_to(root):
        raise ValueError(f"Missing Codex capture for {phase}")
    with sqlite3.connect(db_file) as db:
        db.execute("PRAGMA trusted_schema=OFF")
        for thread, file in db.execute("SELECT id, rollout_path FROM threads").fetchall():
            relative = Path(file).relative_to("/tmp/codex/.codex/sessions")
            target = (codex / "sessions" / relative).resolve()
            if not target.is_relative_to(codex / "sessions") or not target.is_file():
                raise ValueError(f"Unexpected Codex session path {file!r}")
            db.execute("UPDATE threads SET rollout_path=? WHERE id=?", (str(target), thread))


if __name__ == "__main__":
    relocate(sys.argv[1])
