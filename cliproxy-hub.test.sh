#!/bin/bash
# `cliproxy-hub check`, end to end, with fake system commands on PATH.
#
# Ways the check can lie, written down before the fix:
#   1. The serve rule exists, but a long status closes the pipe early and the check says it is missing.
#   2. The rule is missing and the check says it is there.
#   3. Funnel puts the hub on the public internet and the check says nothing.
#      The default port 443 is not in the URL, and there can be more than one rule.
#   4. Funnel serves something else, and the check blames the hub.
#   5. On battery, a caffeinate with no end stops idle sleep, and the check says nothing does.
#   6. Only the lit display stops sleep, and the check calls the hub awake.
set -uo pipefail
cd "$(dirname "$0")" || exit 1
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
fail=0
mkdir "$TMP/bin"
printf 'host: "127.0.0.1"\napi-keys:\n  - "k"\n' > "$TMP/conf"
printf '#!/bin/bash\ncat "%s/serve"\n' "$TMP" > "$TMP/bin/tailscale"
printf '#!/bin/bash\n[ $# = 1 ] && cat "%s/sleep" || cat "%s/assertions"\n' "$TMP" "$TMP" > "$TMP/bin/pmset"
printf '#!/bin/bash\nexit 0\n' > "$TMP/bin/lsof"
printf '#!/bin/bash\necho %s\n' "'{\"data\":[1],\"files\":[]}'" > "$TMP/bin/curl"
chmod +x "$TMP"/bin/*

check() { # name, want (yes|no), text
  local out got=no
  out=$(PATH="$TMP/bin:$PATH" TAILSCALE_BIN="$TMP/bin/tailscale" CLIPROXY_CONF="$TMP/conf" \
    CLIPROXY_MANAGEMENT_KEY=m ./cliproxy-hub check 2>&1)
  [[ "$out" == *"$3"* ]] && got=yes
  if [ "$got" = "$2" ]; then echo "  OK   $1"; else echo "  FAIL $1"; echo "$out" | sed 's/^/       /'; fail=1; fi
}
rule() { printf 'https://hub.example.ts.net:%s (%s)\n|-- / proxy http://127.0.0.1:%s\n\n' "$1" "$2" "$3"; }

echo ' sleep                0' > "$TMP/sleep"; : > "$TMP/assertions"
{ rule 8317 'tailnet only' 8317; for _ in $(seq 3000); do rule 9000 'tailnet only' 9000; done; } > "$TMP/serve"
check "a rule in a long status is found" no "has no :8317 rule"
check "a tailnet rule is not public" no "public internet"
rule 9000 'tailnet only' 9000 > "$TMP/serve"
check "a missing rule is reported" yes "has no :8317 rule"
{ rule 8317 'tailnet only' 8317; rule 8443 'Funnel on' 8317; } > "$TMP/serve"
check "Funnel to the hub is reported" yes "public internet at https://hub.example.ts.net:8443 (run: tailscale funnel --https=8443 off)"
{ rule 8317 'tailnet only' 8317; rule 443 'Funnel on' 8317/v1 | sed 's/:443 / /'; rule 8443 'Funnel on' 8317; } > "$TMP/serve"
check "Funnel on the default port has no port in its URL" yes "https://hub.example.ts.net (run: tailscale funnel --https=443 off)"
check "a second Funnel rule has its own line" yes "https://hub.example.ts.net:8443 (run: tailscale funnel --https=8443 off)"
tcp() { printf '|-- tcp://hub.example.ts.net:10000 (%s)\n|-- tcp://192.0.2.1:10000\n|-- tcp://[2001:db8::1]:10000\n|--> tcp://127.0.0.1:%s\n\n' "$1" "$2"; }
{ rule 8317 'tailnet only' 8317; tcp 'Funnel on' 8317; } > "$TMP/serve"
check "a TCP Funnel is reported" yes "tcp://hub.example.ts.net:10000 (run: tailscale funnel --tcp=10000 off)"
{ rule 8317 'tailnet only' 8317; tcp 'TLS terminated, Funnel on' 8317; } > "$TMP/serve"
check "a TCP Funnel that ends TLS is reported" yes "public internet at tcp://hub.example.ts.net:10000"
{ rule 8317 'tailnet only' 8317; rule 8443 'Funnel on' 9000; tcp 'tailnet only' 8317; } > "$TMP/serve"
check "a tailnet TCP rule after a Funnel is not public" no "public internet"
{ rule 8317 'tailnet only' 8317; rule 8443 'Funnel on' 9000; } > "$TMP/serve"
check "Funnel to another service is not the hub" no "public internet"

check "sleep 0 is awake" no "sleep is not blocked"
echo ' sleep                30 (sleep prevented by caffeinate)' > "$TMP/sleep"
printf '   PreventSystemSleep             0\n   pid 1(caffeinate): [0x1] 32:04:33 PreventUserIdleSystemSleep named: "caffeinate command-line tool"  \n\tDetails: caffeinate asserting forever\n' > "$TMP/assertions"
check "caffeinate on battery is awake" no "sleep is not blocked"
printf '   PreventSystemSleep             1\n' > "$TMP/assertions"
check "caffeinate on power is awake" no "sleep is not blocked"
printf '   PreventSystemSleep             0\n   pid 6(powerd): [0x1] 00:09:15 PreventUserIdleSystemSleep named: "Powerd - Prevent sleep while display is on"  \n   pid 1(caffeinate): [0x2] 32:04:33 PreventSystemSleep named: "caffeinate command-line tool"  \n\tDetails: caffeinate asserting forever\n' > "$TMP/assertions"
check "a lit display alone is not awake" yes "sleep is not blocked"
exit $fail
