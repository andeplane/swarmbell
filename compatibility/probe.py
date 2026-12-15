"""Run unprivileged, offline CLI probes, one throwaway home per harness."""
import json
import os
from pathlib import Path
import shutil
import signal
import sqlite3
import subprocess
import time
import traceback

from mock import mock_model

TOOLS = Path("/tools")
OUT = Path("/results")
CHECKS = {"active": {}, "finished": {}}
PROMPT = "Respond with READY. Do not call tools."
HOOKS = {"gemini": ("BeforeAgent", "AfterAgent"), "copilot": ("userPromptSubmitted", "agentStop")}


def write(path, value):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(value, indent=2) + "\n")


def one(files):
    items = list(files)
    if len(items) != 1:
        raise ValueError(f"Expected one matching session file, found {items!r}")
    return items[0]


def capture(name, home, phase):
    dest = OUT / phase
    dest.mkdir(exist_ok=True)
    if name == "pi":
        root = home / ".pi/agent/sessions"
        session = one(root.rglob("*.jsonl"))
        with session.open() as handle:
            session_id = json.loads(handle.readline())["id"]
        shutil.copytree(root, dest / "pi")
    elif name == "grok":
        root = home / ".grok/sessions"
        log = one(root.glob("*/*/events.jsonl"))
        session_id = log.parent.name
        target = dest / "grok/sessions" / log.parent.relative_to(root)
        target.mkdir(parents=True)
        for entry in ("events.jsonl", "summary.json"):
            if (log.parent / entry).is_file():
                shutil.copy2(log.parent / entry, target / entry)
    else:
        if name == "opencode":
            source = home / ".local/share/opencode/opencode.db"
            target = dest / "opencode.db"
        else:
            source = home / ".codex/state_5.sqlite"
            target = dest / "codex/state_5.sqlite"
            target.parent.mkdir()
            shutil.copytree(source.parent / "sessions", target.parent / "sessions")
        with sqlite3.connect(f"file:{source}?mode=ro", uri=True) as src, sqlite3.connect(target) as db:
            src.backup(db)
            # A standalone fixture travels without WAL sidecars. Normalize the
            # test copy only so a read-only macOS connection can open it.
            db.execute("PRAGMA journal_mode=DELETE").fetchone()
            if name == "opencode":
                tables = {t[0] for t in db.execute("SELECT name FROM sqlite_master WHERE type='table'")}
                table = "session_v2" if "session_v2" in tables and db.execute(
                    "SELECT 1 FROM session_v2 LIMIT 1").fetchone() else "session"
                rows = db.execute(f"SELECT id FROM {table} WHERE parent_id IS NULL").fetchall()
            else:
                rows = db.execute("SELECT id FROM threads WHERE archived=0").fetchall()
            session_id = one(rows)[0]
    if not session_id:
        raise ValueError(f"Missing {name} session ID")
    CHECKS[phase][name] = {"id": session_id, "now": time.time()}


def setup(name, home, cwd, endpoint, env):
    if name == "pi":
        write(home / ".pi/agent/models.json", {"providers": {"local": {
            "baseUrl": endpoint + "/v1", "api": "openai-completions", "apiKey": "dummy",
            "models": [{"id": "probe", "name": "Probe"}]}}})
        return ["--provider", "local", "--model", "probe", "--no-tools", "-p", PROMPT]
    if name == "opencode":
        env.update(OPENCODE_DISABLE_MODELS_FETCH="1", OPENCODE_DISABLE_AUTOUPDATE="1",
                   OPENCODE_DISABLE_DEFAULT_PLUGINS="1", LOCAL_API_KEY="dummy")
        # 1.x still starts the legacy runtime for `opencode run`, even when the
        # native 2.x schema is present. The runtime does not register v2 providers.
        write(cwd / "opencode.json", {"provider": {"local": {
            "name": "Local", "env": ["LOCAL_API_KEY"],
            "npm": "@ai-sdk/openai-compatible",
            "options": {"baseURL": endpoint + "/v1", "apiKey": "dummy"},
            "models": {"probe": {"name": "Probe"}}}}})
        return ["run", "--print-logs", "--model", "local/probe", PROMPT]
    if name == "codex":
        root = home / ".codex"
        root.mkdir()
        env.update(CODEX_HOME=str(root))
        (root / "config.toml").write_text(f"""
model_provider = "probe"
model = "gpt-5"
check_for_update_on_startup = false
[model_providers.probe]
name = "probe"
base_url = "{endpoint}/v1"
wire_api = "responses"
""")
        return ["exec", "--skip-git-repo-check", "--sandbox", "read-only", PROMPT]
    if name == "grok":
        env.update(GROK_HOME=str(home / ".grok"), XAI_API_KEY="dummy",
                   GROK_XAI_API_BASE_URL=endpoint + "/v1", GROK_MODELS_BASE_URL=endpoint + "/v1",
                   GROK_MODELS_LIST_URL=endpoint + "/v1/models", GROK_WRITE_FILE="0")
        return ["--model", "probe", "--no-memory", "--no-subagents", "--disable-web-search",
                "-p", PROMPT]
    def command(event):
        # Never expose a real user's transcript. These hooks run only in the offline
        # container on the fixed prompt above. Produce no permission decision.
        return f"cat > /results/hooks/{name}/{event}.json; echo '{{}}'"
    (OUT / "hooks" / name).mkdir(parents=True)
    if name == "gemini":
        env.update(GEMINI_API_KEY="dummy", GOOGLE_GEMINI_BASE_URL=endpoint,
                   GEMINI_CLI_TRUST_WORKSPACE="true")  # only the blank throwaway project
        hooks = {event: [{"hooks": [{"type": "command", "command": command(event)}]}]
                 for event in HOOKS[name]}
        write(home / ".gemini/settings.json", {"hooks": hooks,
              "security": {"auth": {"selectedType": "gemini-api-key"}}})
        return ["-m", "gemini-2.5-flash", "-p", PROMPT]
    if name == "copilot":
        env.update(COPILOT_PROVIDER_BASE_URL=endpoint + "/v1", COPILOT_PROVIDER_TYPE="openai",
                   COPILOT_PROVIDER_API_KEY="dummy", COPILOT_MODEL="probe")
        hooks = {event: [{"type": "command", "bash": command(event)}] for event in HOOKS[name]}
        write(home / ".copilot/hooks/swarmbell.json", {"version": 1, "hooks": hooks})
        return ["--model", "probe", "-p", PROMPT]
    raise ValueError(name)


def run_session(name, binary, home, cwd, env):
    with mock_model() as server:
        args = setup(name, home, cwd, server.url, env)
        turns = 2 if name == "pi" else 1
        # Pi can defer persistence until an assistant turn exists. Resume that
        # first exchange so even the second user message reaches disk.
        for turn in range(turns):
            warmup = turn < turns - 1
            server.started.clear()
            server.release.clear()
            if warmup or name in HOOKS:
                server.release.set()
            command = [binary, *(["--continue"] if turn else []), *args]
            with (home / "output").open("wb") as log:
                proc = subprocess.Popen(command, cwd=cwd, env=env, stdout=log, stderr=log,
                                        start_new_session=True, stdin=subprocess.DEVNULL)
                try:
                    deadline = time.monotonic() + 45
                    while not server.started.wait(0.1):
                        if proc.poll() is not None or time.monotonic() > deadline:
                            raise RuntimeError(f"{name} failed to reach local model")
                    if not server.release.is_set():
                        # Wait for the CLI's session/index write before replying.
                        time.sleep(1.5)
                        capture(name, home, "active")
                        server.release.set()
                    if proc.wait(timeout=45) != 0:
                        raise RuntimeError(f"{name} exited {proc.returncode}")
                finally:
                    server.release.set()
                    if proc.poll() is None:
                        os.killpg(proc.pid, signal.SIGKILL)
                        proc.wait()
            if b"READY" not in (home / "output").read_bytes():
                raise RuntimeError(f"{name} did not emit the mock answer")
        if name in HOOKS:
            for event in HOOKS[name]:
                json.loads((OUT / "hooks" / name / f"{event}.json").read_bytes())
            return "Captured " + " and ".join(HOOKS[name]) + " command hooks"
        capture(name, home, "finished")
        if CHECKS["active"][name]["id"] != CHECKS["finished"][name]["id"]:
            raise RuntimeError("Session ID changed during the turn")
        return "Captured active and completed sessions"


def run_cli(name, spec, home, result):
    install = TOOLS / name / "node_modules"
    package = install / spec["package"]
    manifest = json.loads((package / "package.json").read_text())
    result["version"] = manifest["version"]
    cwd = home / "project"
    cwd.mkdir(parents=True)
    env = dict(os.environ, HOME=str(home), XDG_CONFIG_HOME=str(home / ".config"),
               XDG_DATA_HOME=str(home / ".local/share"), XDG_CACHE_HOME=str(home / ".cache"))
    binary = install / ".bin" / spec["bin"]
    if manifest.get("scripts", {}).get("postinstall"):
        subprocess.run(["npm", "run", "postinstall"], cwd=package, env=env, timeout=40,
                       check=True, stdout=subprocess.DEVNULL)
    def cli(*args):
        return subprocess.run([binary, *args], cwd=cwd, env=env, timeout=25, check=True,
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True).stdout
    if not cli("--version").strip():
        raise RuntimeError("Empty --version output")
    if name == "claudeCode":
        data = json.loads(cli("agents", "--json", "--all"))
        if not isinstance(data, list):
            raise ValueError("claude agents did not return a list")
        write(OUT / "claude.json", data)
        return f"Claude agents JSON ({len(data)} rows, no authenticated turn)"
    if name == "grok":
        schema = json.loads((TOOLS / "grok-schema.json").read_text())
        write(OUT / "grok-schema.json", schema)
        if not schema["valid"]:
            raise ValueError(f"Check upstream Grok event schema: {schema}")
        return run_session(name, binary, home, cwd, env) + " + upstream schema 1.0"
    if name == "droid":
        if "exec" not in cli("--help"):
            raise ValueError("Droid no longer advertises exec")
        return "CLI version + help only (no authorized turn)"
    return run_session(name, binary, home, cwd, env)


def main():
    reports = {}
    failed = False
    for name, spec in json.loads((TOOLS / "harnesses.json").read_text()).items():
        home = Path("/tmp") / name
        result = reports[name] = {}
        if "skip" in spec:
            result.update(status="not tested", detail=spec["skip"])
        else:
            try:
                detail = run_cli(name, spec, home, result)
                result.update(status="ok", detail=detail)
            except Exception as exc:
                failed = True
                result.update(status="failed", detail=str(exc))
                traceback.print_exc()
                if (home / "output").exists():
                    print(repr((home / "output").read_bytes()[-4800:]))
        print(name, result)
        write(OUT / "checks.json", CHECKS)
        write(OUT / "report.json", reports)
    return int(failed)


if __name__ == "__main__":
    raise SystemExit(main())
