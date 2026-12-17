"""Links a test to the SPEC.md rules it checks.

@spec("V1", "V3")
def test_something(self): ...
"""


def spec(*rule_ids):
    def mark(test):
        test.spec_ids = rule_ids
        return test
    return mark
