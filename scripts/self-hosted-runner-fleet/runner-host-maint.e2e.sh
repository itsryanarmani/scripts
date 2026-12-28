#!/usr/bin/env bash
# Runs the real runner-host-maint.sh against a fake fleet. Linux, as root. No real runner is touched.
#
#   case       state of the runner                      must happen
#   idle       no job                                   caches and checkouts go; .config, .bun/bin, _tool stay
#   linked     home/.bun is a link to another folder    that folder keeps its files
#   busy       a job runs                               nothing goes, the listener was never paused
#   late       a job arrives during the pause           nothing goes, the job lives, the listener runs
#   off        the service is stopped                   nothing goes
#   dead       the service is down after the clean      exit 4, the runner after it keeps its files
#   killed     the cleaner dies during the pause        the listener runs again
#   rooted     root owns one of the caches             exit 5, and the log names that folder
#   leftover   an earlier cleaner was killed hard       its trash goes, its paused listener runs again,
#                                                       also under the --over limit, but not in a dry run
#   under      the disk is under the --over limit       nothing goes
#   drain      a drain runs                             nothing goes; an old drain file does not count
#   mid-drain  a drain starts while a runner is cleaned  the next runner stays, the host steps do not run
#   second     another cleaner holds the lock           a limit run ends, a plain clean waits for its turn
#   diag       only an old log is left in a runner      it goes
#   down-to    idle runners of 30, 20 and 10, a busy    only the largest idle one goes, and the log names it
#              one of 40, limit 90, target 75
#   again      the runner was cleaned before            it is not paused and not in the log line
#   unknown    folders that are not on the lists        they stay, in a runner folder and beside it
#   stuck      root owns the folders of all its caches    exit 5, the runner is not in the log line
#   rest       a run clears 2 and misses the target    the log says so, and the runner rests for 6 hours,
#                                                       but not in a plain clean
#   rest-dead  such a run stops at a dead runner        nothing rests
#   rest-unmoved  such a run could not move a folder    exit 5, and the cleaned runners rest
#   rest-undeleted  a delete ends with an error         exit 5, and only what is gone counts
#   gain       a run clears 20 and misses the target    the runner does not rest
#   store      caches do not reach the target           the store goes last, an empty one is there, the runner rests
#   store-job  a job starts while the store is deleted  the job can write, and its files stay
#   store-late a job starts during the pause            its store stays whole
#   store-used a process still uses a store             its store stays whole
#   store-runs a program runs from a store             its store stays whole
#   store-rest the next run also misses the target      the new store stays
#   store-enough, store-daily  the target is reached, or no --down-to    no store goes
#   store-drain  a drain starts during this step       no other store goes, and the log says so
#   store-drain-first  it starts just before this step  no store goes
#   store-drain-last  it starts at the last store      no "not reachable"
#   store-swap   the swap does not work                the store stays whole, exit 5
#   store-link   a job plants a link in the trash      the target of the link keeps its owner
#   store-mode   the store has a group and mode         the new folder has the same
#   store-dead a runner does not come back               exit 4, no other store goes
#   co         --checkouts, the disk is under the limit  what git does not track goes; .git, tracked files, _temp,
#                                                       _tool and the home stay, and the log names the runner
#   co-off     the same without --checkouts, or a dry run    nothing goes
#   co-young   the last job ended 29 minutes ago        nothing goes
#   co-no-log  the end of the last job is not known     nothing goes
#   co-failed  the last job failed                      nothing goes for 6 hours
#   co-busy, co-late  a job runs, or starts in the pause    nothing goes
#   co-job     a job starts while the files are deleted    its new files stay
#   co-link    a link that git does not track           the link goes, its target stays
#   co-swap    a folder becomes a link in the pause     the target of the link keeps its files, exit 5
#   co-config  the checkout names a program or a folder    the program does not run, the folder keeps its files
#   co-names   names with a space, a dash, a new line   the first two go, the last one stays
#   co-program a folder name holds a command for sed    the command does not run
#   co-space   a name is ".git" or "apps" with a space at its end    the real .git and apps stay
#   co-hang    git waits for ever for its config        that runner stays, the next one is cleared
#   co-stopped git stops itself during the pause        the listener runs again within seconds
#   co-stopped-many  the same with 6 checkouts          the same, they share one time limit
#   co-slow    many files, and each move is slow        the pause ends, exit 0, the next run takes the rest
#   co-moved-stopped  the move stops itself             the same
#   co-died    the log has no result, the job died      nothing goes for 6 hours
#   co-rooted  root owns a folder in the checkout       exit 5, and the next run leaves the runner alone
#   co-max     7 runners are ready                      5 go in the first run, 2 in the next
#   co-max-stuck  7 runners, and nothing can move         5 are paused, not more
#   cache      <repo>/.next-build-cache in a workspace  a plain clean and --checkouts keep it, the rest goes;
#              a link with that name                    the link goes, its target stays
#   cache-low  the same with --down-to                  it goes
#   co-dead    a runner does not come back              exit 4, the next runner stays
#   co-drain   a drain starts during this step          the next runner stays
#   co-over    the disk is also over the limit          both steps run, and only the second counts for the rest
#   host-low   the Windows disk has little space        the log line says so
#   options    --down-to without a higher --over        exit 2, nothing goes
set -uo pipefail
[[ "$(id -u)" == 0 && "$(uname)" == Linux ]] || { echo "needs root on Linux" >&2; exit 2; }
script="$(cd "$(dirname "$0")" && pwd)/runner-host-maint.sh"
t="$(mktemp -d)"; chmod 755 "$t"; mkdir "$t/bin"; bad=0
trap 'pkill -f "^$t/root/"; rm -rf "${t:?}"' EXIT

cat >"$t/bin/systemctl" <<S
#!/bin/bash
name="\${2:-}"; [[ "\$1" == is-active ]] && name="\$3"; name="\${name#actions.runner.}"; name="\${name%.service}"
case "\$1" in
  list-unit-files) for d in $t/root/*/; do echo "actions.runner.\$(basename "\$d").service enabled"; done ;;
  show) echo "$t/root/\$name" ;;
  is-active) [[ ! -e "$t/root/\$name/.off" ]] || exit 3
    # "dead": up at the first look, down at the second.
    [[ ! -e "$t/root/\$name/.dies" ]] || touch "$t/root/\$name/.off" ;;
esac
S
# "host-low": the file "c" holds the free MB of a Windows disk.
printf '#!/bin/sh\n[ -e %s ]\n' "$t/c" >"$t/bin/mountpoint"
for c in fstrim journalctl apt-get; do printf '#!/bin/sh\necho %s >>%s\n' "$c" "$t/host" >"$t/bin/$c"; done
# "late" and "killed": act while the listener is paused, which is when the script looks for children the second time.
cat >"$t/bin/pgrep" <<S
#!/bin/bash
if [[ "\$1" == -P && "\$(ps -o stat= -p "\$2")" == T* ]]; then
  echo paused >>"$t/paused"
  case "\$(ps -o args= -p "\$2")" in
    */late/*) echo child; exit 0 ;;
    */begin/*) touch "$t/drain" ;;
    */zapped/*) touch "$t/root/zapped/.off" ;;
    */killed/*) kill -TERM "\$PPID"; sleep 1 ;;
  esac
fi
exec /usr/bin/pgrep "\$@"
S
# "down-to": each MB below the fake fleet counts as 1 GB on the disk.
cat >"$t/bin/df" <<S
#!/bin/bash
if [[ "\$*" == "-m $t/no-disk" ]]; then printf 'head\\nfake 0 0 %s\\n' "\$(cat "$t/c")"; exit; fi
[[ -e "$t/scale" && "\$*" == "-m /" ]] || exec /usr/bin/df "\$@"
printf 'head\\nfake 0 %s 0\\n' "\$((\$(/usr/bin/du -sm "$t/root" | cut -f1) * 1024))"
S
cat >"$t/bin/du" <<S
#!/bin/bash
if [[ -e "$t/scale" ]]; then /usr/bin/du "\$@" | awk -v OFS='\t' '{\$1 *= 1024} 1'; else exec /usr/bin/du "\$@"; fi
S
chmod +x "$t"/bin/*

runner() { # <name> [busy]
  local d="$t/root/$1"
  mkdir -p "$d"/{_work/{app,_tool,_temp},home/{.cache/x,.npm/_cacache/x,.config},_diag}; touch "$d/.runner" "$d/home/.config/keep"
  if [[ "$1" == linked ]]; then ln -s "$t/outside" "$d/home/.bun"; else mkdir -p "$d/home/.bun"/{bin,install/cache/x}; fi
  chown -R nobody: "$d"
  bash -c "exec -a '$d/bin/Runner.Listener run' sleep 300" &
  [[ "${2:-}" != busy ]] || bash -c "exec -a '$d/bin/Runner.Worker spawn' sleep 300" &
  disown -a
}
clean() { PATH="$t/bin:$PATH" RUNNER_ROOT="$t/root" RUNNER_MAINT_LOG="$t/log" RUNNER_SERVICE_USER=no-such-user RUNNER_DRAIN_MARK="$t/drain" RUNNER_HOST_DISK="$t/no-disk" RUNNER_MAINT_STATE="$t/state" bash "$script" clean "$@" >"$t/out" 2>&1; rc=$?; }
full() { [[ -d "$t/root/$1/_work/app" && -d "$t/root/$1/home/.cache/x" ]]; }
runs() { [[ "$(ps -o stat= -p "$(pgrep -f "^$t/root/$1/bin/Runner.Listener")")" == S* ]]; }
fresh() { pkill -f "^$t/root/"; rm -rf "$t/root" "$t/paused"; mkdir -p "$t/root" "$t/outside/install/cache/keep"; }
check() { if eval "$2"; then echo "PASS  $1"; else echo "FAIL  $1"; bad=1; sed 's/^/      /' "$t/out"; fi; }

fresh; runner idle; runner linked; runner late; runner off; touch "$t/root/off/.off"; runner busy busy; sleep 0.3
clean --over 1000000; check under '[[ $rc == 0 ]] && full idle && ! [[ -e $t/paused ]]'
clean --dry-run; check dry-run '[[ $rc == 0 ]] && full idle && ! [[ -e $t/paused ]]'
clean --only idle; check only '[[ $rc == 0 ]] && ! full idle && full linked'
clean
r="$t/root/idle"
check idle '[[ $rc == 0 && ! -e $r/_work/app && ! -e $r/_work/_temp && ! -e $r/home/.cache && ! -e $r/home/.npm/_cacache && ! -e $r/home/.bun/install/cache ]]'
check kept '[[ -d $r/_work/_tool && -d $r/home/.bun/bin && -e $r/home/.config/keep && -e $r/.runner ]] && runs idle'
check linked '[[ -d $t/outside/install/cache/keep && ! -e $t/root/linked/home/.cache ]] && runs linked'
check busy 'full busy && runs busy && [[ $(wc -l <$t/paused) == 3 ]]'
check late 'full late && runs late'
n=$(wc -l <$t/paused); clean --only idle; check again '[[ $rc == 0 && $(wc -l <$t/paused) == "$n" ]] && tail -1 $t/log | grep -q "runners=none"'
check off 'full off'
check trash '[[ -z "$(find $t/root -maxdepth 1 -name ".clean*")" ]]'
fresh; runner dead; touch "$t/root/dead/.dies"; touch -d '8 days ago' "$t/root/dead/_diag/old"; runner next; sleep 0.3
clean; check dead '[[ $rc == 4 && -e $t/root/dead/_diag/old ]] && grep -q "NOT BACK: dead" $t/log && full next'
fresh; runner killed; sleep 0.3
clean; check killed '[[ $rc != 0 ]] && full killed && runs killed && [[ -z "$(find $t/root -maxdepth 1 -name ".clean*")" ]]'
fresh; runner rooted; runner leftover busy; chown root "$t/root/rooted/home/.npm/_cacache"; mkdir -p "$t/root/.clean.abc/old/1"; sleep 0.3
kill -STOP "$(pgrep -f "^$t/root/leftover/bin/Runner.Listener")"
clean --dry-run; check leftover-dry-run '[[ -e $t/root/.clean.abc ]] && ! runs leftover'
clean --over 1000000; check leftover-under '[[ ! -e $t/root/.clean.abc ]] && runs leftover && full rooted'
clean
check rooted '[[ $rc == 5 ]] && grep -q "could not move: rooted/home/.npm/_cacache" $t/log && [[ ! -e $t/root/rooted/home/.cache ]] && runs rooted'
check leftover 'runs leftover && full leftover'
fresh; runner idle; sleep 0.3
touch "$t/drain"; clean; check drain '[[ $rc == 0 ]] && grep -q "a drain runs" $t/out && full idle && ! [[ -e $t/paused ]]'
exec 8>/var/lock/runner-host-maint.lock; flock 8; touch -d '21 minutes ago' "$t/drain"
clean --over 1 8>&-; check second '[[ $rc == 0 ]] && grep -q "another run is active" $t/out && full idle'
(sleep 1) & exec 8>&-
clean; check second-waits '[[ $rc == 0 ]] && ! full idle'
touch -d '8 days ago' "$t/root/idle/_diag/old"; touch "$t/root/idle/_diag/new"; clean
check diag '[[ ! -e $t/root/idle/_diag/old && -e $t/root/idle/_diag/new ]]'
fresh; runner begin; runner next; rm -f "$t/drain" "$t/host"; sleep 0.3; clean
check mid-drain '[[ $rc == 0 && ! -e $t/host ]] && ! full begin && runs begin && full next && tail -1 $t/log | grep -q "runners=begin$"'
rm -f "$t/drain"; clean; check after-drain '[[ $(wc -l <$t/host) == 3 ]] && ! full next'
kill -STOP "$(pgrep -f "^$t/root/next/bin/Runner.Listener")"; touch "$t/drain"; clean
check drain-resumes 'grep -q "a drain runs" $t/out && runs next'
rm -f "$t/drain"

fresh; for x in small:10 large:30 mid:20 hot:40; do
  n="${x%:*}"; if [[ "$n" == hot ]]; then runner hot busy; else runner "$n"; fi
  head -c "${x#*:}M" /dev/zero >"$t/root/$n/_work/app/data"
done
mkdir -p "$t/root/large/unknown" "$t/root/large/home/unknown" "$t/root/notes"; touch "$t/scale"; sleep 0.3
clean --over 90 --down-to 95; check options '[[ $rc == 2 ]] && full large'
clean --dry-run --over 90 --down-to 75
check down-to-dry-run '[[ $rc == 0 ]] && full large && tail -1 $t/log | grep -q "runners=large$"'
big="$(PATH="$t/bin:$PATH" df -m / | awk 'NR==2{print $3}')"
clean --over 90 --down-to 75
check down-to '[[ $rc == 0 ]] && ! full large && full mid && full small'
check down-to-busy 'full hot && [[ -s $t/root/hot/_work/app/data ]] && runs hot && [[ $(wc -l <$t/paused) == 1 ]]'
check unknown '[[ -d $t/root/large/unknown && -d $t/root/large/home/unknown && -d $t/root/notes ]]'
field() { tail -1 "$t/log" | sed -E "s/.* $1=([0-9]+).*/\1/"; }
small="$(PATH="$t/bin:$PATH" df -m / | awk 'NR==2{print $3}')"
check log '[[ $(grep -c "runners=large$" $t/log) == 2 && $(field before_mb) == "$big" && $(field used_mb) == "$small" && $(field freed_mb) == $((big - small)) ]]'
clean --over 90 --down-to 75; check down-to-again '[[ $rc == 0 ]] && full mid && tail -1 $t/log | grep -qE "under the limit.* before_mb=[0-9]+ used_mb=[0-9]+ runners=none$"'
rm -f "$t/scale"

fill() { mkdir -p "$t/root/$1"/{_work/app,home/.cache/x}; head -c "$2M" /dev/zero >"$t/root/$1/_work/app/data"; chown -R nobody: "$t/root/$1"; }
fresh; runner few; fill few 2; runner hot busy; fill hot 100; touch "$t/scale"; sleep 0.3
clean --over 90 --down-to 75; check rest-first '[[ $rc == 0 ]] && ! full few && tail -1 $t/log | grep -qE "resting=0 .* target not reachable runners=few$"'
fill few 2; n=$(wc -l <"$t/paused"); clean --over 90 --down-to 75
check rest '[[ $rc == 0 && $(wc -l <$t/paused) == "$n" ]] && full few && tail -1 $t/log | grep -qE "resting=1 .* target not reachable runners=none$"'
touch -d '361 minutes ago' "$t/state/few"; clean --over 90 --down-to 75; check rest-over '! full few'
fill few 2; clean; check rest-plain '[[ $rc == 0 ]] && ! full few && tail -1 $t/log | grep -q "runners=few$" && ! tail -1 $t/log | grep -q "not reachable"'
rm -r "$t/state"; fill few 20; clean --over 90 --down-to 75
check gain '! full few && [[ ! -e $t/state/few ]] && ! tail -1 $t/log | grep -q "not reachable"'
echo 81919 >"$t/c"; clean --over 900; check host-low 'tail -1 $t/log | grep -q "host_free_mb=81919 HOST DISK LOW runners=none$"'
echo 81920 >"$t/c"; clean --over 900; check host-ok 'tail -1 $t/log | grep -q "host_free_mb=81920 runners=none$"'
rm -f "$t/c"
fresh; runner few; fill few 2; runner dead; fill dead 1; touch "$t/root/dead/.dies"; runner hot busy; fill hot 100; sleep 0.3
clean --over 90 --down-to 75
check rest-dead '[[ $rc == 4 && ! -e $t/state/few ]] && ! full few && ! tail -1 $t/log | grep -q "not reachable"'

fresh; runner few; fill few 2; chown root "$t/root/few/home/.npm/_cacache"; runner hot busy; fill hot 100; touch "$t/scale"; sleep 0.3
clean --over 90 --down-to 75; check rest-unmoved '[[ $rc == 5 && -e $t/state/few ]] && ! full few'
chown -R nobody "$t/root/few"; rm -r "$t/state"; fill few 20; head -c 6M /dev/zero >"$t/root/few/_work/app/goes"
cat >"$t/bin/rm" <<'S'
#!/bin/bash
[[ "$*" == *--one-file-system*/.clean.* && -d "${*: -1}/old" ]] || exec /usr/bin/rm "$@"
find "${*: -1}" -name goes -delete; exit 1
S
chmod +x "$t/bin/rm"; clean --over 90 --down-to 75; rm "$t/bin/rm"; m="$(field cleared_mb)"
check rest-undeleted '((rc == 5 && m >= 6144 && m < 10240)) && grep -q "could not delete all: few" $t/log'
rm -f "$t/scale"
fresh; runner stuck; rm -r "$t/root/stuck/_work"/{app,_temp}; chown root "$t/root/stuck/home"{,/.bun/install,/.npm}; sleep 0.3
clean; check stuck '[[ $rc == 5 ]] && [[ -d $t/root/stuck/home/.cache/x ]] && runs stuck && tail -1 $t/log | grep -q "cleaned=0 .* runners=none$"'

store() { mkdir -p "$t/root/$1/bun-cache"; head -c "$2M" /dev/zero >"$t/root/$1/bun-cache/pkg"; chown -R nobody: "$t/root/$1"; }
whole() { [[ -s "$t/root/$1/bun-cache/pkg" ]]; }
fresh; rm -rf "$t/state"; runner few; fill few 2; for x in few late held; do [[ $x == few ]] || runner $x; store $x 6; done; runner hot busy; fill hot 100
(cd "$t/root/held/bun-cache" && exec -a "$t/root/held/user" sleep 300) & disown -a; touch "$t/scale"; sleep 0.3
clean; check store-daily '[[ $rc == 0 ]] && whole few && ! full few && tail -1 $t/log | grep -q "stores=none"'
fill few 20; clean --over 130 --down-to 125; check store-enough '[[ $rc == 0 ]] && whole few && ! full few'
clean --dry-run --over 90 --down-to 75; check store-dry-run 'whole few && [[ ! -e $t/state/few ]] && tail -1 $t/log | grep -q "stores=[a-z,]*few"'
fill few 2
cat >"$t/bin/rm" <<S
#!/bin/bash
# The job starts here: the listener runs again and the old store is not deleted yet.
[[ -e "\${*: -1}/old/1/pkg" ]] && runuser -u nobody -- cp /etc/hostname "$t/root/few/bun-cache/new"
exec /usr/bin/rm "\$@"
S
chmod +x "$t/bin/rm"; clean --over 90 --down-to 75; rm "$t/bin/rm"
check store '[[ $rc == 0 && -e $t/state/few ]] && ! full few && ! whole few && runs few && tail -1 $t/log | grep -qE "stores=few runners=.*few"'
check store-job '[[ -s $t/root/few/bun-cache/new && "$(stat -c %U:%a $t/root/few/bun-cache)" == nobody:755 ]]'
check store-late 'whole late && runs late'
check store-used 'whole held && grep -q "store in use, skipped: held" $t/out'
store few 6; clean --over 90 --down-to 75; check store-rest '[[ $rc == 0 ]] && whole few && tail -1 $t/log | grep -q "stores=none"'
fresh; rm -rf "$t/state"; for x in zapped next; do runner $x; rm -r "$t/root/$x"/{_work/{app,_temp},home}; store $x 6; done; runner hot busy; fill hot 100; sleep 0.3
clean --over 90 --down-to 75; check store-dead '[[ $rc == 4 && -e $t/state/zapped ]] && whole next && ! tail -1 $t/log | grep -q "not reachable"'
only_stores() { fresh; rm -rf "$t/state"; for x in "$@"; do runner $x; rm -r "$t/root/$x"/{_work/{app,_temp},home}; store $x 6; done; runner hot busy; fill hot 100; sleep 0.3; }
only_stores begin after; clean --over 90 --down-to 75; rm -f "$t/drain"
check store-drain '[[ $rc == 0 ]] && ! whole begin && whole after && grep -q "a drain started" $t/out && ! tail -1 $t/log | grep -q "not reachable"'
only_stores runs; cp /usr/bin/sleep "$t/root/runs/bun-cache/tool"; "$t/root/runs/bun-cache/tool" 300 & disown -a; sleep 0.2
clean --over 90 --down-to 75; check store-runs '[[ $rc == 0 ]] && whole runs && grep -q "store in use, skipped: runs" $t/out'
cp "$t/bin/fstrim" "$t/fstrim"; echo "touch $t/drain" >>"$t/bin/fstrim"
only_stores one; clean --over 90 --down-to 75; rm -f "$t/drain"; mv "$t/fstrim" "$t/bin/fstrim"
check store-drain-first 'whole one && ! tail -1 $t/log | grep -q "not reachable"'
only_stores begin; store begin 2; clean --over 90 --down-to 75; rm -f "$t/drain"
check store-drain-last '! whole begin && ! tail -1 $t/log | grep -q "not reachable"'
only_stores few; chmod 2775 "$t/root/few/bun-cache"
printf '#!/bin/sh\nexit 1\n' >"$t/bin/perl"; chmod +x "$t/bin/perl"; clean --over 90 --down-to 75; rm "$t/bin/perl"
check store-swap '[[ $rc == 5 ]] && whole few && grep -q "could not move: few/bun-cache" $t/log'
clean --over 90 --down-to 75; check store-mode '! whole few && [[ "$(stat -c %U:%G:%a $t/root/few/bun-cache)" == "nobody:$(id -gn nobody):2775" ]]'

# A runner with a real git checkout. The last job ended <minutes> ago with <result>.
checkout() { # <name> [minutes] [result]
  local c="$t/root/$1/_work/app/app"
  [[ -d "$t/root/$1" ]] || runner "$1"
  mkdir -p "$c/apps/web"; echo 'node_modules' >"$c/.gitignore"; echo 1 >"$c/apps/web/page"
  (cd "$c" && { [[ -d .git ]] || git init -q; } && git add -A && git -c user.name=x -c user.email=x@x commit -qm x)
  mkdir -p "$c/node_modules/a" "$c/apps/web"/{node_modules/b,.next/cache}; touch "$c/node_modules/a/f" "$c/apps/web/node_modules/b/f" "$c/apps/web/.next/cache/f"
  echo "[x INFO JobRunner] Job result after all job steps finish: ${3:-Succeeded}" >"$t/root/$1/_diag/Worker_1.log"
  touch -d "${2:-31} minutes ago" "$t/root/$1/_diag/Worker_1.log"; chown -R nobody: "$t/root/$1"
}
built() { [[ -e "$t/root/$1/_work/app/app/node_modules/a/f" && -e "$t/root/$1/_work/app/app/apps/web/.next/cache/f" ]]; }
bare() { local c="$t/root/$1/_work/app/app"; [[ ! -e "$c/node_modules" && ! -e "$c/apps/web/node_modules" && ! -e "$c/apps/web/.next" && -s "$c/apps/web/page" && -s "$c/.git/index" ]]; }
under() { clean --checkouts --over 1000000 "$@"; }
export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=safe.directory GIT_CONFIG_VALUE_0='*'
fresh; rm -rf "$t/state"; checkout one; sleep 0.3
clean --over 1000000; check co-off '[[ $rc == 0 ]] && built one'
under --dry-run; check co-dry-run '[[ $rc == 0 && ! -e $t/paused ]] && built one && tail -1 $t/log | grep -q "checkouts=one "'
under; check co '[[ $rc == 0 && -d $t/root/one/_work/_tool && -d $t/root/one/_work/_temp && ! -e $t/state/one ]] && bare one && full one && runs one && tail -1 $t/log | grep -qE "under the limit.* checkouts=one checkouts_mb=[0-9]+ runners=none$"'
n=$(wc -l <"$t/paused"); under; check co-again '[[ $rc == 0 && $(wc -l <$t/paused) == "$n" ]] && tail -1 $t/log | grep -q "checkouts=none "'
fresh; checkout young 29; checkout nolog; rm "$t/root/nolog/_diag/Worker_1.log"; checkout failed 359 Failed; checkout late; runner busy busy; checkout busy; sleep 0.3
under; check co-young '[[ $rc == 0 ]] && built young'; check co-no-log 'built nolog'; check co-failed 'built failed'; check co-busy 'built busy'; check co-late 'built late && runs late'
touch -d '361 minutes ago' "$t/root/failed/_diag/Worker_1.log"; under; check co-failed-old 'bare failed'
fresh; checkout job; c="$t/root/job/_work/app/app"; sleep 0.3
cat >"$t/bin/rm" <<S
#!/bin/bash
# The job starts here: the listener runs again and the old files are not deleted yet.
[[ "\$*" == *--one-file-system*/.clean.* && -d "\${*: -1}/old/1" ]] && runuser -u nobody -- mkdir -p "$c/node_modules/new"
exec /usr/bin/rm "\$@"
S
chmod +x "$t/bin/rm"; under; rm "$t/bin/rm"; check co-job '[[ $rc == 0 && -d $c/node_modules/new && ! -e $c/node_modules/a && ! -e $c/apps/web/.next ]]'
fresh; checkout link; c="$t/root/link/_work/app/app"; ln -s "$t/outside" "$c/out"; ln -s "$t/outside/install" "$c/apps/out"
odd="$c/new"$'\n'line; touch "$c/-dash" "$c/a space" "$odd"; chown -Rh nobody: "$c"; sleep 0.3
under; check co-link '[[ $rc == 0 && ! -L $c/out && ! -L $c/apps/out && -d $t/outside/install/cache/keep ]] && bare link'
check co-names '[[ ! -e $c/-dash && ! -e "$c/a space" && -e "$odd" ]]'
fresh; checkout swap; c="$t/root/swap/_work/app/app"; mkdir -p "$t/prey/web/.next/cache"; touch "$t/prey/web/.next/cache/f"; chown -R nobody: "$t/prey"; sleep 0.3
cat >"$t/bin/git" <<S
#!/bin/bash
/usr/bin/git "\$@"
[[ "\$(ps -o stat= -p "\$(/usr/bin/pgrep -f "^$t/root/swap/bin/Runner.Listener")")" != T* || -L apps ]] || { mv apps old-apps; ln -s "$t/prey" apps; }
S
chmod +x "$t/bin/git"; under; rm "$t/bin/git"
check co-swap '[[ $rc == 5 && -L $c/apps && -e $t/prey/web/.next/cache/f && ! -e $c/node_modules ]] && runs swap && grep -q "could not move: swap/_work/app/app/apps/web/.next" $t/log'
fresh; checkout prog; checkout tree; checkout gitlink; c="$t/root/prog/_work/app/app"
printf '#!/bin/sh\ntouch %s/ran\n' "$t/root/prog" >"$t/root/prog/prog"; chmod +x "$t/root/prog/prog"; git -C "$c" config core.fsmonitor "$t/root/prog/prog"
git -C "$t/root/tree/_work/app/app" config core.worktree "$t/prey"
mv "$t/root/gitlink/_work/app/app/.git" "$t/root/gitlink/g"; ln -s "$t/root/gitlink/g" "$t/root/gitlink/_work/app/app/.git"; sleep 0.3
under; check co-config '[[ $rc == 0 && ! -e $t/root/prog/ran && -e $t/prey/web/.next/cache/f ]] && bare prog && bare tree && built gitlink'
fresh; checkout evil; c="$t/root/evil/_work/x/y|e;#"; mkdir -p "$c"; touch "$c/file" "$c/;id >\$(printf \"\\057\")tmp\$(printf \"\\057\")pwned"
(cd "$c" && git init -q && git add file); c="$t/root/evil/_work/app/app"; touch "$c/apps " "$c/.git "; chown -R nobody: "$t/root/evil"; rm -f /tmp/pwned; sleep 0.3
under --dry-run; check co-program-dry-run '[[ $rc == 0 && ! -e /tmp/pwned ]]'
under; check co-program '[[ $rc == 0 && ! -e /tmp/pwned && -z "$(find "$t/root/evil/_work/x" -name ";id*")" ]]'
check co-space 'bare evil && [[ ! -e "$c/apps " && ! -e "$c/.git " ]]'
fresh; checkout hang; checkout next; mkfifo "$t/root/hang/fifo"; git -C "$t/root/hang/_work/app/app" config include.path "$t/root/hang/fifo"; sleep 0.3
under; check co-hang '[[ $rc == 0 ]] && built hang && bare next && runs hang'
stops() { # <program> <runner>: it stops itself while the listener is paused
  printf '#!/bin/bash\n[[ "$(ps -o stat= -p "$(/usr/bin/pgrep -f "^%s/bin/Runner.Listener")")" != T* ]] || kill -STOP $$\nexec /usr/bin/%s "$@"\n' "$t/root/$2" "$1" >"$t/bin/$1"; chmod +x "$t/bin/$1"
}
fresh; checkout still; stops git still; sleep 0.3; SECONDS=0
under; rm "$t/bin/git"; check co-stopped '((SECONDS < 20)) && built still && runs still'
fresh; checkout still; for x in 1 2 3 4 5; do cp -a "$t/root/still/_work/app/app" "$t/root/still/_work/app/app$x"; done; stops git still; sleep 0.3; SECONDS=0
under; rm "$t/bin/git"; check co-stopped-many '((rc == 0 && SECONDS < 20)) && built still && runs still'
fresh; checkout slow; c="$t/root/slow/_work/app/app"; touch "$c"/z{1..6}; chown -R nobody: "$c"; printf '#!/bin/sh\nsleep 4; exec /usr/bin/mv "$@"\n' >"$t/bin/mv"; chmod +x "$t/bin/mv"; sleep 0.3; SECONDS=0
under; rm "$t/bin/mv"; check co-slow '((rc == 0 && SECONDS < 25)) && runs slow && [[ -e $c/z6 ]] && ! built slow && grep -q "a long pause, the next run takes the rest: slow" $t/log'
under; check co-slow-next '[[ $rc == 0 && ! -e $c/z6 ]] && bare slow'
fresh; rm -rf "$t/state"; checkout still; stops mv still; sleep 0.3; SECONDS=0
under; rm "$t/bin/mv"; check co-moved-stopped '((rc == 5 && SECONDS < 35)) && built still && runs still'
fresh; checkout died 359; echo x >"$t/root/died/_diag/Worker_1.log"; touch -d '359 minutes ago' "$t/root/died/_diag/Worker_1.log"; sleep 0.3
under; check co-died '[[ $rc == 0 ]] && built died'
fresh; rm -rf "$t/state"; checkout part; c="$t/root/part/_work/app/app"; mkdir -p "$c/dist/x"; chown root "$c/dist"; sleep 0.3
clean --checkouts --over 1000000 --down-to 1; check co-rooted '[[ $rc == 5 && -d $c/dist/x ]] && bare part && runs part'
n=$(wc -l <"$t/paused"); clean --checkouts --over 1000000 --down-to 1; check co-rooted-next '[[ $rc == 0 && $(wc -l <$t/paused) == "$n" ]]'
fresh; for x in 1 2 3 4 5 6 7; do checkout r$x; done; sleep 0.3
under; check co-max '[[ $rc == 0 ]] && bare r5 && built r6 && built r7 && tail -1 $t/log | grep -q "checkouts=r1,r2,r3,r4,r5 "'
under; check co-max-next 'bare r6 && bare r7'
fresh; for x in 1 2 3 4 5 6 7; do checkout r$x; c="$t/root/r$x/_work/app/app"; mkdir "$c/dist"; rm -r "$c/node_modules" "$c/apps/web"/{node_modules,.next}; touch "$c/dist/f"; chown root "$c/dist"; done; sleep 0.3
under; check co-max-stuck '[[ $rc == 5 && $(sort -u $t/paused | wc -l) == 1 && $(wc -l <$t/paused) == 5 ]]'
fresh; rm -rf "$t/state"; checkout warm; w="$t/root/warm/_work/app"; mkdir -p "$w/.next-build-cache/web" "$w/z" "$t/root/warm/_work/linked"; ln -s "$t/prey" "$t/root/warm/_work/linked/.next-build-cache"; chown -Rh nobody: "$t/root/warm/_work"; sleep 0.3
under; check cache-checkouts '[[ $rc == 0 && -d $w/.next-build-cache/web ]] && bare warm'
clean; check cache '[[ $rc == 0 && -d $w/.next-build-cache/web && ! -e $w/app && ! -e $w/z && ! -e $t/root/warm/_work/linked && ! -e $t/root/warm/home/.cache && -d $t/prey/web ]] && runs warm'
n=$(wc -l <"$t/paused"); clean; check cache-again '[[ $rc == 0 && $(wc -l <$t/paused) == "$n" && -d $w/.next-build-cache/web ]]'
runner hot busy; fill hot 100; touch "$t/scale"; sleep 0.3; clean --over 90 --down-to 75; check cache-low '[[ $rc == 0 && ! -e $w ]]'
fresh; checkout dead; touch "$t/root/dead/.dies"; checkout next; sleep 0.3
under; check co-dead '[[ $rc == 4 ]] && built next && tail -1 $t/log | grep -q "not back"'
fresh; checkout begin; checkout next; sleep 0.3
under; rm -f "$t/drain"; check co-drain '[[ $rc == 0 ]] && bare begin && built next && runs begin && tail -1 $t/log | grep -q "a drain started"'
fresh; rm -rf "$t/state"; checkout few; head -c 20M /dev/zero >"$t/root/few/_work/app/app/node_modules/a/f"; chown -R nobody: "$t/root/few"; runner hot busy; fill hot 100; touch "$t/scale"; sleep 0.3
clean --checkouts --over 90 --down-to 75
check co-over '[[ $rc == 0 && ! -e $t/root/few/_work/app && -e $t/state/few ]] && tail -1 $t/log | grep -qE "cleared_mb=[0-9]{1,4} .*checkouts=few checkouts_mb=[0-9]{5} target not reachable runners=few$"'
only_stores few; mkdir -m 700 "$t/prize"
runuser -u nobody -- perl -e 'while (1) { for (glob "$ARGV[0]/.clean.*") { symlink $ARGV[1], "$_/old/$ARGV[2]" } }' "$t/root" "$t/prize" "${LINK:-1}" & disown -a
for x in 1 2 3 4 5 6; do rm -rf "$t/state"; store few 6; clean --over 90 --down-to 75; done; pkill -f "^perl -e while"
check store-link '[[ "$(stat -c %U:%a $t/prize)" == root:700 && -d $t/root/few/bun-cache && ! -L $t/root/few/bun-cache ]] && grep -q "before_mb=[0-9]* .*cleared_mb=" <(tail -1 $t/log)'
exit "$bad"
