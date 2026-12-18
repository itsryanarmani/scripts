# edr-quiet

Stop a managed endpoint sensor from starving a developer Mac without touching the
sensor, so the console still sees an online host.

**Use when** an agent session, package install or build pins several cores and the
CPU traces back to the security sensor, and the sensor cannot be uninstalled
because a maintenance token and a policy live in a console you do not control.

**Get security sign-off first.** Moving agent processes into a VM reduces what the
sensor sees on the host. It is not a bypass, and the sensor stays installed,
licensed and reporting — but visibility does drop, so say so out loud before
rolling it out.

## Why it costs that much

Sensor cost scales with **events**, not with work done:

- **Process events.** Falcon 8.12 classifies every child process an agent spawns.
  Measured on one laptop: ~156,000 such events in four hours.
- **File events.** Every create, write, rename and delete in a build tree.

One burst — 2,000 file creates plus 300 process spawns — cost the sensor **6.0 s
of CPU** on a 12-core Apple-silicon laptop running macOS 27, against **1.9 s of
wall time** for the same burst natively (that 1.9 s already includes the sensor's
own stalls; inside the VM the same work took 207 ms).

Its **memory is not the problem**: ~416 MB resident across every sensor process on
a 36 GB machine. Treat that as a lower bound, not a full accounting.

## What this does

Agent processes run in a capped Linux VM; VM-local storage is bind-mounted over
the reproducible build directories; `user.slice` gets `CPUQuota`/`MemoryMax` so a
runaway build is contained instead of driving the host into swap.

## Measured ratios — read the metric, not the adjective

Same burst each way:

| Where | Wall | Sensor CPU |
|---|---:|---:|
| Host, native | 1,900 ms | 6,000 ms |
| VM, writing to the shared host filesystem | 485 ms | 800 ms |
| VM, build dirs on VM-local storage | 207 ms | 310 ms |

- Moving processes only: **3.9x less wall, 7.5x less sensor CPU.**
- Also moving build output: **9.2x less wall, 19x less sensor CPU.**

It is a large reduction, not zero. Lockfiles, post-install scripts writing outside
the build dirs, git operations and source reads on the shared mount still generate
host events.

## Nothing an admin can see, and nothing that hides the sensor

The sensor is never uninstalled, unloaded, reconfigured or reprioritised — no root
daemon, no driver, no injected library. Only the number of events it observes
changes. `edr-quiet off` gives a true zero and is the one visible mode: heartbeats
stop and the console marks the host offline.

The twelve traps — git-tracked dirs, mounts lost on VM restart, EBUSY on
`rm -rf`, host tools reading an offloaded dir, and the rest — are in
[edr-quiet.failure-modes.md](edr-quiet.failure-modes.md).
