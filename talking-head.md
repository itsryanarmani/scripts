# talking-head

Runs cut, pace, look, jumpcut, emotion, speed, graphics, then qa. Writes `project.json`. Never writes on the source. There is no retakes stage. A retake is a `"cut"` range in `beats.json`. `pace` prints `--cut` and `tidy.sh` applies it once, on the original source, with `--gap 30`.

```sh
talking-head init "Name, Role.mov" --dir project --skills "$TALKING_HEAD_SKILLS"
talking-head --dir project run --until look
# Read project/03-look/*.jpg. A thinking face is not flagged.
# Add each flagged source span to beats.json "cut", then:
talking-head --dir project pace --beats project/beats.json
talking-head --dir project run --until qa
```

`TALKING_HEAD_SKILLS` or `--skills DIR` is the skills checkout. There is no default path. `cut` writes `words.json` (`whisper-cli` when `WHISPER_CPP_MODEL` is set, else Python `whisper`). `jumpcut` reads `02-pace.report.json`. `speed` keeps `r_frame_rate` and records measured F0. When graphics is enabled, `run` skips speed and passes the rate to `render.sh --pace` on the pre-speed file. `--accept-look` continues after a look flag. A missing report is `not checked`, never `"pass": true`.

Exit 0 when the stage finishes. Exit 1 on a look flag or a stale `status`. Exit 2 on bad use, the wrong order, a missing script, or a write onto the source.

See [`talking-head.failure-modes.md`](talking-head.failure-modes.md).
