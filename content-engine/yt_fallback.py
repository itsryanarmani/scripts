#!/usr/bin/env python3
"""When yt-dlp download is bot-blocked: transcript via Monid free endpoint + YouTube thumbnails (0-3.jpg = 4 frames) + metadata.
usage: yt_fallback.py OUTDIR SLUG VIDEO_ID"""
import sys, os, json, time, urllib.request
sys.path.insert(0, os.path.dirname(__file__))
from monid import call
out, slug, vid = sys.argv[1:4]; d = f"{out}/{slug}"; os.makedirs(d + "/frames", exist_ok=True)
r = call("monid_run", {"provider": "sft", "endpoint": "/free/youtube/transcript", "maxCost": 0, "input": {"body": {"video": vid, "language": "en"}}})
for _ in range(30):
    if r.get("status") in ("COMPLETED", "FAILED", "BLOCKED", "TIMED_OUT", "STOPPED"): break
    time.sleep(4); r = call("monid_get_run", {"runId": r["runId"]})
o = r.get("output") or {}
o = o if isinstance(o, dict) else (o[0] if o else {})
segs = o.get("segments") or (o.get("items") or [{}])[0].get("segments") or []
json.dump(r, open(d + "/transcript_raw.json", "w"), indent=1)
open(d + "/transcript.txt", "w").write(o.get("text") or " ".join(s["text"] for s in segs))
open(d + "/transcript_timed.txt", "w").write("\n".join(f"[{s['startMs']/1000:.0f}s] {s['text']}" for s in segs))
for n in ["maxresdefault", "0", "1", "2", "3"]:
    try: open(f"{d}/frames/yt_{n}.jpg", "wb").write(urllib.request.urlopen(f"https://i.ytimg.com/vi/{vid}/{n}.jpg", timeout=20).read())
    except Exception: pass
print(slug, r.get("status"), len(open(d + "/transcript.txt").read()), "chars")
