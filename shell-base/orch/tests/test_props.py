"""Random-input tests for the verdict rules: thousands of random reviews, broken merger output
included, and the SPEC.md rules must hold for every one. Standard library only.

A failure prints the seed; replay it with ORCH_SEED=<seed>.
"""

import os
import random
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))
sys.path.insert(0, str(HERE))

from orch_lib import verdict as vd  # noqa: E402
from spec import spec  # noqa: E402

RUNS = 2000
JUNK = [None, 5, "x", [], {}, {"members": "a:0"}, {"members": None}, {"members": [None, 3]}]


def random_findings(rnd):
    agents = rnd.sample(["agy", "codex", "claude"], rnd.randint(0, 3))
    return {a: [{"title": rnd.choice(["", "t", "bug"]), "severity": rnd.choice(["blocking", "nit"]),
                 "file": rnd.choice(["", "a.py", "b.py"]), "line": rnd.randint(0, 9), "detail": "d"}
                for _ in range(rnd.randint(0, 4))] for a in agents}


def random_merger(rnd, keys):
    """Whatever an agent might send back: nothing, junk, or groups with real, made-up and
    repeated keys."""
    kind = rnd.random()
    if kind < 0.1:
        return rnd.choice([None, {}, "groups", 7])
    proposals = []
    for _ in range(rnd.randint(0, 5)):
        if rnd.random() < 0.15:
            proposals.append(rnd.choice(JUNK))
            continue
        members = rnd.sample(keys, rnd.randint(0, len(keys))) if keys else []
        members += rnd.choice([[], ["ghost:0"], [members[0]] if members else [], [1]])
        proposals.append({"members": members, "title": rnd.choice(["", "same", None, 3]),
                          "dismiss": rnd.choice(["", "", "wrong", None, 1])})
    return proposals


def reference(reviewers_ok, tests_ok, groups):
    """V5 written again from SPEC.md, independently of verdict.decide."""
    blockers = [g for g in groups if g["severity"] == "blocking"]
    if tests_ok is False:
        return "changes"
    if not reviewers_ok or False in reviewers_ok.values():
        return "incomplete"
    if any(g["disputed"] or g["dismiss"] for g in blockers):
        return "needs_decision"
    return "changes" if blockers else "approved"


class Props(unittest.TestCase):
    def cases(self):
        seed = int(os.environ.get("ORCH_SEED") or 20261217)
        rnd = random.Random(seed)
        for n in range(RUNS):
            findings = random_findings(rnd)
            keyed = vd.keyed(findings)
            groups = vd.build_groups(keyed, random_merger(rnd, list(keyed)))
            ok = {a: rnd.random() > 0.15 for a in findings}
            tests_ok = rnd.choice([None, True, False])
            yield f"seed {seed} case {n}", findings, groups, ok, tests_ok

    # Expectations come from the generated findings, not from orch's own keyed() output.
    @spec("V1")
    def test_no_finding_lost_or_doubled(self):
        for case, findings, groups, _, _ in self.cases():
            want = {f"{a}:{i}": f for a, fs in findings.items() for i, f in enumerate(fs)}
            members = [m for g in groups for m in g["members"]]
            self.assertEqual(sorted(members), sorted(want), case)
            for g in groups:
                self.assertEqual(len(g["members"]), len(g["findings"]), case)
                for key, kept in zip(g["members"], g["findings"]):
                    self.assertEqual({k: v for k, v in kept.items() if k != "agent"}, want[key], case)

    @spec("V2", "V3")
    def test_severity_and_dispute_come_from_findings(self):
        for case, findings, groups, _, _ in self.cases():
            want = {f"{a}:{i}": f for a, fs in findings.items() for i, f in enumerate(fs)}
            for g in groups:
                sev = {want[m]["severity"] for m in g["members"]}
                self.assertEqual(g["severity"], "blocking" if "blocking" in sev else "nit", case)
                self.assertEqual(g["disputed"], len(sev) > 1, case)

    @spec("V4")
    def test_ids_blocking_first_and_numbered(self):
        for case, _, groups, _, _ in self.cases():
            nb = sum(g["severity"] == "blocking" for g in groups)
            want = [f"B{i + 1}" for i in range(nb)] + [f"N{i + 1}" for i in range(len(groups) - nb)]
            self.assertEqual([g["id"] for g in groups], want, case)

    @spec("V5", "V6")
    def test_verdict_matches_spec(self):
        for case, findings, groups, ok, tests_ok in self.cases():
            got = vd.decide(ok, tests_ok, groups)
            self.assertEqual(got, reference(ok, tests_ok, groups), case)
            if any(f["severity"] == "blocking" for fs in findings.values() for f in fs):
                self.assertNotEqual(got, vd.APPROVED, case)


if __name__ == "__main__":
    unittest.main()
