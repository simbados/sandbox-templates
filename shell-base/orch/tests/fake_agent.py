"""A stand-in reviewer for tests. Prints a claude-style stream-json result.

  fake_agent.py review <findings-json>        answers with these findings
  fake_agent.py merge                         groups all keys found in the prompt into one group
  fake_agent.py write                         writes a file (the guard must catch it)
  fake_agent.py fail                          exits 1 without an answer
"""
import json
import re
import sys

mode, prompt = sys.argv[1], sys.argv[-1]
if mode == "fail":
    sys.exit(1)
if mode == "write":
    open("SNEAKY.txt", "w").write("x")
    answer = {"findings": []}
elif mode == "merge":
    keys = re.findall(r"^- (\S+:\d+) ", prompt, re.M)
    answer = {"groups": [{"members": keys, "title": "same problem", "dismiss": ""}]}
else:
    answer = json.loads(sys.argv[2])
print(json.dumps({"type": "system", "session_id": "fake"}))
print(json.dumps({"type": "result", "session_id": "fake", "structured_output": answer}))
