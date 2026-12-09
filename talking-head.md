# talking-head

Runs cut, then pace, then speed. Writes `project.json`. Never writes on the source. There is no retakes stage. A retake is a `"cut"` range in `beats.json`. `pace` prints `--cut` and `tidy.sh` applies it once, on the original source, with `--gap 30`. Pace re-runs on that source, so `01-cut.mp4` feeds speed only when pace is disabled. When cut and pace are both disabled, speed reads the source. An enabled stage with no output stops the next command and names that stage.

A new project enables cut, pace, and speed. `run` skips a disabled stage. A stage that exits non-zero deletes its previous output first and records no output and no verdict. A missing or invalid beats file exits 2.

```sh
talking-head init "Name, Role.mov" --dir project --skills "$TALKING_HEAD_SKILLS"
talking-head --dir project run --until speed
talking-head --dir project pace --beats project/beats.json
talking-head --dir project disable pace
```

`TALKING_HEAD_SKILLS` or `--skills DIR` is the skills checkout. There is no default path. `--skills` is saved in `project.json`. `cut` writes `words.json` (`whisper-cli` when `WHISPER_CPP_MODEL` is set, else Python `whisper`). `speed` keeps `r_frame_rate` and records measured F0. A missing report is `not checked`, never `"pass": true`.

Exit 0 when the stage finishes. Exit 1 on a measured fail (`"pass": false`) or a stale `status`. A measured fail stops `run` and records `failure` in `project.json`. Exit 2 on bad use, an enabled stage with no output, a missing script, a missing or invalid beats file, or a write onto the source.

See [`talking-head.failure-modes.md`](talking-head.failure-modes.md).
