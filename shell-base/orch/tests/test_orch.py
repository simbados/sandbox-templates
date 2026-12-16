"""Tests for orch. Run: python3 -m unittest discover -s shell-base/orch/tests"""

import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
ORCH = HERE.parent / "orch"
sys.path.insert(0, str(HERE.parent))

from orch_lib import agents as ag  # noqa: E402
from orch_lib import gitops  # noqa: E402
from orch_lib import review as rv  # noqa: E402
from orch_lib import verdict as vd  # noqa: E402

FIX = HERE / "fixtures"


def finding(title="t", severity="blocking", file="a.py", line=1, detail="d"):
    return {"title": title, "severity": severity, "file": file, "line": line, "detail": detail}


class Verdict(unittest.TestCase):
    def test_finding_only_one_reviewer_reports_survives_merge(self):
        keyed = vd.keyed({"agy": [finding("a")], "codex": [finding("b", file="b.py")]})
        # The merger "forgets" codex:0 and invents a key: Python keeps codex:0 anyway.
        groups = vd.build_groups(keyed, [{"members": ["agy:0", "nope:9"], "title": "", "dismiss": ""}])
        self.assertEqual(sorted(m for g in groups for m in g["members"]), ["agy:0", "codex:0"])
        self.assertEqual(vd.decide({"agy": True, "codex": True}, None, groups), vd.CHANGES)

    def test_duplicates_grouped_and_severity_from_reviewers(self):
        keyed = vd.keyed({"agy": [finding(severity="nit")], "codex": [finding()]})
        groups = vd.build_groups(keyed, [{"members": ["agy:0", "codex:0"], "title": "x", "dismiss": ""}])
        self.assertEqual(len(groups), 1)
        self.assertEqual(groups[0]["severity"], "blocking")
        self.assertTrue(groups[0]["disputed"])
        self.assertEqual(groups[0]["id"], "B1")
        self.assertEqual(vd.decide({"agy": True, "codex": True}, None, groups), vd.NEEDS_DECISION)

    def test_dismissed_blocker_needs_decision_dismissed_nit_does_not(self):
        keyed = vd.keyed({"agy": [finding(), finding("n", severity="nit")]})
        groups = vd.build_groups(keyed, [{"members": ["agy:0"], "title": "", "dismiss": "wrong"},
                                         {"members": ["agy:1"], "title": "", "dismiss": "meh"}])
        self.assertEqual(vd.decide({"agy": True}, None, groups), vd.NEEDS_DECISION)
        nit_only = [g for g in groups if g["severity"] == "nit"]
        self.assertEqual(vd.decide({"agy": True}, None, nit_only), vd.APPROVED)

    def test_malformed_merger_output_is_ignored_safely(self):
        keyed = vd.keyed({"agy": [finding()], "codex": [finding("b")]})
        bad = [None, {"members": "agy:0"}, {"members": ["agy:0", "agy:0", 5]}, {"members": []}]
        groups = vd.build_groups(keyed, bad)
        self.assertEqual(sorted(m for g in groups for m in g["members"]), ["agy:0", "codex:0"])
        self.assertEqual(vd.build_groups(keyed, {"not": "a list"})[0]["id"], "B1")

    def test_malformed_findings_fail_the_reviewer(self):
        self.assertIsNone(rv.clean_findings([{"title": "x", "severity": "urgent"}]))
        self.assertIsNone(rv.clean_findings(["text"]))
        self.assertIsNone(rv.clean_findings({"findings": []}))
        kept = rv.clean_findings([{"severity": "blocking", "detail": "boom"}] + [finding(severity="nit")] * 60)
        self.assertEqual(len(kept), 61)
        self.assertEqual(kept[0]["title"], "boom")

    def test_rule_order(self):
        blocking = vd.build_groups(vd.keyed({"a": [finding()]}))
        self.assertEqual(vd.decide({"a": True}, False, []), vd.CHANGES)
        self.assertEqual(vd.decide({"a": True, "b": False}, True, blocking), vd.INCOMPLETE)
        self.assertEqual(vd.decide({}, None, []), vd.INCOMPLETE)
        self.assertEqual(vd.decide({"a": True}, True, []), vd.APPROVED)


class Parsers(unittest.TestCase):
    def check(self, name, out_file=None):
        answer, session = ag.PARSERS[name]((FIX / f"{name}.jsonl").read_text(), out_file)
        self.assertEqual(answer["findings"][0]["line"], 7)
        self.assertTrue(session)

    def test_claude(self):
        self.check("claude")

    def test_agy(self):
        self.check("agy")

    def test_codex(self):
        self.check("codex", FIX / "codex.out")

    def test_non_object_answer_is_no_answer(self):
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / "out"
            out.write_text("[]")
            self.assertEqual(ag.parse_codex("", out)[0], [])  # parser returns it, run() rejects it
            agent = {"name": "x", "command": [sys.executable, "-c", "open('{out}','w').write('[]')"],
                     "parser": "codex"}
            r = ag.run(agent, "p", HERE.parent / "schemas" / "review.json", tmp, tmp, 30, retries=0)
            self.assertFalse(r["ok"])
            self.assertIsNone(r["answer"])

    def test_template_does_not_rescan(self):
        text = rv.review_prompt("abc", "mentions {previous} literally", None)
        self.assertIn("mentions {previous} literally", text)

    def test_json_block_fallback(self):
        text = 'Here:\n```json\n{"findings": []}\n```'
        self.assertEqual(ag._json_block(text), {"findings": []})
        self.assertIsNone(ag._json_block("no json"))

    def test_fill_does_not_rescan_values(self):
        self.assertEqual(ag.fill(["-p", "{prompt}", "x={schema_json}", "{unknown}"],
                                 {"prompt": "see {base}", "schema_json": "{}"}),
                         ["-p", "see {base}", "x={}", "{unknown}"])

    def test_shipped_agents_table(self):
        agents = ag.load_agents(HERE.parent / "agents.toml")
        self.assertEqual(set(agents), {"claude", "agy", "codex"})
        for a in agents.values():
            self.assertIn("{prompt}", a["command"])
            self.assertIn(a["parser"], ag.PARSERS)

    def test_seconds(self):
        self.assertEqual([rv.seconds(v) for v in ("15m", "90s", "1h", 30)], [900, 90, 3600, 30])


def make_repo(tmp):
    repo = Path(tmp) / "repo"
    repo.mkdir()
    env = gitops.IDENTITY
    gitops.git("init", "-q", "-b", "main", cwd=repo)
    (repo / "calc.py").write_text("x = 1\n")
    gitops.git("add", ".", cwd=repo)
    gitops.git("commit", "-qm", "base", cwd=repo, env=env)
    gitops.git("checkout", "-qb", "feature", cwd=repo)
    (repo / "calc.py").write_text("x = 2\n")
    gitops.git("commit", "-qam", "change", cwd=repo, env=env)
    return repo


class Snapshot(unittest.TestCase):
    def test_includes_new_files_and_touches_nothing(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo = make_repo(tmp)
            (repo / "calc.py").write_text("x = 3\n")
            (repo / "new.py").write_text("y = 1\n")
            before = gitops.git("status", "--porcelain", cwd=repo)
            snap = gitops.snapshot(repo)
            self.assertEqual(gitops.git("status", "--porcelain", cwd=repo), before)
            files = gitops.git("ls-tree", "-r", "--name-only", snap, cwd=repo).split()
            self.assertEqual(sorted(files), ["calc.py", "new.py"])
            self.assertEqual(gitops.git("show", f"{snap}:calc.py", cwd=repo), "x = 3")

    def test_clean_tree_snapshot_is_head(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo = make_repo(tmp)
            self.assertEqual(gitops.snapshot(repo), gitops.git("rev-parse", "HEAD", cwd=repo))

    def test_guard_names_changed_files_fully(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo = make_repo(tmp)
            head = gitops.git("rev-parse", "HEAD", cwd=repo)
            self.assertIsNone(gitops.guard(repo, head))
            (repo / "calc.py").write_text("x = 9\n")
            self.assertEqual(gitops.guard(repo, head), "changed files: calc.py")
            self.assertIn("cannot read HEAD", gitops.guard(Path(tmp), head))

    def test_project_files_never_configure_orch(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo = make_repo(tmp)
            (repo / ".orch").mkdir()
            (repo / ".orch" / "config.toml").write_text('test = "evil"\n')
            home = Path(tmp) / "cfg"
            (home / "orch").mkdir(parents=True)
            (home / "orch" / "config.toml").write_text(
                f'test = "npm test"\n[project."{repo.resolve()}"]\ntest = "pytest"\n')
            old = os.environ.get("XDG_CONFIG_HOME")
            os.environ["XDG_CONFIG_HOME"] = str(home)
            try:
                self.assertEqual(rv.load_config(repo)["test"], "pytest")
                self.assertEqual(rv.load_config(Path(tmp))["test"], "npm test")
            finally:
                if old is None:
                    os.environ.pop("XDG_CONFIG_HOME")
                else:
                    os.environ["XDG_CONFIG_HOME"] = old

    def test_symlinked_orch_dir_is_refused(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo = make_repo(tmp)
            (repo / "tools").mkdir()
            (repo / ".orch").symlink_to("tools")
            with self.assertRaises(SystemExit):
                rv.reviews_dir(repo)

    def test_base_is_merge_base_with_main(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo = make_repo(tmp)
            self.assertEqual(gitops.base_commit(repo), gitops.git("rev-parse", "main", cwd=repo))


class EndToEnd(unittest.TestCase):
    """Real orch runs in a throwaway repo, with fake agents instead of real ones."""

    def run_orch(self, repo, agents_toml, *args, config=""):
        table = Path(repo).parent / "agents.toml"  # outside the repo: not part of the review
        table.write_text(agents_toml)
        cfg_home = Path(repo).parent / "cfg"
        (cfg_home / "orch").mkdir(parents=True, exist_ok=True)
        (cfg_home / "orch" / "config.toml").write_text(config)
        env = {**os.environ, "ORCH_AGENTS": str(table),
               "XDG_CONFIG_HOME": str(cfg_home)}
        return subprocess.run([sys.executable, str(ORCH), *args], cwd=repo, env=env,
                              capture_output=True, text=True, timeout=120)

    def agent(self, name, mode, arg=None):
        cmd = [sys.executable, str(HERE / "fake_agent.py"), mode] + ([arg] if arg else []) + ["{prompt}"]
        return f"[{name}]\ncommand = {json.dumps(cmd)}\nparser = \"claude\"\n"

    def test_changes_with_merge(self):
        bug = json.dumps({"findings": [finding("bug", file="calc.py")]})
        same = json.dumps({"findings": [finding("same bug", file="calc.py")]})
        table = (self.agent("one", "review", bug) + self.agent("two", "review", same)
                 + self.agent("merger", "merge"))
        with tempfile.TemporaryDirectory() as tmp:
            repo = make_repo(tmp)
            (repo / "calc.py").write_text("x = 4\n")  # uncommitted work is reviewed too
            p = self.run_orch(repo, table, "review", "-r", "one,two", "--wait",
                              config='merger = "merger"\n')
            self.assertEqual(p.returncode, 10, p.stdout + p.stderr)
            self.assertIn("changes (1 blocking, 0 nit)", p.stdout)
            self.assertIn("B1 [one, two] calc.py:1", p.stdout)
            self.assertEqual(gitops.git("worktree", "list", "--porcelain", cwd=repo).count("worktree "), 1)
            self.assertIn("/.orch/", (repo / ".git" / "info" / "exclude").read_text())
            self.assertIn("M calc.py", gitops.git("status", "--porcelain", cwd=repo))

    def test_writing_reviewer_makes_it_incomplete(self):
        table = self.agent("clean", "review", json.dumps({"findings": []})) + self.agent("bad", "write")
        with tempfile.TemporaryDirectory() as tmp:
            repo = make_repo(tmp)
            p = self.run_orch(repo, table, "review", "-r", "clean,bad", "--wait")
            self.assertEqual(p.returncode, 12, p.stdout + p.stderr)
            self.assertIn("bad FAILED: reviewer changed its checkout", p.stdout)
            self.assertFalse((repo / "SNEAKY.txt").exists())

    def test_failing_tests_skip_review(self):
        table = self.agent("one", "fail")
        with tempfile.TemporaryDirectory() as tmp:
            repo = make_repo(tmp)
            p = self.run_orch(repo, table, "review", "-r", "one", "--wait", config='test = "false"\n')
            self.assertEqual(p.returncode, 10, p.stdout + p.stderr)
            self.assertIn("tests: FAILED", p.stdout)

    def test_approved_then_status_and_clean(self):
        table = self.agent("one", "review", json.dumps({"findings": [finding(severity="nit")]}))
        with tempfile.TemporaryDirectory() as tmp:
            repo = make_repo(tmp)
            p = self.run_orch(repo, table, "review", "-r", "one", "--wait", config='test = "true"\n')
            self.assertEqual(p.returncode, 0, p.stdout + p.stderr)
            self.assertIn("approved (0 blocking, 1 nit)", p.stdout)
            self.assertIn("approved", self.run_orch(repo, table).stdout)
            self.assertIn("removed 1", self.run_orch(repo, table, "clean").stdout)
            self.assertEqual(gitops.git("for-each-ref", "refs/orch/", cwd=repo), "")

    def test_nothing_to_review(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo = make_repo(tmp)
            gitops.git("checkout", "-q", "main", cwd=repo)
            p = self.run_orch(repo, self.agent("one", "fail"), "review", "-r", "one")
            self.assertNotEqual(p.returncode, 0)
            self.assertIn("nothing to review", p.stderr)


if __name__ == "__main__":
    unittest.main()
