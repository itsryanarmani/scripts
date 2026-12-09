# mac-agent-tune failure modes

Agent CLIs write to their home folders all day. Spotlight indexes each write,
and Time Machine copies each changed file. `mac-agent-tune` stops both for
agent homes, caches and package stores. It also turns off Low Power Mode on AC
power, sets two git speed options, and makes the UI animations short.

This file lists every way the tool can fail. The tests in
`mac-agent-tune.test.sh` cover each row marked "tested".

| # | Failure | Wanted behavior | Tested |
|---|---|---|---|
| 1 | A listed folder does not exist (no Cursor on this Mac). | Skip it and say `missing`. Never create it. | yes |
| 2 | A folder is a symlink (`~/.codex` to `~/.codex-personal`), so two patterns name one folder. | Act on the resolved target once. One state line, one Spotlight entry. | yes |
| 3 | `apply` runs twice. | The second run changes nothing and adds no duplicate Spotlight entry. | yes |
| 4 | No sudo (no password, no `-n` access). | Do the no-sudo steps. Report each sudo step as `skipped: needs sudo`, never as done. Exit 0. | yes |
| 5 | `--dry-run`. | Print every action. Change nothing: no `tmutil` change, no `defaults write`, no `git config`, no sudo command that writes. It may read the Spotlight list with sudo. | yes |
| 6 | Spotlight reads `VolumeConfiguration.plist` only at start. | Restart `mds` after a change, then check with `verify`. | no, needs sudo |
| 7 | The plist is not readable even with sudo (no Full Disk Access). | Report `spotlight: unreadable`, exit 2, change nothing. | no, needs sudo |
| 8 | A Spotlight exclusion is in the plist but does not work. | `verify` writes a marker into a visible excluded folder (`~/Documents/Personal/_wt`) and a control into `~/Documents`, then looks both up by `kMDItemFSName`. Spotlight does not index new files in dot folders live, excluded or not, and `mdfind -name` is blind there, so a dot-folder marker proves nothing. Pass needs the control found and the marker not. No control hit is `inconclusive`. | live: FAIL before the exclusion |
| 9 | Excluding a folder from Time Machine loses data the user wants. | The Time Machine list holds caches, package stores and agent homes. Agent homes hold settings, memory and history: the owner chose to drop them from backups. Worktrees and scratch folders can hold uncommitted work, so they are Spotlight-only. `--list` prints both lists. `revert` removes every exclusion this tool added. | yes |
| 10 | `revert` removes an exclusion the user set by hand. | The tool records what it added in a state file and reverts only those. | yes |
| 11 | Low Power Mode is turned off on battery too. | Use `pmset -c` (AC only). Battery keeps the user's choice. | no, needs sudo |
| 12 | `git config` writes to a repo file. | Write only with `--global`. | yes |
| 13 | `status --json` holds a secret or private file content. | It holds paths, flags and counts only. | yes |
| 14 | A `tmutil`, PlistBuddy or revert step fails. | Print `FAILED`, exit non-zero, record nothing for it, and keep a failed revert line in the state file. Restart `mds` when other Spotlight entries changed. | yes, for tmutil |
