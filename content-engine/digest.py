#!/usr/bin/env python3
"""Make compact digests from raw pulls (TikTok search jobs + X posts) so LLM steps read little.
usage: digest.py ROUND_DIR   -> raw/_digest_crossniche.txt, raw/_digest_x.txt"""
import sys, json, glob, os
R = sys.argv[1] + "/raw"
def find(o):
    if isinstance(o, list) and o and isinstance(o[0], dict): return o
    if isinstance(o, dict):
        for v in o.values():
            r = find(v)
            if r: return r
rows = []
for f in glob.glob(f"{R}/tt_search_*.json"):
    for e in find(json.load(open(f)).get("output", {})) or []:
        rows.append((e.get("views") or 0, os.path.basename(f)[10:-5], e["author"]["handle"], e.get("likes"), e.get("durationSeconds"), (e.get("text") or "")[:110].replace("\n", " "), e["url"]))
rows.sort(reverse=True)
open(f"{R}/_digest_crossniche.txt", "w").write("\n".join(f"{r[0]} views | {r[1]} | @{r[2]} | likes {r[3]} | {r[4]}s | {r[5]} | {r[6]}" for r in rows))
xs = []
for f in glob.glob(f"{R}/x_creators*.json"):
    d = json.load(open(f)); um = {u["id"]: u["username"] for u in d.get("includes", {}).get("users", [])}
    for p in d.get("data", []): xs.append((p["public_metrics"]["like_count"], um.get(p["author_id"]), p["public_metrics"]["impression_count"], p["text"][:160].replace("\n", " "), p.get("url")))
xs.sort(reverse=True)
open(f"{R}/_digest_x.txt", "w").write("\n".join(f"{a} likes | @{b} | {c} imp | {t} | {u}" for a, b, c, t, u in xs))
print(len(rows), "tiktok rows,", len(xs), "x posts")
