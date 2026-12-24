#!/usr/bin/env python3
"""Install from a trusted host-only clone. Run with python3 -I scripts/install-host.py."""
import argparse
import os
from pathlib import Path
import re
import subprocess
import tempfile

SOURCE = Path(__file__).resolve().parents[1]
COMMANDS = ("sbx-up", "sbx-work", "sbx-gh-token")
SCRIPTS = tuple("bin/" + name for name in COMMANDS) + ("lib/sandbox.sh",)
FILES = SCRIPTS + ("agents", "shell-base",
         "personal", "addons", "project-template", "host/shortcuts.fish", "host/rex", "scripts/export-work.sh")
# Links below ~/.config into the release. Optional: they never stop the commands from updating.
CONFIG = {"rex/workspaces.lua": "host/rex/workspaces.lua", "fish/functions/rr.fish": "host/rex/rr.fish"}


def git(*args):
    env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
    return subprocess.check_output(["git", "--no-replace-objects", *args], cwd=SOURCE, env=env)


# Example: stage("ab12...", staging) copies regular tracked files from that commit.
def stage(commit, dest):
    entries = git("ls-tree", "-rz", commit, "--", *FILES)
    for entry in entries.split(b"\0"):
        if not entry:
            continue
        meta, name = entry.split(b"\t", 1)
        mode, kind, oid = meta.decode().split()
        path = Path(os.fsdecode(name))
        if kind != "blob" or mode not in ("100644", "100755") or path.is_absolute() or ".." in path.parts:
            raise SystemExit(f"Refusing non-regular or unsafe entry: {path}")
        target = dest / path
        target.parent.mkdir(parents=True, exist_ok=True)
        with target.open("xb") as f:
            f.write(git("cat-file", "blob", oid))
        target.chmod(int(mode[-3:], 8))
    for file in SCRIPTS + ("personal/session.env", "shell-base/shell-base.yaml",
                 "shell-base/shell-base.dockerfile", "agents/claude.ref", "agents/codex.ref",
                 "agents/antigravity.ref"):
        if not (dest / file).is_file():
            raise SystemExit(f"Incomplete release: missing {file}")
    for command in COMMANDS:
        if not os.access(dest / "bin" / command, os.X_OK):
            raise SystemExit(f"Command is not executable: {command}")
    for script in SCRIPTS:
        subprocess.run(["/bin/bash", "-n", str(dest / script)], check=True)
    (dest / "REVISION").write_text(commit + "\n")


# Links the Rex files after the new release is active. A problem here is printed, never raised.
# Example: link_config(home / ".config", current, False, release.name) creates
#   ~/.config/rex/workspaces.lua -> .../current/host/rex/workspaces.lua
# A symlinked folder (dotfile managers) can lead into a repo that a sandbox mounts, so nothing is written there.
def link_config(config, current, replace, suffix):
    for name, file in CONFIG.items():
        path, target = config / name, current / file
        folders = [config, *reversed([p for p in path.parents if config in p.parents])]
        try:
            linked = next((folder for folder in folders if folder.is_symlink()), None)
            ours = path.is_symlink() and os.readlink(path) == str(target)
            if not target.exists():  # a release from before host/rex
                if ours and linked:
                    print(f"{path} leads nowhere now, this release has no {file}. Remove it yourself: {linked} is a symlink")
                elif ours:
                    path.unlink()
                    print(f"Removed {path}: this release has no {file}")
                if ours and path.suffix == ".lua":
                    print("Rex can't load its config while init.lua requires it: comment that part out, then rex config reload")
                continue
            if ours:
                continue
            if linked:
                print(f"Skipped {path}: {linked} is a symlink. To link it yourself: ln -s '{target}' '{path}'")
                continue
            for folder in folders:
                folder.mkdir(mode=0o700, exist_ok=True)
            if path.is_symlink() or path.exists():
                if not replace or not (path.is_symlink() or path.is_file()):
                    print(f"Skipped {path}: it exists. Inspect it, then use --replace to back it up")
                    continue
                backup = path.with_name("." + path.name + ".bak-" + suffix)
                path.rename(backup)
                print(f"Saved {path} as {backup}")
            path.symlink_to(target)
        except OSError as error:
            print(f"Skipped {path}: {error}")


# Example: install(False) refuses to replace an unmanaged ~/.local/bin/sbx-up.
def install(replace, revision="HEAD"):
    if revision != "HEAD" and not re.fullmatch("[0-9a-f]{40}", revision):
        raise SystemExit("Supply a full reviewed commit ID")
    if Path(os.fsdecode(git("rev-parse", "--show-toplevel").rstrip(b"\n"))).resolve() != SOURCE:
        raise SystemExit("Run the installer from a trusted host clone")
    commit = git("rev-parse", "--verify", revision + "^{commit}").decode().strip()
    local = Path.home().resolve() / ".local"
    store = local / "share" / "sbx-templates"
    commands = local / "bin"
    current = store / "current"
    for folder in (local, local / "share", store, commands):
        if folder.is_symlink():
            raise SystemExit(f"Refusing symlinked install directory: {folder}")
        folder.mkdir(mode=0o700, exist_ok=True)
    if current.exists() and not current.is_symlink():
        raise SystemExit(f"Expected a symlink at {current}")

    links = {}
    for name in COMMANDS:
        path = commands / name
        target = current / "bin" / name
        if path.is_symlink() and os.readlink(path) == str(target):
            continue
        if path.is_symlink() or path.exists():
            if not replace or not (path.is_symlink() or path.is_file()):
                raise SystemExit(f"{path} exists. Inspect it, then use --replace to back it up.")
        links[path] = target

    # Stage on the same filesystem. Existing launchers stay on the last complete release.
    with tempfile.TemporaryDirectory(dir=store) as tmp:
        staged = Path(tmp) / "bundle"
        staged.mkdir()
        stage(commit, staged)
        release = store / (commit[:12] + "-" + Path(tmp).name)
        staged.rename(release)
        pointer = Path(tmp) / "current"
        pointer.symlink_to(release.name)
        pointer.replace(current)
    for path, target in links.items():
        if path.is_symlink() or path.exists():
            backup = commands / ("." + path.name + ".bak-" + release.name)
            path.rename(backup)
            print(f"Saved {path} as {backup}")
        path.symlink_to(target)
    print(f"Installed {commit} in {release}")
    link_config(local.parent / ".config", current, replace, release.name)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--replace", action="store_true", help="back up existing launcher files or links")
    parser.add_argument("--revision", default="HEAD", help="full local commit ID (defaults to HEAD)")
    args = parser.parse_args()
    install(args.replace, args.revision)
