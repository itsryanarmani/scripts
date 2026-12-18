#!/usr/bin/env bash
# edr-quiet: rows marked "tested" in edr-quiet.failure-modes.md.
# Offline and OS-independent: stub orbctl/ps/pgrep, no VM, no macOS.
set -uo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="${EQ_UNDER_TEST:-$DIR/edr-quiet}"
PASS=0; FAIL=0
pass() { echo "ok - $1"; PASS=$((PASS+1)); }
fail() { echo "FAIL - $1"; echo "  $2"; FAIL=$((FAIL+1)); }

T="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/eq-test.XXXXXX")" && pwd -P)"
trap 'rm -rf "$T"' EXIT
S="$T/bin"; mkdir -p "$S"
# orbctl stub: one running machine that sees anything under /tmp.
cat >"$S/orbctl" <<'STUB'
#!/usr/bin/env bash
case "$1" in
  list) printf 'edr-vm  running  ubuntu  noble  arm64  2.0 GB  10.0.0.9\n' ;;
  run)  shift; while [ "$1" = "-m" ]; do shift 2; done
        case "$1" in
          test) shift; [ -e "$2" ] || case "$2" in /mnt/mac*) [ -e "${2#/mnt/mac}" ] || exit 1;; esac; exit 0 ;;
          bash) [ -n "${EQ_OFFLOAD_FAIL:-}" ] && exit 1; echo "stub-run $*" ;;
          *) echo "stub-run $*" ;;
        esac ;;
  *) exit 0 ;;
esac
STUB
chmod +x "$S/orbctl"
export PATH="$S:$PATH"

# ps/pgrep stubs so sensor_cpu_cs is deterministic: one process, 0:10.00 of CPU.
cat >"$S/pgrep" <<'STUB'
#!/usr/bin/env bash
echo 4242
STUB
cat >"$S/ps" <<'STUB'
#!/usr/bin/env bash
echo "0:10.00"
STUB
chmod +x "$S/pgrep" "$S/ps"

# 1. cputime parsing: MM:SS.cc and HH:MM:SS.cc -> centiseconds.
cpu_case() {
  local input="$1" want="$2" got
  got=$(printf '%s\n' "$input" | _cpu_cs)
  [ "$got" = "$want" ] && pass "cputime '$input' -> $want cs" \
                       || fail "cputime '$input'" "want $want, got $got"
}

# 2. Path mapping must resolve, never guess.
path_case() {
  local got
  got=$(vm_path_for "${1:-/tmp}" 2>/dev/null)
  [ "$got" = "$2" ] && pass "vm_path_for ${1:-/tmp} -> $2" || fail "vm_path_for ${1:-/tmp}" "got '$got'"
}

# shellcheck disable=SC1090
EDR_QUIET_LIB=1 source "$SCRIPT"

cpu_case "0:00.05" 5
cpu_case "216:54.92" 1301492
cpu_case "1:02:03.50" 372350

path_case /tmp /tmp
# 3. A burst must never run in an undefined TARGET (substituted by the caller).
if burst_script | head -2 | grep -q 'TARGET/eq.XXXXXX'; then
  pass "burst_script keeps the TARGET placeholder"
else
  fail "burst_script keeps the TARGET placeholder" "placeholder missing"
fi

# 4. The offload list covers build dirs and never source.
case " $OFFLOAD_DIRS " in
  *" node_modules "*) pass "offload list includes node_modules" ;;
  *) fail "offload list includes node_modules" "$OFFLOAD_DIRS" ;;
esac
case " $OFFLOAD_DIRS " in
  *" src "*) fail "offload list excludes src" "src must stay on the host" ;;
  *) pass "offload list excludes src" ;;
esac

# 5. Sensor CPU is summed across all matching processes.
export MATCH="stub"
total=$(sensor_cpu_cs)
[ "$total" = "1000" ] && pass "sensor_cpu_cs sums processes (1000 cs)" \
                      || fail "sensor_cpu_cs" "want 1000, got $total"

# 6. A git-tracked build dir is SKIPPED, not mounted: a mount over it would make
#    `git status` inside the VM lie, and a commit there could delete it.
R="$T/repo"; mkdir -p "$R/node_modules"; echo x >"$R/node_modules/pkg.js"
( cd "$R" && git init -q . && git add -A >/dev/null 2>&1 \
  && git -c user.email=t@t -c user.name=t commit -qm init >/dev/null 2>&1 )
SAVED="$OFFLOAD_DIRS"; HERE="$PWD"; cd "$R"
out=$(cmd_offload on 2>&1); cd "$HERE"
case "$out" in
  *"tracked by git"*) pass "tracked dir is skipped with a warning" ;;
  *) fail "tracked dir is skipped with a warning" "got: $out" ;;
esac
[ "$OFFLOAD_DIRS" = "$SAVED" ] && pass "skipping does not mutate the default list" \
  || fail "skipping does not mutate the default list" "now: $OFFLOAD_DIRS"

# 7. Unknown commands exit 2 and print usage.
EDR_QUIET_LIB= ./edr-quiet bogus >/dev/null 2>&1; rc=$?
[ "$rc" -eq 2 ] && pass "unknown command exits 2" || fail "unknown command exits 2" "rc=$rc"

# 7. `here` must refuse rather than run a build it cannot make VM-local.
( export EQ_OFFLOAD_FAIL=1; cmd_here echo hi >/dev/null 2>&1 ) && rc=0 || rc=$?
[ "$rc" -ne 0 ] && pass "here fails hard when offload mounts nothing" \
                || fail "here fails hard when offload mounts nothing" "rc=$rc"

echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
