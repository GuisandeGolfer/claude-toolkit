#!/usr/bin/env bash
# Tests for run-task.sh against a throwaway repo and a stub opencode. No model calls.
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
RUN_TASK=${RUN_TASK:-$HERE/../../../scripts/opencode-task.sh}
export OPENCODE_BIN=$HERE/stub-opencode
pass=0; failed=0

ok()   { echo "ok   $1"; pass=$((pass+1)); }
bad()  { echo "FAIL $1: $2"; failed=$((failed+1)); }
check() { # name, condition-description, command...
  local name=$1 desc=$2; shift 2
  if "$@"; then ok "$name"; else bad "$name" "$desc"; fi
}

fixture() { # fresh repo + worktree root; exports T, REPO, WT_ROOT, STUB_ARGS
  T=$(mktemp -d); REPO=$T/repo; export WT_ROOT=$T/wt STUB_ARGS=$T/args BASE=master
  unset STUB_EXIT STUB_SLEEP STUB_NOSESSION STUB_EVENTS STUB_MODELS_PAD TASK_TIMEOUT MODEL
  mkdir -p "$REPO/docs/tasks" && cd "$REPO"
  git init -q -b master
  printf '# P9-01 · Hello "task" · déjà\n\n- status: claimed\n\n## Brief\n- Goal: say hi\n' > docs/tasks/P9-01.md
  printf '# P9-02 · No brief yet\n\n## Plan\n' > docs/tasks/P9-02.md
  git add -A && git -c user.name=t -c user.email=t@t commit -qm init
}
rt() { "$RUN_TASK" "$@" >"$T/out" 2>&1; echo $? > "$T/code"; }
code() { cat "$T/code"; }
said() { grep -q -- "$1" "$T/out"; }

fixture; wt_before=$(git worktree list | wc -l)
rt start P2-2; c1=$(code); rt start ../x; c2=$(code)
check rejects_bad_id "exit 2 twice, no new worktree" \
  test "$c1/$c2/$(git worktree list | wc -l)" = "2/2/$wt_before"

fixture; rt start P9-01
check needs_milestone "exit 2 mentioning milestone" bash -c "[ $(code) = 2 ] && grep -q milestone $T/out"

fixture; rt milestone 9 hello; rt start P9-02
check needs_brief "exit 2 with 'no ## Brief'" bash -c "[ $(code) = 2 ] && grep -q 'no ## Brief' $T/out"

fixture; rt milestone 9 hello; touch "$WT_ROOT/m9/stray"; rt start P9-01
check refuses_dirty_milestone "exit 2" test "$(code)" = 2

fixture; rt milestone 9 hello; rt start P9-01 --model nope/x
check refuses_unknown_model "exit 2 with 'unknown model'" bash -c "[ $(code) = 2 ] && grep -q 'unknown model' $T/out"

fixture; rt milestone 9 hello; rt start P9-01
check slugifies_title "branch task/P9-01-hello-task-deja" \
  git -C "$WT_ROOT/P9-01" show-ref --verify -q refs/heads/task/P9-01-hello-task-deja
runline=$(grep '^run ' "$STUB_ARGS" | tail -1)
check starts_worker "run --auto -m flash --title P9-01 --format json, session saved, exit 0" bash -c '
  l=$1; [[ $l == *--auto* && $l == *"-m opencode/deepseek-v4.1-flash-free"* && $l == *"--title P9-01"* && $l == *"--format json"* ]] &&
  [ "$(cat "$2/P9-01.session")" = ses_test ] && [ "$3" = 0 ]' _ "$runline" "$WT_ROOT" "$(code)"
check status_json "branch + session in --json" bash -c '
  "$1" status P9-01 --json | jq -e ".branch == \"task/P9-01-hello-task-deja\" and .session == \"ses_test\"" >/dev/null' _ "$RUN_TASK"
rt start P9-01
check refuses_restart "exit 2 with 'use fix'" bash -c "[ $(code) = 2 ] && grep -q 'use fix' $T/out"
rt fix P9-01 "tighten copy"; runline=$(grep '^run ' "$STUB_ARGS" | tail -1)
check fix_reuses_session "--session ses_test + notes" bash -c '[[ $1 == *"--session ses_test"* && $1 == *"tighten copy"* ]]' _ "$runline"

fixture; rt milestone 9 hello; STUB_EXIT=3 rt start P9-01; c=$(code)
check records_worker_failure "start exits 3, status .exit 3" bash -c '
  [ "$1" = 3 ] && "$2" status P9-01 --json | jq -e ".exit == 3" >/dev/null' _ "$c" "$RUN_TASK"

fixture; rt milestone 9 hello; STUB_SLEEP=5 TASK_TIMEOUT=1 rt start P9-01; c=$(code)
check times_out "exit 124, status .exit 124" bash -c '
  [ "$1" = 124 ] && "$2" status P9-01 --json | jq -e ".exit == 124" >/dev/null' _ "$c" "$RUN_TASK"

fixture; rt milestone 9 hello; rt start P9-01; rt merge P9-01; c_empty=$(code); said 'nothing to merge'; s_empty=$?
touch "$WT_ROOT/P9-01/wip.txt"; rt merge P9-01; c_dirty=$(code); said 'uncommitted'; s_dirty=$?
check merge_refuses_dirty_or_empty "exit 2 'nothing to merge', then exit 2 'uncommitted'" \
  test "$c_empty/$s_empty/$c_dirty/$s_dirty" = "2/0/2/0"

fixture; rt milestone 9 hello; rt start P9-01; master_before=$(git rev-parse master)
echo hi > "$WT_ROOT/P9-01/hello.txt"
git -C "$WT_ROOT/P9-01" add hello.txt && git -C "$WT_ROOT/P9-01" -c user.name=t -c user.email=t@t commit -qm hi
rt merge P9-01; c=$(code)
check merge_lands_on_milestone "exit 0, merge commit on m/9, worktree gone, master unchanged" bash -c '
  [ "$1" = 0 ] && [[ $(git -C "$2/m9" log -1 --format=%s) == "Merge branch '"'"'task/P9-01"* ]] &&
  [ ! -d "$2/P9-01" ] && [ "$(git rev-parse master)" = "$3" ] && [ -f "$2/P9-01.log" ]' _ "$c" "$WT_ROOT" "$master_before"

fixture; rt milestone 9 hello; STUB_NOSESSION=1 rt start P9-01; c1=$(code); rt start P9-01; c2=$(code)
check retry_after_early_failure "failed start with no session can be started again" bash -c '
  [ "$1/$2" = "1/0" ] && [ "$(cat "$3/P9-01.session")" = ses_test ]' _ "$c1" "$c2" "$WT_ROOT"

fixture; rt milestone 9 hello; rt start P9-01
echo hi > "$WT_ROOT/P9-01/hello.txt"
git -C "$WT_ROOT/P9-01" add hello.txt && git -C "$WT_ROOT/P9-01" -c user.name=t -c user.email=t@t commit -qm hi
rt milestone 10 other; rt merge P9-01; c=$(code)
check merge_uses_task_milestone "lands on m/9-hello even when m10 is current" bash -c '
  [ "$1" = 0 ] && git -C "$2/m9" log -1 --format=%s | grep -q "task/P9-01" &&
  ! git -C "$2/m10" log --format=%s | grep -q "task/P9-01"' _ "$c" "$WT_ROOT"
rt fix P9-01 "again"; c1=$(code); said 'already merged'; s1=$?
rt start P9-01; c2=$(code); said 'already merged'; s2=$?
check merged_task_is_final "fix and start refuse a merged task" test "$c1/$s1/$c2/$s2" = "2/0/2/0"

fixture; rt milestone 9 hello; STUB_MODELS_PAD=20000 rt start P9-01
check long_model_list "a long 'opencode models' list still finds the model" test "$(code)" = 0

fixture; rt milestone 9 hello; STUB_EVENTS=30000 rt start P9-01
check long_worker_log "a long worker log still exits 0 with the session saved" bash -c '
  [ "$1" = 0 ] && [ "$(cat "$2/P9-01.session")" = ses_test ]' _ "$(code)" "$WT_ROOT"

echo; echo "$pass passed, $failed failed"
[ "$failed" -eq 0 ]
