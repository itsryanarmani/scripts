# academic_collab

Queue and log academic co-author outreach that goes through web forms. The
workflow, pitch rules and form rules live in the
[academic-collab-outreach](https://github.com/itsryanarmani/skills/tree/main/academic-collab-outreach)
skill. Python 3 standard library only. No network calls.

`pitch-template.md` holds the pitch. `examples/` has fictional leads and a
fictional identity file. `queue.test.py` runs in CI.

## CSV schemas

```text
leads: date_added,region,country,institution,lab_or_person,role,topic_fit,recent_paper_title,recent_paper_url,form_url,form_type,status,notes
log:   date_pt,type,org,person,country,region,form_url,status,message_text,notes
```

Optional extra lead columns fill the per-lead pitch lines: `last_name`,
`venue_year`, `paper_topic`, `observation`, `experiment`. A lead is open
when `status` is empty, `open`, `new`, `queued` or `todo`.

## Commands

```bash
python3 queue.py validate --leads leads.csv                  # header, missing URLs, unknown regions, duplicates
python3 queue.py dedupe --leads leads.csv --out clean.csv    # drop later duplicates (form_url or institution + lab)
python3 queue.py next --leads leads.csv --log log.csv -n 5   # next open leads, rotating regions
python3 queue.py pitch --leads leads.csv --identity id.json --row 2 --slop-check <skills>/deslop-writing/scripts/slop_check.py
python3 queue.py log --log log.csv --leads leads.csv --row 2 --status submitted --message-file pitch.txt
```

`next` goes one region at a time: Middle East, Africa, Latin America, UK,
rest of Europe, Asia, Australia. It skips form URLs already in the log.
`log` refuses a form URL that is already logged. `--row` is the CSV line
number (the first lead is row 2); `--form-url URL` selects a lead instead.

The identity file is JSON, or flat YAML with one `key: value` per line, with
keys `name`, `role_at_org`, `benchmark_count`, `benchmark_area`,
`booking_link` and `target_venue`. Keep real identity files outside public
repos. Per-lead placeholders come from the lead row or `--set
"Placeholder=value"`; the observation must end with its own full stop.

Exit codes: 0 done; 1 problems found (validation issues, unfilled placeholders,
over 150 words, a failed slop check, or a repeat log row).
