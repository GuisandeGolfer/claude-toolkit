# Worker instructions (opencode)

You are a worker on one task. A lead agent wrote your brief and will review what you hand
back; a human merges. Project rules are in `CLAUDE.md` (or the README) — read them before
changing anything.

1. Read your task file, `docs/tasks/<id>.md`. Do only what its `## Brief` says; anything
   else you think should happen goes under `## Notes` as a suggestion.
2. Stay inside the Brief's **Touch** list. Do not add dependencies.
   Scratch files go in `.scratch/` in your worktree (add it to `.gitignore`).
   Writes outside your worktree are denied.
   Use paths relative to your worktree: shell arguments with `/…`, `~`, `..` or `$` are denied.
3. Run the project's tests (<test command>). They must pass.
4. Fill `## Result` (what changed, what you skipped, what to check), set `status: review`,
   and commit everything on your branch.
5. Shell access is an allowlist in `opencode.json`. Never run `git push`, `git merge`,
   `git checkout <base>`, `pass` or <project-specific commands>. If a command you need is
   blocked, do not look for a way around it — say so in Notes.
