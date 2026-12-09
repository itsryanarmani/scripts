# talking-head

`talking-head` runs the stages in [talking-head-video](https://github.com/itsryanarmani/skills/blob/main/talking-head-video/SKILL.md). It writes `project.json` and never writes on the source.

```sh
talking-head init "Name, Role.mov" --dir project
talking-head --dir project cut
talking-head --dir project speed --rate 1.1
talking-head --dir project run --until qa
talking-head --dir project status
```

`init` creates `project.json` (`./talking-head` when `--dir` is omitted).
`cut` runs `tidy.sh`. `pace` runs `pace.py`, then `tidy.sh --gap 30`.
`retakes` applies the `beats.json` cut list. `speed` is 1.05 to 1.12 with
`atempo` (pitch kept) and libx264 crf 18. `jumpcut` calls
`jumpcut.py IN OUT --report REPORT`. `emotion --emotion NAME [--rung 1,2,3]`
runs presets, the re-record list, or regen. Rung 3 stays a dry run.
`graphics` runs prep, build, cutouts, and render, with pace 1 when speed
already ran. `qa` runs `ad-audio-qa`. `run --until STAGE` runs each enabled
stage in order. `status` prints one row per stage and a JSON line. Exit 1
when an input is stale.

Exit 0 when the stage finishes. Exit 2 on bad use, the wrong order, a missing script, or a write onto the source. `TALKING_HEAD_SKILLS` is the skills checkout. The default is `~/Documents/Personal/skills`. A missing script prints its path. `WHISPER_CPP_MODEL` is passed through. Keep the ggml file outside `~/.cache/hyperframes`, because that cache can be wiped.

Pause targets before speed are mid 0.14 s, clause 0.22 s, sentence 0.38 s, and hold 0.7 s. At 1.1x, 0.38 s is heard as 0.35 s. The command sets 0.418 s when `beats.json` has no `targets`. `pace` needs `words` on the cut's clock. Those times name the pause. They are not cut points. `speed` before any cut is the wrong order.

See [`talking-head.failure-modes.md`](talking-head.failure-modes.md).
