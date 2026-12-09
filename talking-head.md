# talking-head

Runs cut, pace, look, jumpcut, emotion, speed, graphics, then qa. Writes `project.json`. Never writes on the source. There is no retakes stage. A retake is a `"cut"` range in `beats.json`. `pace` prints `--cut` and `tidy.sh` applies it once, on the original source, with `--gap 30`. Pace re-runs on that source, so `01-cut.mp4` feeds a later stage only when pace is disabled. When cut and pace are both disabled, speed reads the source. An enabled stage with no output stops the next command and names that stage.

A new project enables cut, pace, look, and speed. Jumpcut, emotion, graphics, and qa stay off until `enable`. `run` skips a disabled stage. `enable emotion` requires `--emotion NAME` from the presets in `energy.py`.

```sh
talking-head init "Name, Role.mov" --dir project --skills "$TALKING_HEAD_SKILLS"
talking-head --dir project run --until look
# Read project/03-look/*.jpg. A thinking face is not flagged.
# Add each flagged source span to beats.json "cut", then:
talking-head --dir project pace --beats project/beats.json
talking-head --dir project run --until qa --accept-look
```

```sh
talking-head --dir project enable jumpcut
talking-head --dir project enable emotion --emotion warm
talking-head --dir project disable pace
```

`TALKING_HEAD_SKILLS` or `--skills DIR` is the skills checkout. There is no default path. `--skills` is saved in `project.json`. Emotion rung 1 runs `energy.py SRC OUT --emotion NAME` and records `OUT.pace.json` and `recommended_rate`. It does not change the overall speed. Rung 2 runs `lines.py` on the transcript `tidy.sh` wrote (`02-pace.transcript.txt` while pace is on, otherwise `01-cut.transcript.txt`). Rung 2 records `05-emotion.mp4` only when that file's stored input token still matches. Rung 3 stops and names the missing `regen.py` until that script is in the checkout. `cut` writes `words.json` (`whisper-cli` when `WHISPER_CPP_MODEL` is set, else Python `whisper`). Look and jumpcut read the report of the file they open: `02-pace.report.json` when pace is enabled, otherwise `01-cut.report.json`. A missing report, or one whose input token does not match that file, exits 2 and names the file. `speed` accepts `--rate` from 0.90 to 1.15 (default 1.10), keeps `r_frame_rate`, and records measured F0. An explicit `--rate` is stored apart from the default and wins. Otherwise an enabled emotion rung 1 `recommended_rate` is used. The verdict records the rate and its source (`explicit`, `emotion`, or `default`). When graphics is enabled, `run` skips speed and passes that rate to `render.sh --pace` on the pre-speed file. `--accept-look` continues after a look flag. A missing report is `not checked`, never `"pass": true`. A stage that exits non-zero records no output and no verdict.

Exit 0 when the stage finishes. Exit 1 on a measured fail (`"pass": false`), a look flag, or a stale `status`. A measured fail stops `run` and records `failure` in `project.json`. Exit 2 on bad use, an enabled stage with no output, a missing script, a missing or invalid beats file, or a write onto the source.

See [`talking-head.failure-modes.md`](talking-head.failure-modes.md).
