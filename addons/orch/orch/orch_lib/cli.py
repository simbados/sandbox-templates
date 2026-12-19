"""orch command line. See `orch -h`."""

import argparse
import json
import shutil
import subprocess
import sys
import tempfile
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

from . import agents as ag
from . import gitops
from . import review as rv

USAGE = """\
orch review [--self AGENT] [-r a,b] [--base REF] [--context TEXT] [--prev ID] [--no-tests] [--wait]
                         start a review of the current work (uncommitted changes included)
orch wait ID [--timeout 8m]  wait for the result; exit 0 approved, 10 changes,
                         11 needs_decision, 12 incomplete, 20 still running, 1 error
orch show ID             print a finished review again
orch                     list reviews (same as orch status)
orch doctor [-r a,b]     check that each agent can review (a tiny real review)
orch clean               remove finished reviews and their snapshot refs
"""


def main(argv=None):
    argv = sys.argv[1:] if argv is None else argv
    if not argv or argv[0] in ("status", "ls"):
        argv = ["status"]
    if argv[0] in ("-h", "--help", "help"):
        print(USAGE, end="")
        return 0
    if argv[0] == "_work":
        rv.work(gitops.main_checkout(Path.cwd()), argv[1])
        return 0
    commands = {"status": lambda _argv: status(), "review": cmd_review, "wait": cmd_wait, "show": cmd_show,
                "doctor": cmd_doctor, "clean": cmd_clean}
    if argv[0] not in commands:
        print(f"orch: unknown command {argv[0]}\n\n{USAGE}", end="", file=sys.stderr)
        return 2
    try:
        return commands[argv[0]](argv[1:])
    except gitops.GitError as e:
        print(f"orch: {e}", file=sys.stderr)
        return 1


def cmd_review(argv):
    p = argparse.ArgumentParser(prog="orch review")
    p.add_argument("--self", dest="self_agent", help="the driver; left out of the reviewers")
    p.add_argument("-r", "--reviewers", help="comma-separated agents (default: config, else others)")
    p.add_argument("--base", help="compare against this ref (default: merge-base with the default branch)")
    p.add_argument("--context", default="", help="what the change is for, in a sentence or two")
    p.add_argument("--prev", help="the previous review's ID, so reviewers check its findings")
    p.add_argument("--no-tests", action="store_true", help="skip the configured test command")
    p.add_argument("--wait", action="store_true", help="wait for the result (up to 8 min)")
    a = p.parse_args(argv)
    cwd = Path.cwd()
    main_dir = gitops.main_checkout(cwd)
    cfg = rv.load_config(main_dir)
    agents = ag.load_agents()
    if a.self_agent and a.self_agent not in agents:
        raise SystemExit(f"orch: unknown --self {a.self_agent} (see agents.toml)")
    reviewers = rv.pick_reviewers(agents, a.reviewers or cfg.get("reviewers"), a.self_agent)
    missing = [n for n in reviewers if not shutil.which(agents[n]["command"][0])]
    if missing:
        raise SystemExit(f"orch: not installed: {', '.join(missing)}")
    if not reviewers:
        raise SystemExit("orch: no reviewers (only the driver is installed?); use -r")
    main_dir, review_id = rv.start(cwd, reviewers, a.self_agent, a.base, a.context, a.prev,
                                   tests=not a.no_tests)
    print(f"review {review_id} started: {', '.join(reviewers)}")
    if a.wait:
        code, text = rv.wait(main_dir, review_id, 480)
        print(text)
        return code
    print(f"next: orch wait {review_id}")
    return 0


def cmd_wait(argv):
    p = argparse.ArgumentParser(prog="orch wait")
    p.add_argument("id")
    p.add_argument("--timeout", default="8m", help="give up waiting after this (default 8m)")
    a = p.parse_args(argv)
    code, text = rv.wait(gitops.main_checkout(Path.cwd()), a.id, rv.seconds(a.timeout))
    print(text)
    return code


def cmd_show(argv):
    if len(argv) != 1:
        raise SystemExit("usage: orch show ID")
    main_dir = gitops.main_checkout(Path.cwd())
    if not (rv.review_dir(main_dir, argv[0]) / "state.json").exists():
        raise SystemExit(f"orch: no review {argv[0]}")
    print(rv.summary(main_dir, argv[0]))
    return 0


def status():
    main_dir = gitops.main_checkout(Path.cwd())
    root = rv.reviews_dir(main_dir)
    rows = []
    for state_file in sorted(root.glob("*/state.json")) if root.exists() else []:
        try:
            s = json.loads(state_file.read_text())
            when = time.strftime("%m-%d %H:%M", time.localtime(s["created"]))
            result = s.get("verdict") or s["status"]
            rows.append(f"{s['id']}  {when}  {result:<15} {', '.join(s['reviewers'])}")
        except (OSError, ValueError, TypeError, KeyError, OverflowError):
            print(f"Skipping invalid review state: {state_file}", file=sys.stderr)
    print("\n".join(rows) if rows else "no reviews yet (orch review)")
    return 0


def cmd_clean(argv):
    main_dir = gitops.main_checkout(Path.cwd())
    root = rv.reviews_dir(main_dir)
    removed = 0
    for state_file in sorted(root.glob("r-*/state.json")) if root.exists() else []:
        rdir = state_file.parent
        try:
            s = json.loads(state_file.read_text())
        except (OSError, ValueError):
            continue
        if not isinstance(s, dict):
            continue
        # Only reviews orch made: a plain directory named like its ID, whose snapshot ref exists
        # (a repo can ship files under .orch/, but not refs).
        ref = gitops.git("rev-parse", "-q", "--verify", f"refs/orch/{rdir.name}", cwd=main_dir,
                         check=False)
        if (rdir.is_symlink() or s.get("id") != rdir.name or not ref
                or s.get("status") not in ("done", "error")):
            continue
        for path in (root.parent / "wt").glob(f"{rdir.name}-*"):
            print(f"Leftover review worktree, inspect before removal: {path}", file=sys.stderr)
        gitops.drop(main_dir, s["id"])
        shutil.rmtree(rdir)
        removed += 1
    print(f"removed {removed} review(s)")
    return 0


PLANTED = ("def average(xs):\n    return sum(xs) / len(xs)\n\n\n"
           "def percent(part, total):\n    # part as a percentage of total\n    return part / total * 10\n")


def cmd_doctor(argv):
    """Runs a tiny real review per agent on a throwaway repo with a planted bug."""
    p = argparse.ArgumentParser(prog="orch doctor")
    p.add_argument("-r", "--reviewers", help="comma-separated agents (default: all installed)")
    p.add_argument("--timeout", default="5m")
    a = p.parse_args(argv)
    agents = ag.load_agents()
    names = rv.pick_reviewers(agents, a.reviewers, None) if a.reviewers else ag.installed(agents)
    if not names:
        print("orch doctor: no agent from agents.toml is installed")
        return 1
    timeout_s = rv.seconds(a.timeout)
    prompt = rv.review_prompt("HEAD~1", "Adds percent().", None)

    def one(name):
        with tempfile.TemporaryDirectory(prefix=f"orch-doctor-{name}-") as tmp:
            repo, files = Path(tmp) / "repo", Path(tmp) / "files"
            repo.mkdir()
            files.mkdir()
            env = gitops.IDENTITY
            (repo / "calc.py").write_text(PLANTED.split("\n\n\n")[0] + "\n")
            for args in (["init", "-q"], ["add", "."], ["commit", "-qm", "base"]):
                gitops.git(*args, cwd=repo, env=env)
            (repo / "calc.py").write_text(PLANTED)
            gitops.git("commit", "-qam", "percent", cwd=repo, env=env)
            head = gitops.git("rev-parse", "HEAD", cwd=repo)
            started = time.time()
            r = ag.run(dict(agents[name], name=name), prompt, rv.ORCH_DIR / "schemas" / "review.json",
                       repo, files, timeout_s)
            secs = int(time.time() - started)
            problem = gitops.guard(repo, head)
            findings = rv.clean_findings((r.get("answer") or {}).get("findings"))
            if problem:
                return name, False, f"changed the repo: {problem}"
            if not r["ok"] or findings is None:
                return name, False, f"{r.get('error') or 'no findings list'} ({secs}s)"
            found = any(f["severity"] == "blocking" and f["file"].endswith("calc.py") for f in findings)
            return name, True, (f"{len(findings)} finding(s), planted bug "
                                f"{'found' if found else 'NOT found'}, {secs}s")

    print(f"checking {', '.join(names)} (a real review each, up to {a.timeout}) …", flush=True)
    with ThreadPoolExecutor(max_workers=len(names)) as pool:
        results = list(pool.map(one, names))
    for name, ok, text in results:
        print(f"{'ok  ' if ok else 'FAIL'} {name}: {text}")
    return 0 if all(ok for _, ok, _ in results) else 1


if __name__ == "__main__":
    sys.exit(main())
