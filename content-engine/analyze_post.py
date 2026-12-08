#!/usr/bin/env python3
"""Break a post down with a FREE OpenRouter vision model. Reads SLUG dir made by breakdown_fetch.py / yt_fallback.py.
usage: analyze_post.py BREAKDOWN_DIR SLUG "stats/context line"   -> writes SLUG/breakdown.md"""
import sys, os, json, base64, urllib.request, re
d = f"{sys.argv[1]}/{sys.argv[2]}"; ctx = sys.argv[3] if len(sys.argv) > 3 else ""
key = [l.split("=", 1)[1].strip().strip('"') for l in open(os.path.expanduser("~/.secrets/openrouter.env")) if l.startswith("OPENROUTER_API_KEY=")][0]
MODELS = ["google/gemma-4-31b-it:free", "nvidia/nemotron-3.5-super-vl:free", "google/gemma-4-26b-a4b-it:free", "particle-ai/particle-1:free"]
tr = open(f"{d}/transcript.txt").read() if os.path.exists(f"{d}/transcript.txt") else ""
timed = open(f"{d}/transcript_timed.txt").read()[:9000] if os.path.exists(f"{d}/transcript_timed.txt") else tr[:9000]
stats = open(f"{d}/media_stats.json").read() if os.path.exists(f"{d}/media_stats.json") else "(no media download; only YT thumbnails at ~25/50/75% + max thumbnail; audio unknown)"
img = base64.b64encode(open(f"{d}/contact_sheet.jpg", "rb").read()).decode()
prompt = f"""You are a short-form/long-form video analyst. Post context: {ctx}
Media stats: {stats[:700]}
Transcript (timed where available, may be truncated): {timed}
The image is a contact sheet of key frames (left-to-right, top-to-bottom, time order).
Produce a breakdown in markdown with these exact sections, concise bullets:
## Hook (first 3 sec / first line, quote it, and classify the hook type)
## Structure (beat by beat with approx timestamps)
## Storyboard (frame-by-frame from the contact sheet: what is on screen)
## Framing & shots (camera distance, angle, cuts, b-roll, screen recordings, text overlays)
## Character / on-camera style (wardrobe, energy, delivery, pace, eye contact)
## Audio & music (voice, music presence/genre guess, SFX, loudness; say 'unknown' if not inferable)
## Call to action
## Why it works (3 bullets)
## Steal-able pattern (1 line)
Be honest about what you cannot see."""
body = lambda m: json.dumps({"model": m, "messages": [{"role": "user", "content": [{"type": "text", "text": prompt},
        {"type": "image_url", "image_url": {"url": "data:image/jpeg;base64," + img}}]}], "max_tokens": 1800}).encode()
import subprocess, shutil
def hub(model="sonnet"):
    """fallback: cliproxy claude-hub CLI, reads the contact sheet from disk"""
    env = dict(os.environ, CLAUDE_CONFIG_DIR=os.path.expanduser("~/.claude-hub"))
    p = prompt + f"\nThe contact sheet image is at {d}/contact_sheet.jpg - open it with your Read tool first."
    r = subprocess.run(["claude", "-p", p, "--model", model, "--allowed-tools", "Read", "--add-dir", d], capture_output=True, text=True, env=env, timeout=300)
    return r.stdout.strip()
for m in (MODELS if os.environ.get("BACKEND") != "hub" else []):
    try:
        r = urllib.request.Request("https://openrouter.ai/api/v1/chat/completions", body(m), {"Authorization": "Bearer " + key, "Content-Type": "application/json"})
        j = json.loads(urllib.request.urlopen(r, timeout=180).read())
        txt = j["choices"][0]["message"]["content"]; u = j.get("usage", {})
        open(f"{d}/breakdown.md", "w").write(f"# {sys.argv[2]}\n_{ctx}_\n_model: {m} | tokens in/out: {u.get('prompt_tokens')}/{u.get('completion_tokens')}_\n\n{txt}\n")
        print(sys.argv[2], "ok", m, u.get("prompt_tokens"), u.get("completion_tokens")); break
    except Exception as e:
        print(sys.argv[2], "fail", m, str(e)[:100])

if not os.path.exists(f"{d}/breakdown.md"):
    t = hub(os.environ.get("HUB_MODEL", "sonnet"))
    if t:
        open(f"{d}/breakdown.md", "w").write(f"# {sys.argv[2]}\n_{ctx}_\n_model: claude-hub {os.environ.get('HUB_MODEL','sonnet')} (cliproxy)_\n\n{t}\n"); print(sys.argv[2], "ok hub")
    else: print(sys.argv[2], "hub failed")
