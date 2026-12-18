# edr-quiet

Stop a managed endpoint sensor from starving a developer Mac without touching the
sensor: it stays installed, licensed and reporting.

**Use when** an agent session, install or build pins several cores and the CPU
traces back to the security sensor, which cannot be uninstalled because its token
and policy live in a console you do not control.

**Get security sign-off first.** Moving agent processes into a VM reduces what the
sensor sees on the host. It is not a bypass, and the sensor stays installed,
licensed and reporting — but visibility does drop, so say so out loud before
rolling it out.

## Why it costs that much

Sensor cost scales with **events**, not work done: Falcon 8.12 classifies every
child process an agent spawns (~156,000 in four hours here) and scans every create,
write, rename and delete in a build tree.

One burst of 2,000 creates plus 300 spawns cost **6.0 s of sensor CPU** on a
12-core Apple-silicon laptop on macOS 27, against **1.9 s of wall time** natively.
CPU and wall seconds are different currencies, and a Linux VM forks faster than
macOS regardless of any sensor, so only the sensor-CPU column isolates it.

Its **memory is not the problem**: ~416 MB resident on a 36 GB machine, a lower
bound rather than a full accounting.

## Measured ratios — read the metric, not the adjective

Synthetic burst, each side writing to its own /tmp, so an upper bound:

| Where | Wall | Sensor CPU |
|---|---:|---:|
| Host, native | 1,900 ms | 6,000 ms |
| VM, writing to the shared host filesystem | 485 ms | 800 ms |
| VM, build dirs on VM-local storage | 207 ms | 310 ms |

- Moving processes only: **3.9x less wall, 7.5x less sensor CPU.**
- Also moving build output: **9.2x less wall, 19x less sensor CPU.**

A large reduction, not zero: lockfiles, post-install scripts outside the build
dirs, git operations and shared-mount source reads still generate host events.

## What this does not touch

The sensor is never uninstalled, unloaded, reconfigured or reprioritised — no root
daemon, no driver, no injected library. Only the number of events it observes
changes. The tool ships no unload command: stopping the sensor takes the console
record offline, and that decision belongs to whoever accepts it.

## Traps

All of them, marked with what the tests cover, are in
[edr-quiet.failure-modes.md](edr-quiet.failure-modes.md). The two that bite first:

- A git-tracked dir is skipped with a warning; if every candidate is skipped,
  `offload on` fails, so a repo tracking `node_modules` cannot use `here` until it
  is ignored.
- `here` creates an empty `node_modules` on a non-JS project.
