#!/usr/bin/env python3
"""Tiny Monid MCP client. Key read from ~/.secrets/monid.env (never printed).
usage: monid.py tool '{json args}'"""
import os, sys, json, urllib.request
def _env():
    e = {}
    for l in open(os.path.expanduser("~/.secrets/monid.env")):
        l = l.strip()
        if "=" in l and not l.startswith("#"):
            k, v = l.replace("export ", "").split("=", 1); e[k] = v.strip().strip('"\'')
    return e
def call(tool, args=None):
    e = _env()
    body = json.dumps({"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":tool,"arguments":args or {}}}).encode()
    r = urllib.request.Request(e["MONID_MCP_URL"], body, {"Authorization":"Bearer "+e["MONID_API_KEY"],"Content-Type":"application/json","Accept":"application/json, text/event-stream"})
    t = urllib.request.urlopen(r, timeout=90).read().decode()
    for l in t.splitlines():
        if l.startswith("data:"): t = l[5:].strip()
    d = json.loads(t)
    if "error" in d: raise RuntimeError(d["error"])
    txt = d["result"]["content"][0]["text"]
    try: return json.loads(txt)
    except Exception: return txt
if __name__ == "__main__":
    print(json.dumps(call(sys.argv[1], json.loads(sys.argv[2]) if len(sys.argv)>2 else {}), indent=1)[:int(os.environ.get("MAXC","4000"))])
