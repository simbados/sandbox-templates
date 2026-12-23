"""Agent adapters: agents.toml says how to run each agent, a small parser per agent reads its answer."""

import json
import os
import re
import shutil
import signal
import subprocess
import tomllib
from pathlib import Path

ORCH_DIR = Path(__file__).resolve().parent.parent
PLACEHOLDER = re.compile(r"\{(\w+)\}")


def load_agents(path=None):
    """Reads agents.toml: {"claude": {"command": [...], "parser": "claude", "ok_exit": [0]}, ...}

    ORCH_AGENTS=/path/to/agents.toml replaces the shipped table (tests, experiments).
    """
    with open(path or os.environ.get("ORCH_AGENTS") or ORCH_DIR / "agents.toml", "rb") as f:
        return tomllib.load(f)


def installed(agents):
    """Agent names whose program is on PATH, in agents.toml order."""
    return [name for name, a in agents.items() if shutil.which(a["command"][0])]


def fill(command, values):
    """Replaces {placeholders} inside each argument. Unknown ones stay, values are not re-scanned.

    fill(["x", "-p", "{prompt}", "--s={schema_json}"], {"prompt": "hi {base}", "schema_json": "{}"})
      =>  ["x", "-p", "hi {base}", "--s={}"]
    """
    return [PLACEHOLDER.sub(lambda m: str(values.get(m.group(1), m.group(0))), arg) for arg in command]


def agy_allow_list(workdir):
    """agy denies unlisted tools in headless mode: allow reading and read-only git and shell tools."""
    tools = ["git diff", "git show", "git log", "git status", "git ls-files", "git blame",
             "git rev-parse", "git rev-list", "rg", "grep", "ls", "cat", "head", "wc"]
    allow = [f"read_file({workdir})"] + [f"command({t})" for t in tools]
    return {"permissions": {"allow": allow}}


def run(agent, prompt, schema_path, workdir, files_dir, timeout_s, retries=1):
    """Runs one agent headless in workdir and returns {"ok", "answer", "session", "error", "exit"}.

    Its raw event stream goes to files_dir/<name>.jsonl, stderr to files_dir/<name>.err. An
    attempt without any answer (e.g. agy picked a command outside its allow list, which headless
    mode can't ask about) is retried; a timeout is not.

    run({"name": "codex", "command": [...], "parser": "codex"}, prompt, schema, wt, rdir, 900)
      =>  {"ok": True, "answer": {"findings": [...]}, "session": "019…", "exit": 0, "error": None}
    """
    result = _run_once(agent, prompt, schema_path, workdir, files_dir, timeout_s)
    for attempt in range(retries):
        if result["answer"] is not None or result["exit"] is None:
            break
        _keep_attempt(files_dir, agent["name"], attempt + 1)
        result = _run_once(agent, prompt, schema_path, workdir, files_dir, timeout_s)
        result["attempts"] = attempt + 2
    return result


def _keep_attempt(files_dir, name, n):
    """Moves a failed attempt's files aside: codex.jsonl => codex.1.jsonl, so a retry can't
    overwrite what went wrong."""
    for ext in ("jsonl", "err", "out"):
        path = Path(files_dir) / f"{name}.{ext}"
        if path.exists():
            path.replace(Path(files_dir) / f"{name}.{n}.{ext}")


def _run_once(agent, prompt, schema_path, workdir, files_dir, timeout_s):
    name = agent["name"]
    files_dir = Path(files_dir)
    out_file = files_dir / f"{name}.out"
    allow_file = files_dir / f"{name}.allow.json"
    allow_file.write_text(json.dumps(agy_allow_list(workdir)))
    schema_text = Path(schema_path).read_text()
    cmd = fill(agent["command"], {
        "prompt": prompt,
        "schema_json": json.dumps(json.loads(schema_text)),
        "schema_file": str(schema_path),
        "out": str(out_file),
        "allow_list": str(allow_file),
        "timeout_s": timeout_s,
    })
    log = files_dir / f"{name}.jsonl"
    err = files_dir / f"{name}.err"
    try:
        with open(log, "w") as stdout, open(err, "w") as stderr:
            code = run_process(cmd, workdir, stdout, stderr, timeout_s, env=_env())
    except subprocess.TimeoutExpired:
        return {"ok": False, "answer": None, "session": None, "exit": None,
                "error": f"timed out after {timeout_s}s"}
    except (OSError, ValueError) as e:  # ValueError: a NUL byte in an argument
        return {"ok": False, "answer": None, "session": None, "exit": None, "error": str(e)}
    answer, session = PARSERS[agent.get("parser", name)](log.read_text(errors="replace"), out_file)
    if not isinstance(answer, dict):  # valid JSON but not an object ([] or "error")
        answer = None
    ok_exit = agent.get("ok_exit", [0])
    if answer is None:
        tail = err.read_text(errors="replace").strip().splitlines()[-3:]
        return {"ok": False, "answer": None, "session": session, "exit": code,
                "error": f"no valid answer (exit {code}) " + " | ".join(tail)}
    if code not in ok_exit:
        return {"ok": False, "answer": answer, "session": session, "exit": code,
                "error": f"exit {code}"}
    return {"ok": True, "answer": answer, "session": session, "exit": code, "error": None}


def run_process(cmd, cwd, stdout, stderr, timeout_s, env=None):
    """Runs cmd in its own process group; on timeout kills the whole group (agent helpers, test
    runners started by bash -lc), then raises TimeoutExpired. Returns the exit code."""
    proc = subprocess.Popen(cmd, cwd=cwd, stdin=subprocess.DEVNULL, stdout=stdout, stderr=stderr,
                            env=env, start_new_session=True)
    try:
        return proc.wait(timeout=timeout_s)
    except subprocess.TimeoutExpired:
        try:
            os.killpg(proc.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        proc.wait()
        raise


def _env():
    env = dict(os.environ)
    env["BRAIN_SKIP_HOOKS"] = "1"  # leave task prompts and reminders for the driver
    env.pop("CLAUDECODE", None)  # a reviewer claude started from a claude driver is its own session
    return env


def _lines(text):
    for line in text.splitlines():
        line = line.strip()
        if line.startswith("{"):
            try:
                yield json.loads(line)
            except json.JSONDecodeError:
                continue


def parse_claude(text, _out_file=None):
    """claude --output-format stream-json: the "result" event has structured_output and session_id."""
    answer = session = None
    for ev in _lines(text):
        session = ev.get("session_id") or session
        if ev.get("type") == "result":
            if "structured_output" in ev:
                answer = ev["structured_output"]
            else:
                answer = _json_block(ev.get("result", "")) or answer
    return answer, session


def parse_agy(text, _out_file=None):
    """agy --output-format stream-json: init has conversation_id, the result event structured_output."""
    answer = session = None
    for ev in _lines(text):
        if ev.get("event") == "init":
            session = ev.get("conversation_id") or session
        if ev.get("event") == "result":
            result = ev.get("result")
            if not isinstance(result, dict):
                continue
            if "structured_output" in result:
                answer = result["structured_output"]
            else:
                answer = _json_block(result.get("response", "")) or answer
    return answer, session


def parse_codex(text, out_file=None):
    """codex exec --json: thread.started has thread_id; -o writes the final answer to a file."""
    session = None
    for ev in _lines(text):
        if ev.get("type") == "thread.started":
            session = ev.get("thread_id") or session
    answer = None
    if out_file and Path(out_file).exists():
        raw = Path(out_file).read_text(errors="replace")
        try:
            answer = json.loads(raw)
        except json.JSONDecodeError:
            answer = _json_block(raw)
    return answer, session


def _json_block(text):
    """Fallback: the last ```json block, or the whole text if there is none, as JSON. Only that
    one: an earlier block may be an example, so a broken last block is no answer (None).

    _json_block('e.g. ```{"findings": []}``` ... ```{"findings": [broken``` ')  =>  None
    """
    if not isinstance(text, str) or not text.strip():
        return None
    blocks = re.findall(r"```(?:json)?\s*(.*?)\s*```", text, re.S)
    try:
        return json.loads(blocks[-1] if blocks else text.strip())
    except json.JSONDecodeError:
        return None


PARSERS = {"claude": parse_claude, "agy": parse_agy, "codex": parse_codex}
