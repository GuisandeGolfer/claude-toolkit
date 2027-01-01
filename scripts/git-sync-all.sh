#!/usr/bin/env bash
# Fetch every git repo under a folder and report ahead/behind/dirty. With --ff, also
# fast-forward repos that are clean and strictly behind. Never merges, stashes, or pushes.
# Usage: git-sync-all.sh [--ff] [root]     (default root: ~/Desktop)
# Exit: 0 = nothing needs attention; 1 = a fetch failed, or a repo is diverged or still behind.
set -u
ff=0; [ "${1:-}" = "--ff" ] && { ff=1; shift; }
root=${1:-$HOME/Desktop}; rc=0
[ -d "$root" ] || { echo "no such folder: $root" >&2; exit 2; }
export GIT_TERMINAL_PROMPT=0 GIT_SSH_COMMAND="ssh -o BatchMode=yes -o ConnectTimeout=15"
while IFS= read -r g; do
  r=${g%/.git}; note=""
  if [ -z "$(git -C "$r" remote 2>/dev/null)" ]; then note="no remote"
  elif ! git -C "$r" fetch --all --quiet </dev/null 2>/dev/null; then note="FETCH FAILED"; rc=1; fi
  dirty=$(git -C "$r" status --porcelain | wc -l | tr -d ' ')
  if counts=$(git -C "$r" rev-list --left-right --count 'HEAD...@{u}' 2>/dev/null); then
    read -r ahead behind <<<"$counts"
    if [ "$behind" -gt 0 ]; then
      if [ "$ahead" -gt 0 ]; then note="$note DIVERGED"; rc=1
      elif [ $ff = 1 ] && [ "$dirty" = 0 ] && git -C "$r" merge --ff-only --quiet '@{u}' >/dev/null 2>&1; then
        note="$note fast-forwarded $behind"; behind=0
      else note="$note BEHIND"; rc=1; fi
    fi
  else ahead=-; behind=-; [ -n "$note" ] || note="no upstream"; fi
  printf '%-60s ahead=%s behind=%s dirty=%s %s\n' "${r#"$root"/}" "$ahead" "$behind" "$dirty" "$note"
done < <(find "$root" \( -name node_modules -o -name DerivedData \) -prune -o -name .git -prune -print 2>/dev/null | sort)
exit $rc
