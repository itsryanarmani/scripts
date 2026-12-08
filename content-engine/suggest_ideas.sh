#!/usr/bin/env bash
# Generate cross-niche formats + post ideas from breakdowns via claude-hub (cliproxy). usage: suggest_ideas.sh ROUND_DIR
R=${1:-/workspace/content-engine/round-01}
cd "$R"
PROMPT="You are the content strategist for Ryan Armani (@itsryanarmani, AI Researcher at Mozilla). Topics: AI, and AI-and-money crossovers. His X style: short, casual, a few emoji. Use only the public name Ryan Armani, never any other name. Do not invent personal results or numbers; use placeholders like [my result] where he must fill in.
Inputs in $R: breakdowns/*/breakdown.md (3 AI-creator posts: riley_brainloves, dan_7things, peter_antigravity; 4 cross-niche TikToks: x_*), raw/_digest_crossniche.txt (top TikToks by views across pov/storytime/skit/day-in-life/ai-money searches), raw/_digest_creators_yt.txt, raw/x_creators.json and raw/x_creators2.json (X posts w/ likes). Read what you need (Read tool).
Write TWO files:
1) cross_niche_formats.md: 'Top 5 cross-niche formats'. For each: format name; example link + views (from the data); why it works; how Ryan adapts it to AI / AI-and-money.
2) ideas.md: exactly 10 post ideas across formats: text post (X) x3, image post x1, carousel x1, short video x3, long video x2. Each: format, hook (exact first line), outline, why it should work (which breakdown pattern/cross-niche format it borrows), and for short videos 'Production: AI-generated (WaveSpeed) or self-recorded' with a reason. At least 3 ideas must adapt one of the 5 cross-niche formats (tag them [CROSS-NICHE: name]). Voice: short/casual, 1-3 emoji max on X posts. Draft text only.
Also append at the end of ideas.md a section '3 patterns from viral posts' (most useful patterns seen in the viral posts)."
CLAUDE_CONFIG_DIR=~/.claude-hub claude -p "$PROMPT" --model sonnet --allowed-tools "Read,Write" --add-dir "$R"
