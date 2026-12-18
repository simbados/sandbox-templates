"""Git helpers: base commit, a snapshot of uncommitted work, worktrees for reviewers, the guard."""

import os
import shutil
import subprocess
import tempfile
from pathlib import Path

# commit-tree needs an identity; the sandbox may have none, and the snapshot is never pushed.
IDENTITY = {"GIT_AUTHOR_NAME": "orch", "GIT_AUTHOR_EMAIL": "orch@localhost.invalid",
            "GIT_COMMITTER_NAME": "orch", "GIT_COMMITTER_EMAIL": "orch@localhost.invalid"}


class GitError(Exception):
    pass


def git(*args, cwd, env=None, check=True):
    proc = subprocess.run(["git", *args], cwd=cwd, capture_output=True, text=True,
                          env={**os.environ, **(env or {})})
    if check and proc.returncode != 0:
        raise GitError(f"git {' '.join(args)}: {proc.stderr.strip()}")
    return proc.stdout.strip()


def toplevel(cwd):
    """The checkout orch was called from: the main checkout or a driver's worktree."""
    return Path(git("rev-parse", "--show-toplevel", cwd=cwd))


def main_checkout(cwd):
    """The main checkout, also from a worktree. .orch/ lives there, shared by all worktrees."""
    common = Path(git("rev-parse", "--path-format=absolute", "--git-common-dir", cwd=cwd))
    return common.parent if common.name == ".git" else common


def ignore_orch(cwd):
    """Adds /.orch/ to .git/info/exclude (not .gitignore: nothing to commit, and .git/config may be
    locked by sbx-up, info/exclude is not)."""
    exclude = Path(git("rev-parse", "--path-format=absolute", "--git-path", "info/exclude", cwd=cwd))
    text = exclude.read_text() if exclude.exists() else ""
    if "/.orch/" not in text.splitlines():
        exclude.parent.mkdir(parents=True, exist_ok=True)
        exclude.write_text(text + ("" if text.endswith("\n") or not text else "\n") + "/.orch/\n")


def default_branch(cwd):
    """origin's default branch (origin/main), else a local main or master."""
    ref = git("rev-parse", "--abbrev-ref", "origin/HEAD", cwd=cwd, check=False)
    if ref and ref != "origin/HEAD":
        return ref
    for name in ("origin/main", "origin/master", "main", "master"):
        if git("rev-parse", "-q", "--verify", name + "^{commit}", cwd=cwd, check=False):
            return name
    raise GitError("no default branch found; pass --base")


def base_commit(cwd, base=None):
    """The commit the review compares against: --base, else where HEAD left the default branch."""
    if base:
        return git("rev-parse", "--verify", base + "^{commit}", cwd=cwd)
    return git("merge-base", "HEAD", default_branch(cwd), cwd=cwd)


def snapshot(cwd):
    """A commit of the current work, uncommitted and new files included, without touching the
    working tree, the index or the branch. (git stash create would miss new files.)

    snapshot(".")  =>  "4f2c…"  (parent: HEAD)
    """
    head = git("rev-parse", "HEAD", cwd=cwd)
    index = Path(git("rev-parse", "--path-format=absolute", "--git-path", "index", cwd=cwd))
    with tempfile.TemporaryDirectory(prefix="orch-index-") as tmp:
        tmp_index = Path(tmp) / "index"
        if index.exists():
            shutil.copy2(index, tmp_index)
        env = {"GIT_INDEX_FILE": str(tmp_index)}
        git("add", "-A", cwd=cwd, env=env)
        tree = git("write-tree", cwd=cwd, env=env)
    if tree == git("rev-parse", "HEAD^{tree}", cwd=cwd):
        return head
    return git("commit-tree", tree, "-p", head, "-m", "orch snapshot", cwd=cwd, env=IDENTITY)


def keep(cwd, review_id, commit):
    """A ref, so the snapshot survives git gc while the review exists."""
    git("update-ref", f"refs/orch/{review_id}", commit, cwd=cwd)


def drop(cwd, review_id):
    git("update-ref", "-d", f"refs/orch/{review_id}", cwd=cwd, check=False)


def changed_files(cwd, base, commit):
    return git("diff", "--name-only", base, commit, cwd=cwd).splitlines()


def add_worktree(cwd, path, commit):
    """A detached worktree at commit (detached: no branch, no tracking config to write)."""
    git("worktree", "add", "--detach", "-q", str(path), commit, cwd=cwd)


def remove_worktree(cwd, path):
    """Removes only this worktree (no global prune: that could drop other worktrees' records)."""
    git("worktree", "remove", "--force", str(path), cwd=cwd, check=False)
    shutil.rmtree(path, ignore_errors=True)


def guard(path, commit):
    """None if the worktree is still exactly at commit with a clean tree, else what changed."""
    try:
        head = git("rev-parse", "HEAD", cwd=path)
    except GitError as e:
        return f"cannot read HEAD: {e}"
    if head != commit:
        return f"HEAD moved to {head[:12]}"
    # Not git(): its strip() would eat the leading space of " M file" and cut the first name.
    proc = subprocess.run(["git", "status", "--porcelain", "--untracked-files=all"], cwd=path,
                          capture_output=True, text=True)
    if proc.returncode != 0:
        return f"git status failed: {proc.stderr.strip()}"
    lines = [line for line in proc.stdout.splitlines() if line]
    if lines:
        return "changed files: " + ", ".join(line[3:] for line in lines[:5])
    return None
