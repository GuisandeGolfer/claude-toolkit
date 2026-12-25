#!/usr/bin/env python3
"""Does a Claude Code skill activate when it should? Runs each prompt in evals.json through headless
`claude -p` with only the Skill tool available, so nothing can be edited, run or bought.

  skill-trigger-test.py ~/.claude/skills/<name> [more skills] [--jobs 6] [--model sonnet] [--json]

evals.json: {"skill": "name", "cases": [{"prompt": "...", "expect": "trigger" | "skip" | "ask"}]}
  trigger  the skill is loaded        skip  not loaded, not offered
  ask      not loaded, and the reply offers it ("Want me to use the <name> skill ...")
Exit 0 = every case as expected. Uses your Claude subscription: one short run per case.
"""
import argparse, concurrent.futures as cf, json, pathlib, re, subprocess, sys, tempfile


def run(skill, case, model, cwd):
    cmd = ["claude", "-p", "--output-format", "stream-json", "--verbose", "--tools", "Skill", "--allowedTools", "Skill",
           "--strict-mcp-config", "--no-session-persistence"] + (["--model", model] if model else [])
    slash = case["prompt"].split()[0] == "/" + skill
    loaded, text, err = False, [], ""
    p = subprocess.Popen(cmd, cwd=cwd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
    p.stdin.write(case["prompt"]); p.stdin.close()
    finished = False
    for line in p.stdout:
        try:
            m = json.loads(line)
        except ValueError:
            continue
        if slash and m.get("subtype") == "init":   # slash commands load without a tool call; the CLI must know the name
            loaded = skill in m.get("slash_commands", [])
        for b in (m.get("message") or {}).get("content") or [] if m.get("type") == "assistant" else []:
            if b.get("type") == "text":
                text.append(b["text"])
            if b.get("type") == "tool_use" and b["name"] == "Skill" and b["input"].get("skill", "").split(":")[-1] == skill:
                loaded = True
        if m.get("type") == "result":
            finished = True
            err = m.get("result", "") if m.get("is_error") else ""
        if loaded and not slash:
            finished = True
            p.kill()      # decided; don't pay for the rest of the answer
            break
    p.wait()
    reply = "\n".join(text)
    offered = bool(re.search(rf"want me to use the [`*]*{re.escape(skill)}[`*]* skill", reply, re.I))
    got = "error" if err or not finished else "trigger" if loaded else "ask" if offered else "skip"
    return dict(skill=skill, prompt=case["prompt"], expect=case["expect"], got=got, ok=got == case["expect"], reply=(err or reply)[:300])


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("skills", nargs="+", type=pathlib.Path)
    ap.add_argument("--jobs", type=int, default=6)
    ap.add_argument("--model")
    ap.add_argument("--repeat", type=int, default=1, help="run each case N times; activation is not deterministic")
    ap.add_argument("--json", action="store_true")
    a = ap.parse_args()
    todo = []
    for s in a.skills:
        d = json.loads((s / "evals.json").read_text())
        todo += [(d["skill"], c) for c in d["cases"] for _ in range(a.repeat)]
    with tempfile.TemporaryDirectory() as cwd, cf.ThreadPoolExecutor(a.jobs) as ex:
        res = list(ex.map(lambda t: run(*t, a.model, cwd), todo))
    if a.json:
        print(json.dumps(res, indent=1))
    else:
        for r in res:
            print("ok  " if r["ok"] else "FAIL", f"{r['skill']:<22} want {r['expect']:<8} got {r['got']:<8}", r["prompt"][:70])
            if not r["ok"]:
                print("      reply:", r["reply"].replace("\n", " ")[:220])
        print(f"{sum(r['ok'] for r in res)}/{len(res)} as expected")
    sys.exit(not all(r["ok"] for r in res))


if __name__ == "__main__":
    main()
