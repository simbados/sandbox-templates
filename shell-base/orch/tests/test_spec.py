"""SPEC.md and the tests stay in step: every rule has a test, every test names a rule."""

import re
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
SPEC = HERE.parent / "SPEC.md"
RULE = re.compile(r"^- \*\*([A-Z]\d+)\*\*", re.M)


def rules():
    return RULE.findall(SPEC.read_text())


def tests():
    """(name, spec_ids) for every test in tests/, except this file's."""
    out = []

    def walk(suite):
        for item in suite:
            if isinstance(item, unittest.TestSuite):
                walk(item)
            # By module name, not class: run directly, this file is __main__ and discover
            # imports it a second time as a different class.
            elif type(item).__module__.rsplit(".", 1)[-1] != "test_spec":
                method = getattr(item, item._testMethodName)
                out.append((item.id(), getattr(method, "spec_ids", None)))
    walk(unittest.TestLoader().discover(str(HERE), top_level_dir=str(HERE)))  # own loader
    return out


class Coverage(unittest.TestCase):
    def test_rules_are_unique(self):
        found = rules()
        self.assertTrue(found, "no rules found in SPEC.md")
        self.assertEqual(len(found), len(set(found)), "a rule ID is used twice")

    def test_every_test_names_a_known_rule(self):
        known = set(rules())
        untagged = [name for name, ids in tests() if not ids]
        unknown = [f"{name}: {i}" for name, ids in tests() for i in ids or () if i not in known]
        self.assertEqual(untagged, [], "tests without @spec(...)")
        self.assertEqual(unknown, [], "tests naming rules that are not in SPEC.md")

    def test_every_rule_has_a_test(self):
        covered = {i for _, ids in tests() for i in ids or ()}
        self.assertEqual([r for r in rules() if r not in covered], [], "rules without a test")


if __name__ == "__main__":
    unittest.main()
