#!/usr/bin/env python3
"""YouTube search sorted by view count (this week) via yt-dlp. usage: pull_yt_search.py OUT.json "query" ...
Uses sp filter: this week + sort by views + short(<4min) = CAMSBAgDEAE%3D? (falls back to plain search)."""
import sys, json, subprocess, os, shutil, urllib.parse
YT = shutil.which("yt-dlp") or os.path.join(os.path.dirname(__file__), "../.venv/bin/yt-dlp")
SP = "CAMSBAgDEAE%3D"  # sort=views, upload=this week, type=video
out = {}
for q in sys.argv[2:]:
    url = f"https://www.youtube.com/results?search_query={urllib.parse.quote(q)}&sp={SP}"
    p = subprocess.run([YT, "--flat-playlist", "-J", "--playlist-end", "15", url], capture_output=True, text=True)
    try: d = json.loads(p.stdout)
    except Exception: out[q] = []; continue
    out[q] = [{"id": e["id"], "title": e.get("title"), "views": e.get("view_count"), "duration": e.get("duration"),
               "channel": e.get("channel") or e.get("uploader"), "url": f"https://www.youtube.com/watch?v={e['id']}"} for e in d.get("entries", []) if e]
json.dump(out, open(sys.argv[1], "w"), indent=1)
for q, v in out.items(): print(q, len(v), [(x["title"][:35], x["views"], x["duration"]) for x in v[:3]])
