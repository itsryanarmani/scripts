# edr-quiet — failure modes

Each row names the failure, how it presents, and whether `edr-quiet.test.sh`
covers it.

| # | Failure | Presents as | Tested |
|---|---|---|---|
| 1 | Offloading a source dir | Edits inside the VM vanish from the host; `git status` on the host is clean while the VM has changes | yes (`src` excluded from `OFFLOAD_DIRS`) |
| 2 | Offloading a dir the host already populated | Host-side `node_modules` becomes invisible; a build inside the VM reinstalls from scratch | no — documented, destructive-looking but harmless |
| 3 | Bind mount survives a VM crash | Host dir looks empty until the mount is recreated; `edr-quiet offload off` clears it | no |
| 4 | `taskpolicy -b` / heavy `renice` on the sensor | File operations stall machine-wide: a 1.9 s burst took 310 s | no — a deliberate non-feature |
| 5 | `off` on a policy that requires a maintenance token | `unload failed`; the sensor stays loaded, so the host never goes dark by accident | yes (missing-binary path) |
| 6 | `off` succeeding | Console marks the host offline once heartbeats stop. The only admin-visible mode | no — by design |
| 7 | ORbStack not installed / VM absent | `up` fails with a clear message; `here` calls `up` first | partial (orbctl stubbed) |
| 8 | Host path the VM cannot see (file sharing off) | `edr-quiet here` refuses instead of guessing a path | yes (`vm_path_for` failure) |
| 9 | Burst placeholder not substituted | The burst would write to `/eq.XXXXXX` at the filesystem root | yes |
| 10 | Measuring the first process only | A multi-process sensor (agent + XPC services) looks idle when it is not | yes (sums all pids) |
| 11 | VM has no `mountpoint` | `offload on` reports 0 dirs; builds silently run on the host filesystem | no |
| 12 | `limit` applied to a running VM | OrbStack accepts `machine.<name>.cpu` but never applies it; only the in-VM cgroup is real | no — documented in code |

## Never

- Deprioritise the sensor process. Authorsation replies are synchronous.
- Uninstall, unload or reconfigure the sensor to "fix" CPU without being willing
  to show up offline in the console.
- Put `src/`, `test/`, docs or lockfiles in `OFFLOAD_DIRS`.
