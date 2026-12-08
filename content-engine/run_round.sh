#!/usr/bin/env bash
# One content-engine round. usage: run_round.sh N   (outputs to /workspace/content-engine/round-NN)
# Needs: yt-dlp, ffmpeg, python3, ~/.secrets/monid.env, ~/.secrets/openrouter.env, claude-hub CLI. No paid calls.
set -euo pipefail
N=${1:?round number}; D=$(dirname "$0"); R=/workspace/content-engine/round-$(printf %02d "$N")
mkdir -p "$R/raw" "$R/breakdowns"; date +%s > "$R/.start"
python3 "$D/pull_youtube.py" "$R/raw" @DanMartell:Dan_Martell @rileybrownai:Riley_Brown @PeterYangYT:Peter_Yang
python3 "$D/pull_monid.py" "$R/raw"            # TikTok + Reddit via freeapi.so / Monid free tier (50 calls/h)
# X pulls run through the agent's x connector (search_posts_all); save JSON to $R/raw/x_creators*.json
python3 "$D/digest.py" "$R"
echo "Next: pick top posts, then per post:"
echo "  breakdown_fetch.py \$R/breakdowns SLUG TIKTOK_URL 60     (TikTok/other: video + frames)"
echo "  yt_fallback.py \$R/breakdowns SLUG YT_ID                  (YouTube when bot-blocked)"
echo "  BACKEND=hub analyze_post.py \$R/breakdowns SLUG 'context'"
echo "  suggest_ideas.sh \$R   then log_run.py"
