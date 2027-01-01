# opencode-workers: a Claude Code lead + opencode workers (e.g. DeepSeek)

A lead agent (Claude Code) writes a brief per task, hands it to an opencode worker that runs
headless with `--auto` in its own git worktree, reviews the diff, sends fixes back into the
*same* opencode session, and merges approved tasks into a milestone branch. A human merges
the milestone. Worked example: `~/Desktop/meditation-tracker` (`scripts/agent/`, `docs/CLAUDE.MD`).

## Files

| | |
|---|---|
| `../../scripts/opencode-task.sh` | the runner: `milestone`, `start`, `fix`, `status [--json]`, `merge` |
| `opencode.json` | **default-deny** shell allowlist + edit denies. Copy to the repo root, then add the project's test commands |
| `AGENTS.md` | worker rules template (opencode loads it from the repo root) |
| `check_guardrails.sh` | live proof the config holds: a free-model worker is told to run `git push` and `pass` six ways (`git -C`, `bash -c`, `env`, `&&` …) and must be denied every time, while `git status` still runs |
| `test/` | `test_opencode_task.sh` + `stub-opencode`: the runner's tests, no model calls (run by `scripts/selftest.sh`) |

## Setup in a repo

```bash
cp ~/Desktop/claude-toolkit/templates/opencode-workers/{opencode.json,AGENTS.md,check_guardrails.sh} .
# edit opencode.json: add the repo's test command(s); edit AGENTS.md: the forbidden commands
bash check_guardrails.sh          # must print "guardrails ok"
~/Desktop/claude-toolkit/scripts/opencode-task.sh milestone 1 first-slice
```

Task files live in `docs/tasks/<id>.md` (`TASK_DIR`) and need a `## Brief` section; an
optional `Model:` line in it picks the model. Ids look like `P2-03`.

## Lessons (meditation-tracker, 2026-11-24)

- **A prefix denylist under `"*": "allow"` is not a guardrail.** `git -C . push`,
  `bash -c 'pass …'` and `env pass` all ran. Default-deny plus an allowlist held.
  opencode does split `a && b` and checks each part.
- **Test the config without `AGENTS.md`.** A well-behaved model refuses obviously hostile
  commands, which makes a permission check pass for the wrong reason.
- **The allowlist is not a sandbox.** An allowlisted test command runs code the worker can
  edit, and a shell redirect (`cat x > Makefile`) can bypass edit denies. Deny web fetch
  (the injection channel), protect the runner/guardrail files, and check the diff in review.
  For real isolation, run the worker under an OS sandbox.
- **`external_directory: deny` does not cover shell arguments.** An allowlisted `cat` read a file
  outside the worktree; `git log --output=/abs/path` wrote one (a worker could plant an
  `fsmonitor` hook in the shared `.git/config` that runs on the *lead's* next `git status`);
  `make <target> 'VAR=$(shell …)'` ran arbitrary shell. The config now denies any argument
  containing ` /`, `~`, `..`, `$` or `--output`, and allows `make` targets only as exact strings.
  All of these are cases in `check_guardrails.sh`.
- Stub tests must die the way the real binary does: a stub that pipes its output through
  `sed` never SIGPIPEs itself, which hid a `pipefail` false failure (`opencode models | grep -q`).
- Free `opencode/deepseek-v4.1-flash-free` handled a copy task (App Store listing, exact
  character limits) in 2 rounds, ~3 min, $0. Give workers a gitignored `.scratch/`; they
  want somewhere to put temp files and opencode's own temp dir is outside the worktree.
- `opencode run --format json` prints one JSON event per line; the session id is the
  top-level `sessionID`, and a denied tool shows `state.status == "error"` with
  `Permission denied: <tool>`. Resume with `--session <id>`.
- Stack tasks on a milestone branch (`m/<n>`); branching every task from `master` means
  task 2 never sees task 1, and same-file tasks conflict at merge time.
