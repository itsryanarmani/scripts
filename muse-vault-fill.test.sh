#!/bin/bash
# muse-vault-fill never touches the live Muse app in CI. A stub `peekaboo`
# on PATH keeps a fake Secure store and answers list/see/click/paste, so the
# tests pin: it compiles, --help works, a missing entries file fails loudly,
# a domain already stored is skipped and reports the stored username, and a
# new entry is filled through the Add dialog and ends `ok`.
set -uo pipefail

TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

fails=0
check() { # $1 desc  $2 condition-result
  if [ "$2" -eq 0 ]; then echo "ok - $1"; else echo "FAIL - $1"; fails=$((fails+1)); fi
}

# 1. compiles
python3 -m py_compile "$SCRIPT_DIR/muse-vault-fill"
check "script compiles" $?

# 2. --help prints usage without touching the app
out=$(python3 "$SCRIPT_DIR/muse-vault-fill" --help 2>&1)
echo "$out" | grep -q 'entries'
check "--help documents the entries argument" $?

# 3. a missing entries file fails loudly, not silently
python3 "$SCRIPT_DIR/muse-vault-fill" "$TMP/does-not-exist.json" >/dev/null 2>&1
[ $? -ne 0 ]
check "missing entries.json exits non-zero" $?

mkdir -p "$TMP/bin"
cat > "$TMP/bin/peekaboo" <<'STUB'
#!/usr/bin/env python3
# Stub peekaboo for muse-vault-fill tests. Keeps a fake Secure store in
# $STUB_STATE (JSON) and answers list/see/click/paste/scroll from it.
import json, os, sys

STATE = os.environ["STUB_STATE"]
SNAP = os.environ["STUB_SNAP"]
a = sys.argv[1:]

def load():
    return json.load(open(STATE))

def save(s):
    json.dump(s, open(STATE, "w"))

def el(label, role, x, y):
    return {"label": label, "role": role, "frame": [[x, y], [100, 20]]}

def render(s):
    ui = {}
    n = 0
    def add(label, role, x, y):
        nonlocal n
        ui["e%d" % n] = el(label, role, x, y)
        n += 1
    if s["view"] == "list":
        add("scroll area", "AXScrollArea", 10, 100)
        add("Add", "AXButton", 400, 60)
        for i, d in enumerate(s["rows"]):
            add(d, "AXButton", 20, 150 + 30 * i)
    elif s["view"] == "detail":
        add("Go back", "AXButton", 20, 60)
        add("Edit", "AXButton", 300, 60)
        add("Delete", "AXButton", 360, 60)
        add(s["detail"], "AXUnknown", 20, 120)
        add(s["users"].get(s["detail"], ""), "AXStaticText", 20, 150)
    elif s["view"] == "dialog":
        for i, l in enumerate(("URL", "Username", "Password")):
            add(l, "AXTextField", 50, 300 + 40 * i)
        add("Cancel", "AXButton", 50, 500)
        add("Add", "AXButton", 300, 500)
    json.dump({"uiMap": ui, "windowBounds": [[0, 0], [800, 900]]}, open(SNAP, "w"))
    return ui

def hit(ui, x, y):
    for e in ui.values():
        (ex, ey), (ew, eh) = e["frame"]
        if ex <= x <= ex + ew and ey <= y <= ey + eh:
            return e
    return None

if a[:2] == ["list", "windows"]:
    print(json.dumps({"data": {"windows": [{"title": "Settings", "window_id": 7}]}}))
    sys.exit(0)

s = load()
if a[:1] == ["see"]:
    render(s)
    print(json.dumps({"data": {"snapshot_id": "s1", "ui_map": SNAP}}))
    sys.exit(0)
if a[:1] == ["click"]:
    coords = a[a.index("--coords") + 1]
    x, y = (int(v) for v in coords.split(","))
    e = hit(render(s), x, y)
    s["clicks"].append(e["label"] if e else None)
    if e:
        label = e["label"]
        if s["view"] == "list" and label == "Add":
            s["view"] = "dialog"; s["form"] = {}
        elif s["view"] == "list" and label in s["rows"]:
            s["view"] = "detail"; s["detail"] = label
        elif s["view"] == "detail" and label == "Go back":
            s["view"] = "list"
        elif s["view"] == "dialog" and label in ("URL", "Username", "Password"):
            s["focus"] = label
        elif s["view"] == "dialog" and label == "Add" and e["frame"][0][1] > 200:
            f = s["form"]
            host = f.get("URL", "").split("//")[-1].split("/")[0]
            dom = ".".join(host.split(".")[-2:])
            if dom not in s["rows"]:
                s["rows"].append(dom)
            s["users"][dom] = f.get("Username", "")
            s["saved"].append(dom)
            s["view"] = "list"
    save(s)
    sys.exit(0)
if a[:1] == ["paste"]:
    text = a[a.index("--text") + 1]
    if s["view"] == "dialog" and s.get("focus"):
        s["form"][s["focus"]] = text
    save(s)
    sys.exit(0)
sys.exit(0)
STUB
chmod +x "$TMP/bin/peekaboo"
export STUB_STATE="$TMP/state.json" STUB_SNAP="$TMP/snap.json"

# 4. domain-keyed skip: the store already lists costco.com, so the entry is
#    skipped, and the skip line reports the username stored for that domain.
cat > "$STUB_STATE" <<'J'
{"view": "list", "rows": ["costco.com"], "users": {"costco.com": "dana@example.com"}, "clicks": [], "saved": []}
J
cat > "$TMP/entries.json" <<'J'
[{"name": "Costco", "url": "https://signin.costco.com/", "username": "other", "password": "pw-secret-1"}]
J
out=$(PATH="$TMP/bin:$PATH" python3 "$SCRIPT_DIR/muse-vault-fill" "$TMP/entries.json" --settle 0 2>&1)
echo "$out" | grep -q 'Costco: already in store (user: dana@example.com)'
check "stored domain is skipped and reports the stored username" $?
echo "$out" | grep -q 'DONE ok=0 fail=0 skip=1'
check "skip run ends DONE ok=0 fail=0 skip=1" $?
python3 -c "import json,sys; s=json.load(open('$STUB_STATE')); sys.exit(0 if s['saved']==[] else 1)"
check "skip run saves nothing" $?
echo "$out" | grep -q 'pw-secret-1'
[ $? -ne 0 ]
check "skip run never prints the password" $?

# 5. dialog fill: a new domain goes through Add, URL, Username, Password and
#    the dialog's Add, then shows in the list as ok.
cat > "$STUB_STATE" <<'J'
{"view": "list", "rows": ["costco.com"], "users": {"costco.com": "dana@example.com"}, "clicks": [], "saved": []}
J
cat > "$TMP/entries2.json" <<'J'
[{"name": "BCH", "url": "https://app.bchydro.com/login", "username": "sam@example.com", "password": "pw-secret-2"}]
J
out=$(PATH="$TMP/bin:$PATH" python3 "$SCRIPT_DIR/muse-vault-fill" "$TMP/entries2.json" --settle 0 2>&1)
echo "$out" | grep -q '\[0\] BCH: ok'
check "new domain is filled through the dialog and ends ok" $?
echo "$out" | grep -q 'DONE ok=1 fail=0 skip=0'
check "fill run ends DONE ok=1 fail=0 skip=0" $?
python3 -c "import json,sys; s=json.load(open('$STUB_STATE')); sys.exit(0 if s['saved']==['bchydro.com'] and s['users'].get('bchydro.com')=='sam@example.com' else 1)"
check "fill run stores the registrable domain with its username" $?
echo "$out" | grep -q 'pw-secret-2'
[ $? -ne 0 ]
check "fill run never prints the password" $?

echo; [ $fails -eq 0 ] && echo "all tests passed" || { echo "$fails failed"; exit 1; }
