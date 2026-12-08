#!/usr/bin/env python3
"""Append one JSON line to runs.jsonl (the improvement log).
usage: log_run.py RUNS.jsonl --round 1 --wall-min 55 --own-tokens 150000 --free-tokens 60000 \
       --quality 7 --why "..." --ok "yt-dlp,monid" --failed "yt-download,reddit" [--feedback "..."]
Targets: 50% faster, 50% fewer tokens, 50% higher quality vs round 1 baseline."""
import argparse, json, datetime
a = argparse.ArgumentParser()
a.add_argument("path"); a.add_argument("--round", type=int, required=True); a.add_argument("--wall-min", type=float, required=True)
a.add_argument("--own-tokens", type=int, default=0); a.add_argument("--free-tokens", type=int, default=0)
a.add_argument("--quality", type=float, required=True); a.add_argument("--why", default=""); a.add_argument("--ok", default=""); a.add_argument("--failed", default="")
a.add_argument("--feedback", default="")
x = a.parse_args()
rec = {"round": x.round, "ts": datetime.datetime.now().astimezone().isoformat(timespec="seconds"), "wall_min": x.wall_min,
       "tokens": {"agent": x.own_tokens, "free_models_and_hubs": x.free_tokens}, "quality_1_10": x.quality, "quality_why": x.why,
       "sources_ok": [s for s in x.ok.split(",") if s], "sources_failed": [s for s in x.failed.split(",") if s], "user_feedback": x.feedback}
open(x.path, "a").write(json.dumps(rec) + "\n"); print(json.dumps(rec))
