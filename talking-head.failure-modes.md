# talking-head failure modes

`talking-head` runs the stages in order and records each output in
`project.json`. `talking-head.test.py` covers the rows marked yes.

| # | Failure | Wanted behavior | Tested |
| --- | --- | --- | --- |
| 1 | `speed` runs before `cut`. | Exit 2. The message says `wrong order`. | yes |
| 2 | A later stage keeps an old input after an earlier file changes. | `status` says `stale` and exits 1. The next run reads the new file. | yes |
| 3 | The stage output path is the source. | Exit 2. The source bytes do not change. | yes |
| 4 | The path has a space and a comma (`Name, Role.mov`). | `init`, `cut`, `speed`, and `status` exit 0. | yes |
| 5 | The stage script is not in the skills checkout. | Exit 2. Stderr contains the missing path. | yes |
| 6 | Speed changes the pitch. | `atempo` keeps F0 within 8% of the source. A control `asetrate` shift must move F0, or the test exits 1. | yes |
| 7 | `project.json` is not updated. | After `cut` and `speed`, both outputs are set and the files exist. | yes |
| 8 | No `say` or no `ffmpeg` (test only). | The test prints SKIP and exits 0. | yes |
