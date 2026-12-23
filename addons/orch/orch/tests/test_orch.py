"""Tests for orch. Run: python3 -m unittest discover -s addons/orch/orch/tests"""

import json
import os
import subprocess
import sys
import tempfile
import time
import unittest
from unittest import mock
from pathlib import Path

HERE = Path(__file__).resolve().parent
ORCH = HERE.parent / "orch"
sys.path.insert(0, str(HERE.parent))

from orch_lib import agents as ag  # noqa: E402
from orch_lib import gitops  # noqa: E402
from orch_lib import review as rv  # noqa: E402
from orch_lib import verdict as vd  # noqa: E402

sys.path.insert(0, str(HERE))
from spec import spec  # noqa: E402

FIX = HERE / "fixtures"


def finding(title="t", severity="blocking", file="a.py", line=1, detail="d"):
    return {"title": title, "severity": severity, "file": file, "line": line, "detail": detail}


class Verdict(unittest.TestCase):
    @spec("V1")
    def test_finding_only_one_reviewer_reports_survives_merge(self):
        keyed = vd.keyed({"agy": [finding("a")], "codex": [finding("b", file="b.py")]})
        # The merger "forgets" codex:0 and invents a key: Python keeps codex:0 anyway.
        groups = vd.build_groups(keyed, [{"members": ["agy:0", "nope:9"], "title": "", "dismiss": ""}])
        self.assertEqual(sorted(m for g in groups for m in g["members"]), ["agy:0", "codex:0"])
        self.assertEqual(vd.decide({"agy": True, "codex": True}, None, groups), vd.CHANGES)

    @spec("V2", "V3", "V4")
    def test_duplicates_grouped_and_severity_from_reviewers(self):
        keyed = vd.keyed({"agy": [finding(severity="nit")], "codex": [finding()]})
        groups = vd.build_groups(keyed, [{"members": ["agy:0", "codex:0"], "title": "x", "dismiss": ""}])
        self.assertEqual(len(groups), 1)
        self.assertEqual(groups[0]["severity"], "blocking")
        self.assertTrue(groups[0]["disputed"])
        self.assertEqual(groups[0]["id"], "B1")
        self.assertEqual(vd.decide({"agy": True, "codex": True}, None, groups), vd.NEEDS_DECISION)

    @spec("V5", "V7")
    def test_dismissed_blocker_needs_decision_dismissed_nit_does_not(self):
        keyed = vd.keyed({"agy": [finding(), finding("n", severity="nit")]})
        groups = vd.build_groups(keyed, [{"members": ["agy:0"], "title": "", "dismiss": "wrong"},
                                         {"members": ["agy:1"], "title": "", "dismiss": "meh"}])
        self.assertEqual(vd.decide({"agy": True}, None, groups), vd.NEEDS_DECISION)
        nit_only = [g for g in groups if g["severity"] == "nit"]
        self.assertEqual(vd.decide({"agy": True}, None, nit_only), vd.APPROVED)

    @spec("V1")
    def test_malformed_merger_output_is_ignored_safely(self):
        keyed = vd.keyed({"agy": [finding()], "codex": [finding("b")]})
        bad = [None, {"members": "agy:0"}, {"members": ["agy:0", "agy:0", 5]}, {"members": []}]
        groups = vd.build_groups(keyed, bad)
        self.assertEqual(sorted(m for g in groups for m in g["members"]), ["agy:0", "codex:0"])
        self.assertEqual(vd.build_groups(keyed, {"not": "a list"})[0]["id"], "B1")

    @spec("F1", "F2", "F3")
    def test_malformed_findings_fail_the_reviewer(self):
        self.assertIsNone(rv.clean_findings([{"title": "x", "severity": "urgent"}]))
        self.assertIsNone(rv.clean_findings(["text"]))
        self.assertIsNone(rv.clean_findings({"findings": []}))
        kept = rv.clean_findings([{"severity": "blocking", "detail": "boom"}] + [finding(severity="nit")] * 60)
        self.assertEqual(len(kept), 61)
        self.assertEqual(kept[0]["title"], "boom")

    @spec("V5")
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

    @spec("A1")
    def test_claude(self):
        self.check("claude")

    @spec("A1")
    def test_agy(self):
        self.check("agy")

    @spec("A1")
    def test_codex(self):
        self.check("codex", FIX / "codex.out")

    @spec("A2")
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

    @spec("A6")
    def test_template_does_not_rescan(self):
        text = rv.review_prompt("abc", "mentions {previous} literally", None)
        self.assertIn("mentions {previous} literally", text)

    @spec("A1")
    def test_json_block_fallback(self):
        text = 'Here:\n```json\n{"findings": []}\n```'
        self.assertEqual(ag._json_block(text), {"findings": []})
        self.assertIsNone(ag._json_block("no json"))

    @spec("A9", "D2")
    def test_broken_last_block_is_no_answer_not_the_example(self):
        text = ('Example:\n```json\n{"findings": []}\n```\nMy answer:\n'
                '```json\n{"findings": [{"severity": "blocking",, }]}\n```')
        self.assertIsNone(ag._json_block(text))
        result = json.dumps({"type": "result", "result": text})
        with tempfile.TemporaryDirectory() as tmp:
            agent = {"name": "x", "parser": "claude",
                     "command": [sys.executable, "-c", f"print({result!r})"]}
            r = ag.run(agent, "p", HERE.parent / "schemas" / "review.json", tmp, tmp, 30)
            self.assertFalse(r["ok"])  # both attempts broken: the reviewer failed => incomplete
            self.assertEqual(r["attempts"], 2)

    @spec("A6")
    def test_fill_does_not_rescan_values(self):
        self.assertEqual(ag.fill(["-p", "{prompt}", "x={schema_json}", "{unknown}"],
                                 {"prompt": "see {schema_json}", "schema_json": "{}"}),
                         ["-p", "see {schema_json}", "x={}", "{unknown}"])

    @spec("A7")
    def test_shipped_agents_table(self):
        agents = ag.load_agents(HERE.parent / "agents.toml")
        self.assertEqual(set(agents), {"claude", "agy", "codex"})
        for a in agents.values():
            self.assertIn("{prompt}", a["command"])
            self.assertIn(a["parser"], ag.PARSERS)

    @spec("D1")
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
    @spec("S1")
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

    @spec("S1")
    def test_clean_tree_snapshot_is_head(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo = make_repo(tmp)
            self.assertEqual(gitops.snapshot(repo), gitops.git("rev-parse", "HEAD", cwd=repo))

    @spec("S2")
    def test_guard_names_changed_files_fully(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo = make_repo(tmp)
            head = gitops.git("rev-parse", "HEAD", cwd=repo)
            self.assertIsNone(gitops.guard(repo, head))
            (repo / "calc.py").write_text("x = 9\n")
            self.assertEqual(gitops.guard(repo, head), "changed files: calc.py")
            self.assertIn("cannot read HEAD", gitops.guard(Path(tmp), head))

    @spec("S4")
    def test_project_files_never_configure_orch(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo = make_repo(tmp)
            (repo / ".orch").mkdir()
            (repo / ".orch" / "config.toml").write_text('test = "evil"\nsetup = "evil"\n')
            home = Path(tmp) / "cfg"
            (home / "orch").mkdir(parents=True)
            (home / "orch" / "config.toml").write_text(
                f'test = "npm test"\n[project."{repo.resolve()}"]\ntest = "pytest"\n')
            old = os.environ.get("XDG_CONFIG_HOME")
            os.environ["XDG_CONFIG_HOME"] = str(home)
            try:
                self.assertEqual(rv.load_config(repo)["test"], "pytest")
                self.assertEqual(rv.load_config(repo)["setup"], "")
                self.assertEqual(rv.load_config(Path(tmp))["test"], "npm test")
            finally:
                if old is None:
                    os.environ.pop("XDG_CONFIG_HOME")
                else:
                    os.environ["XDG_CONFIG_HOME"] = old

    @spec("S5")
    def test_symlinked_orch_dir_is_refused(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo = make_repo(tmp)
            (repo / "tools").mkdir()
            (repo / ".orch").symlink_to("tools")
            with self.assertRaises(SystemExit):
                rv.reviews_dir(repo)

    @spec("R1")
    def test_base_is_merge_base_with_main(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo = make_repo(tmp)
            fork = gitops.git("rev-parse", "main", cwd=repo)
            gitops.git("checkout", "-q", "main", cwd=repo)
            gitops.git("commit", "-q", "--allow-empty", "-m", "main moves on", cwd=repo, env=gitops.IDENTITY)
            gitops.git("checkout", "-q", "feature", cwd=repo)
            self.assertEqual(gitops.base_commit(repo), fork)


class EndToEnd(unittest.TestCase):
    """Real orch runs in a throwaway repo, with fake agents instead of real ones."""

    def run_orch(self, repo, agents_toml, *args, config="", cwd=None):
        table = Path(repo).parent / "agents.toml"  # outside the repo: not part of the review
        table.write_text(agents_toml)
        cfg_home = Path(repo).parent / "cfg"
        (cfg_home / "orch").mkdir(parents=True, exist_ok=True)
        (cfg_home / "orch" / "config.toml").write_text(config)
        env = {**os.environ, "ORCH_AGENTS": str(table),
               "XDG_CONFIG_HOME": str(cfg_home)}
        return subprocess.run([sys.executable, str(ORCH), *args], cwd=cwd or repo, env=env,
                              capture_output=True, text=True, timeout=120)

    def agent(self, name, mode, *args):
        cmd = [sys.executable, str(HERE / "fake_agent.py"), mode, *args, "{prompt}"]
        return f"[{name}]\ncommand = {json.dumps(cmd)}\nparser = \"claude\"\n"

    def review_id(self, p):
        return p.stdout.split()[1]  # "review r-1217-0930-ab12 started: …"

    def assertNoWorktrees(self, repo):
        self.assertEqual(gitops.git("worktree", "list", "--porcelain", cwd=repo).count("worktree "), 1)
        wt = repo / ".orch" / "wt"
        self.assertEqual(list(wt.iterdir()) if wt.exists() else [], [])

    @spec("D2", "S2", "S3", "S6", "R7")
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

    @spec("S2", "S3", "D2")
    def test_writing_reviewer_makes_it_incomplete(self):
        table = self.agent("clean", "review", json.dumps({"findings": []})) + self.agent("bad", "write")
        with tempfile.TemporaryDirectory() as tmp:
            repo = make_repo(tmp)
            p = self.run_orch(repo, table, "review", "-r", "clean,bad", "--wait")
            self.assertEqual(p.returncode, 12, p.stdout + p.stderr)
            self.assertIn("bad FAILED: reviewer changed its checkout", p.stdout)
            self.assertFalse((repo / "SNEAKY.txt").exists())
            self.assertNoWorktrees(repo)

    @spec("R4", "S3", "V5")
    def test_failing_tests_skip_review(self):
        table = self.agent("one", "fail")
        with tempfile.TemporaryDirectory() as tmp:
            repo = make_repo(tmp)
            p = self.run_orch(repo, table, "review", "-r", "one", "--wait", config='test = "false"\n')
            self.assertEqual(p.returncode, 10, p.stdout + p.stderr)
            self.assertIn("tests: FAILED", p.stdout)
            self.assertIn("reviewers: - |", p.stdout)  # the reviewers never ran
            self.assertIn("note: tests failed, review skipped", p.stdout)
            self.assertFalse((repo / ".orch/reviews" / self.review_id(p) / "one.jsonl").exists())
            self.assertNoWorktrees(repo)

    @spec("D2", "C1", "S7", "R4")
    def test_approved_then_status_and_clean(self):
        table = self.agent("one", "review", json.dumps({"findings": [finding(severity="nit")]}))
        with tempfile.TemporaryDirectory() as tmp:
            repo = make_repo(tmp)
            p = self.run_orch(repo, table, "review", "-r", "one", "--wait",
                              config='test = "touch made-by-tests"\n')
            self.assertEqual(p.returncode, 0, p.stdout + p.stderr)
            self.assertFalse((repo / "made-by-tests").exists())  # tests ran in their own copy
            self.assertIn("tests: passed", p.stdout)
            rid = self.review_id(p)
            self.assertEqual(gitops.git("rev-parse", f"refs/orch/{rid}", cwd=repo),
                             json.loads((repo / ".orch/reviews" / rid / "state.json").read_text())["snapshot"])
            self.assertIn("approved (0 blocking, 1 nit)", p.stdout)
            self.assertIn("approved", self.run_orch(repo, table).stdout)
            self.assertIn("removed 1", self.run_orch(repo, table, "clean").stdout)
            self.assertEqual(gitops.git("for-each-ref", "refs/orch/", cwd=repo), "")

    @spec("R2")
    def test_nothing_to_review(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo = make_repo(tmp)
            gitops.git("checkout", "-q", "main", cwd=repo)
            p = self.run_orch(repo, self.agent("one", "fail"), "review", "-r", "one")
            self.assertNotEqual(p.returncode, 0)
            self.assertIn("nothing to review", p.stderr)
            self.assertFalse((repo / ".orch" / "reviews").exists())
            self.assertEqual(gitops.git("for-each-ref", "refs/orch/", cwd=repo), "")

    @spec("D2", "V3")
    def test_disputed_blocker_exits_11(self):
        table = (self.agent("one", "review", json.dumps({"findings": [finding()]}))
                 + self.agent("two", "review", json.dumps({"findings": [finding(severity="nit")]}))
                 + self.agent("merger", "merge"))
        with tempfile.TemporaryDirectory() as tmp:
            repo = make_repo(tmp)
            p = self.run_orch(repo, table, "review", "-r", "one,two", "--wait",
                              config='merger = "merger"\n')
            self.assertEqual(p.returncode, 11, p.stdout + p.stderr)
            self.assertIn("DISPUTED (one: blocking, two: nit)", p.stdout)

    @spec("D2")
    def test_unknown_review_is_an_error(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo = make_repo(tmp)
            p = self.run_orch(repo, "", "wait", "r-nope")
            self.assertEqual(p.returncode, 1)
            self.assertIn("no review r-nope", p.stdout)

    @spec("R3")
    def test_prev_is_checked_before_anything_is_created(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo = make_repo(tmp)
            p = self.run_orch(repo, self.agent("one", "fail"), "review", "-r", "one", "--prev", "r-nope")
            self.assertNotEqual(p.returncode, 0)
            self.assertIn("no finished review r-nope", p.stderr)
            self.assertFalse((repo / ".orch" / "reviews").exists())
            self.assertEqual(gitops.git("for-each-ref", "refs/orch/", cwd=repo), "")
            for status in ("running", "error", None):  # findings.json alone is not enough
                d = repo / ".orch" / "reviews" / f"r-{status}"
                d.mkdir(parents=True)
                (d / "state.json").write_text(json.dumps(status and {"id": d.name, "status": status}))
                (d / "findings.json").write_text('{"groups": []}')
                p = self.run_orch(repo, self.agent("one", "fail"), "review", "-r", "one",
                                  "--prev", d.name)
                self.assertIn(f"no finished review {d.name}", p.stderr)
            self.assertEqual(sorted(x.name for x in (repo / ".orch" / "reviews").iterdir()),
                             ["r-None", "r-error", "r-running"])

    @spec("R5")
    def test_reviewers_run_in_parallel(self):
        # Each fake agent answers only while the other one runs too: no timing involved.
        none = json.dumps({"findings": []})
        with tempfile.TemporaryDirectory() as tmp:
            meet = Path(tmp) / "meet"
            meet.mkdir()
            table = (self.agent("one", "barrier", str(meet), "one", none)
                     + self.agent("two", "barrier", str(meet), "two", none))
            repo = make_repo(tmp)
            p = self.run_orch(repo, table, "review", "-r", "one,two", "--wait")
            self.assertEqual(p.returncode, 0, p.stdout + p.stderr)

    @spec("R7")
    def test_failed_merge_keeps_findings_and_verdict(self):
        table = (self.agent("one", "review", json.dumps({"findings": [finding("a")]}))
                 + self.agent("two", "review", json.dumps({"findings": [finding("b", file="b.py")]}))
                 + self.agent("merger", "fail"))
        with tempfile.TemporaryDirectory() as tmp:
            repo = make_repo(tmp)
            p = self.run_orch(repo, table, "review", "-r", "one,two", "--wait",
                              config='merger = "merger"\n')
            self.assertEqual(p.returncode, 10, p.stdout + p.stderr)
            self.assertIn("changes (2 blocking, 0 nit)", p.stdout)
            self.assertIn("note: merge failed", p.stdout)

    @spec("R7")
    def test_no_merge_with_one_reviewer(self):
        two = json.dumps({"findings": [finding("a"), finding("b", file="b.py")]})
        table = self.agent("one", "review", two) + self.agent("merger", "merge")
        with tempfile.TemporaryDirectory() as tmp:
            repo = make_repo(tmp)
            p = self.run_orch(repo, table, "review", "-r", "one", "--wait", config='merger = "merger"\n')
            self.assertEqual(p.returncode, 10, p.stdout + p.stderr)
            rdir = repo / ".orch" / "reviews" / self.review_id(p)
            self.assertFalse((rdir / "merge-merger.jsonl").exists())
            self.assertIn("2 blocking", p.stdout)

    @spec("D1")
    def test_wait_gives_up_with_20_while_running(self):
        table = self.agent("one", "slow", "6", json.dumps({"findings": []}))
        with tempfile.TemporaryDirectory() as tmp:
            repo = make_repo(tmp)
            p = self.run_orch(repo, table, "review", "-r", "one")
            self.assertEqual(p.returncode, 0, p.stdout + p.stderr)
            rid = self.review_id(p)
            started = time.time()
            code, text = rv.wait(repo, rid, 1)  # in this process: no start-up time to allow for
            self.assertEqual(code, 20, text)
            self.assertLess(time.time() - started, 1.3)
            self.assertIn(f"orch wait {rid}", text)
            self.assertEqual(self.run_orch(repo, table, "wait", rid).returncode, 0)

    @spec("A1", "A9")
    def test_bad_output_does_not_promote_prose(self):
        prose = '{"findings":[]}'
        result = {"structured_output": {}, "result": prose, "response": prose}
        self.assertEqual(ag.parse_claude(json.dumps(dict(result, type="result")))[0], {})
        self.assertEqual(ag.parse_agy(json.dumps({"event": "result", "result": result}))[0], {})
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / "answer"
            out.write_bytes(b"\xff")
            self.assertIsNone(ag.parse_codex("", out)[0])

    @spec("C1")
    def test_clean_removes_only_finished_orch_reviews(self):
        table = self.agent("one", "review", json.dumps({"findings": []}))
        with tempfile.TemporaryDirectory() as tmp:
            repo = make_repo(tmp)
            p = self.run_orch(repo, table, "review", "-r", "one", "--wait")
            rid = self.review_id(p)
            reviews = repo / ".orch" / "reviews"
            state = json.loads((reviews / rid / "state.json").read_text())
            snap = state["snapshot"]

            def fake(name, status, ref=True, where=None):
                d = where or reviews / name
                d.mkdir(parents=True)
                (d / "state.json").write_text(json.dumps(dict(state, id=name, status=status)))
                if ref:
                    gitops.git("update-ref", f"refs/orch/{name}", snap, cwd=repo)
                return d

            fake("r-running", "running")
            fake("r-noref", "done", ref=False)
            fake("r-null", "done")
            (reviews / "r-null" / "state.json").write_text("null")  # valid JSON, not a review
            outside = fake("r-link", "done", where=Path(tmp) / "elsewhere")
            (reviews / "r-link").symlink_to(outside)
            status = self.run_orch(repo, table, "status")
            self.assertIn(rid, status.stdout)
            self.assertIn("r-null", status.stderr)
            for invalid in ("../outside", "/tmp/r-other", "r-link"):
                with self.assertRaises(gitops.GitError):
                    rv.review_dir(repo, invalid)
            orphan = repo / ".orch" / "wt" / f"{rid}-one"
            orphan.mkdir(parents=True, exist_ok=True)
            clean = self.run_orch(repo, table, "clean")
            self.assertIn(str(orphan), clean.stderr)
            self.assertIn("removed 1", clean.stdout)
            self.assertFalse((reviews / rid).exists())
            for name in ("r-running", "r-noref", "r-link", "r-null"):
                self.assertTrue((reviews / name).exists(), name)
            self.assertTrue((outside / "state.json").exists())

    @spec("R4")
    def test_setup_runs_before_tests_and_both_can_stop_the_review(self):
        table = self.agent("one", "review", json.dumps({"findings": []}))
        with tempfile.TemporaryDirectory() as tmp:
            repo = make_repo(tmp)
            ok = self.run_orch(repo, table, "review", "-r", "one", "--wait",
                               config='setup = "touch ready"\ntest = "test -e ready"\n')
            self.assertEqual(ok.returncode, 0, ok.stdout + ok.stderr)
            for config in ('setup = "false"\ntest = "true"\n',
                           'test = "sleep 30"\ntest_timeout = "1s"\n'):
                started = time.time()
                p = self.run_orch(repo, table, "review", "-r", "one", "--wait", config=config)
                self.assertEqual(p.returncode, 10, config + p.stdout + p.stderr)
                self.assertIn("tests: FAILED", p.stdout)
                self.assertLess(time.time() - started, 15, config)
            p = self.run_orch(repo, table, "review", "-r", "one", "--no-tests", "--wait",
                              config='test = "false"\n')
            self.assertEqual(p.returncode, 0, p.stdout + p.stderr)
            self.assertIn("tests: not run", p.stdout)

    @spec("R6")
    def test_cli_refuses_bad_reviewer_choices(self):
        table = (self.agent("one", "fail")
                 + '[ghost]\ncommand = ["orch-test-no-such-program", "{prompt}"]\nparser = "claude"\n')
        with tempfile.TemporaryDirectory() as tmp:
            repo = make_repo(tmp)
            cases = [(["--self", "nope", "-r", "one"], "unknown --self nope"),
                     (["-r", "ghost"], "not installed: ghost"),
                     (["--self", "one"], "no reviewers"),
                     (["--self", "one", "-r", "one"], "no reviewers"),
                     (["-r", "nope"], "unknown agent(s): nope")]
            for args, message in cases:
                p = self.run_orch(repo, table, "review", *args)
                self.assertNotEqual(p.returncode, 0, args)
                self.assertIn(message, p.stderr, args)
            self.assertFalse((repo / ".orch" / "reviews").exists())

    @spec("R7")
    def test_merge_limit_is_100_findings(self):
        def many(n, name):
            return json.dumps({"findings": [finding(f"{name}{i}", file=f"{name}{i}.py") for i in range(n)]})
        for total, grouped in ((100, True), (101, False)):
            table = (self.agent("one", "review", many(50, "a"))
                     + self.agent("two", "review", many(total - 50, "b"))
                     + self.agent("merger", "merge"))
            with tempfile.TemporaryDirectory() as tmp:
                repo = make_repo(tmp)
                p = self.run_orch(repo, table, "review", "-r", "one,two", "--wait",
                                  config='merger = "merger"\n')
                self.assertEqual(p.returncode, 10, p.stdout + p.stderr)
                want = "changes (1 blocking" if grouped else f"changes ({total} blocking"
                self.assertIn(want, p.stdout, total)
                self.assertEqual("too many to merge" in p.stdout, not grouped, total)

    @spec("R7", "F3")
    def test_nul_byte_in_a_finding_does_not_break_the_merge(self):
        one = json.dumps({"findings": [finding("a", detail="bad\u0000byte")]})
        two = json.dumps({"findings": [finding("b", file="b.py")]})
        table = (self.agent("one", "review", one) + self.agent("two", "review", two)
                 + self.agent("merger", "merge"))
        with tempfile.TemporaryDirectory() as tmp:
            repo = make_repo(tmp)
            p = self.run_orch(repo, table, "review", "-r", "one,two", "--wait",
                              config='merger = "merger"\n')
            self.assertEqual(p.returncode, 10, p.stdout + p.stderr)
            self.assertIn("changes (1 blocking", p.stdout)  # merged, so the merger got the prompt
            self.assertIn("badbyte", p.stdout)

    @spec("R7")
    def test_merger_that_writes_is_ignored_and_failed_reviewer_stops_merge(self):
        one = json.dumps({"findings": [finding("a")]})
        two = json.dumps({"findings": [finding("b", file="b.py")]})
        with tempfile.TemporaryDirectory() as tmp:
            repo = make_repo(tmp)
            table = (self.agent("one", "review", one) + self.agent("two", "review", two)
                     + self.agent("merger", "write"))
            p = self.run_orch(repo, table, "review", "-r", "one,two", "--wait",
                              config='merger = "merger"\n')
            self.assertEqual(p.returncode, 10, p.stdout + p.stderr)
            self.assertIn("note: merger changed its checkout", p.stdout)
            self.assertIn("2 blocking", p.stdout)
            self.assertNoWorktrees(repo)
            both = json.dumps({"findings": [finding("a"), finding("b", file="b.py")]})
            table = (self.agent("one", "review", both) + self.agent("two", "fail")
                     + self.agent("merger", "merge"))
            p = self.run_orch(repo, table, "review", "-r", "one,two", "--wait",
                              config='merger = "merger"\n')
            self.assertEqual(p.returncode, 12, p.stdout + p.stderr)
            rdir = repo / ".orch" / "reviews" / self.review_id(p)
            self.assertFalse((rdir / "merge-merger.jsonl").exists())
            # Two reviewers but only one finding: nothing to merge.
            table = (self.agent("one", "review", one) + self.agent("two", "review", json.dumps({"findings": []}))
                     + self.agent("merger", "merge"))
            p = self.run_orch(repo, table, "review", "-r", "one,two", "--wait",
                              config='merger = "merger"\n')
            self.assertEqual(p.returncode, 10, p.stdout + p.stderr)
            rdir = repo / ".orch" / "reviews" / self.review_id(p)
            self.assertFalse((rdir / "merge-merger.jsonl").exists())

    @spec("R9")
    def test_from_a_worktree(self):
        table = self.agent("one", "review", json.dumps({"findings": []}))
        with tempfile.TemporaryDirectory() as tmp:
            repo = make_repo(tmp)
            wt = Path(tmp) / "wt"
            gitops.git("worktree", "add", "-q", "-b", "task", str(wt), cwd=repo)
            (wt / "calc.py").write_text("x = 7\n")
            # Only the main checkout's path matches: the worktree's own path must not.
            config = f'[project."{repo.resolve()}"]\ntest = "false"\n[project."{wt.resolve()}"]\ntest = "true"\n'
            p = self.run_orch(repo, table, "review", "-r", "one", "--wait", config=config, cwd=wt)
            self.assertEqual(p.returncode, 10, p.stdout + p.stderr)
            self.assertIn("tests: FAILED", p.stdout)
            rid = self.review_id(p)
            self.assertFalse((wt / ".orch").exists())
            state = json.loads((repo / ".orch" / "reviews" / rid / "state.json").read_text())
            self.assertEqual(Path(state["checkout"]).resolve(), wt.resolve())
            self.assertEqual(gitops.git("show", f"{state['snapshot']}:calc.py", cwd=repo), "x = 7")

    @spec("F1", "D2")
    def test_malformed_answer_makes_the_review_incomplete(self):
        table = self.agent("one", "review", json.dumps({"findings": [{"title": "x", "severity": "urgent"}]}))
        with tempfile.TemporaryDirectory() as tmp:
            repo = make_repo(tmp)
            p = self.run_orch(repo, table, "review", "-r", "one", "--wait")
            self.assertEqual(p.returncode, 12, p.stdout + p.stderr)
            self.assertIn("answer is not a valid findings list", p.stdout)

    @spec("R8")
    def test_prev_findings_reach_the_reviewer(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo = make_repo(tmp)
            first = self.run_orch(repo, self.agent("one", "review", json.dumps({"findings": [finding("bug", file="calc.py")]})),
                                  "review", "-r", "one", "--wait")
            self.assertEqual(first.returncode, 10, first.stdout + first.stderr)
            seen = Path(tmp) / "prompt.txt"
            table = self.agent("one", "record", str(seen), json.dumps({"findings": []}))
            p = self.run_orch(repo, table, "review", "-r", "one", "--prev", self.review_id(first), "--wait")
            self.assertEqual(p.returncode, 0, p.stdout + p.stderr)
            self.assertIn("- B1 calc.py:1 bug", seen.read_text())

    @spec("D6")
    def test_show(self):
        table = self.agent("one", "review", json.dumps({"findings": []}))
        with tempfile.TemporaryDirectory() as tmp:
            repo = make_repo(tmp)
            p = self.run_orch(repo, table, "review", "-r", "one", "--wait")
            rid = self.review_id(p)
            shown = self.run_orch(repo, table, "show", rid)
            self.assertEqual(shown.returncode, 0)
            self.assertEqual(shown.stdout.strip(), p.stdout.split("\n", 1)[1].strip())
            missing = self.run_orch(repo, table, "show", "r-nope")
            self.assertNotEqual(missing.returncode, 0)
            self.assertIn("no review r-nope", missing.stderr)


def alive(pid):
    """Running, so neither a zombie (in a container nobody may reap an orphan) nor X: dead, shown
    for a moment while a zombie is reaped."""
    stat = Path(f"/proc/{pid}/stat")
    if stat.parent.parent.exists() and Path("/proc/self").exists():
        try:
            return stat.read_text().rsplit(")", 1)[1].split()[0] not in ("Z", "X")
        except OSError:
            return False
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False


class Agents(unittest.TestCase):
    schema = HERE.parent / "schemas" / "review.json"

    def fake(self, *args):
        return {"name": "fake", "parser": "claude",
                "command": [sys.executable, str(HERE / "fake_agent.py"), *args, "{prompt}"]}

    @spec("A3", "A10")
    def test_no_answer_is_tried_once_more(self):
        with tempfile.TemporaryDirectory() as tmp:
            agent = self.fake("flaky", str(Path(tmp) / "counter"), json.dumps({"findings": []}))
            r = ag.run(agent, "p", self.schema, tmp, tmp, 30)
            self.assertTrue(r["ok"], r)
            self.assertEqual(r["attempts"], 2)
            self.assertEqual((Path(tmp) / "fake.1.jsonl").read_text(), "")  # the failed attempt
            self.assertIn('"result"', (Path(tmp) / "fake.jsonl").read_text())

    @spec("A3", "A4")
    def test_timeout_is_not_retried_and_kills_children(self):
        with tempfile.TemporaryDirectory() as tmp:
            pidfile = Path(tmp) / "child.pid"
            count = Path(tmp) / "count"
            agent = {"name": "slow", "parser": "claude",
                     "command": ["bash", "-c", f"echo run >> {count}; sleep 30 & echo $! > {pidfile}; wait"]}
            r = ag.run(agent, "p", self.schema, tmp, tmp, 1)
            self.assertIn("timed out", r["error"])
            self.assertEqual(count.read_text(), "run\n")  # started once, not retried
            child = int(pidfile.read_text())
            for _ in range(20):
                if not alive(child):
                    break
                time.sleep(0.1)
            self.assertFalse(alive(child), "the agent's child process survived the timeout")

    @spec("A5")
    def test_exit_code_must_be_allowed(self):
        with tempfile.TemporaryDirectory() as tmp:
            agent = self.fake("exit", "2", json.dumps({"findings": []}))
            r = ag.run(agent, "p", self.schema, tmp, tmp, 30)
            self.assertFalse(r["ok"])
            self.assertEqual(r["error"], "exit 2")
            self.assertTrue(ag.run(dict(agent, ok_exit=[0, 2]), "p", self.schema, tmp, tmp, 30)["ok"])

    @spec("A8")
    def test_reviewer_does_not_inherit_claudecode(self):
        code = ("import json, os; print(json.dumps({'type': 'result', 'structured_output': "
                "{'findings': [], 'cc': os.environ.get('CLAUDECODE'), "
                "'skip_hooks': os.environ.get('BRAIN_SKIP_HOOKS')}}))")
        agent = {"name": "env", "parser": "claude", "command": [sys.executable, "-c", code]}
        with tempfile.TemporaryDirectory() as tmp, mock.patch.dict(os.environ, {"CLAUDECODE": "1"}):
            r = ag.run(agent, "p", self.schema, tmp, tmp, 30)
        self.assertTrue(r["ok"], r)
        self.assertIsNone(r["answer"]["cc"])
        self.assertEqual(r["answer"]["skip_hooks"], "1")


class Review(unittest.TestCase):
    @spec("S1")
    def test_snapshot_keeps_staging_and_branch(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo = make_repo(tmp)
            (repo / "staged.py").write_text("s = 1\n")
            gitops.git("add", "staged.py", cwd=repo)
            (repo / "calc.py").write_text("x = 5\n")
            before = [gitops.git(*a, cwd=repo) for a in
                      (["rev-parse", "HEAD"], ["branch", "--show-current"], ["diff", "--cached"],
                       ["status", "--porcelain"])]
            snap = gitops.snapshot(repo)
            after = [gitops.git(*a, cwd=repo) for a in
                     (["rev-parse", "HEAD"], ["branch", "--show-current"], ["diff", "--cached"],
                      ["status", "--porcelain"])]
            self.assertEqual(before, after)
            self.assertEqual(sorted(gitops.git("ls-tree", "-r", "--name-only", snap, cwd=repo).split()),
                             ["calc.py", "staged.py"])

    @spec("S2")
    def test_guard_catches_a_moved_head(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo = make_repo(tmp)
            head = gitops.git("rev-parse", "HEAD", cwd=repo)
            gitops.git("commit", "-q", "--allow-empty", "-m", "sneaky", cwd=repo, env=gitops.IDENTITY)
            self.assertIn("HEAD moved", gitops.guard(repo, head))

    @spec("R1")
    def test_base_option_overrides(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo = make_repo(tmp)
            self.assertEqual(gitops.base_commit(repo, "HEAD"), gitops.git("rev-parse", "HEAD", cwd=repo))

    @spec("R6")
    def test_pick_reviewers(self):
        agents = {"claude": {"command": [sys.executable]}, "agy": {"command": [sys.executable]},
                  "ghost": {"command": ["orch-test-no-such-program"]}}
        self.assertEqual(rv.pick_reviewers(agents, "others", "claude"), ["agy"])
        self.assertEqual(rv.pick_reviewers(agents, "agy, agy,claude", None), ["agy", "claude"])
        self.assertEqual(rv.pick_reviewers(agents, "agy,claude", "claude"), ["agy"])
        self.assertEqual(rv.pick_reviewers(agents, ["claude"], "claude"), [])
        with self.assertRaises(SystemExit):
            rv.pick_reviewers(agents, "agy,nope", None)

    @spec("R8")
    def test_previous_findings_go_into_the_prompt(self):
        prev = {"groups": [{"id": "B1", "file": "a.py", "line": 3, "title": "bug",
                            "findings": [{"detail": "only when\nx is empty " + "y" * 400}]}]}
        text = rv.review_prompt("abc", "", prev)
        self.assertIn("- B1 a.py:3 bug\n  only when x is empty " + "y" * 279 + "…", text)
        self.assertIn("last review round", text)
        self.assertNotIn("last review round", rv.review_prompt("abc", "", None))

    @spec("D3")
    def test_dead_worker_is_an_error(self):
        with tempfile.TemporaryDirectory() as tmp:
            rdir = rv.review_dir(Path(tmp), "r-dead")
            rdir.mkdir(parents=True)
            rv.write_json(rdir / "state.json", {"id": "r-dead", "status": "running", "created": time.time()})
            proc = subprocess.Popen(["true"])
            proc.wait()
            (rdir / "worker.pid").write_text(str(proc.pid))
            started = time.time()
            code, text = rv.wait(Path(tmp), "r-dead", 0)  # also with no time left
            self.assertLess(time.time() - started, 0.5)
            self.assertEqual(code, 1)
            self.assertIn("worker died", text)

    @spec("D3")
    def test_review_without_worker_pid(self):
        with tempfile.TemporaryDirectory() as tmp:
            for rid, age, want in (("r-new", 0, 20), ("r-old", 86400, 1)):
                rdir = rv.review_dir(Path(tmp), rid)
                rdir.mkdir(parents=True)
                rv.write_json(rdir / "state.json", {"id": rid, "status": "running",
                                                    "created": time.time() - age})
                code, text = rv.wait(Path(tmp), rid, 0.5)
                self.assertEqual(code, want, text)
            self.assertIn("never started", text)

    @spec("D3")
    def test_zombie_worker_counts_as_dead(self):
        # A parent that never reaps its child: the child stays a zombie, and this test process
        # is not its parent (like orch wait and a worker started by an earlier orch review).
        code = ("import os, time\npid = os.fork()\nif pid == 0:\n    os._exit(0)\n"
                "print(pid, flush=True)\ntime.sleep(30)")
        parent = subprocess.Popen([sys.executable, "-c", code], stdout=subprocess.PIPE, text=True)
        try:
            zombie = int(parent.stdout.readline())
            time.sleep(0.2)
            if not Path("/proc").exists():
                self.skipTest("needs /proc")
            self.assertFalse(rv._alive(zombie))
            self.assertTrue(rv._alive(parent.pid))
        finally:
            parent.kill()
            parent.wait()
            parent.stdout.close()

    @spec("D4")
    def test_worker_that_cannot_start_is_an_error(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo = make_repo(tmp)
            with mock.patch.object(rv.sys, "executable", str(Path(tmp) / "no-python")):
                with self.assertRaises(SystemExit):
                    rv.start(repo, ["one"])
            (rdir,) = rv.reviews_dir(repo).iterdir()
            state = rv.read_state(rdir)
            self.assertEqual(state["status"], "error")
            self.assertIn("could not start the worker", state["error"])

    @spec("D5")
    def test_summary_is_short(self):
        with tempfile.TemporaryDirectory() as tmp:
            rdir = rv.review_dir(Path(tmp), "r-sum")
            rdir.mkdir(parents=True)
            state = {"id": "r-sum", "status": "running", "snapshot": "s", "base": "b"}
            rv.write_json(rdir / "state.json", state)
            findings = [finding("long", detail="x" * 1000), finding("same", detail="second detail"),
                        finding("two\nlines", severity="nit", file="b.py", detail="a\nb")]
            groups = vd.build_groups(vd.keyed({"agy": findings}),
                                     [{"members": ["agy:0", "agy:1"], "title": "", "dismiss": ""}])
            results = {"agy": {"ok": True, "error": None, "session": "s", "findings": findings}}
            rv.finish(rdir, state, results, None, groups)
            text = rv.summary(Path(tmp), "r-sum")
            self.assertNotIn("second detail", text)  # one detail per group: its first finding's
            lines = text.splitlines()
            self.assertEqual(lines[0], "review r-sum: changes (1 blocking, 1 nit)")
            self.assertEqual(lines[1], "reviewers: agy ok | tests: not run")
            self.assertEqual(len(lines), 2 + 2 * 2 + 1)
            self.assertEqual(lines[3], "   " + "x" * 280 + "…")
            self.assertEqual(lines[-1], f"details: {rdir / 'findings.json'}")
            self.assertIn("two lines", lines[4])
            self.assertEqual(lines[5], "   a b")


if __name__ == "__main__":
    unittest.main()
