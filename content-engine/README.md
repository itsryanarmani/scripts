# content-engine scripts (v1)

Repeatable pull -> breakdown -> ideas pipeline. Free sources only.

| script | job |
|---|---|
| `pull_youtube.py` | top + recent videos/shorts per channel via yt-dlp (no key) |
| `pull_monid.py`, `monid.py` | freeapi.so / Monid free endpoints (TikTok, Reddit, YouTube). Reads `~/.secrets/monid.env`, never prints it |
| `pull_yt_search.py` | YouTube search sorted by views (noisy) |
| `digest.py` | compact digests of raw pulls |
| `breakdown_fetch.py` | low-res clip, subs, key frames, contact sheet, audio stats |
| `yt_fallback.py` | YouTube transcript (Monid) + thumbnails when yt-dlp is bot-blocked |
| `analyze_post.py` | storyboard/hook/structure/audio/CTA via free OpenRouter vision model, falls back to claude-hub |
| `suggest_ideas.sh` | cross-niche formats + 10 ideas via claude-hub |
| `log_run.py` | append to `runs.jsonl` (feedback, wall time, tokens, quality) |
| `run_round.sh` | glue for the pull steps |
| `round2_synth.sh` | claude-hub writes cross-niche formats, ideas and production briefs (cards.json) |

Round 1 lessons: YouTube downloads need a cookie or JS runtime from datacenter IPs (blocked); TikTok downloads work; Reddit direct JSON is 403 from the box, use Monid; OpenRouter free vision models were rate limited, claude-hub worked.
