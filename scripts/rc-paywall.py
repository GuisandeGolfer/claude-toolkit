#!/usr/bin/env python3
"""RevenueCat paywalls through REST API v2: read, back up, upload images, patch, publish.

Key: $RC_API_KEY, else `pass show $RC_PASS` (default api/revenuecat-v2). A v2 secret key
with Project configuration -> Offerings read_write (Packages read_write to duplicate).
v1 keys are rejected by v2. Project: $RC_PROJECT, else the key's only project.

  rc-paywall.py list                          paywalls in the project
  rc-paywall.py get PW [--out f.json]         full paywall incl. components (back this up first)
  rc-paywall.py tree PW                       component tree: type, id, text_lid, package_id
  rc-paywall.py text PW                       the published en_US (or default) localizations
  rc-paywall.py upload FILE [--json]          media asset -> prints an image `source` block
  rc-paywall.py patch PW BODY.json            WRITES the draft; fills `revision` from the server
  rc-paywall.py publish PW                    WRITES: publishes the draft

Read-only except `upload`, `patch`, `publish`. Exit 0 ok, 1 API error, 2 usage.

Lessons (2026-11-30, API v2):
- GET a paywall returns no design unless `?expand=components`; the design is under
  components.published / components.draft (draft is null until you patch).
- PATCH needs `default_locale` as a string (published may hold null; send "en_US"),
  and `revision` equal to the current one.
- Every `text_lid` must match ^[a-zA-Z0-9-_]{10}$, exactly 10 chars, or validation fails.
- Copy lives in components_localizations[locale][text_lid]; images in `source.light`
  (heic, heic_low_res, webp, webp_low_res, original, width, height).
- media_assets accepts {filename, content_type, file_data_base64} only, base64 <= 2.79 MB.
- Package cards take `overrides: [{conditions:[{type:"selected"}], properties:{...}}]`.
- Text variables: {{ product.price }}, {{ product.price_per_year }}, {{ product.offer_price_per_year }}.
"""
import base64, json, mimetypes, os, subprocess, sys, urllib.error, urllib.request

API = "https://api.revenuecat.com/v2"


def key():
    k = os.environ.get("RC_API_KEY")
    if not k:
        entry = os.environ.get("RC_PASS", "api/revenuecat-v2")
        k = subprocess.run(["pass", "show", entry], capture_output=True, text=True, check=True).stdout.splitlines()[0]
    return k.strip()


def call(method, path, body=None):
    req = urllib.request.Request(API + path, method=method,
                                 data=None if body is None else json.dumps(body).encode(),
                                 headers={"Authorization": "Bearer " + KEY, "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req) as r:
            return json.load(r)
    except urllib.error.HTTPError as e:
        err = json.loads(e.read() or b"{}")
        sys.exit(f"rc-paywall: {e.code} {err.get('message')} [{err.get('param')}]")


def project():
    p = os.environ.get("RC_PROJECT")
    if p:
        return p
    items = call("GET", "/projects")["items"]
    if len(items) != 1:
        sys.exit("rc-paywall: several projects; set RC_PROJECT to one of " + ", ".join(i["id"] for i in items))
    return items[0]["id"]


def full(pw):
    return call("GET", f"/projects/{PROJ}/paywalls/{pw}?expand=components")


def walk(c, depth=0):
    extra = " ".join(f"{k}={c[k]}" for k in ("text_lid", "package_id", "name") if c.get(k))
    print("  " * depth + f"{c.get('type')} {c.get('id')} {extra}")
    for ch in c.get("components") or []:
        walk(ch, depth + 1)
    for k in ("stack", "sticky_footer", "header"):
        if isinstance(c.get(k), dict):
            walk(c[k], depth + 1)


def main(a):
    if not a or a[0] in ("-h", "--help"):
        print(__doc__); return 0 if a else 2
    cmd, rest = a[0], a[1:]
    if cmd == "list":
        for p in call("GET", f"/projects/{PROJ}/paywalls")["items"]:
            print(p["id"], p.get("offering_id"), "rev", p.get("revision"), p.get("name"))
    elif cmd == "get":
        d = full(rest[0])
        if "--out" in rest:
            json.dump(d, open(rest[rest.index("--out") + 1], "w"), indent=1)
        else:
            print(json.dumps(d, indent=1))
    elif cmd == "tree":
        base = full(rest[0])["components"]["published"]["components_config"]["base"]
        for k in ("header", "stack", "sticky_footer"):
            if base.get(k):
                print(f"[{k}]"); walk(base[k])
    elif cmd == "text":
        pub = full(rest[0])["components"]["published"]
        loc = pub["components_localizations"]
        print(json.dumps(loc.get(pub.get("default_locale") or "en_US") or loc, indent=1, ensure_ascii=False))
    elif cmd == "upload":
        f = rest[0]
        ctype = mimetypes.guess_type(f)[0] or "image/png"
        a = call("POST", f"/projects/{PROJ}/media_assets", {"filename": os.path.basename(f), "content_type": ctype,
                 "file_data_base64": base64.b64encode(open(f, "rb").read()).decode()})
        b, fm = a["asset_base_url"], a["formats"]
        src = {"light": {k: f"{b}/{fm[k]['object_name']}" for k in fm}
               | {"original": f"{b}/{fm['webp']['object_name']}", "width": a["original_width"], "height": a["original_height"]}}
        print(json.dumps(a if "--json" in rest else src, indent=1))
    elif cmd == "patch":
        body = json.load(open(rest[1]))
        body["revision"] = call("GET", f"/projects/{PROJ}/paywalls/{rest[0]}")["revision"]
        body["default_locale"] = body.get("default_locale") or "en_US"
        r = call("PATCH", f"/projects/{PROJ}/paywalls/{rest[0]}", body)
        print("draft saved, revision", r["revision"])
    elif cmd == "publish":
        r = call("POST", f"/projects/{PROJ}/paywalls/{rest[0]}/actions/publish", {})
        print("published, revision", r["revision"])
    else:
        print(__doc__); return 2
    return 0


if __name__ == "__main__":
    if len(sys.argv) < 2 or sys.argv[1] in ("-h", "--help"):
        print(__doc__); sys.exit(0 if len(sys.argv) > 1 else 2)
    KEY = key()
    PROJ = project()
    sys.exit(main(sys.argv[1:]))
