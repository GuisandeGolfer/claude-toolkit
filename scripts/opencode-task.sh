#!/usr/bin/env bash
# Hand a roadmap task to an opencode worker in its own git worktree.
# Pattern and guardrails: templates/opencode-workers/README.md. Tests: templates/opencode-workers/test/.
#
#   opencode-task.sh milestone <n> <slug>    branch m/<n>-<slug> from $BASE, worktree $WT_ROOT/m<n>
#   opencode-task.sh start <id> [--model M]  worktree $WT_ROOT/<id> on task/<id>-<slug>, run the worker
#   opencode-task.sh fix <id> "<notes>"      another round in the same opencode session
#   opencode-task.sh status <id> [--json]    branch, worktree, session, last exit, log
#   opencode-task.sh merge <id>              land a reviewed task on its milestone branch
#
# Env: OPENCODE_BIN, WT_ROOT, BASE, TASK_TIMEOUT (seconds), MODEL, TASK_DIR.
# Exit: 0 ok, 2 refused (bad input or state), 124 worker timed out, else the worker's code.
set -euo pipefail

OPENCODE_BIN=${OPENCODE_BIN:-opencode}
BASE=${BASE:-master}
TASK_TIMEOUT=${TASK_TIMEOUT:-1800}
TASK_DIR=${TASK_DIR:-docs/tasks}
DEFAULT_MODEL=opencode/deepseek-v4.1-flash-free
# The main checkout, even when called from inside a task worktree.
REPO=$(dirname "$(git rev-parse --path-format=absolute --git-common-dir)")
WT_ROOT=${WT_ROOT:-$(dirname "$REPO")/$(basename "$REPO")-wt}

die() { echo "run-task: $*" >&2; exit 2; }

need_id() {
  [[ ${1:-} =~ ^P[0-9]+-[0-9]{2}$ ]] || die "bad task id '${1:-}' (want e.g. P2-03)"
}

# use_milestone m2: sets M, MWT (its worktree) and MBRANCH.
use_milestone() {
  M=$1; MWT=$WT_ROOT/$M
  [ -d "$MWT" ] || die "milestone worktree $MWT is missing"
  MBRANCH=$(git -C "$MWT" branch --show-current)
}

# New tasks go on the current milestone.
need_milestone() {
  [ -f "$WT_ROOT/current" ] || die "no milestone yet: run 'opencode-task.sh milestone <n> <slug>' first"
  use_milestone "$(cat "$WT_ROOT/current")"
}

# An existing task stays on the milestone it was cut from, whatever is current now.
task_milestone() {
  [ -f "$WT_ROOT/$1.milestone" ] || die "$1 was never started"
  [ -f "$WT_ROOT/$1.merged" ] && die "$1 already merged into $(cat "$WT_ROOT/$1.merged")"
  use_milestone "$(cat "$WT_ROOT/$1.milestone")"
}

# "# P9-01 · Hello "task" · déjà" -> "hello-task-deja"
slug_of() {
  head -1 "$1" | sed -E 's/^#[[:space:]]*P[0-9]+-[0-9]+[[:space:]]*//' |
    perl -CS -MUnicode::Normalize -pe '$_ = NFKD($_); s/\p{M}//g; $_ = lc; s/[^a-z0-9]+/-/g; s/^-+|-+$//g' |
    cut -c1-40 | sed -E 's/-+$//'
}

# The Brief's "Model:" line, if it has one.
brief_model() {
  sed -n '/^## Brief/,/^## /p' "$1" | grep -m1 -iE 'model:' |
    sed -E 's/.*[Mm]odel:[*[:space:]]*`?([^` ]+)`?.*/\1/' || true
}

worker_prompt() {
  cat <<EOF
You are a worker on task $1. Read AGENTS.md, CLAUDE.md, docs/CLAUDE.MD and $TASK_DIR/$1.md.
Do only what the Brief says and stay inside its Touch list. Run make test; it must pass.
Fill the Result section, set status: review, and commit on your branch.
Never push, merge, switch to the base branch, or touch secrets. AGENTS.md lists what else is off limits.
EOF
}

# run_worker <id> <prompt> [extra opencode args...]; records exit and session id.
run_worker() {
  local id=$1 prompt=$2; shift 2
  local wt=$WT_ROOT/$id log=$WT_ROOT/$id.log model code=0
  model=$(cat "$WT_ROOT/$id.model")
  (cd "$wt" && perl -e 'alarm shift; exec @ARGV' "$TASK_TIMEOUT" \
    "$OPENCODE_BIN" run --auto -m "$model" --format json --title "$id" \
    --file "$TASK_DIR/$id.md" "$@" "$prompt") >>"$log" 2>&1 || code=$?
  [ "$code" = 142 ] && code=124   # SIGALRM from the watchdog
  echo "$code" > "$WT_ROOT/$id.exit"
  if [ ! -s "$WT_ROOT/$id.session" ]; then
    jq -rRn 'first(inputs | fromjson? | objects | .sessionID // empty)' "$log" > "$WT_ROOT/$id.session"
  fi
  if [ "$code" = 124 ]; then echo "run-task: $id timed out after ${TASK_TIMEOUT}s" >&2
  elif [ "$code" != 0 ]; then echo "run-task: worker for $id exited $code (log: $log)" >&2
  else echo "$id: worker finished, review with: git -C $WT_ROOT/$M diff $MBRANCH...$(cat "$WT_ROOT/$id.branch")"
  fi
  return "$code"
}

cmd_milestone() {
  local n=${1:-} slug=${2:-}
  [[ $n =~ ^[0-9]+$ && $slug =~ ^[a-z0-9-]+$ ]] || die "usage: milestone <n> <slug>"
  mkdir -p "$WT_ROOT"
  if [ ! -d "$WT_ROOT/m$n" ]; then
    git -C "$REPO" worktree add -q -b "m/$n-$slug" "$WT_ROOT/m$n" "$BASE"
  fi
  echo "m$n" > "$WT_ROOT/current"
  echo "milestone m/$n-$slug at $WT_ROOT/m$n"
}

cmd_start() {
  local id=${1:-} model=""; need_id "$id"; shift
  [ "${1:-}" = --model ] && model=${2:-}
  [ -f "$WT_ROOT/$id.merged" ] && die "$id already merged into $(cat "$WT_ROOT/$id.merged")"
  need_milestone
  if [ -e "$WT_ROOT/$id" ]; then
    [ -s "$WT_ROOT/$id.session" ] && die "$id already started; use fix"
    # A start that died before opencode gave a session id (auth, bun install): start over.
    echo "run-task: $id never got a session; recreating its worktree" >&2
    git -C "$REPO" worktree remove --force "$WT_ROOT/$id"
    git -C "$REPO" branch -q -D "$(cat "$WT_ROOT/$id.branch")" 2>/dev/null || true
  fi
  [ -z "$(git -C "$MWT" status --porcelain)" ] ||
    die "$MWT has uncommitted changes; commit the brief on $MBRANCH first"
  local file=$MWT/$TASK_DIR/$id.md
  [ -f "$file" ] || die "no $TASK_DIR/$id.md on $MBRANCH"
  grep -q '^## Brief' "$file" || die "no ## Brief in $TASK_DIR/$id.md"
  model=${model:-$(brief_model "$file")}; model=${model:-${MODEL:-$DEFAULT_MODEL}}
  grep -qxF -- "$model" <<<"$("$OPENCODE_BIN" models)" || die "unknown model '$model' (see: opencode models)"

  local branch="task/$id-$(slug_of "$file")"
  echo "$model" > "$WT_ROOT/$id.model"; echo "$branch" > "$WT_ROOT/$id.branch"
  echo "$M" > "$WT_ROOT/$id.milestone"
  : > "$WT_ROOT/$id.log"; : > "$WT_ROOT/$id.session"
  git -C "$REPO" worktree add -q -b "$branch" "$WT_ROOT/$id" "$MBRANCH"
  if [ -f "$WT_ROOT/$id/package.json" ]; then
    (cd "$WT_ROOT/$id" && bun install --frozen-lockfile --silent)
  fi
  run_worker "$id" "$(worker_prompt "$id")"
}

cmd_fix() {
  local id=${1:-} notes=${2:-}; need_id "$id"
  [ -n "$notes" ] || die "usage: fix <id> \"<review notes>\""
  task_milestone "$id"
  [ -d "$WT_ROOT/$id" ] || die "no worktree for $id"
  [ -s "$WT_ROOT/$id.session" ] || die "no session recorded for $id; run start again"
  run_worker "$id" "Review notes from the lead on $id:
$notes
Apply them, run make test, update the Result section, and commit." \
    --session "$(cat "$WT_ROOT/$id.session")"
}

cmd_status() {
  local id=${1:-}; need_id "$id"
  [ -f "$WT_ROOT/$id.branch" ] || die "$id was never started"
  local exit; exit=$(cat "$WT_ROOT/$id.exit" 2>/dev/null || echo null)
  local wt=$WT_ROOT/$id; [ -d "$wt" ] || wt=""
  local json; json=$(jq -n --arg id "$id" --arg branch "$(cat "$WT_ROOT/$id.branch")" \
    --arg worktree "$wt" --arg session "$(cat "$WT_ROOT/$id.session" 2>/dev/null)" \
    --argjson exit "$exit" --arg log "$WT_ROOT/$id.log" \
    --arg milestone "$(cat "$WT_ROOT/$id.milestone" 2>/dev/null)" \
    --arg merged "$(cat "$WT_ROOT/$id.merged" 2>/dev/null)" \
    '{id: $id, branch: $branch, milestone: $milestone, worktree: $worktree, session: $session, exit: $exit, merged: $merged, log: $log}')
  if [ "${2:-}" = --json ]; then echo "$json"
  else jq -r 'to_entries[] | "\(.key)\t\(.value)"' <<<"$json"
  fi
}

cmd_merge() {
  local id=${1:-}; need_id "$id"; task_milestone "$id"
  local wt=$WT_ROOT/$id branch
  [ -d "$wt" ] || die "no worktree for $id"
  branch=$(cat "$WT_ROOT/$id.branch")
  [ -z "$(git -C "$wt" status --porcelain)" ] ||
    die "$id has uncommitted changes in $wt; the worker must commit (send a fix round)"
  [ "$(git -C "$REPO" rev-list --count "$MBRANCH..$branch")" -gt 0 ] ||
    die "nothing to merge: $branch has no commits beyond $MBRANCH"
  git -C "$MWT" merge -q --no-ff --no-edit "$branch"
  git -C "$REPO" worktree remove "$wt"
  git -C "$MWT" branch -q -d "$branch"
  echo "$MBRANCH" > "$WT_ROOT/$id.merged"
  echo "$id merged into $MBRANCH (log kept at $WT_ROOT/$id.log)"
}

case "${1:-}" in
  milestone|start|fix|status|merge) cmd=$1; shift; "cmd_$cmd" "$@" ;;
  *) sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'; exit 2 ;;
esac
