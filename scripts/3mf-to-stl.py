#!/usr/bin/env python3
"""Extract every mesh object from a .3mf (Bambu/Orca/Prusa project or plain 3MF) to binary STL,
and print each mesh's bounding box. Python 3 stdlib only.

Why: OpenSCAD can't always import multi-object Bambu 3MFs, and you often just need the reference
part (a clip, a board) as an STL to import(), measure, or slice in OpenSCAD.

Meshes are written in their LOCAL object coordinates (component/build transforms are NOT applied),
which is what you want for measuring a part. Output: <outdir>/<3mf-stem>_<object-file>_<id>.stl

Usage:  3mf-to-stl.py FILE.3mf [--out DIR] [--json]
Exit:   0 = at least one mesh written, 1 = no meshes found, 2 = usage/read error.
"""
import json, os, re, struct, sys, zipfile

def meshes(xml):
    # one 3MF model file can hold several <object id=..><mesh>; split on object tags
    for m in re.finditer(r'<object\b[^>]*\bid="(\d+)"[^>]*>(.*?)</object>', xml, re.S):
        body = m.group(2)
        v = [tuple(map(float, t)) for t in re.findall(r'<vertex\s+x="([^"]+)"\s+y="([^"]+)"\s+z="([^"]+)"', body)]
        f = [tuple(map(int, t)) for t in re.findall(r'<triangle\s+v1="(\d+)"\s+v2="(\d+)"\s+v3="(\d+)"', body)]
        if v and f:
            yield m.group(1), v, f

def main(argv):
    args = [a for a in argv if not a.startswith("--")]
    as_json = "--json" in argv
    out = None
    if "--out" in argv:
        i = argv.index("--out")
        out = argv[i + 1] if i + 1 < len(argv) else None
        args = [a for a in args if a != out]
    if len(args) != 1:
        print(__doc__, file=sys.stderr); return 2
    src = args[0]
    out = out or os.path.dirname(os.path.abspath(src))
    os.makedirs(out, exist_ok=True)
    stem = os.path.splitext(os.path.basename(src))[0]
    try:
        z = zipfile.ZipFile(src)
    except Exception as e:
        print(f"cannot read {src}: {e}", file=sys.stderr); return 2
    rows = []
    for name in z.namelist():
        if not name.endswith(".model"):
            continue
        xml = z.read(name).decode("utf-8", "replace")
        for oid, v, f in meshes(xml):
            mn = [min(p[i] for p in v) for i in range(3)]
            mx = [max(p[i] for p in v) for i in range(3)]
            path = os.path.join(out, f"{stem}_{os.path.splitext(os.path.basename(name))[0]}_{oid}.stl")
            with open(path, "wb") as o:
                o.write(b"\0" * 80 + struct.pack("<I", len(f)))
                for a, b, c in f:
                    o.write(struct.pack("<12fH", 0, 0, 0, *v[a], *v[b], *v[c], 0))
            rows.append({"stl": path, "source": name, "object_id": oid, "triangles": len(f),
                         "min": [round(x, 3) for x in mn], "size": [round(mx[i] - mn[i], 3) for i in range(3)]})
    if as_json:
        print(json.dumps(rows, indent=1))
    else:
        for r in rows:
            print(f"{os.path.basename(r['stl'])}: {r['triangles']} tris, size {r['size']} mm, min {r['min']}")
        if not rows:
            print("no meshes found")
    return 0 if rows else 1

if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
