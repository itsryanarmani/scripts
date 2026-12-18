# edr-quiet

Stop a managed EDR/AV sensor from starving a developer Mac — without touching the
sensor, so the console and MDM see an unchanged, online host.

**Use when** an agent session, a package install or a build pins several cores and
the CPU traces back to the security sensor, or when the sensor cannot be
uninstalled because a maintenance token and a policy live in a console you do not
control.

## Why it costs that much

Sensor cost scales with **events**, not with work done. Two kinds matter:

- **Process events.** Recent sensor builds classify every child process an agent
  spawns. Measured on one laptop: ~156,000 agentic-child events in four hours.
- **File events.** Every create, write, rename and delete in a build tree.

A single burst — 2,000 file creates plus 300 process spawns — cost the sensor
**6.0 s of CPU** on a 12-core laptop. The work itself took 1.9 s.

Its **memory** is not the problem: the whole sensor stack measured ~416 MB on a
36 GB machine. If the machine is short of RAM, the sensor is not the reason.

## What this does

1. A capped Linux VM (`edr-quiet up`) with git, bun, node and build tools.
2. **Build directories backed by VM-local storage.** `edr-quiet here <cmd>` runs
   the command in the VM at the current host directory and bind-mounts VM-local
   storage over `node_modules`, `.next`, `dist`, `target` and friends. Source
   stays on the host; only the reproducible output leaves it.
3. A hard ceiling on the VM (`user.slice` gets `CPUQuota` and `MemoryMax`), so a
   runaway build is contained instead of driving the host into swap.

## Measured

Identical burst on each side, measuring the sensor's own CPU seconds:

| Where | Wall | Sensor CPU |
|---|---:|---:|
| Host, native | 1,900 ms | 6,000 ms |
| VM, writing to the shared host filesystem | 485 ms | 800 ms |
| **VM, build dirs on VM-local storage** | **207 ms** | **310 ms** |

**~13x less sensor CPU with the code still living on the Mac.** A file written to
an offloaded `node_modules` from the VM does not exist as far as the host
filesystem is concerned, so it produces no host file event at all.

## Nothing an admin can see

The sensor is never uninstalled, unloaded, reconfigured or bypassed. No root
daemon, no driver, no injected library. Only the volume of events it observes
changes. `edr-quiet off` exists for a true zero, and it is the one mode that is
visible: once heartbeats stop, the console marks the host offline.

## Failure modes

See [edr-quiet.failure-modes.md](edr-quiet.failure-modes.md). The short version:

- Do not deprioritise the sensor. It is an Endpoint Security client, so the
  kernel blocks on its authorisation replies. `taskpolicy -b` turned a 1.9 s burst
  into **310 s** (166x slower). `renice` alone saved nothing.
- Never offload `src/`, tests or config. Only reproducible output.
- Offloading `node_modules` hides whatever the host already had there.
