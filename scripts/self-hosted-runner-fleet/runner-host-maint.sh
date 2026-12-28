#!/usr/bin/env bash
# Periodic cleanup for a Linux or WSL2 host that runs many GitHub Actions runners.
# Run on the host itself, as root. Configure with RUNNER_ROOT (default /opt/actions-runner).
#
#   runner-host-maint.sh status            disk use, busy workers, dead runner folders
#   runner-host-maint.sh clean [--dry-run] [--prune-orphans] [--docker] [--over GB [--down-to GB]]
#                              [--checkouts] [--only RUNNER]
#   runner-host-maint.sh install-timer     daily systemd timer that runs "clean", and one every
#                                          30 minutes that runs "clean --checkouts --over 340 --down-to 310"
#
# What "clean" does, in order of risk:
#   1. For each runner folder whose service is active and has no running job: pause the
#      listener, move away the job checkouts in _work (keeps _tool, _actions and _update, and
#      <repo>/.next-build-cache in a run without --down-to) and
#      the package caches in its own home folder, when it has one (<runner>/home), resume the
#      listener, then delete. A runner with a job is never touched, and one that was already
#      stopped stays stopped. When a runner does not come back, "clean" stops there.
#   2. Old _diag logs.
#   3. Only when no job runs anywhere: the runner service account's package caches.
#   4. With --docker: `docker system prune -af --filter until=24h`. That removes unused
#      images, stopped containers, unused networks and build cache older than 24 hours.
#      Docker is shared by the whole host, so this is off by default.
#   5. Journal, apt cache, fstrim.
# With --over GB, "clean" does nothing while the disk of / holds less than that. With --down-to GB
# it starts with the idle runner that holds the most and stops when / holds less than that.
# When such a run clears less than 5 GB in the runner folders and misses the target, its log line says "target not
# reachable", and the next runs with --down-to leave the runners that it cleaned alone for 6 hours.
# If caches and job folders are not enough, it then clears the Bun stores (<runner>/bun-cache), one runner at
# a time. Such a runner also stays alone for 6 hours. A clean without --down-to never clears a store.
# With --checkouts, "clean" first clears old build output, at any disk level: the files in a job checkout that git does
# not track, such as node_modules and .next. The next actions/checkout deletes them anyway, unless it sets "clean: false".
# Do not use this option when a workflow on the host does that. It needs a runner that ended its last job 30 minutes ago,
# or 6 hours ago when that job failed. It clears 5 runners at most in one run, and it keeps .git and all caches.
# While a drain of the host runs, "clean" does nothing. A drain renews the file /run/dell-drain
# each minute, so a file older than 20 minutes is left over.
# Each run writes one line to the log: used space before and after, and the cleaned runners.
# A runner folder is a folder that holds .runner or config.sh. A runner folder with no
# service is a dead registration. "clean" lists it. --prune-orphans deletes it.
# "clean" refuses to run when it finds runner folders but no runner services at all, because
# an empty service map would make every runner look dead.
set -uo pipefail
shopt -s nullglob

ROOT="${RUNNER_ROOT:-/opt/actions-runner}"
LOG="${RUNNER_MAINT_LOG:-/var/log/runner-host-maint.log}"
DRAIN_MARK="${RUNNER_DRAIN_MARK:-/run/dell-drain}"
STATE="${RUNNER_MAINT_STATE:-/var/lib/runner-host-maint}" # One empty file for each runner that rests.
HOST_DISK="${RUNNER_HOST_DISK:-/mnt/c}" # On WSL2: the Windows disk that holds the virtual disk file.
KEEP_IN_WORK=(_tool _actions _update)
BUILD_CACHE=.next-build-cache # In $RUNNER_WORKSPACE (_work/<repo>). Only a clean with --down-to clears it.
HOME_CACHES=(.cache .npm/_cacache .bun/install/cache)
DRY=0 PRUNE_ORPHANS=0 DOCKER=0 OVER=0 DOWN_TO=0 ONLY="" PAUSED="" TRASH="" UNMOVED=0 DRY_MB=0 CLEARED_MB=0 STORES=0 CHECKOUTS=0 IN_CHECKOUTS=0 PAUSES=0 NOTE=""
REST_MIN=360 MIN_GAIN_MB=5120 HOST_LOW_MB=81920 IDLE_MIN=30 FAILED_MIN=360 MAX_CHECKOUTS=5

log() { printf '%s %s\n' "$(date -u +%FT%TZ)" "$*" | tee -a "$LOG" 2>/dev/null; }
used_mb() { df -m / | awk 'NR==2{print $3}'; }
host_free() { mountpoint -q "$HOST_DISK" 2>/dev/null && df -m "$HOST_DISK" | awk -v low="$HOST_LOW_MB" 'NR==2{print " host_free_mb="$4 ($4 < low ? " HOST DISK LOW" : "")}'; }
draining() { [[ -n "$(find "$DRAIN_MARK" -mmin -20 2>/dev/null)" ]]; }
# A dry run deletes nothing, so it counts what it would have deleted.
low_enough() { ((DOWN_TO > 0 && $(used_mb) - DRY_MB < DOWN_TO * 1024)); }
rests() { ((DOWN_TO > 0)) && [[ -n "$(find "$STATE/$(basename "$1")" -mmin "-$REST_MIN" 2>/dev/null)" ]]; }
rest() { { mkdir -p "$STATE" && (cd "$STATE" && touch -- "$@"); } || log "could not save the rest in $STATE"; }
nothing_to_do() { local mb; mb="$(used_mb)"; log "clean: $1, nothing to do. before_mb=$mb used_mb=$mb$(host_free)$NOTE runners=none"; exit "$((UNMOVED > 0 ? 5 : 0))"; }
real() { readlink -f -- "$1" 2>/dev/null || printf '%s' "$1"; }
is_runner_dir() { [[ -f "$1/.runner" || -f "$1/config.sh" ]]; }
any_busy() { pgrep -f 'Runner\.Worker' >/dev/null 2>&1; }
busy_in() { pgrep -f "$(real "$1")/.*Runner\.Worker" >/dev/null 2>&1; }
run() { if ((DRY)); then echo "dry-run: $*"; else "$@"; fi; }

# Map each runner folder (resolved path) to its service unit, once.
declare -A UNIT_FOR=()
UNIT_COUNT=0
build_map() {
  local u wd
  while read -r u; do
    [[ -n "$u" ]] || continue
    wd="$(systemctl show "$u" -p WorkingDirectory --value 2>/dev/null)"
    if [[ -n "$wd" ]]; then UNIT_FOR["$(real "$wd")"]="$u"; UNIT_COUNT=$((UNIT_COUNT + 1)); fi
  done < <(systemctl list-unit-files 'actions.runner.*' --no-legend --plain 2>/dev/null | awk '{print $1}')
}

runner_dirs() {
  local d
  for d in "$ROOT"/*/; do
    d="${d%/}"
    is_runner_dir "$d" && printf '%s\n' "$(real "$d")"
  done
}

cmd_status() {
  build_map
  df -h / | tail -1
  echo "busy workers: $(pgrep -fc 'Runner\.Worker' || true)"
  local d orphans=0
  while read -r d; do
    [[ -n "$d" ]] || continue
    if [[ -z "${UNIT_FOR[$d]:-}" ]]; then
      echo "orphan (no service): $(basename "$d") $(du -sh "$d" 2>/dev/null | cut -f1)"; orphans=$((orphans + 1))
    fi
  done < <(runner_dirs)
  echo "orphans: $orphans"
}

# Return 0 cleaned, 1 left alone, 2 the runner did not come back.
# The listener is paused, not stopped: a stop can cancel a job that has just started. While it is
# paused it takes no job, and a job that it took a moment before starts after the resume. The pause
# lasts only for the renames. The slow delete comes later.
clean_runner() {
  local d="$1" unit="$2" name listener user trash entry k moved unmoved since find_args=() entries=()
  name="$(basename "$d")"
  if ! systemctl is-active --quiet "$unit"; then echo "inactive, left alone: $name"; return 1; fi
  listener="$(pgrep -f "^$d/.*Runner\.Listener ")"
  [[ "$listener" =~ ^[0-9]+$ ]] || { echo "no single listener, left alone: $name"; return 1; }
  if busy "$d" "$listener"; then echo "busy, skipped: $name"; return 1; fi
  for k in "${KEEP_IN_WORK[@]}"; do find_args+=(! -name "$k"); done
  mapfile -t entries < <(targets "$d" "${find_args[@]}")
  ((${#entries[@]} > 0)) || { ((DRY)) || old_logs "$d"; echo "nothing to clear: $name"; return 1; }
  if ((DRY)); then
    k="$(cd "$d" && du -scm /dev/null "${entries[@]}" 2>/dev/null | tail -1 | cut -f1)"; DRY_MB=$((DRY_MB + ${k:-0}))
    echo "dry-run: $name ${#entries[@]} folders, ${k:-0} MB"
    return 0
  fi

  # The folders belong to the user of the jobs, and a process of a job could swap one for a link.
  # So that user moves them, and root deletes only below a folder of its own.
  user="$(stat -c %U "$d/_work" 2>/dev/null || stat -c %U "$d")"
  trash="$(mktemp -d "$ROOT/.clean.XXXXXX")" || return 1
  PAUSED="$listener" TRASH="$trash"
  chmod 711 "$trash" && install -d -o "$user" "$trash/old" || return 1
  # The user makes this folder too: as root, a link that a job puts there would give it any folder.
  if ((STORES)) && ! runuser -u "$user" -- bash -c 'mkdir "$2" && chgrp --reference="$1" "$2" && chmod --reference="$1" "$2"' _ "$d/bun-cache" "$trash/old/1" 2>/dev/null; then
    PAUSED=''; rm -rf --one-file-system -- "${trash:?}"; TRASH=''
    log "could not prepare an empty store: $name"; return 1
  fi
  # A move to another disk is a slow copy, so it must not happen during the pause.
  if [[ "$(stat -c %d "$d" "$d/_work" "$d/home" "$trash" 2>/dev/null | sort -u | wc -l)" != 1 ]]; then
    PAUSED=''; rm -rf -- "${trash:?}"; TRASH=''
    log "on another disk, skipped: $name"; return 1
  fi
  if ! kill -STOP "$listener" || ! stopped "$listener" || busy "$d" "$listener"; then
    resume; rm -rf -- "${trash:?}"; TRASH=''
    echo "got a job, skipped: $name"; return 1
  fi
  if ((STORES)) && in_use "$d/bun-cache"; then
    resume; rm -rf -- "${trash:?}"; TRASH=''
    echo "store in use, skipped: $name"; return 1
  fi
  k=0 moved=0 unmoved=$UNMOVED since=$SECONDS PAUSES=$((PAUSES + 1))
  while IFS= read -r entry; do
    ((SECONDS - since < 15)) || { log "a long pause, the next run takes the rest: $name"; break; }
    k=$((k + 1)); move "$user" "$d/$entry" "$trash/old/$k" 2>/dev/null &&
      moved=$((moved + 1)) || { log "could not move: $name/$entry"; UNMOVED=$((UNMOVED + 1)); }
  done < <(targets "$d" "${find_args[@]}")
  resume
  ((!IN_CHECKOUTS || UNMOVED == unmoved)) || rest "$name.checkouts" # A person must fix it, so do not try again at once.
  ((!STORES || moved == 0)) || rest "$name" # At once, so that a run that stops here does not lose it.
  sleep 1
  if ! systemctl is-active --quiet "$unit" || [[ "$(ps -o stat= -p "$listener")" != [SR]* ]]; then
    log "NOT BACK: $name ($unit) after its cleanup"; return 2
  fi
  chmod 700 "$trash"; k="$(du -sm "$trash" | cut -f1)"
  if ! rm -rf --one-file-system -- "${trash:?}"; then
    log "could not delete all: $name"; UNMOVED=$((UNMOVED + 1))
    k=$((${k:-0} - $(du -sm "$trash" 2>/dev/null | cut -f1)))
  fi
  CLEARED_MB=$((CLEARED_MB + ${k:-0})); TRASH=''
  old_logs "$d"
  ((moved > 0)) || return 1
  return 0
}

# A job runs, or the listener has a child that will become one.
busy() { busy_in "$1" || pgrep -P "$2" >/dev/null 2>&1 || { ((IN_CHECKOUTS)) && ! rested "$1"; }; }
# The last job ended long ago. The runner writes one Worker log for each job, and the log ends with the job.
# Without a log the end is not known, so the answer is no. A log without a result is from a job that died, so it failed.
rested() {
  local log result
  log="$(find "$1/_diag" -maxdepth 1 -type f -name 'Worker_*.log' -printf '%T@ %p\n' 2>/dev/null | sort -rn | head -1 | cut -d' ' -f2-)"
  [[ -n "$log" && -z "$(find "$log" -mmin "-$IDLE_MIN")" ]] || return 1
  result="$(timeout -k 1 5 grep -aoE 'Job result after all job steps finish: [A-Za-z]+' "$log" | tail -1)"
  [[ -n "$result" && "$result" != *Failed || -z "$(find "$log" -mmin "-$FAILED_MIN")" ]]
}
# What git does not track in the job checkouts, relative to the runner folder. The user of the jobs asks git, and the
# options stop a config of the checkout that names a program or another folder. Git does not follow links.
untracked() {
  local c f list names=() start=$SECONDS
  list="$(mktemp)" || return 0
  for c in "$1"/_work/[!_]*/*; do
    [[ -d "$c/.git" && -f "$c/.git/index" && "$(real "$c/.git")" == "$c/.git" ]] || continue
    ((SECONDS - start < 8)) || break # A job can make many checkouts, so all of them share one limit.
    (cd "$c" && as_user "$(stat -c %U "$1/_work")" env -i PATH="$PATH" HOME=/ GIT_CONFIG_NOSYSTEM=1 \
      git -c core.fsmonitor=false --git-dir=.git --work-tree=. ls-files -z --others --directory) >"$list" 2>/dev/null || continue
    # A job chooses these names, so they never go into a program text. A name with a new line stays.
    while IFS= read -r -d '' f; do
      f="${c#"$1"/}/${f%/}"; [[ "$f" == *$'\n'* ]] || names+=("$f")
    done <"$list"
  done
  rm -f -- "$list"
  ((${#names[@]} == 0)) || printf '%s\n' "${names[@]}"
}
# The user of the jobs can stop its own processes, or let them wait for ever. Then root goes on without them. They also
# do not get the lock of this run.
as_user() { local u="$1"; shift; timeout -k 1 5 runuser -u "$u" -- "$@" 9>&-; }
# Only for a runner that is idle, and after a clean only when it is back.
old_logs() { find "$1/_diag" -type f -mtime +7 -delete 2>/dev/null; }
in_use() { [[ -n "$(find /proc/[0-9]*/{cwd,exe,fd,map_files} -maxdepth 1 \( -lname "$1" -o -lname "$1/*" \) -print -quit 2>/dev/null)" ]]; }
# Other paths link to a store, so it must never be missing. It changes places with the empty folder in one
# step (renameat2 with RENAME_EXCHANGE). This mv has no option for that.
move() {
  # A folder above the entry can be a link by now, and then the entry is not in the checkout.
  if ((IN_CHECKOUTS)); then as_user "$1" bash -c '[[ "$(readlink -f -- "${1%/*}")" == "${1%/*}" ]] && mv -T -- "$1" "$2"' _ "$2" "$3"; return; fi
  if ((!STORES)); then as_user "$1" mv -T -- "$2" "$3"; return; fi
  as_user "$1" perl -e 'exit(syscall(`uname -m` =~ /x86_64/ ? 316 : 276, -100, $ARGV[0], -100, $ARGV[1], 2) ? 1 : 0)' "$2" "$3"
}
# The signal needs a moment. Before that, the listener could still take a job after the look at its children.
stopped() { local i; for i in {1..40}; do [[ "$(ps -o stat= -p "$1")" != T* ]] || return 0; sleep 0.05; done; return 1; }
resume() { [[ -z "$PAUSED" ]] || kill -CONT "$PAUSED" 2>/dev/null; PAUSED=''; }
# What to clear, relative to the runner folder: with IN_CHECKOUTS only what git does not track, with STORES only the Bun store, else a fixed list of caches, and _work but for the kept names.
targets() {
  local d="$1" k; shift
  if ((IN_CHECKOUTS)); then untracked "$d"; return 0; fi
  if ((STORES)); then
    [[ ! -L "$d/bun-cache" && -n "$(ls -A "$d/bun-cache" 2>/dev/null)" ]] && echo bun-cache
    return 0
  fi
  if [[ ! -L "$d/_work" && -d "$d/_work" ]]; then
    find "$d/_work" -mindepth 1 -maxdepth 1 "$@" -printf '_work/%f\n' | while IFS= read -r k; do
      if ((DOWN_TO == 0)) && [[ ! -L "$d/$k" && ! -L "$d/$k/$BUILD_CACHE" && -d "$d/$k/$BUILD_CACHE" ]]; then
        find "$d/$k" -mindepth 1 -maxdepth 1 ! -name "$BUILD_CACHE" -printf "%p\n" | cut -c"$((${#d} + 2))-"
      else printf '%s\n' "$k"; fi
    done
  fi
  for k in "${HOME_CACHES[@]}"; do
    [[ -d "$d/home/$k" && "$(real "$d/home/$k")" == "$d/home/$k" ]] && echo "home/$k"
  done
  return 0
}

# The runner folders on stdin, the one with the most to clear first. A busy runner is not measured.
largest_first() {
  local d k find_args=() entries
  for k in "${KEEP_IN_WORK[@]}"; do find_args+=(! -name "$k"); done
  while read -r d; do
    entries=()
    busy_in "$d" || mapfile -t entries < <(targets "$d" "${find_args[@]}")
    printf '%s\t%s\n' "$(cd "$d" && nice -n 19 du -scm /dev/null "${entries[@]}" 2>/dev/null | tail -1 | cut -f1)" "$d"
  done | sort -rn | cut -f2-
}

# Everything outside the runner folders that have a service. Uses the variables of cmd_clean.
clean_host() {
  for d in "${orphans[@]}"; do
    # Also keep a folder with a live listener: its unit may have another name.
    if ((PRUNE_ORPHANS)) && ! busy_in "$d" && ! pgrep -f "$d/.*Runner\.Listener" >/dev/null 2>&1; then
      run rm -rf -- "$d"; log "removed orphan $(basename "$d")"
    else echo "orphan kept: $(basename "$d") (use --prune-orphans, and it must have no live listener)"; fi
  done
  # Package caches of the runner service account. A job may be using them, so skip
  # this step while any job runs. clean_runner covers a service with its own HOME.
  local h="/home/${RUNNER_SERVICE_USER:-actions}"
  if [[ -d "$h" && -z "$ONLY" ]] && ! low_enough; then
    if any_busy; then echo "jobs running, caches kept"
    else run rm -rf "$h/.cache" "$h/.npm/_cacache" "$h/.bun/install/cache"; fi
  fi
  if ((DOCKER)) && command -v docker >/dev/null 2>&1; then
    run docker system prune -af --filter until=24h >/dev/null 2>&1
  fi
  run journalctl --vacuum-size=100M >/dev/null 2>&1
  run apt-get clean
  run fstrim / >/dev/null 2>&1
}

# Sets the variable of cmd_clean, so that the end of the run knows it too.
drain_now() { draining || return 1; drain=1; log "a drain started: this run stops here"; return 0; }

# Uses the variables of cmd_clean. This step does not count for the target of --down-to.
clean_checkouts() {
  local names=()
  IN_CHECKOUTS=1 PAUSES=0
  for d in "${dirs[@]}"; do
    [[ -z "$ONLY" || "$(basename "$d")" == "$ONLY" ]] && [[ -n "${UNIT_FOR[$d]:-}" ]] || continue
    # A dry run pauses nothing, so it counts the names.
    if ((PAUSES >= MAX_CHECKOUTS || ${#names[@]} >= MAX_CHECKOUTS)) || draining; then break; fi
    if rests "$d.checkouts"; then continue; fi
    clean_runner "$d" "${UNIT_FOR[$d]}"
    case "$?" in 0) names+=("$(basename "$d")") ;; 2) failed=1; break ;; esac
  done
  IN_CHECKOUTS=0
  NOTE=" checkouts=$(IFS=,; echo "${names[*]:-none}") checkouts_mb=$((CLEARED_MB + DRY_MB))"
  CLEARED_MB=0
}

cmd_clean() {
  local d
  exec 9>/var/lock/runner-host-maint.lock
  # The limit is checked again soon, but the daily clean must not get lost behind a limit run.
  flock -w "$((OVER > 0 ? 0 : 1800))" 9 || { nothing_to_do "another run is active"; }
  # A cleaner that was killed can leave a paused listener and a trash folder behind.
  if ! ((DRY)); then
    for d in $(pgrep -f "^$ROOT/.*Runner\.Listener "); do [[ "$(ps -o stat= -p "$d")" != T* ]] || kill -CONT "$d"; done
  fi
  if draining; then nothing_to_do "a drain runs"; fi
  ((DRY)) || rm -rf --one-file-system -- "$ROOT"/.clean.*
  ((CHECKOUTS)) || (($(used_mb) >= OVER * 1024)) || nothing_to_do "under the limit of $OVER GB"
  trap 'resume; [[ -z "$TRASH" ]] || rm -rf --one-file-system -- "$TRASH"' EXIT
  trap 'exit 143' INT TERM HUP
  build_map
  local dirs=() before after cleaned=0 skipped=0 failed=0 drain=0 resting=0 orphans=() names=() stores=() rc note=""
  while read -r d; do [[ -n "$d" ]] && dirs+=("$d"); done < <(runner_dirs)
  if ((${#dirs[@]} > 0 && UNIT_COUNT == 0)); then
    echo "refusing: found ${#dirs[@]} runner folders and no runner services (is systemd up?)" >&2
    exit 3
  fi
  if ((CHECKOUTS)); then
    clean_checkouts
    ((failed == 0)) || { log "clean: stopped at a runner that is not back.$NOTE runners=none"; exit 4; }
    if draining; then nothing_to_do "a drain started"; fi
    (($(used_mb) >= OVER * 1024)) || nothing_to_do "under the limit of $OVER GB"
  fi
  before="$(used_mb)"
  if ((DOWN_TO > 0 && ${#dirs[@]} > 0)); then mapfile -t dirs < <(printf '%s\n' "${dirs[@]}" | largest_first); fi
  for d in "${dirs[@]}"; do
    [[ -z "$ONLY" || "$(basename "$d")" == "$ONLY" ]] || continue
    if [[ -z "${UNIT_FOR[$d]:-}" ]]; then orphans+=("$d"); continue; fi
    if low_enough; then continue; fi
    if draining; then drain=1; break; fi
    if rests "$d"; then resting=$((resting + 1)); continue; fi
    clean_runner "$d" "${UNIT_FOR[$d]}"; rc=$?
    case "$rc" in
      0) cleaned=$((cleaned + 1)); names+=("$(basename "$d")") ;;
      2) failed=1; break ;; # Do not touch another runner.
      *) skipped=$((skipped + 1)) ;;
    esac
  done
  # A drain can also start after the last runner.
  if draining; then drain=1; fi
  if ((drain)); then log "a drain started: this run stops here"
  else clean_host; fi
  # The stores come last, because the next job of such a runner must download its packages again.
  STORES=1
  for d in "${dirs[@]}"; do
    if ((DOWN_TO == 0 || drain || failed)) || low_enough; then break; fi
    [[ -z "$ONLY" || "$(basename "$d")" == "$ONLY" ]] && [[ -n "${UNIT_FOR[$d]:-}" ]] && ! rests "$d" || continue
    if drain_now; then break; fi
    clean_runner "$d" "${UNIT_FOR[$d]}"; rc=$?
    case "$rc" in 0) stores+=("$(basename "$d")") ;; 2) failed=1 ;; esac
    if drain_now; then break; fi
  done
  after="$(used_mb)"
  # Count what this run cleared. The change in used space also holds what the jobs wrote.
  # A runner with a folder that cannot move rests too: a person must fix it, and an early retry
  # would only empty its other caches again.
  if ((DOWN_TO > 0 && !DRY && !drain && !failed && CLEARED_MB < MIN_GAIN_MB)) && ! low_enough; then
    note=" target not reachable"
    ((${#names[@]} == 0)) || rest "${names[@]}"
  fi
  log "clean dry=$DRY cleaned=$cleaned skipped=$skipped not_back=$failed not_moved=$UNMOVED orphans=${#orphans[@]} freed_mb=$((before - after)) before_mb=$before used_mb=$after$(host_free) resting=$resting cleared_mb=$CLEARED_MB stores=$(IFS=,; echo "${stores[*]:-none}")$NOTE$note runners=$(IFS=,; echo "${names[*]:-none}")"
  ((failed == 0)) || exit 4
  ((UNMOVED == 0)) || exit 5
}

cmd_install_timer() {
  local self; self="$(readlink -f "$0")"
  install -m 0755 "$self" /usr/local/bin/runner-host-maint
  cat >/etc/systemd/system/runner-host-maint.service <<'UNIT'
[Unit]
Description=Clean idle GitHub Actions runners
[Service]
Type=oneshot
Environment=RUNNER_ROOT=__ROOT__
Environment=RUNNER_SERVICE_USER=__USER__
ExecStart=/usr/local/bin/runner-host-maint clean
UNIT
  sed -i "s|__ROOT__|$ROOT|; s|__USER__|${RUNNER_SERVICE_USER:-actions}|" /etc/systemd/system/runner-host-maint.service
  cat >/etc/systemd/system/runner-host-maint.timer <<'UNIT'
[Unit]
Description=Daily runner host cleanup
[Timer]
OnCalendar=*-*-* 04:15:00
RandomizedDelaySec=10m
Persistent=true
[Install]
WantedBy=timers.target
UNIT
  sed 's/^Description=.*/Description=Clean idle GitHub Actions runners and their old build output/; s/ clean$/ clean --checkouts --over 340 --down-to 310/' \
    /etc/systemd/system/runner-host-maint.service >/etc/systemd/system/runner-host-limit.service
  cat >/etc/systemd/system/runner-host-limit.timer <<'UNIT'
[Unit]
Description=Runner host cleanup, every 30 minutes
[Timer]
OnCalendar=*-*-* *:05,35:00
[Install]
WantedBy=timers.target
UNIT
  systemctl daemon-reload
  systemctl enable --now runner-host-maint.timer runner-host-limit.timer
  systemctl list-timers 'runner-host-*' --no-pager
  echo "Installed a copy at /usr/local/bin/runner-host-maint. Re-run install-timer after you update this script."
}

main() {
  local sub="${1:-status}"; shift || true
  while (($#)); do
    case "$1" in
      --dry-run) DRY=1 ;;
      --over)
        [[ "${2:-}" =~ ^[1-9][0-9]*$ ]] || { echo "--over needs a number of GB" >&2; exit 2; }
        OVER="$2"; shift ;;
      --down-to)
        [[ "${2:-}" =~ ^[1-9][0-9]*$ ]] || { echo "--down-to needs a number of GB" >&2; exit 2; }
        DOWN_TO="$2"; shift ;;
      --checkouts) CHECKOUTS=1 ;;
      --only) ONLY="${2:?--only needs the name of a runner folder}"; shift ;;
      --prune-orphans) PRUNE_ORPHANS=1 ;;
      --docker) DOCKER=1 ;;
      *) echo "unknown option: $1" >&2; exit 2 ;;
    esac
    shift
  done
  ((DOWN_TO == 0 || DOWN_TO < OVER)) || { echo "--down-to needs --over with a higher number" >&2; exit 2; }
  [[ -d "$ROOT" ]] || { echo "RUNNER_ROOT not found: $ROOT" >&2; exit 2; }
  case "$sub" in
    status) cmd_status ;;
    clean) cmd_clean ;;
    install-timer) cmd_install_timer ;;
    *) echo "usage: $0 status | clean [--dry-run] [--prune-orphans] [--docker] [--over GB [--down-to GB]] [--checkouts] [--only RUNNER] | install-timer" >&2; exit 2 ;;
  esac
}
main "$@"
