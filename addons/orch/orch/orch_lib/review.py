"""One review: snapshot, tests, reviewers in parallel, merge, verdict. Runs as a detached worker."""

import json
import os
import re
import secrets
import subprocess
import sys
import time
import tomllib
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

from . import agents as ag
from . import gitops
from . import verdict as vd

ORCH_DIR = ag.ORCH_DIR
DEFAULTS = {"reviewers": "others", "merger": "", "test": "", "setup": "", "timeout": "15m",
            "test_timeout": "20m"}
MAX_MERGE = 100  # more findings than this are not sent to the merger (all still count)
START_GRACE = 30  # seconds a new review may have no worker.pid yet (start was interrupted)


# ---- config and paths ---------------------------------------------------------------------------

def load_config(main):
    """~/.config/orch/config.toml only; a [project."<main checkout path>"] table overrides it.

    There is deliberately no config inside the project: a repo must never bring its own test
    or setup commands for orch to run.

    # ~/.config/orch/config.toml
    test = "npm test"
    [project."/Users/me/projects/api"]
    test = "uv run pytest"
    """
    cfg = dict(DEFAULTS)
    home = Path(os.environ.get("XDG_CONFIG_HOME") or Path.home() / ".config") / "orch" / "config.toml"
    if home.is_file():
        with open(home, "rb") as f:
            data = tomllib.load(f)
        projects = data.pop("project", {})
        cfg.update(data)
        cfg.update(projects.get(str(Path(main).resolve()), {}))
    return cfg


def orch_dir(main):
    """.orch/ in the main checkout, refusing symlinks so nothing orch writes or deletes lands
    elsewhere."""
    orch = Path(main) / ".orch"
    for path in (orch, orch / "reviews", orch / "wt"):
        if path.is_symlink():
            raise SystemExit(f"orch: {path} is a symlink; remove it")
    return orch


def seconds(value):
    """ "15m" => 900, "90s" => 90, "1h" => 3600, 300 => 300"""
    if isinstance(value, (int, float)):
        return int(value)
    value = str(value).strip()
    units = {"s": 1, "m": 60, "h": 3600}
    if value and value[-1] in units:
        return int(float(value[:-1]) * units[value[-1]])
    return int(value)


def reviews_dir(main):
    return orch_dir(main) / "reviews"


def review_dir(main, review_id):
    if not re.fullmatch(r"r-[a-zA-Z0-9-]+", review_id):
        raise gitops.GitError(f"invalid review ID: {review_id}")
    path = reviews_dir(main) / review_id
    if path.is_symlink():
        raise gitops.GitError(f"unexpected review symlink: {path}")
    return path


def new_id():
    return time.strftime("r-%m%d-%H%M-") + secrets.token_hex(2)


def pick_reviewers(all_agents, requested, self_agent):
    """ "others" = every installed agent except the driver; or an explicit "agy,codex".

    The driver is never one of them, also when a list names it.

    pick_reviewers(agents, "others", "claude")     =>  ["agy", "codex"]
    pick_reviewers(agents, "agy,codex", "codex")   =>  ["agy"]
    """
    if requested in (None, "", "others"):
        return [a for a in ag.installed(all_agents) if a != self_agent]
    parts = requested if isinstance(requested, list) else str(requested).split(",")
    names = list(dict.fromkeys(str(n).strip() for n in parts if str(n).strip()))
    unknown = [n for n in names if n not in all_agents]
    if unknown:
        raise SystemExit(f"orch: unknown agent(s): {', '.join(unknown)} (see agents.toml)")
    return [n for n in names if n != self_agent]


# ---- state --------------------------------------------------------------------------------------

def read_state(rdir):
    return json.loads((Path(rdir) / "state.json").read_text())


def write_json(path, data):
    """Atomic: write a temp file, then rename."""
    path = Path(path)
    tmp = path.with_name(f".{path.name}.{os.getpid()}.{secrets.token_hex(3)}.tmp")
    tmp.write_text(json.dumps(data, indent=2) + "\n")
    tmp.replace(path)


def update_state(rdir, **changes):
    state = read_state(rdir)
    state.update(changes)
    write_json(Path(rdir) / "state.json", state)
    return state


# ---- start --------------------------------------------------------------------------------------

def start(cwd, reviewers, self_agent=None, base=None, context="", prev=None, tests=True):
    """Prepares a review and starts the worker in the background. Returns (main, review_id).

    start(".", ["agy", "codex"], self_agent="claude")  =>  (Path("/repo"), "r-1216-2032-3fa1")
    """
    top = gitops.toplevel(cwd)
    main = gitops.main_checkout(top)
    gitops.ignore_orch(top)
    base_sha = gitops.base_commit(top, base)
    snap = gitops.snapshot(top)
    if not gitops.changed_files(top, base_sha, snap):
        raise SystemExit("orch: nothing to review (no changes against the base); use --base")
    previous = None
    if prev:
        prev_dir = review_dir(main, prev)
        try:
            prev_state = read_state(prev_dir)
            finished = isinstance(prev_state, dict) and prev_state.get("status") == "done"
        except (OSError, ValueError):
            finished = False
        if not finished or not (prev_dir / "findings.json").exists():
            raise SystemExit(f"orch: no finished review {prev} for --prev")
        previous = json.loads((prev_dir / "findings.json").read_text())
    review_id = new_id()
    rdir = review_dir(main, review_id)
    rdir.mkdir(parents=True)
    gitops.keep(top, review_id, snap)
    state = {
        "id": review_id, "status": "running", "created": time.time(), "checkout": str(top),
        "base": base_sha, "snapshot": snap, "self": self_agent, "reviewers": reviewers,
        "context": context, "prev": prev, "previous": previous, "tests": tests,
    }
    write_json(rdir / "state.json", state)
    # The pid goes to its own file, not state.json, which the worker is already writing.
    try:
        with open(rdir / "worker.log", "w") as log:
            proc = subprocess.Popen([sys.executable, str(ORCH_DIR / "orch"), "_work", review_id],
                                    cwd=main, stdin=subprocess.DEVNULL, stdout=log, stderr=log,
                                    start_new_session=True)
        (rdir / "worker.pid").write_text(str(proc.pid))
    except OSError as e:
        update_state(rdir, status="error", error=f"could not start the worker: {e}")
        raise SystemExit(f"orch: could not start the worker: {e}")
    return main, review_id


# ---- worker -------------------------------------------------------------------------------------

def work(main, review_id):
    """The detached worker. Always ends with status done or error in state.json."""
    rdir = review_dir(main, review_id)
    try:
        _work(main, rdir)
    except BaseException as e:  # noqa: BLE001 - the driver must never wait for a dead worker
        update_state(rdir, status="error", error=f"{type(e).__name__}: {e}", finished=time.time())
        raise


def _work(main, rdir):
    state = read_state(rdir)
    cfg = load_config(main)
    all_agents = ag.load_agents()
    top = Path(state["checkout"])
    snap, base = state["snapshot"], state["base"]
    wt_root = orch_dir(main) / "wt"
    wt_root.mkdir(parents=True, exist_ok=True)
    worktrees = []
    try:
        outcome = _steps(state, cfg, all_agents, top, snap, base, wt_root, worktrees, rdir)
    finally:
        for path in worktrees:
            gitops.remove_worktree(top, path)
    results, tests_ok, groups, note = outcome
    return finish(rdir, state, results, tests_ok, groups, note=note)


def _steps(state, cfg, all_agents, top, snap, base, wt_root, worktrees, rdir):
    """Tests, reviewers, merge. Returns (results, tests_ok, groups, note); no verdict yet."""
    # Tests first: no review tokens on code that doesn't pass.
    tests_ok = None
    if state.get("tests", True) and cfg.get("test"):
        path = wt_root / f"{state['id']}-tests"
        gitops.add_worktree(top, path, snap)
        worktrees.append(path)
        tests_ok = run_tests(cfg, path, rdir)
        update_state(rdir, tests_ok=tests_ok)
        if not tests_ok:
            return {}, tests_ok, [], "tests failed, review skipped"

    # Reviewers in parallel, each in its own detached worktree at the snapshot.
    prompt = review_prompt(base, state.get("context", ""), state.get("previous"))
    timeout_s = seconds(cfg.get("timeout", "15m"))
    paths = {}
    for name in state["reviewers"]:
        path = wt_root / f"{state['id']}-{name}"
        gitops.add_worktree(top, path, snap)
        worktrees.append(path)
        paths[name] = path

    def one(name):
        agent = dict(all_agents[name], name=name)
        result = ag.run(agent, prompt, ORCH_DIR / "schemas" / "review.json", paths[name],
                        rdir, timeout_s)
        problem = gitops.guard(paths[name], snap)
        if problem:
            result.update(ok=False, error=f"reviewer changed its checkout: {problem}")
        findings = clean_findings((result.get("answer") or {}).get("findings"))
        if result["ok"] and findings is None:
            result.update(ok=False, error="answer is not a valid findings list")
        result["findings"] = findings or []
        write_json(rdir / f"{name}.json", result)
        return name, result

    with ThreadPoolExecutor(max_workers=len(paths) or 1) as pool:
        results = dict(pool.map(one, paths))
    reviewers_ok = {n: r["ok"] for n, r in results.items()}
    keyed = vd.keyed({n: r["findings"] for n, r in results.items() if r["ok"]})

    # Merge: an agent proposes groups and dismissals; Python keeps every finding.
    merger_groups, note = None, ""
    ok_names = [n for n in state["reviewers"] if reviewers_ok.get(n)]
    if len(keyed) > MAX_MERGE:
        note = f"{len(keyed)} findings, too many to merge; not grouped"
    elif len(ok_names) > 1 and len(keyed) > 1:
        merger = cfg.get("merger") or ok_names[0]
        if merger not in all_agents:
            note = f"merger {merger} is not in agents.toml; findings not grouped"
        else:
            # Reuse a reviewer's checkout only if that reviewer left it clean.
            path = paths.get(merger) if reviewers_ok.get(merger) else None
            if path is None:
                path = wt_root / f"{state['id']}-merge-{merger}"
                gitops.add_worktree(top, path, snap)
                worktrees.append(path)
            merger_groups, note = merge(all_agents, merger, keyed, base, path, snap, rdir,
                                        timeout_s)
    groups = vd.build_groups(keyed, merger_groups)
    return results, tests_ok, groups, note


def run_tests(cfg, path, rdir):
    timeout_s = seconds(cfg.get("test_timeout", "20m"))
    with open(Path(rdir) / "tests.log", "w") as log:
        for step in ("setup", "test"):
            cmd = cfg.get(step)
            if not cmd:
                continue
            log.write(f"$ {cmd}\n")
            log.flush()
            try:
                code = ag.run_process(["bash", "-lc", cmd], path, log, subprocess.STDOUT, timeout_s)
            except subprocess.TimeoutExpired:
                log.write(f"\n{step} timed out after {timeout_s}s\n")
                return False
            if code != 0:
                log.write(f"\n{step} failed with exit {code}\n")
                return False
    return True


def merge(all_agents, merger, keyed, base, path, snap, rdir, timeout_s):
    listing = "\n".join(
        f"- {k} [{f['severity']}] {f.get('file', '')}:{f.get('line', 0)} {f['title']}: {f['detail']}"
        for k, f in keyed.items())
    prompt = template("merge.md", base=base, findings=listing)
    agent = dict(all_agents[merger], name=f"merge-{merger}")
    agent["parser"] = all_agents[merger].get("parser", merger)
    result = ag.run(agent, prompt, ORCH_DIR / "schemas" / "merge.json", path, rdir, timeout_s)
    if gitops.guard(path, snap):
        return None, "merger changed its checkout; findings not grouped"
    groups = (result.get("answer") or {}).get("groups")
    if not result["ok"] or not isinstance(groups, list):
        return None, f"merge failed ({result.get('error')}); findings not grouped"
    return groups, ""


def clean_findings(findings):
    """Checks the reviewer's findings. None (the reviewer counts as failed) if anything is
    malformed: a blocker must never be dropped or turned into a nit silently.

    clean_findings([{"title": "t", "severity": "blocking", ...}])  =>  [{...}]
    clean_findings([{"severity": "urgent"}])                       =>  None
    """
    if not isinstance(findings, list):
        return None
    out = []

    def text(value):
        return str(value or "").replace("\x00", "").strip()  # NUL can't go into a prompt argument

    for f in findings:
        if not isinstance(f, dict) or f.get("severity") not in ("blocking", "nit"):
            return None
        title = text(f.get("title")) or text(f.get("detail"))[:80]
        out.append({
            "title": title or "(no title)",
            "severity": f["severity"],
            "file": text(f.get("file")),
            "line": f.get("line") if isinstance(f.get("line"), int) else 0,
            "detail": text(f.get("detail")),
        })
    return out


def template(name, **values):
    """Fills {key} in a prompt file in one pass, so a value containing "{previous}" stays as is."""
    text = (ORCH_DIR / "prompts" / name).read_text()
    return re.sub(r"\{(\w+)\}", lambda m: values.get(m.group(1), m.group(0)), text)


def review_prompt(base, context, previous):
    ctx = f"What the author says the change is for:\n{context.strip()}\n" if context.strip() else ""
    prev = ""
    if previous:
        lines = []
        for g in previous.get("groups", []):
            lines.append(f"- {g['id']} {g['file']}:{g['line']} {g['title']}")
            detail = one_line(g["findings"][0].get("detail", ""), 300) if g.get("findings") else ""
            if detail:
                lines.append(f"  {detail}")  # the title alone may miss when the bug happens
        if lines:
            prev = ("Findings from the last review round. Check whether each is fixed; report again "
                    "only those that are not, plus anything new:\n" + "\n".join(lines) + "\n")
    return template("review.md", base=base, context=ctx, previous=prev)


def finish(rdir, state, results, tests_ok, groups, note=""):
    reviewers_ok = {n: r["ok"] for n, r in results.items()}
    verdict = vd.decide(reviewers_ok, tests_ok, groups)
    write_json(Path(rdir) / "findings.json", {"groups": groups})
    write_json(Path(rdir) / "verdict.json", {
        "verdict": verdict, "snapshot": state["snapshot"], "base": state["base"],
        "tests_ok": tests_ok, "note": note,
        "reviewers": {n: {"ok": r["ok"], "error": r.get("error"), "session": r.get("session"),
                          "findings": len(r.get("findings", []))} for n, r in results.items()},
    })
    update_state(rdir, status="done", verdict=verdict, finished=time.time())
    return verdict


# ---- output -------------------------------------------------------------------------------------

def one_line(value, limit):
    """Whitespace and newlines folded to single spaces, cut at limit characters.

    one_line("a\n  b", 280)  =>  "a b"
    """
    text = " ".join(str(value).split())
    return text[:limit] + "…" if len(text) > limit else text


def summary(main, review_id, detail_chars=280):
    """The short text the driver reads."""
    rdir = review_dir(main, review_id)
    state = read_state(rdir)
    if state["status"] != "done":
        return f"review {review_id}: {state['status']}" + (f" ({state.get('error')})" if state.get("error") else "")
    v = json.loads((rdir / "verdict.json").read_text())
    groups = json.loads((rdir / "findings.json").read_text())["groups"]
    blocking = sum(g["severity"] == "blocking" for g in groups)
    lines = [f"review {review_id}: {v['verdict']} ({blocking} blocking, {len(groups) - blocking} nit)"]
    who = ", ".join(f"{n} {'ok' if r['ok'] else 'FAILED: ' + str(r['error'])}" for n, r in v["reviewers"].items())
    tests = {None: "not run", True: "passed", False: "FAILED (see tests.log)"}[v["tests_ok"]]
    lines.append(f"reviewers: {who or '-'} | tests: {tests}")
    if v.get("note"):
        lines.append(f"note: {v['note']}")
    for g in groups:
        flags = []
        if g["disputed"]:
            sev = ", ".join(f"{f['agent']}: {f['severity']}" for f in g["findings"])
            flags.append(f"DISPUTED ({sev})")
        if g["dismiss"]:
            flags.append(f"merger suggests dismissing: {one_line(g['dismiss'], 160)}")
        where = one_line(f"{g['file']}:{g['line']}", 160) if g["file"] else "-"
        lines.append(f"{g['id']} [{', '.join(g['agents'])}] {where} {one_line(g['title'], 160)}"
                     + (f"  << {'; '.join(flags)}" if flags else ""))
        detail = one_line(g["findings"][0]["detail"], detail_chars)
        if detail:
            lines.append("   " + detail)
    lines.append(f"details: {rdir / 'findings.json'}")
    return "\n".join(lines)


EXIT = {vd.APPROVED: 0, vd.CHANGES: 10, vd.NEEDS_DECISION: 11, vd.INCOMPLETE: 12}
EXIT_RUNNING = 20


def wait(main, review_id, timeout_s):
    """Waits until the review is done or timeout_s passes. Returns (exit code, text)."""
    rdir = review_dir(main, review_id)
    if not (rdir / "state.json").exists():
        return 1, f"orch: no review {review_id}"
    deadline = time.time() + timeout_s
    while True:
        state = read_state(rdir)
        if state["status"] == "done":
            return EXIT[state["verdict"]], summary(main, review_id)
        if state["status"] == "error":
            return 1, summary(main, review_id)
        pid = _pid(rdir)
        if pid is None and time.time() - state.get("created", 0) > START_GRACE:
            if read_state(rdir)["status"] == "running":
                update_state(rdir, status="error", error="the worker never started (no worker.pid)")
            continue
        if pid and not _alive(pid):
            # It may have just finished: it writes state.json before it exits, so look again.
            if read_state(rdir)["status"] == "running":
                update_state(rdir, status="error", error="worker died; see worker.log")
            continue
        left = deadline - time.time()
        if left <= 0:
            elapsed = int(time.time() - state["created"])
            return EXIT_RUNNING, (f"review {review_id}: still running ({elapsed}s). "
                                  f"Run again: orch wait {review_id}")
        time.sleep(min(2, left))  # never past the deadline


def _pid(rdir):
    try:
        return int((Path(rdir) / "worker.pid").read_text())
    except (OSError, ValueError):
        return None


def _alive(pid):
    """Running and not a zombie. A dead worker can stay a zombie when nobody reaps it (a
    container whose PID 1 does not), and os.kill(pid, 0) still succeeds for a zombie."""
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    try:
        if Path(f"/proc/{pid}/stat").read_text().rsplit(")", 1)[1].split()[0] == "Z":
            return False
    except (OSError, IndexError):
        pass  # no /proc (macOS): fall back to waitpid below
    # A finished child of this process stays as a zombie until reaped; treat it as gone.
    try:
        return os.waitpid(pid, os.WNOHANG) == (0, 0)
    except ChildProcessError:
        return True
