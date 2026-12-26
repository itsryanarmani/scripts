# slop-check

`slop-check` reads the commits on a branch and names the needless code they add.
It runs offline, and it judges added lines only. Old code never fails a new change.

```bash
./slop-check                              # compare HEAD with origin/main
./slop-check --base release --json        # another base, for a script
./slop-check --head my-branch             # a branch that is not checked out
./slop-check --body-file pr-body.md       # read Slop-ok lines from the PR body
```

| Rule | What it names |
| --- | --- |
| `copied-block` | 15 or more lines that carry meaning and match another file |
| `unused-export` | An exported name that nothing uses, or that only tests use |
| `one-off-file` | A new script, probe or proof file that nothing in the repository names |
| `test-cannot-fail` | A test with no assertion, or an assertion that is always true |
| `empty-catch` | A `catch` with an empty body and no comment inside it |

Exit codes: 0 clean, 1 findings, 2 bad arguments, 3 not measured. A caller must
not read 3 as a pass.

## When a finding is wrong

Say why in the pull request body. The line clears that path only, and the reason
must have 20 characters or more. A reviewer reads it. Write it outside a code block.

```text
Slop-ok: src/client.ts - the next pull request in this stack calls it
```

## What it skips

- Names that a framework reads, such as `GET` or `metadata`.
- Exports of a package that is not marked `private`, because outside code can use them.
- Exports of a schema folder, test files that a runner finds by pattern, and reset helpers for tests.
- Copied settings: `*.config.*` files, themes and messages.
- Generated code, vendored code and migrations.

It cannot judge a wrapper that does nothing, a comment that repeats the code, or
a check for a case that never happens. A reviewer still has to look for those.

`unused-export`, `test-cannot-fail` and `empty-catch` read JavaScript and TypeScript.

Test: `./slop-check.test.sh`. Each case is one way the checker can go wrong.
