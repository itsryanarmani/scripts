#!/usr/bin/env python3
"""Fetch a post's assets for breakdown: low-res clip (first N sec), auto-subs/transcript, key frames, contact sheet, audio stats.
usage: breakdown_fetch.py OUTDIR SLUG URL [SECONDS=150]"""
import sys, os, subprocess, json, glob, re, shutil
YT = shutil.which("yt-dlp") or os.path.join(os.path.dirname(__file__), "../.venv/bin/yt-dlp")
out, slug, url = sys.argv[1:4]; secs = int(sys.argv[4]) if len(sys.argv) > 4 else 150
d = f"{out}/{slug}"; os.makedirs(d, exist_ok=True)
def sh(*a): return subprocess.run(a, capture_output=True, text=True)
sh(YT, "-f", "worst[height>=360]/worst", "--download-sections", f"*0-{secs}", "--force-keyframes-at-cuts",
   "--write-auto-subs", "--write-subs", "--sub-langs", "en.*,en", "--sub-format", "vtt", "--write-info-json",
   "-o", f"{d}/clip.%(ext)s", url)
vid = (glob.glob(f"{d}/clip.mp4") + glob.glob(f"{d}/clip.*.mp4") + glob.glob(f"{d}/clip.webm") + glob.glob(f"{d}/clip.mkv"))
vid = vid[0] if vid else None
# transcript
txt = ""
for v in glob.glob(f"{d}/*.vtt"):
    seen = []; 
    for l in open(v, errors="ignore"):
        l = re.sub(r"<[^>]+>", "", l).strip()
        if not l or "-->" in l or l.startswith(("WEBVTT", "Kind:", "Language:", "NOTE")): continue
        if not seen or seen[-1] != l: seen.append(l)
    txt = " ".join(seen); break
open(f"{d}/transcript.txt", "w").write(txt)
if vid:
    dur = float(sh("ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", vid).stdout.strip() or 0)
    meta = sh("ffprobe", "-v", "error", "-show_entries", "stream=codec_type,width,height,r_frame_rate", "-of", "json", vid).stdout
    os.makedirs(f"{d}/frames", exist_ok=True)
    # hook frames at 0,1,2,3s then uniform
    ts = [0, 1, 2, 3] + [round(dur * i / 8, 1) for i in range(2, 8)]
    for i, t in enumerate(sorted(set(ts))):
        sh("ffmpeg", "-y", "-ss", str(t), "-i", vid, "-frames:v", "1", "-vf", "scale=360:-2", f"{d}/frames/f{i:02d}_{t}s.jpg")
    sh("bash", "-c", f"ffmpeg -y -pattern_type glob -i '{d}/frames/f*.jpg' -vf tile=5x2 -frames:v 1 {d}/contact_sheet.jpg")
    vol = sh("ffmpeg", "-i", vid, "-af", "volumedetect", "-vn", "-f", "null", "-").stderr
    sil = sh("ffmpeg", "-i", vid, "-af", "silencedetect=n=-35dB:d=0.5", "-vn", "-f", "null", "-").stderr
    json.dump({"duration_s": dur, "streams": json.loads(meta or "{}"),
               "volume": re.findall(r"(mean_volume|max_volume): (-?[\d.]+) dB", vol),
               "silences": len(re.findall("silence_start", sil))}, open(f"{d}/media_stats.json", "w"), indent=1)
info = glob.glob(f"{d}/*.info.json")
if info:
    i = json.load(open(info[0]))
    json.dump({k: i.get(k) for k in ["title", "uploader", "view_count", "like_count", "comment_count", "duration", "upload_date", "description", "tags", "track", "artist", "chapters", "webpage_url"]},
              open(f"{d}/meta.json", "w"), indent=1)
print(slug, "video" if vid else "NO VIDEO", "transcript_chars", len(txt))
