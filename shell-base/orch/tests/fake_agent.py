"""A stand-in reviewer for tests. Prints a claude-style stream-json result.

  fake_agent.py review <findings-json>        answers with these findings
  fake_agent.py merge                         groups all keys found in the prompt into one group
  fake_agent.py write                         writes a file (the guard must catch it)
  fake_agent.py fail                          exits 1 without an answer
  fake_agent.py slow <secs> <findings-json>   waits, then answers
  fake_agent.py flaky <counter> <findings>    no answer the first time, answers after that
  fake_agent.py exit <code> <findings-json>   answers, then exits with this code
  fake_agent.py barrier <dir> <name> <find.>  answers only once 2 names are in <dir> (5s max)
  fake_agent.py record <file> <findings>      writes the prompt it got to <file>, then answers
"""
import json
import os
import re
import sys
import time

mode, prompt = sys.argv[1], sys.argv[-1]
code = 0
if mode == "fail":
    sys.exit(1)
if mode == "slow":
    time.sleep(float(sys.argv[2]))
if mode == "flaky" and not os.path.exists(sys.argv[2]):
    open(sys.argv[2], "w").close()
    sys.exit(1)
if mode == "exit":
    code = int(sys.argv[2])
if mode == "barrier":
    open(os.path.join(sys.argv[2], sys.argv[3]), "w").close()  # a retry is the same name
    deadline = time.time() + 5
    while len(os.listdir(sys.argv[2])) < 2:
        if time.time() > deadline:
            sys.exit(1)  # the other agent never came: they did not run at the same time
        time.sleep(0.05)
if mode == "record":
    open(sys.argv[2], "w").write(prompt)
if mode == "write":
    open("SNEAKY.txt", "w").write("x")
    answer = {"findings": []}
elif mode == "merge":
    keys = re.findall(r"^- (\S+:\d+) ", prompt, re.M)
    answer = {"groups": [{"members": keys, "title": "same problem", "dismiss": ""}]}
elif mode == "barrier":
    answer = json.loads(sys.argv[4])
elif mode in ("slow", "flaky", "exit", "record"):
    answer = json.loads(sys.argv[3])
else:
    answer = json.loads(sys.argv[2])
print(json.dumps({"type": "system", "session_id": "fake"}))
print(json.dumps({"type": "result", "session_id": "fake", "structured_output": answer}))
sys.exit(code)
