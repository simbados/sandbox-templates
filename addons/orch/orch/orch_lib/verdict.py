"""Merging findings and deciding the verdict. Pure functions, no I/O: Python decides, not an agent."""

APPROVED = "approved"
CHANGES = "changes"
NEEDS_DECISION = "needs_decision"
INCOMPLETE = "incomplete"


def keyed(findings_by_agent):
    """Gives every finding a stable key "<agent>:<index>".

    keyed({"agy": [f0, f1], "codex": [f2]})  =>  {"agy:0": f0, "agy:1": f1, "codex:0": f2}
    """
    out = {}
    for agent in sorted(findings_by_agent):
        for i, finding in enumerate(findings_by_agent[agent]):
            out[f"{agent}:{i}"] = dict(finding, agent=agent)
    return out


def build_groups(keyed_findings, merger_groups=None):
    """Turns the merger's proposal into groups, without ever losing a finding.

    The merger only proposes which findings belong together and which to dismiss. Python keeps
    every finding: a key the merger dropped or made up is fixed here, and severity and dispute
    come from the reviewers' own findings, not from the merger.

    build_groups({"agy:0": blocking, "codex:0": nit},
                 [{"members": ["agy:0", "codex:0"], "title": "t", "dismiss": ""}])
      =>  [{"id": "B1", "severity": "blocking", "disputed": True, "agents": ["agy", "codex"], ...}]
    """
    seen = set()
    groups = []
    for proposal in merger_groups if isinstance(merger_groups, list) else []:
        if not isinstance(proposal, dict) or not isinstance(proposal.get("members"), list):
            continue
        members = []
        for key in proposal["members"]:
            if isinstance(key, str) and key in keyed_findings and key not in seen:
                seen.add(key)  # also drops a key repeated inside one proposal
                members.append(key)
        if not members:
            continue
        title, dismiss = proposal.get("title"), proposal.get("dismiss")
        groups.append(_group(keyed_findings, members, title if isinstance(title, str) else "",
                             dismiss if isinstance(dismiss, str) else ""))
    for key in keyed_findings:
        if key not in seen:
            groups.append(_group(keyed_findings, [key], "", ""))
    groups.sort(key=lambda g: (g["severity"] != "blocking", g["file"], g["line"]))
    counters = {"blocking": 0, "nit": 0}
    for g in groups:
        counters[g["severity"]] += 1
        g["id"] = ("B" if g["severity"] == "blocking" else "N") + str(counters[g["severity"]])
    return groups


def _group(keyed_findings, members, title, dismiss):
    findings = [keyed_findings[k] for k in members]
    severities = {f["severity"] for f in findings}
    first = findings[0]
    return {
        "title": title.strip() or first["title"],
        "severity": "blocking" if "blocking" in severities else "nit",
        # Reviewers disagree on the same problem: one calls it blocking, another a nit.
        "disputed": len(severities) > 1,
        "dismiss": (dismiss or "").strip(),
        "agents": sorted({f["agent"] for f in findings}),
        "file": first.get("file", ""),
        "line": first.get("line", 0),
        "members": members,
        "findings": findings,
    }


def decide(reviewers_ok, tests_ok, groups):
    """The verdict. The first matching rule wins.

    decide({"agy": True, "codex": False}, None, [])        =>  "incomplete"
    decide({"agy": True}, False, [])                       =>  "changes"
    decide({"agy": True}, True, [blocking_with_dismiss])   =>  "needs_decision"
    decide({"agy": True}, True, [blocking])                =>  "changes"
    decide({"agy": True}, None, [nit])                     =>  "approved"
    """
    if tests_ok is False:
        return CHANGES
    if not reviewers_ok or not all(reviewers_ok.values()):
        return INCOMPLETE
    blocking = [g for g in groups if g["severity"] == "blocking"]
    if any(g["disputed"] or g["dismiss"] for g in blocking):
        return NEEDS_DECISION
    if blocking:
        return CHANGES
    return APPROVED
