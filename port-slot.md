# port-slot

Run parallel e2e suites from several worktrees without port collisions.

```sh
port-slot run -- bun run test:e2e
```

`port-slot` takes one of four slots (base ports 10000, 20000, 30000, 40000).
It exports the port variables that the `directory` e2e harness reads, then runs
the command. When all four slots are busy, it waits (`PORT_SLOT_WAIT` seconds,
default 540) and then fails.

Limits:

- It only helps tools that read these variables. A fixed port in a config file
  stays fixed.
- A slot is free again when the owner process is gone. A server that survives
  its parent keeps its port; `port-slot` then skips that slot.
- The wait is not first-come, first-served.
