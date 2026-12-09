#!/usr/bin/env bash
# mac-agent-tune: rows marked "tested" in mac-agent-tune.failure-modes.md.
# Offline: a fake HOME, and stubs for tmutil, defaults, sudo, pmset, killall.
# git is real, with GIT_CONFIG_GLOBAL in the temp folder.
set -uo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="${MAT_UNDER_TEST:-$DIR/mac-agent-tune}"
PASS=0
FAIL=0
pass() { echo "ok - $1"; PASS=$((PASS+1)); }
fail() { echo "FAIL - $1"; echo "  $2"; FAIL=$((FAIL+1)); }

T="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/mat-test.XXXXXX")" && pwd -P)"
trap 'rm -rf "$T"' EXIT
H="$T/home"; S="$T/stubbin"
mkdir -p "$H/.grok" "$H/.codex-personal" "$H/Library/Application Support/Claude" "$H/.claude-personal-1" "$S"
ln -s "$H/.codex-personal" "$H/.codex"
: >"$T/tm"; : >"$T/defaults"; : >"$T/calls"
export MAT_T="$T"

cat >"$S/tmutil" <<'STUB'
#!/usr/bin/env bash
T="${MAT_T:?}"; echo "tmutil $*" >>"$T/calls"
case "$1" in
  isexcluded) if grep -qxF "$2" "$T/tm"; then echo "[Excluded]    $2"; else echo "[Included]    $2"; fi ;;
  addexclusion) [ -n "${MAT_TM_FAIL:-}" ] && exit 1; grep -qxF "$2" "$T/tm" || echo "$2" >>"$T/tm" ;;
  removeexclusion) grep -vxF "$2" "$T/tm" >"$T/tm.n"; mv "$T/tm.n" "$T/tm" ;;
esac
STUB
cat >"$S/defaults" <<'STUB'
#!/usr/bin/env bash
T="${MAT_T:?}"; echo "defaults $*" >>"$T/calls"
row() { grep -F "$1|$2|" "$T/defaults" | head -1; }
case "$1" in
  read) r="$(row "$2" "$3")"; [ -n "$r" ] || exit 1; echo "${r##*|}" ;;
  read-type) r="$(row "$2" "$3")"; [ -n "$r" ] || exit 1; t="$(echo "$r" | cut -d'|' -f3)"; echo "Type is $t" ;;
  write) grep -vF "$2|$3|" "$T/defaults" >"$T/d.n"; mv "$T/d.n" "$T/defaults"
         v="$5"; [ "$4" = -bool ] && { [ "$v" = true ] && v=1 || v=0; }
         echo "$2|$3|${4#-}|$v" >>"$T/defaults" ;;
  delete) grep -vF "$2|$3|" "$T/defaults" >"$T/d.n"; mv "$T/d.n" "$T/defaults" ;;
esac
STUB
for c in sudo pmset killall sysctl; do
  printf '#!/usr/bin/env bash\necho "%s $*" >>"$MAT_T/calls"\n[ "%s" = sudo ] && exit 1\nexit 0\n' "$c" "$c" >"$S/$c"
done
chmod +x "$S"/*

export PATH="$S:$PATH" MAT_HOME="$H" MAT_STATE_DIR="$T/state" GIT_CONFIG_GLOBAL="$T/gitconfig"
unset MAT_SUDO_PASS_FILE
git config --global core.untrackedCache false   # a prior value revert must restore
echo "NSGlobalDomain|NSWindowResizeTime|float|0.2" >>"$T/defaults"
echo "$H/.grok" >>"$T/tm"                        # set by hand before the tool ran

# Row 5: --dry-run changes nothing.
out="$("$SCRIPT" apply --dry-run 2>&1)"
if grep -qE 'addexclusion|defaults write|Add :Exclusions|pmset -c|sudo -S|killall' "$T/calls" || [ -d "$T/state" ] \
   || [ "$(git config --global core.untrackedCache)" != false ]; then
  fail "dry run changes nothing" "$(cat "$T/calls")"
else pass "dry run changes nothing"; fi
echo "$out" | grep -q 'would: tmutil addexclusion' && pass "dry run prints actions" || fail "dry run prints actions" "$out"

# Rows 1, 2, 4, 12: apply.
: >"$T/calls"
out="$("$SCRIPT" apply 2>&1)"; rc=$?
[ $rc = 0 ] && pass "apply exits 0 without sudo" || fail "apply exits 0 without sudo" "rc=$rc $out"
echo "$out" | grep -q 'missing  ~/.cursor' && [ ! -e "$H/.cursor" ] && pass "missing folder is skipped, not made" || fail "missing folder is skipped, not made" "$out"
[ "$(grep -cxF "$H/.codex-personal" "$T/tm")" = 1 ] && [ "$(grep -cF "tm	$H/.codex-personal" "$T/state/state")" = 1 ] && ! grep -qxF "$H/.codex" "$T/tm" && pass "symlink resolves to its target" || fail "symlink resolves to its target" "$(cat "$T/tm")"
grep -qxF "$H/Library/Application Support/Claude" "$T/tm" && pass "path with a space is excluded" || fail "path with a space is excluded" "$(cat "$T/tm")"
grep -qxF "$H/.claude-personal-1" "$T/tm" && pass "glob .claude-* matches" || fail "glob .claude-* matches" "$(cat "$T/tm")"
[ "$(echo "$out" | grep -c 'skipped: needs sudo')" -ge 1 ] && ! grep -q 'Add :Exclusions' "$T/calls" && pass "sudo steps skipped, not claimed" || fail "sudo steps skipped, not claimed" "$out"
[ "$(git config --global core.untrackedCache)" = true ] && pass "git set in global config" || fail "git set in global config" "$(cat "$T/gitconfig")"

# Row 3: apply twice adds nothing.
before="$(cat "$T/tm" "$T/defaults" "$T/state/state" | shasum)"
: >"$T/calls"; "$SCRIPT" apply >/dev/null 2>&1
after="$(cat "$T/tm" "$T/defaults" "$T/state/state" | shasum)"
[ "$before" = "$after" ] && ! grep -q addexclusion "$T/calls" && pass "second apply is a no-op" || fail "second apply is a no-op" "$(cat "$T/calls")"

# Row 13: JSON status holds paths and flags only, and parses.
"$SCRIPT" status --json "$T/s.json" >/dev/null 2>&1
if python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); assert {"folders","git","low_power_on_ac"} <= d.keys(); assert any(f["time_machine"]=="excluded" for f in d["folders"])' "$T/s.json" 2>/dev/null \
   && ! grep -qiE 'token|password|secret' "$T/s.json"; then pass "status JSON parses, no secrets"
else fail "status JSON parses, no secrets" "$(cat "$T/s.json" 2>/dev/null)"; fi

# Rows 9, 10: revert removes only what apply added, restores prior values.
"$SCRIPT" revert >/dev/null 2>&1
grep -qxF "$H/.grok" "$T/tm" && pass "hand-set exclusion survives revert" || fail "hand-set exclusion survives revert" "$(cat "$T/tm")"
! grep -qxF "$H/.codex-personal" "$T/tm" && pass "tool exclusions removed" || fail "tool exclusions removed" "$(cat "$T/tm")"
[ "$(git config --global core.untrackedCache)" = false ] && [ -z "$(git config --global fetch.writeCommitGraph)" ] && pass "git restored" || fail "git restored" "$(cat "$T/gitconfig")"
grep -qF 'NSGlobalDomain|NSWindowResizeTime|float|0.2' "$T/defaults" && ! grep -qF 'autohide-delay' "$T/defaults" && pass "defaults restored" || fail "defaults restored" "$(cat "$T/defaults")"

# Row 14: a failing tmutil is reported, exits non-zero, records nothing.
mkdir -p "$H/.gemini"; : >"$T/calls"
out="$(MAT_TM_FAIL=1 "$SCRIPT" apply --no-ui 2>&1)"; rc=$?
if [ $rc != 0 ] && echo "$out" | grep -q 'FAILED   ~/.gemini' && ! grep -qF "$H/.gemini" "$T/state/state" 2>/dev/null; then
  pass "failed tmutil is reported and not recorded"
else fail "failed tmutil is reported and not recorded" "rc=$rc $out"; fi

echo "$PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
