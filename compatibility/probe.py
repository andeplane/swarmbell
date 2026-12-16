"""Run unprivileged, offline CLI probes, one throwaway home per harness."""
from enum import Enum
import json
import os
from pathlib import Path
import signal
import subprocess
import time
import traceback

from captures import capture_codex, capture_grok, capture_opencode, capture_pi
from mock import mock_model


class Harness(str, Enum):
    PI = "pi"
    GROK = "grok"
    OPENCODE = "opencode"
    CODEX = "codex"
    GEMINI = "gemini"
    COPILOT = "copilot"
    CLAUDE = "claudeCode"
    DROID = "droid"


TURN_TIMEOUT = 45
START_POLL_SECONDS = 0.1
SESSION_FLUSH_SECONDS = 1.5
INSTALL_TIMEOUT = 40
CLI_TIMEOUT = 25
FAILURE_LOG_BYTES = 4800
TOOLS = Path("/tools")
OUT = Path("/results")
SESSION_ID = "id"
CHECKS = {"active": {}, "finished": {}}
PROMPT = "Respond with READY. Do not call tools."
HOOKS = {
    Harness.GEMINI: ("BeforeAgent", "AfterAgent"),
    Harness.COPILOT: ("userPromptSubmitted", "agentStop"),
}


def write(path, value):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(value, indent=2) + "\n")


CAPTURE = {
    Harness.PI: capture_pi,
    Harness.GROK: capture_grok,
    Harness.CODEX: capture_codex,
    Harness.OPENCODE: capture_opencode,
}


def capture(name, home, phase):
    dest = OUT / phase
    dest.mkdir(exist_ok=True)
    session_id = CAPTURE[name](home, dest)
    if not session_id:
        raise ValueError(f"Missing {name} session ID")
    CHECKS[phase][name] = {SESSION_ID: session_id, "now": time.time()}


def setup(name, home, cwd, endpoint, env):
    if name == Harness.PI:
        write(home / ".pi/agent/models.json", {"providers": {"local": {
            "baseUrl": endpoint + "/v1", "api": "openai-completions", "apiKey": "dummy",
            "models": [{"id": "probe", "name": "Probe"}]}}})
        return ["--provider", "local", "--model", "probe", "--no-tools", "-p", PROMPT]
    if name == Harness.OPENCODE:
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
    if name == Harness.CODEX:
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
    if name == Harness.GROK:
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
    if name == Harness.GEMINI:
        env.update(GEMINI_API_KEY="dummy", GOOGLE_GEMINI_BASE_URL=endpoint,
                   GEMINI_CLI_TRUST_WORKSPACE="true")  # only the blank throwaway project
        hooks = {event: [{"hooks": [{"type": "command", "command": command(event)}]}]
                 for event in HOOKS[name]}
        write(home / ".gemini/settings.json", {"hooks": hooks,
              "security": {"auth": {"selectedType": "gemini-api-key"}}})
        return ["-m", "gemini-2.5-flash", "-p", PROMPT]
    if name == Harness.COPILOT:
        env.update(COPILOT_PROVIDER_BASE_URL=endpoint + "/v1", COPILOT_PROVIDER_TYPE="openai",
                   COPILOT_PROVIDER_API_KEY="dummy", COPILOT_MODEL="probe")
        hooks = {event: [{"type": "command", "bash": command(event)}] for event in HOOKS[name]}
        write(home / ".copilot/hooks/swarmbell.json", {"version": 1, "hooks": hooks})
        return ["--model", "probe", "-p", PROMPT]
    raise ValueError(name)


def await_model(name, proc, server, home):
    deadline = time.monotonic() + TURN_TIMEOUT
    while not server.started.wait(START_POLL_SECONDS):
        if proc.poll() is not None or time.monotonic() > deadline:
            raise RuntimeError(f"{name} failed to reach local model")
    if not server.release.is_set():
        # Wait for the CLI's session/index write before replying.
        time.sleep(SESSION_FLUSH_SECONDS)
        capture(name, home, "active")
        server.release.set()
    if proc.wait(timeout=TURN_TIMEOUT) != 0:
        raise RuntimeError(f"{name} exited {proc.returncode}")


def run_turn(name, server, command, cwd, env):
    home = Path(env["HOME"])
    output = home / "output"
    with output.open("wb") as log:
        proc = subprocess.Popen(command, cwd=cwd, env=env, stdout=log, stderr=log,
                                start_new_session=True, stdin=subprocess.DEVNULL)
        try:
            await_model(name, proc, server, home)
        finally:
            server.release.set()
            if proc.poll() is None:
                os.killpg(proc.pid, signal.SIGKILL)
                proc.wait()
    if b"READY" not in output.read_bytes():
        raise RuntimeError(f"{name} did not emit the mock answer")


def finish_session(name, home):
    if name in HOOKS:
        for event in HOOKS[name]:
            json.loads((OUT / "hooks" / name / f"{event}.json").read_bytes())
        return "Captured " + " and ".join(HOOKS[name]) + " command hooks"
    capture(name, home, "finished")
    active = CHECKS["active"][name]
    finished = CHECKS["finished"][name]
    if active[SESSION_ID] != finished[SESSION_ID]:
        raise RuntimeError("Session ID changed during the turn")
    return "Captured active and completed sessions"


def run_session(name, binary, home, cwd, env):
    with mock_model() as server:
        args = setup(name, home, cwd, server.url, env)
        turns = 2 if name == Harness.PI else 1
        # Pi can defer persistence until an assistant turn exists. Resume that
        # first exchange so even the second user message reaches disk.
        for turn in range(turns):
            server.started.clear()
            server.release.clear()
            if turn < turns - 1 or name in HOOKS:
                server.release.set()
            command = [binary, *(["--continue"] if turn else []), *args]
            run_turn(name, server, command, cwd, env)
        return finish_session(name, home)


def run_cli(name, spec, home, result):
    install = TOOLS / name / "node_modules"
    package = install / spec["package"]
    manifest = json.loads((package / "package.json").read_text())
    result.update(version=manifest["version"])
    cwd = home / "project"
    cwd.mkdir(parents=True)
    env = dict(os.environ, HOME=str(home), XDG_CONFIG_HOME=str(home / ".config"),
               XDG_DATA_HOME=str(home / ".local/share"), XDG_CACHE_HOME=str(home / ".cache"))
    binary = install / ".bin" / spec["bin"]
    if manifest.get("scripts", {}).get("postinstall"):
        subprocess.run(["npm", "run", "postinstall"], cwd=package, env=env, timeout=INSTALL_TIMEOUT,
                       check=True, stdout=subprocess.DEVNULL)
    def cli(*args):
        return subprocess.run([binary, *args], cwd=cwd, env=env, timeout=CLI_TIMEOUT, check=True,
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True).stdout
    if not cli("--version").strip():
        raise RuntimeError("Empty --version output")
    if name == Harness.CLAUDE:
        data = json.loads(cli("agents", "--json", "--all"))
        if not isinstance(data, list):
            raise ValueError("claude agents did not return a list")
        write(OUT / "claude.json", data)
        return f"Claude agents JSON ({len(data)} rows, no authenticated turn)"
    if name == Harness.GROK:
        schema = json.loads((TOOLS / "grok-schema.json").read_text())
        write(OUT / "grok-schema.json", schema)
        if not schema["valid"]:
            raise ValueError(f"Check upstream Grok event schema: {schema}")
        return run_session(name, binary, home, cwd, env) + " + upstream schema 1.0"
    if name == Harness.DROID:
        if "exec" not in cli("--help"):
            raise ValueError("Droid no longer advertises exec")
        return "CLI version + help only (no authorized turn)"
    return run_session(name, binary, home, cwd, env)


def probe(name, spec):
    if "skip" in spec:
        return {"status": "not tested", "detail": spec["skip"]}
    home = Path("/tmp") / name
    result = {}
    try:
        detail = run_cli(name, spec, home, result)
        result.update(status="ok", detail=detail)
    except Exception as exc:
        result.update(status="failed", detail=str(exc))
        traceback.print_exc()
        output = home / "output"
        if output.exists():
            print(repr(output.read_bytes()[-FAILURE_LOG_BYTES:]))
    return result


def main():
    reports = {}
    for name, spec in json.loads((TOOLS / "harnesses.json").read_text()).items():
        result = reports[name] = probe(name, spec)
        print(name, result)
        write(OUT / "checks.json", CHECKS)
        write(OUT / "report.json", reports)
    return int(any(item["status"] == "failed" for item in reports.values()))


if __name__ == "__main__":
    raise SystemExit(main())
