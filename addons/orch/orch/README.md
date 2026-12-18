# orch

The agent you work with (the driver) asks the other agents for a review. Python standard library
only; the agents are called through their own CLIs. Usually you don't call orch yourself: the
`cross-review` skill does (`/cross-review 3` for up to three rounds).

```
 you ⇄ driver (claude, agy or codex)
         │ orch review --self claude
         ▼
 snapshot of the work (uncommitted too)
         │
   ┌─────┴─────┐  one detached worktree each,
   ▼           ▼  read-only, in parallel
  agy        codex
   └─────┬─────┘
         ▼
 merge (an agent groups duplicates)
         ▼
 verdict (Python) → orch wait prints it
```

## Commands

| Command | |
|---|---|
| `orch review --self claude [--context TEXT] [--prev ID]` | start a review; prints its ID |
| `orch wait ID` | wait up to 8 min; exit 0 approved, 10 changes, 11 needs_decision, 12 incomplete, 20 still running, 1 error |
| `orch show ID` | print a finished review again |
| `orch` | list reviews |
| `orch doctor` | a tiny real review per agent, to check the adapters |
| `orch clean` | remove finished reviews |

`-r agy,codex` picks the reviewers (default: every installed agent except `--self`); `--base REF`
changes what the work is compared against (default: where HEAD left the default branch).

## Verdict

Every finding is `blocking` or `nit`. The first matching rule wins:

| If | Verdict |
|---|---|
| the configured tests fail (reviewers are skipped) | `changes` |
| a reviewer failed: timeout, no valid answer, or it changed its checkout | `incomplete` |
| a blocker is disputed (reviewers disagree on severity) or the merger suggests dismissing it | `needs_decision` |
| any blocker | `changes` |
| otherwise | `approved` |

The merger only proposes groups and dismissals. Python never drops a finding, and a malformed
finding fails its reviewer instead of turning into a nit.

## Config

Only `~/.config/orch/config.toml` (in the sandbox's home). There is deliberately no config inside
the project: a repo must never bring its own commands for orch to run. Per-project values go in a
`[project."<main checkout path>"]` table:

```toml
reviewers    = "others"   # or "agy,codex"
merger       = ""         # default: the first reviewer that succeeded
test         = ""         # e.g. "npm test": runs before the review in its own worktree; fail = no review
setup        = ""         # e.g. "npm ci": runs before test
timeout      = "15m"      # per reviewer
test_timeout = "20m"

[project."/Users/me/projects/api"]
test = "uv run pytest"
```

## Agents

`agents.toml` holds each agent's command line; `orch_lib/agents.py` has a small parser per agent
for its event stream. `ORCH_AGENTS=/path/agents.toml` replaces the table. After an agent update,
run `orch doctor`.

Read-only is enforced by claude (plan mode) and codex (read-only sandbox). agy's plan mode is
only an instruction (its write tools stay available), so the guard is what counts: each reviewer
works on its own detached worktree, and afterwards orch checks that HEAD and the tree are
unchanged.

All agents and orch run as the same user, so these checks catch mistakes, not attacks: an agent
could still write to `.orch/` or elsewhere. You decide what gets committed and pushed.

## Files

`.orch/` in the main checkout (added to `.git/info/exclude`; orch refuses to use it if it is a
symlink):
`reviews/<id>/` holds `state.json`, each reviewer's answer and raw event stream, `findings.json`,
`verdict.json` and `tests.log`; worktrees live in `.orch/wt/` while a review runs. The snapshot is
kept as `refs/orch/<id>` until `orch clean`, which only removes reviews that have such a ref.

## Tests

```bash
python3 -m unittest discover -s addons/orch/orch/tests
```

[`SPEC.md`](SPEC.md) lists what orch promises, as numbered rules. Every test names the rules it
checks (`@spec("V1")`), and `tests/test_spec.py` fails if a rule has no test.

- `test_orch.py`: unit tests, and real orch reviews in throwaway repos with fake agents
  (`tests/fake_agent.py`).
- `test_props.py`: 2000 random reviews, broken merger output included; the verdict rules must
  hold for each. A failure prints its seed: replay with `ORCH_SEED=<seed>`.
- `orch doctor` covers the real agents.
