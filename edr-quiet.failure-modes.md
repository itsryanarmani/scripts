# edr-quiet — failure modes

Each row names the failure, how it presents, and whether `edr-quiet.test.sh` covers it.

| # | Failure | Presents as | Tested |
|---|---|---|---|
| 1 | Offloading a source dir | Edits inside the VM vanish from the host; host `git status` is clean while the VM has changes | yes (`src` excluded) |
| 2 | Offloading a **git-tracked** dir | `git status` inside the VM shows mass modification or deletion; a commit made there deletes the tracked files | yes (warns on tracked dirs) |
| 3 | Offloading a dir the host already populated | Host copy becomes invisible; the first VM build reinstalls from scratch | no |
| 4 | Bind mount does not survive a VM restart | The build silently falls back to the host filesystem and the saving vanishes with no error | no |
| 5 | Recreating or deleting the VM | Offloaded data is gone. Fine for reproducible output, fatal for stateful generated trees | no |
| 6 | Host tools reading an offloaded dir | IDE or language server sees an empty or stale `node_modules`/`dist` | no |
| 7 | `rm -rf node_modules` or `git clean -fdx` on a mount point | `EBUSY`; use `edr-quiet offload off` first | no |
| 8 | `taskpolicy -b` / heavy `renice` on the sensor | File operations stall machine-wide: a 1.9 s burst took 310 s | no — a deliberate non-feature |
| 9 | Visibility drop reported as concealment | The sensor sees fewer processes. Get security sign-off before rollout | no — process, not code |
| 10 | `off` on a policy that requires a maintenance token | `unload failed`; the sensor stays loaded, so the host never goes dark by accident | yes (missing binary) |
| 11 | `off` succeeding | Console marks the host offline once heartbeats stop. The only admin-visible mode | no — by design |
| 12 | Host path the VM cannot see (file sharing off) | `edr-quiet here` refuses instead of guessing a path | yes (`vm_path_for`) |
| 13 | Burst placeholder not substituted | The burst would write to `/eq.XXXXXX` at the filesystem root | yes |
| 14 | Measuring only the first sensor process | A multi-process sensor looks idle when it is not | yes (sums all pids) |
| 15 | VM has no `mountpoint` | `offload on` reports 0 dirs; builds silently run on the host filesystem | no |
| 16 | `limit` on a running VM | OrbStack 2.2.5 accepts `machine.<name>.cpu` and never applies it; only the in-VM cgroup is real | no — documented in code |
