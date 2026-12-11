#!/usr/bin/env python3
"""Queue academic co-author outreach through web forms: validate, dedupe, next, pitch, log.

Standard library only. Workflow: academic-collab-outreach skill,
https://github.com/itsryanarmani/skills/tree/main/academic-collab-outreach
"""

import argparse
import csv
import json
import re
import subprocess
import sys
from datetime import datetime
from zoneinfo import ZoneInfo
from pathlib import Path
from urllib.parse import urlsplit, urlunsplit

DEFAULT_TEMPLATE = Path(__file__).resolve().parent / "pitch-template.md"
LEAD_COLUMNS = ("date_added,region,country,institution,lab_or_person,role,topic_fit,"
                "recent_paper_title,recent_paper_url,form_url,form_type,status,notes").split(",")
LOG_COLUMNS = "date_pt,type,org,person,country,region,form_url,status,message_text,notes".split(",")
REGIONS = ["Middle East", "Africa", "Latin America", "UK", "rest of Europe", "Asia", "Australia"]
REGION_ALIASES = {
    "mena": "Middle East", "gcc": "Middle East", "latam": "Latin America",
    "south america": "Latin America", "united kingdom": "UK", "great britain": "UK",
    "europe": "rest of Europe", "europe (rest)": "rest of Europe", "eu": "rest of Europe",
    "oceania": "Australia", "new zealand": "Australia",
}
OPEN_STATUSES = {"", "open", "new", "queued", "todo"}
WORD_LIMIT = 150

# Pitch placeholder -> (source, key). "lead" keys may be extra CSV columns.
PLACEHOLDERS = {
    "Last name": ("lead", "last_name"),
    "Paper": ("lead", "recent_paper_title"),
    "Venue Year": ("lead", "venue_year"),
    "topic": ("lead", "paper_topic"),
    "One specific observation tying their work to a gap": ("lead", "observation"),
    "concrete joint experiment": ("lead", "experiment"),
    "role at org": ("identity", "role_at_org"),
    "N": ("identity", "benchmark_count"),
    "area": ("identity", "benchmark_area"),
    "Venue 2027": ("identity", "target_venue"),
    "booking link": ("identity", "booking_link"),
    "Name": ("identity", "name"),
}

def norm_text(value):
    return re.sub(r"\s+", " ", (value or "").strip().lower())

def norm_url(value):
    parts = urlsplit((value or "").strip())
    return urlunsplit((parts.scheme.lower(), parts.netloc.lower(), parts.path.rstrip("/"),
                       parts.query, ""))

def canon_region(value):
    key = norm_text(value)
    for region in REGIONS:
        if key == region.lower():
            return region
    return REGION_ALIASES.get(key, (value or "").strip())

def read_csv(path):
    with open(path, newline="", encoding="utf-8-sig") as fh:
        reader = csv.DictReader(fh)
        return list(reader.fieldnames or []), [dict(r) for r in reader]

def write_csv(path, columns, rows):
    out = sys.stdout if path == "-" else open(path, "w", newline="", encoding="utf-8")
    writer = csv.DictWriter(out, fieldnames=columns, extrasaction="ignore")
    writer.writeheader()
    writer.writerows({c: row.get(c, "") for c in columns} for row in rows)
    if out is not sys.stdout:
        out.close()

def find_duplicates(rows):
    """Return [(index, kept_index, key_kind)] for later duplicate rows."""
    seen, dups = {}, []
    for i, row in enumerate(rows):
        keys = []
        if norm_url(row.get("form_url")):
            keys.append(("form_url", norm_url(row.get("form_url"))))
        inst, lab = norm_text(row.get("institution")), norm_text(row.get("lab_or_person"))
        if inst and lab:
            keys.append(("institution+lab", inst + " | " + lab))
        hit = next((k for k in keys if k in seen), None)
        if hit:
            dups.append((i, seen[hit], hit[0]))
        for k in keys:
            seen.setdefault(k, i)
    return dups

def is_open(row, logged):
    url = norm_url(row.get("form_url"))
    return norm_text(row.get("status")) in OPEN_STATUSES and bool(url) and url not in logged

def rotate_regions(rows, n):
    buckets = {}
    for row in rows:
        buckets.setdefault(canon_region(row.get("region")), []).append(row)
    order = [r for r in REGIONS if r in buckets] + [r for r in buckets if r not in REGIONS]
    picked = []
    while len(picked) < n and any(buckets[r] for r in order):
        for region in order:
            if buckets[region] and len(picked) < n:
                picked.append(buckets[region].pop(0))
    return picked

def load_identity(path):
    text = Path(path).read_text(encoding="utf-8")
    data = {}
    if str(path).lower().endswith(".json"):
        data = json.loads(text)
    else:
        for num, line in enumerate(text.splitlines(), 1):
            line = line.strip()
            if not line or line.startswith("#"):
                continue
            if ":" not in line:
                raise ValueError(f"{path}:{num}: expected 'key: value'")
            key, value = line.split(":", 1)
            value = value.strip()
            if len(value) >= 2 and value[0] == value[-1] and value[0] in (chr(34), chr(39)):
                value = value[1:-1]
            data[key.strip()] = value
    if not isinstance(data, dict):
        raise ValueError(f"{path}: identity must be a mapping")
    return {str(k): "" if v is None else str(v) for k, v in data.items()}

def fill_pitch(template, lead, identity, overrides):
    missing = []

    def replace(match):
        name = match.group(1).strip()
        source, key = PLACEHOLDERS.get(name, ("", ""))
        table = lead if source == "lead" else identity
        value = overrides.get(name) or (table.get(key) or "").strip()
        if not value and name == "topic":
            value = (lead.get("topic_fit") or "").strip()
        if not value:
            missing.append(name)
            return match.group(0)
        return value

    return re.sub(r"\{([^{}]+)\}", replace, template), missing

def select_lead(rows, form_url=None, row_number=None):
    if form_url:
        for row in rows:
            if norm_url(row.get("form_url")) == norm_url(form_url):
                return row
        raise SystemExit(f"no lead with form_url {form_url}")
    if row_number is None:
        raise SystemExit("pass --form-url or --row")
    if row_number < 2 or row_number - 2 >= len(rows):
        raise SystemExit(f"row {row_number} is out of range (data rows are 2..{len(rows) + 1})")
    return rows[row_number - 2]

# Commands -----------------------------------------------------------------

def cmd_validate(args):
    columns, rows = read_csv(args.leads)
    problems = ["missing columns: " + ", ".join(c for c in LEAD_COLUMNS if c not in columns)]
    problems = [p for p in problems if not p.endswith(": ")]
    for i, row in enumerate(rows, 2):
        for col in ("form_url", "recent_paper_url", "institution"):
            if not (row.get(col) or "").strip():
                problems.append(f"row {i}: empty {col}")
        if canon_region(row.get("region")) not in REGIONS:
            problems.append(f"row {i}: region '{row.get('region', '')}' is not in the priority list")
    for i, kept, kind in find_duplicates(rows):
        problems.append(f"row {i + 2}: duplicate of row {kept + 2} by {kind}")
    print(*problems, f"{len(rows)} rows, {len(problems)} problems", sep="\n")
    return 1 if problems else 0

def cmd_dedupe(args):
    columns, rows = read_csv(args.leads)
    drop = {i: (kept, kind) for i, kept, kind in find_duplicates(rows)}
    for i, (kept, kind) in drop.items():
        print(f"dropped row {i + 2}: duplicate of row {kept + 2} by {kind}", file=sys.stderr)
    write_csv(args.out, columns, [r for i, r in enumerate(rows) if i not in drop])
    print(f"{len(rows)} rows in, {len(rows) - len(drop)} kept, {len(drop)} dropped", file=sys.stderr)
    return 0

def cmd_next(args):
    columns, rows = read_csv(args.leads)
    logged = set()
    if args.log:
        if not Path(args.log).exists():
            raise SystemExit(f"log not found: {args.log}")
        columns, log_rows = read_csv(args.log)
        if "form_url" not in columns:
            raise SystemExit(f"log has no form_url column: {args.log}")
        logged = {norm_url(r.get("form_url")) for r in log_rows} - {""}
    dup_idx = {i for i, _, _ in find_duplicates(rows)}
    open_rows = [r for i, r in enumerate(rows) if i not in dup_idx and is_open(r, logged)]
    picked = rotate_regions(open_rows, args.n)
    if args.format == "json":
        print(json.dumps(picked, indent=2, ensure_ascii=False))
    else:
        write_csv("-", columns, picked)
    print(f"{len(open_rows)} open, {len(picked)} picked", file=sys.stderr)
    return 0

def cmd_pitch(args):
    lead = select_lead(read_csv(args.leads)[1], args.form_url, args.row)
    overrides = {}
    for item in args.set or []:
        if "=" not in item:
            raise SystemExit(f"--set needs 'Placeholder=value', got {item!r}")
        key, value = item.split("=", 1)
        overrides[key.strip().strip("{}")] = value.strip()
    text, missing = fill_pitch(Path(args.template).read_text(encoding="utf-8"), lead,
                               load_identity(args.identity), overrides)
    if args.out:
        Path(args.out).write_text(text, encoding="utf-8")
    else:
        print(text)
    status, words = 0, len(re.findall(r"\S+", text))
    notes = [f"words: {words} (limit {WORD_LIMIT})"]
    if words >= WORD_LIMIT:
        notes.append("at or over the word limit")
        status = 1
    if missing:
        notes.append("unfilled placeholders: " + ", ".join("{" + m + "}" for m in missing))
        status = 1
    if args.slop_check:
        proc = subprocess.run([sys.executable, args.slop_check, "-"], input=text,
                              capture_output=True, text=True, timeout=60)
        notes.append("slop_check: " + ((proc.stdout + proc.stderr).strip() or f"exit {proc.returncode}"))
        status = 1 if proc.returncode != 0 else status
    print(*notes, sep="\n", file=sys.stderr)
    return status

def cmd_log(args):
    lead = select_lead(read_csv(args.leads)[1], args.form_url, args.row)
    log_path = Path(args.log)
    existing, columns = [], LOG_COLUMNS
    if log_path.exists() and log_path.stat().st_size > 0:
        columns, existing = read_csv(log_path)
        missing = [c for c in LOG_COLUMNS if c not in columns]
        if missing:
            raise SystemExit("log is missing columns: " + ", ".join(missing))
    url = norm_url(lead.get("form_url"))
    if any(norm_url(r.get("form_url")) == url for r in existing) and not args.allow_repeat:
        raise SystemExit("form_url already logged; submit each form once. "
                         "Pass --allow-repeat to log a follow-up.")
    row = {
        "date_pt": args.date or datetime.now(ZoneInfo("America/Los_Angeles")).strftime("%Y-%m-%d %H:%M"),
        "type": args.type, "org": lead.get("institution", ""),
        "person": lead.get("lab_or_person", ""), "country": lead.get("country", ""),
        "region": canon_region(lead.get("region")), "form_url": lead.get("form_url", ""),
        "status": args.status, "notes": args.notes or "",
        "message_text": Path(args.message_file).read_text(encoding="utf-8").strip()
        if args.message_file else "",
    }
    with open(log_path, "a", newline="", encoding="utf-8") as fh:
        writer = csv.DictWriter(fh, fieldnames=columns, extrasaction="ignore")
        if fh.tell() == 0:
            writer.writeheader()
        writer.writerow(row)
    print(f"logged {args.status}: {row['org']} / {row['person']}")
    return 0

def build_parser():
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    sub = p.add_subparsers(dest="command", required=True)
    leads = ("--leads", {"required": True})
    pick = [("--form-url", {}), ("--row", {"type": int, "help": "CSV line number, header is line 1"})]
    specs = {
        "validate": (cmd_validate, [leads]),
        "dedupe": (cmd_dedupe, [leads, ("--out", {"default": "-", "help": "output CSV, '-' for stdout"})]),
        "next": (cmd_next, [leads, ("--log", {"help": "outreach log; its form_urls are skipped"}),
                            ("-n", {"type": int, "default": 5}),
                            ("--format", {"choices": ["csv", "json"], "default": "csv"})]),
        "pitch": (cmd_pitch, [leads, ("--identity", {"required": True, "help": "JSON or flat YAML"})]
                  + pick + [("--template", {"default": str(DEFAULT_TEMPLATE)}),
                            ("--set", {"action": "append", "metavar": "PLACEHOLDER=VALUE"}),
                            ("--slop-check", {"help": "path to deslop-writing/scripts/slop_check.py"}),
                            ("--out", {})]),
        "log": (cmd_log, [("--log", {"required": True}), leads] + pick + [
            ("--status", {"required": True, "help": "e.g. submitted, 'not sent (captcha)', yes, booked"}),
            ("--type", {"default": "academic collab form"}), ("--message-file", {}),
            ("--date", {"help": "Pacific time, default now"}), ("--notes", {}),
            ("--allow-repeat", {"action": "store_true"})]),
    }
    for name, (func, flags) in specs.items():
        sp = sub.add_parser(name)
        for flag, opts in flags:
            sp.add_argument(flag, **opts)
        sp.set_defaults(func=func)
    return p

def main(argv=None):
    args = build_parser().parse_args(argv)
    return args.func(args)


if __name__ == "__main__":
    sys.exit(main())
