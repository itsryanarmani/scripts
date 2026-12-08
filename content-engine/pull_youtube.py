#!/usr/bin/env python3
"""Pull top (popular) + recent + shorts from YouTube channels with yt-dlp (no key).
usage: pull_youtube.py OUTDIR @handle[:Name] ..."""
import sys, json, subprocess, os, shutil
YT = shutil.which("yt-dlp") or os.path.join(os.path.dirname(__file__), "../.venv/bin/yt-dlp")
def flat(url, n):
    p = subprocess.run([YT, "--flat-playlist", "-J", "--playlist-end", str(n), url], capture_output=True, text=True)
    try: d = json.loads(p.stdout) or {}
    except Exception: return []
    return [{"id": e["id"], "title": e.get("title"), "views": e.get("view_count"), "duration": e.get("duration"),
             "url": f"https://www.youtube.com/watch?v={e['id']}"} for e in d.get("entries", []) if e]
def main(out, chans):
    os.makedirs(out, exist_ok=True)
    for c in chans:
        h, _, name = c.partition(":"); name = name or h
        base = f"https://www.youtube.com/{h}"
        r = {"creator": name, "handle": h,
             "popular_videos": sorted(flat(base + "/videos?view=0&sort=p", 15), key=lambda x: -(x["views"] or 0)),
             "recent_videos": flat(base + "/videos", 10),
             "popular_shorts": sorted(flat(base + "/shorts?view=0&sort=p", 15), key=lambda x: -(x["views"] or 0)),
             "recent_shorts": flat(base + "/shorts", 10)}
        json.dump(r, open(f"{out}/yt_{name.replace(' ','_')}.json", "w"), indent=1)
        print(name, {k: len(v) for k, v in r.items() if isinstance(v, list)})
if __name__ == "__main__": main(sys.argv[1], sys.argv[2:])
