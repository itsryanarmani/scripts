#!/usr/bin/env python3
"""Free Monid (freeapi.so) pulls: TikTok / Reddit / YouTube. Free tier: 50 calls/hr, 200/day.
usage: pull_monid.py OUTDIR   (edit JOBS or pass jobs json via JOBS env)"""
import sys, os, json, time
from concurrent.futures import ThreadPoolExecutor
sys.path.insert(0, os.path.dirname(__file__))
from monid import call
JOBS = [
 ("tt_Dan_Martell",  "/free/tiktok/videos", {"handle": "danmartell", "limit": 10}),
 ("tt_Riley_Brown",  "/free/tiktok/videos", {"handle": "rileybrown.ai", "limit": 10}),
 ("tt_Peter_Yang",   "/free/tiktok/videos", {"handle": "peteryang", "limit": 10}),
 ("tt_search_pov",       "/free/tiktok/search", {"query": "pov", "limit": 20}),
 ("tt_search_storytime", "/free/tiktok/search", {"query": "storytime", "limit": 20}),
 ("tt_search_skit",      "/free/tiktok/search", {"query": "comedy skit", "limit": 20}),
 ("tt_search_dayinmylife","/free/tiktok/search", {"query": "day in my life", "limit": 20}),
 ("tt_search_ai_money",  "/free/tiktok/search", {"query": "ai make money", "limit": 20}),
 ("rd_TikTokCringe_top", "/free/reddit/subreddit-posts", {"subreddit": "TikTokCringe", "sort": "top", "limit": 25}),
 ("rd_videos_top",       "/free/reddit/subreddit-posts", {"subreddit": "videos", "sort": "top", "limit": 25}),
 ("rd_all_top",          "/free/reddit/subreddit-posts", {"subreddit": "all", "sort": "top", "limit": 25}),
]
def run(job):
    name, ep, body = job
    try:
        r = call("monid_run", {"provider": "sft", "endpoint": ep, "maxCost": 0, "input": {"body": body}})
        for _ in range(30):
            st = r.get("status") if isinstance(r, dict) else None
            if st in (None, "COMPLETED", "FAILED", "BLOCKED", "TIMED_OUT", "STOPPED"): break
            time.sleep(5); r = call("monid_get_run", {"runId": r.get("runId") or r.get("id")})
        return name, r
    except Exception as e:
        return name, {"error": str(e)[:300]}
if __name__ == "__main__":
    out = sys.argv[1]; os.makedirs(out, exist_ok=True)
    jobs = json.loads(os.environ["JOBS"]) if "JOBS" in os.environ else JOBS
    with ThreadPoolExecutor(6) as ex:
        for name, r in ex.map(run, jobs):
            json.dump(r, open(f"{out}/{name}.json", "w"), indent=1)
            print(name, (r.get("status") or r.get("error") or "?") if isinstance(r, dict) else "?")
