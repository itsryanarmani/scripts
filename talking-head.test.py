#!/usr/bin/env python3
"""E2E for talking-head. Failure modes first:

1. No skills path. No TALKING_HEAD_SKILLS and no --skills: exit 2.
2. Enabled but empty. speed while pace is enabled and empty exits 2 and says
   "pace is enabled but has no output; run pace first".
3. Retake once. beats.json "cut" drops the second apple. The output has one.
   The source still has two, so a counter that always says one cannot pass.
4. Pace report. jumpcut gets 02-pace.report.json. Missing jumpcut.py exits 2 and names the path.
5. No fake pass. pass true only beside a measured field. Missing report is not checked.
6. Frame rate. A 25 fps source stays 25 fps. The filter is not fps=30.
7. Pitch. Measured F0 stays within 8%. Control asetrate must move F0 more than 8%.
8. Words. cut writes words.json. Disabled pace: speed reads 01-cut.mp4.
9. Stale, overwrite, and a comma in the path.
10. Failed stage. A non-zero exit deletes the old files first and records no output or verdict. Repro: jumpcut once, pace again, then `jumpcut --emphasis not-json` exits 1. project.json must not keep 04-jumpcut.mp4, status must not call it current, and speed exits 2 and names jumpcut. Graphics, emotion, and qa do the same.
11. Bad beats. `pace --beats` with a missing file, invalid JSON, or a non-object
    exits 2. It must not exit 0 and ignore the path.
12. New project. Only cut, pace, look, and speed start enabled. `enable emotion` without `--emotion NAME` exits 2. The example in talking-head.md, including `run --until qa`, finishes. Jumpcut, emotion, graphics, and qa stay off unless enabled.
13. Matching report. Look and jumpcut read the pace report when pace is on, otherwise 01-cut.report.json. A missing report, or one whose input token does not match, exits 2 and names the file. The stage script does not run.
14. Saved skills. `--skills` is stored in project.json and a later command
    works with the variable unset.
15. CI skip. When this e2e cannot run, the job summary says "not run".
16. Emotion arguments. energy.py is SRC OUT --emotion NAME, writes OUT.pace.json and recommended_rate, and does not take --json. lines.py reads the pace transcript, or the cut transcript when pace is off. enable then run --until emotion exits 0. Rung 3 exits 2 and names the missing regen.py.
17. Pace failed, then speed. Pace stays enabled and its file is gone.
    speed must exit 2 and name pace. It must not encode 01-cut.mp4.
    Without the fix, speed opens that cut and exits 0.
18. Measured fail. A pitch-shifted encode (asetrate in place of atempo)
    makes the verdict "pass" false. run exits 1, stops, and records
    failure in project.json. Forcing "pass" true still fails this check.
19. Both earlier stages off. cut and pace disabled: speed reads the
    source. It must not die with "run cut before speed".
20. Emotion rate. No --rate and recommended_rate 1.00: speed uses 1.00, source emotion, and the output stays about as long as its input. --rate 1.10 wins (source explicit), including the next run with no flag. --rate 1.3 exits 2.
21. Stale rung-1 video. Rung 1 on take one, then the source changes to a path with a space and a comma, run --until look, then emotion --rung 2. The old 05-emotion.mp4 is not stored on the new token. status is not stale. speed opens the previous stage's picture.
22. Graphics skip. With graphics enabled, run --until graphics writes no 06-speed.mp4 and passes --pace <rate> to render.sh.
23. Emotion name. enable emotion --emotion bogus exits 2 and lists the presets from energy.py.
Needs ffmpeg, say, and TALKING_HEAD_SKILLS with tidy.sh and pace.py.
No ffmpeg: print SKIP, write "not run" to the job summary, and exit 0.
No say: the logic checks still run; the speech e2e is not run.
"""
import hashlib, importlib.machinery, importlib.util, json, os, re, shutil, subprocess, sys, tempfile
from pathlib import Path
TOOL = Path(__file__).resolve().with_name("talking-head")
_loader = importlib.machinery.SourceFileLoader("thcli", str(TOOL))
_spec = importlib.util.spec_from_loader("thcli", _loader)
CLI = importlib.util.module_from_spec(_spec); _spec.loader.exec_module(CLI)
MEASURED = ("keep", "checks", "f0_ratio", "f0_before", "loudness_lufs", "samples", "flags", "planned_s")
def write_not_run(reason, summary_path=None):
    # A skip is not a pass. The job summary has to say the e2e did not run.
    line = f"talking-head e2e: not run ({reason})"
    dest = summary_path or os.environ.get("GITHUB_STEP_SUMMARY")
    if dest:
        with open(dest, "a", encoding="utf-8") as handle:
            handle.write(line + "\n")
    return line
def skip(reason):
    line = write_not_run(reason)
    print("SKIP " + line)
    print(json.dumps({"status": "not run", "reason": reason})); sys.exit(0)
def ff(*args):
    got = subprocess.run(["ffmpeg", "-y", "-hide_banner", "-loglevel", "error", *args], capture_output=True, text=True)
    if got.returncode != 0: sys.stderr.write(got.stderr); raise SystemExit("ffmpeg failed")
def dur(path):
    got = subprocess.run(["ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", str(path)], capture_output=True, text=True, check=True)
    return float(got.stdout.strip())
def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()
def rate(path):
    return subprocess.check_output(["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries", "stream=r_frame_rate", "-of", "csv=p=0", str(path)], text=True).strip()
def f0(path):
    got = CLI.median_f0(path)
    if not got: raise SystemExit(f"not enough voiced frames in {path}")
    return got
def words_of(path):
    work = Path(tempfile.mkdtemp(prefix="th-words-"))
    ff("-i", str(path), "-vn", "-ac", "1", "-ar", "16000", str(work / "a.wav"))
    subprocess.check_call(["whisper", str(work / "a.wav"), "--model", os.environ.get("WHISPER_MODEL", "base.en"), "--language", "en", "--output_format", "txt", "--output_dir", str(work), "--verbose", "False"], stdout=subprocess.DEVNULL)
    text = (work / "a.txt").read_text().lower(); shutil.rmtree(work, ignore_errors=True)
    return re.findall(r"[a-z']+", text)
def call(skills, *args, skills_on=True, env_extra=None):
    env = os.environ.copy(); env["WHISPER_MODEL"] = "base.en"
    if env_extra: env.update(env_extra)
    cmd = [sys.executable, str(TOOL)]
    if skills_on:
        env["TALKING_HEAD_SKILLS"] = str(skills); cmd.extend(["--skills", str(skills)])
    else:
        env.pop("TALKING_HEAD_SKILLS", None)
    got = subprocess.run([*cmd, *args], env=env, capture_output=True, text=True)
    return got.returncode, got.stdout, got.stderr
def pitch_shift_path(folder):
    # Speed's own filter keeps pitch, so a normal run cannot fail this check.
    # This ffmpeg rewrites atempo into an asetrate shift. Decode is unchanged.
    real = shutil.which("ffmpeg")
    folder.mkdir(parents=True, exist_ok=True)
    script = folder / "ffmpeg"
    script.write_text(
        "#!/bin/bash\n"
        f"real={real}\n"
        "args=()\n"
        "while [[ $# -gt 0 ]]; do\n"
        "  if [[ \"$1\" == \"-filter_complex\" && $# -ge 2 ]]; then\n"
        "    filt=\"${2//atempo=/asetrate=48000*0.8,aresample=48000,atempo=}\"\n"
        "    args+=(\"-filter_complex\" \"$filt\")\n"
        "    shift 2\n"
        "  else\n"
        "    args+=(\"$1\")\n"
        "    shift\n"
        "  fi\n"
        "done\n"
        "exec \"$real\" \"${args[@]}\"\n"
    )
    script.chmod(0o755)
    return str(folder) + os.pathsep + os.environ.get("PATH", "")
def build_clip(dest):
    work, spans, clock, order = dest.parent / "_build", {}, 0.0, []
    work.mkdir()
    def add(label, kind, text=None, seconds=0.0):
        nonlocal clock
        wav = work / f"{label}.wav"
        if kind == "say":
            subprocess.check_call(["say", "-o", str(work / f"{label}.aiff"), text])
            ff("-i", str(work / f"{label}.aiff"), "-ar", "48000", "-ac", "1", str(wav))
        else:
            ff("-f", "lavfi", "-i", f"anullsrc=r=48000:cl=mono:d={seconds}", str(wav))
        length = dur(wav); spans[label] = (clock, clock + length); clock += length; order.append(wav)
    add("open", "say", "The opening line stays in the film.")
    add("gap1", "gap", seconds=1.8)
    add("keep", "say", "Please remember the apple.")
    add("gap2", "gap", seconds=1.8)
    add("drop", "say", "Please remember the apple.")
    add("gap4", "gap", seconds=1.8)
    add("close", "say", "The closing line stays in the film.")
    ins = [arg for wav in order for arg in ("-i", str(wav))]
    n = len(order)
    ff(*ins, "-filter_complex", "".join(f"[{i}:a]" for i in range(n)) + f"concat=n={n}:v=0:a=1[a]", "-map", "[a]", str(work / "speech.wav"))
    seconds = dur(work / "speech.wav")
    ff("-i", str(work / "speech.wav"), "-f", "lavfi", "-i", f"anoisesrc=color=white:amplitude=0.02:sample_rate=48000:d={seconds + 1:.2f}",
       "-filter_complex", "[0:a]volume=-12dB[s];[1:a]volume=-46dB[n];[s][n]amix=inputs=2:duration=first:dropout_transition=0:normalize=0[a]",
       "-map", "[a]", str(work / "mix.wav"))
    seconds = dur(work / "mix.wav")
    ff("-f", "lavfi", "-i", f"color=c=0x335577:s=640x360:r=25:d={seconds:.3f}", "-i", str(work / "mix.wav"), "-shortest", "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac", str(dest))
    return round(spans["drop"][0] - 0.15, 3), round(spans["drop"][1] + 0.15, 3)
def emotion_clip(dest, face):
    work = dest.parent / "_emotion_build"
    work.mkdir()
    subprocess.check_call(["say", "-o", str(work / "line.aiff"), "Please remember the apple."])
    ff("-i", str(work / "line.aiff"), "-ar", "48000", "-ac", "1", str(work / "line.wav"))
    seconds = dur(work / "line.wav")
    ff("-loop", "1", "-framerate", "25", "-i", str(face), "-i", str(work / "line.wav"), "-t", f"{seconds:.3f}", "-r", "25", "-vf", "scale=640:360,format=yuv420p", "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac", "-shortest", str(dest))
def project_of(folder):
    return json.loads((Path(folder) / "project.json").read_text())
def save_project(folder, data):
    (Path(folder) / "project.json").write_text(json.dumps(data, indent=2) + "\n")
def tally(folder, name):
    path = Path(folder) / name
    if not path.is_file(): return 0
    return int(path.read_text().strip() or "0")
def write_stubs(skills):
    # Stand-ins so the failure modes do not need whisper or a face model.
    edit = skills / "talking-head-edit/scripts"
    jump = skills / "talking-head-jumpcut/scripts"
    graph = skills / "talking-head-graphics/scripts"
    emo = skills / "talking-head-emotion/scripts"
    for folder in (edit, jump, graph, emo): folder.mkdir(parents=True)
    (edit / "tidy.sh").write_text("""#!/bin/bash
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
out="$2"
count="$here/tidy.count"
n=0
if [[ -f "$count" ]]; then n=$(cat "$count"); fi
n=$((n + 1))
echo "$n" > "$count"
printf -v color "%02x%02x%02x" $((n % 200 + 20)) $((n % 150 + 30)) 90
ffmpeg -y -hide_banner -loglevel error -f lavfi -i "color=c=0x${color}:s=160x90:r=25:d=1" \\
  -f lavfi -i "sine=frequency=440:sample_rate=48000:d=1" -shortest \\
  -c:v libx264 -preset ultrafast -pix_fmt yuv420p -c:a aac -metadata comment="take-$n" "$out"
python3 -c 'import json,sys; json.dump({"keep":[[0.0,1.0]],"audio_start_s":0,"original_s":2.0}, open(sys.argv[1],"w"))' "${out%.*}.report.json"
printf '[   0.0] Please remember the apple maybe.\\n' > "${out%.*}.transcript.txt"
""")
    (edit / "pace.py").write_text("raise SystemExit(0)\n")
    (edit / "look.py").write_text("import json,sys\nfrom pathlib import Path\nhere=Path(__file__).resolve().parent\nc=here/'look.count'\nc.write_text(str(int(c.read_text())+1 if c.is_file() else 1))\n(here/'look.args').write_text('\\n'.join(sys.argv[1:])+'\\n')\nprint(json.dumps({'flags':[],'samples':1}))\n")
    (jump / "jumpcut.py").write_text("import json,sys,shutil\nfrom pathlib import Path\nhere=Path(__file__).resolve().parent\nc=here/'jumpcut.count'\nc.write_text(str(int(c.read_text())+1 if c.is_file() else 1))\n(here/'jumpcut.args').write_text('\\n'.join(sys.argv[1:])+'\\n')\nargs=sys.argv[1:]\nif '--emphasis' in args:\n  try: json.loads(Path(args[args.index('--emphasis')+1]).read_text())\n  except Exception: raise SystemExit(1)\nshutil.copy(args[0],args[1]); print(json.dumps({'stage':'jumpcut'}))\n")
    (graph / "prep.sh").write_text("#!/bin/bash\nexit 0\n")
    (graph / "build.py").write_text("raise SystemExit(0)\n")
    (graph / "cutouts.sh").write_text("#!/bin/bash\nexit 0\n")
    (graph / "render.sh").write_text("#!/bin/bash\nexit 1\n")
    (emo / "energy.py").write_text("import json,pathlib,shutil,sys\nif '-h' in sys.argv or '--help' in sys.argv:\n print('--emotion {calm,confident,excited,sad,serious,surprised,warm}'); raise SystemExit(0)\npathlib.Path(__file__).with_name('energy.args').write_text('\\n'.join(sys.argv[1:])+'\\n')\nif not pathlib.Path(__file__).with_name('energy.ok').is_file(): raise SystemExit(1)\nshutil.copy(sys.argv[1],sys.argv[2])\npathlib.Path(sys.argv[2]).with_suffix('.pace.json').write_text(json.dumps({'recommended_rate':1.0})+'\\n')\nprint(json.dumps({'recommended_rate':1.0}))\n")
    (emo / "lines.py").write_text("import pathlib,sys\npathlib.Path(__file__).with_name('lines.args').write_text('\\n'.join(sys.argv[1:])+'\\n')\nprint('No line failed the heuristic. Keep the take.')\n")
def logic_checks():
    # Each check below is false on the code the review sent back.
    root = Path(tempfile.mkdtemp(prefix="talking-head-logic-"))
    stub = root / "stub"
    write_stubs(stub)
    src = root / "src.mp4"
    ff("-f", "lavfi", "-i", "color=c=0x224466:s=160x90:r=25:d=1", "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000:d=1", "-shortest", "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p", "-c:a", "aac", str(src))
    words = root / "words.json"
    words.write_text(json.dumps({"segments": [{"words": [{"word": "hi", "start": 0.1, "end": 0.4}]}]}) + "\n")
    checks = {}
    def note(name, ok, err=""):
        checks[name] = bool(ok)
        if not ok and err: print(f"{name}: {err[-800:]}", file=sys.stderr)
    summary = root / "summary.txt"
    written = write_not_run("no say", summary)
    note("ci_not_run", summary.read_text().strip() == written and "pass" not in summary.read_text())
    beats = root / "beats"
    call(stub, "init", str(src), "--dir", str(beats))
    code, _, err = call(stub, "--dir", str(beats), "pace", "--beats", str(beats / "beats-typo.json"))
    (beats / "bad.json").write_text("{")
    code_bad, _, err_bad = call(stub, "--dir", str(beats), "pace", "--beats", str(beats / "bad.json"))
    (beats / "list.json").write_text("[]\n")
    code_list, _, err_list = call(stub, "--dir", str(beats), "pace", "--beats", str(beats / "list.json"))
    note("beats_rejected", code == 2 and code_bad == 2 and code_list == 2 and "beats" in err and "beats" in err_bad and "beats" in err_list, err + err_bad + err_list)
    fresh = root / "fresh"
    call(stub, "init", str(src), "--dir", str(fresh))
    turned_on = {name for name, rec in project_of(fresh)["stages"].items() if rec.get("enabled")}
    note("defaults", turned_on == {"cut", "pace", "look", "speed"}, str(sorted(turned_on)))
    code, _, err = call(stub, "--dir", str(fresh), "enable", "emotion")
    note("emotion_needs_name", code == 2 and "--emotion" in err, err)
    code, _, err = call(stub, "--dir", str(fresh), "enable", "emotion", "--emotion", "warm")
    data = project_of(fresh)
    note("enable_emotion", code == 0 and data["stages"]["emotion"]["enabled"] is True and data["emotion"] == "warm", err)
    code, _, err = call(stub, "--dir", str(fresh), "enable", "emotion", "--emotion", "bogus")
    note("emotion_name", code == 2 and "warm" in err and "calm" in err and "excited" in err and project_of(fresh).get("emotion") == "warm", err)
    code, _, err = call(stub, "--dir", str(fresh), "disable", "look")
    note("disable", code == 0 and project_of(fresh)["stages"]["look"]["enabled"] is False, err)
    saved = root / "saved"
    code, _, err = call(stub, "init", str(src), "--dir", str(saved))
    remembered = project_of(saved).get("skills") == str(stub.resolve())
    code, _, err = call(stub, "--dir", str(saved), "cut", skills_on=False)
    note("skills_saved", remembered and code == 0 and (saved / "01-cut.mp4").is_file(), err)
    fail = root / "failpace"
    call(stub, "init", str(src), "--dir", str(fail))
    data = project_of(fail); data["words"] = str(words); save_project(fail, data)
    call(stub, "--dir", str(fail), "cut")
    call(stub, "--dir", str(fail), "pace")
    pace_py = stub / "talking-head-edit/scripts/pace.py"
    pace_py.write_text("raise SystemExit(1)\n")
    code, _, err = call(stub, "--dir", str(fail), "pace")
    data = project_of(fail)
    note("failed_stage", code == 1 and data["stages"]["pace"]["output"] is None and data["stages"]["pace"]["verdict"] is None and data["stages"]["pace"].get("failure") == 1 and not (fail / "02-pace.mp4").exists() and not (fail / "02-pace.report.json").exists(), err)
    # Look sits between pace and speed. Turn it off so the empty stage is pace.
    call(stub, "--dir", str(fail), "disable", "look")
    code_gap, _, err_gap = call(stub, "--dir", str(fail), "speed")
    note("enabled_gap", code_gap == 2 and "pace is enabled but has no output" in err_gap and not (fail / "06-speed.mp4").exists(), err_gap)
    pace_py.write_text("raise SystemExit(0)\n")
    pipe = root / "pipe"
    call(stub, "init", str(src), "--dir", str(pipe))
    data = project_of(pipe); data["words"] = str(words); save_project(pipe, data)
    call(stub, "--dir", str(pipe), "cut"); call(stub, "--dir", str(pipe), "pace")
    look_py = stub / "talking-head-edit/scripts"
    jump_py = stub / "talking-head-jumpcut/scripts"
    call(stub, "--dir", str(pipe), "look"); call(stub, "--dir", str(pipe), "jumpcut")
    note("report_pace", "02-pace.report.json" in (look_py / "look.args").read_text() and "02-pace.report.json" in (jump_py / "jumpcut.args").read_text())
    call(stub, "--dir", str(pipe), "disable", "pace"); call(stub, "--dir", str(pipe), "look"); call(stub, "--dir", str(pipe), "jumpcut")
    look_args, jump_args = (look_py / "look.args").read_text(), (jump_py / "jumpcut.args").read_text()
    note("report_cut", "01-cut.report.json" in look_args and "02-pace.report.json" not in look_args and "01-cut.report.json" in jump_args and "02-pace.report.json" not in jump_args, look_args + jump_args)
    call(stub, "--dir", str(pipe), "enable", "pace")
    before = tally(look_py, "look.count")
    missing = pipe / "02-pace.report.json"
    missing.unlink()
    code, _, err = call(stub, "--dir", str(pipe), "look")
    note("report_missing", code == 2 and str(missing) in err and tally(look_py, "look.count") == before, err)
    call(stub, "--dir", str(pipe), "pace")
    before = tally(look_py, "look.count")
    report = json.loads(missing.read_text()); report["input_token"] = "stale"; missing.write_text(json.dumps(report) + "\n")
    code, _, err = call(stub, "--dir", str(pipe), "look")
    note("report_token", code == 2 and str(missing) in err and "does not match" in err and tally(look_py, "look.count") == before, err)
    retake = root / "retake"
    call(stub, "init", str(src), "--dir", str(retake))
    data = project_of(retake); data["words"] = str(words); save_project(retake, data)
    call(stub, "--dir", str(retake), "enable", "jumpcut"); call(stub, "--dir", str(retake), "disable", "look")
    call(stub, "--dir", str(retake), "cut"); call(stub, "--dir", str(retake), "pace")
    code, _, err = call(stub, "--dir", str(retake), "jumpcut")
    old_jump = sha(retake / "04-jumpcut.mp4")
    call(stub, "--dir", str(retake), "pace")
    new_pace = sha(retake / "02-pace.mp4")
    (retake / "not-json").write_text("not-json\n")
    code, _, err = call(stub, "--dir", str(retake), "jumpcut", "--emphasis", str(retake / "not-json"))
    data = project_of(retake)
    status_code, status_out, status_err = call(stub, "--dir", str(retake), "status")
    status = json.loads(status_out.strip().splitlines()[-1])
    speed_code, _, speed_err = call(stub, "--dir", str(retake), "speed", "--rate", "1.1")
    data = project_of(retake)
    speed_in = data["stages"]["speed"].get("input") or ""
    note("failed_jumpcut", code == 1 and data["stages"]["jumpcut"]["output"] is None and data["stages"]["jumpcut"]["verdict"] is None and data["stages"]["jumpcut"].get("failure") == 1 and not (retake / "04-jumpcut.mp4").exists() and not (retake / "04-jumpcut.verdict.json").exists() and status.get("stale") == [] and status_code == 0 and speed_code == 2 and "jumpcut is enabled but has no output" in speed_err and not (retake / "06-speed.mp4").exists() and new_pace != old_jump, err + status_err + speed_err)
    gfx = root / "gfx"
    call(stub, "init", str(src), "--dir", str(gfx))
    data = project_of(gfx); data["words"] = str(words); save_project(gfx, data)
    call(stub, "--dir", str(gfx), "cut"); call(stub, "--dir", str(gfx), "disable", "look")
    call(stub, "--dir", str(gfx), "disable", "pace"); call(stub, "--dir", str(gfx), "enable", "graphics")
    planted, verdict = gfx / "07-graphics.mp4", gfx / "07-graphics.verdict.json"
    shutil.copy(src, planted); verdict.write_text("{}\n")
    data = project_of(gfx)
    data["stages"]["graphics"]["output"] = str(planted)
    data["stages"]["graphics"]["verdict"] = str(verdict)
    save_project(gfx, data)
    code, _, err = call(stub, "--dir", str(gfx), "graphics")
    data = project_of(gfx)
    note("failed_graphics", code == 1 and data["stages"]["graphics"]["output"] is None and data["stages"]["graphics"]["verdict"] is None and data["stages"]["graphics"].get("failure") == 1 and not planted.exists() and not verdict.exists(), err)
    render = stub / "talking-head-graphics/scripts/render.sh"
    render.write_text("#!/bin/bash\nprintf '%s\\n' \"$@\" > \"$(dirname \"$0\")/render.args\"\n: > \"$2\"\n")
    code, _, err = call(stub, "--dir", str(gfx), "run", "--until", "graphics", "--rate", "0.90")
    args_path = stub / "talking-head-graphics/scripts/render.args"
    args = args_path.read_text().splitlines() if args_path.is_file() else []
    note("graphics_pace", code == 0 and not (gfx / "06-speed.mp4").exists() and "--pace" in args and args[args.index("--pace") + 1] == "0.9", err + "\n".join(args))
    emo = root / "emo"
    call(stub, "init", str(src), "--dir", str(emo))
    data = project_of(emo); data["words"] = str(words); save_project(emo, data)
    call(stub, "--dir", str(emo), "cut"); call(stub, "--dir", str(emo), "pace")
    call(stub, "--dir", str(emo), "disable", "look"); call(stub, "--dir", str(emo), "enable", "emotion", "--emotion", "warm")
    planted = emo / "05-emotion.mp4"
    shutil.copy(src, planted)
    (emo / "05-emotion-r1.json").write_text("{}\n")
    data = project_of(emo)
    data["stages"]["emotion"]["output"] = str(planted)
    data["stages"]["emotion"]["verdict"] = str(emo / "05-emotion-r1.json")
    save_project(emo, data)
    code, _, err = call(stub, "--dir", str(emo), "emotion", "--emotion", "warm")
    data = project_of(emo)
    energy_path = stub / "talking-head-emotion/scripts/energy.args"
    energy_args = energy_path.read_text().splitlines() if energy_path.is_file() else []
    note("failed_emotion", code == 1 and data["stages"]["emotion"]["output"] is None and data["stages"]["emotion"]["verdict"] is None and data["stages"]["emotion"].get("failure") == 1 and not planted.exists(), err)
    note("emotion_energy_args", len(energy_args) >= 4 and energy_args[0].endswith("02-pace.mp4") and energy_args[1].endswith("05-emotion.mp4") and energy_args[2:] == ["--emotion", "warm"] and "--json" not in energy_args, "\n".join(energy_args))
    code, _, err = call(stub, "--dir", str(emo), "emotion", "--rung", "2")
    lines_path = stub / "talking-head-emotion/scripts/lines.args"
    lines_args = lines_path.read_text().splitlines() if lines_path.is_file() else []
    note("emotion_lines_pace", code == 0 and len(lines_args) >= 3 and lines_args[0].endswith("02-pace.transcript.txt") and lines_args[1:] == ["--emotion", "warm"] and Path(lines_args[0]).is_file() and "--json" not in lines_args, err + "\n" + "\n".join(lines_args))
    call(stub, "--dir", str(emo), "disable", "pace")
    code, _, err = call(stub, "--dir", str(emo), "emotion", "--rung", "2")
    lines_args = lines_path.read_text().splitlines() if lines_path.is_file() else []
    note("emotion_lines_cut", code == 0 and len(lines_args) >= 3 and lines_args[0].endswith("01-cut.transcript.txt") and lines_args[1:] == ["--emotion", "warm"] and "02-pace" not in lines_args[0], err + "\n" + "\n".join(lines_args))
    qdir = root / "qaproj"
    call(stub, "init", str(src), "--dir", str(qdir))
    fake = qdir / "not-a-video.txt"; fake.write_text("nope\n")
    old, verd = qdir / "old-master.mp4", qdir / "08-qa.verdict.json"
    shutil.copy(src, old); verd.write_text('{"pass": true}\n')
    data = project_of(qdir)
    data["stages"]["cut"]["output"] = str(fake)
    data["stages"]["pace"]["enabled"] = False
    data["stages"]["look"]["enabled"] = False
    data["stages"]["speed"]["enabled"] = False
    data["stages"]["qa"]["output"] = str(old)
    data["stages"]["qa"]["verdict"] = str(verd)
    save_project(qdir, data)
    code, _, err = call(stub, "--dir", str(qdir), "qa")
    data = project_of(qdir)
    note("failed_qa", code != 0 and data["stages"]["qa"]["output"] is None and data["stages"]["qa"]["verdict"] is None and data["stages"]["qa"].get("failure") == code and not verd.exists() and old.exists(), err)
    md = Path(__file__).resolve().with_name("talking-head.md").read_text()
    block = md.split("```sh", 1)[1].split("```", 1)[0]
    commands = [line.strip() for line in block.splitlines() if line.strip() and not line.strip().startswith("#")]
    want = [
        'talking-head init "Name, Role.mov" --dir project --skills "$TALKING_HEAD_SKILLS"',
        "talking-head --dir project run --until look",
        "talking-head --dir project pace --beats project/beats.json",
        "talking-head --dir project run --until qa --accept-look",
    ]
    example = root / "example"
    clip = root / "Name, Role.mov"
    shutil.copy(src, clip)
    code, _, err = call(stub, "init", str(clip), "--dir", str(example))
    data = project_of(example); data["words"] = str(words); save_project(example, data)
    (example / "beats.json").write_text("{}\n")
    jumps = tally(jump_py, "jumpcut.count")
    code_look, _, err_look = call(stub, "--dir", str(example), "run", "--until", "look")
    code_pace, _, err_pace = call(stub, "--dir", str(example), "pace", "--beats", str(example / "beats.json"))
    code_qa, _, err_qa = call(stub, "--dir", str(example), "run", "--until", "qa", "--accept-look")
    data = project_of(example)
    note("example_runs", commands == want and "enable emotion --emotion" in md and "disable pace" in md and "only when pace is disabled" in md and code == 0 and code_look == 0 and code_pace == 0 and code_qa == 0 and (example / "06-speed.mp4").is_file() and data["stages"]["jumpcut"]["enabled"] is False and data["stages"]["emotion"]["enabled"] is False and data["stages"]["graphics"]["enabled"] is False and tally(jump_py, "jumpcut.count") == jumps, "\n".join((err, err_look, err_pace, err_qa, str(commands))))
    plain = root / "plain"
    call(stub, "init", str(src), "--dir", str(plain))
    call(stub, "--dir", str(plain), "disable", "cut")
    call(stub, "--dir", str(plain), "disable", "pace")
    call(stub, "--dir", str(plain), "disable", "look")
    code, _, err = call(stub, "--dir", str(plain), "speed", "--rate", "1.1")
    data = project_of(plain)
    note("source_fallback", code == 0 and data["stages"]["speed"]["input"] == str(src.resolve()), err)
    shifted = root / "shifted"
    call(stub, "init", str(src), "--dir", str(shifted))
    data = project_of(shifted); data["words"] = str(words); save_project(shifted, data)
    code, _, err = call(stub, "--dir", str(shifted), "run", "--until", "speed", "--rate", "1.1", env_extra={"PATH": pitch_shift_path(root / "shift-bin")})
    verdict_path = shifted / "06-speed.verdict.json"
    body = json.loads(verdict_path.read_text()) if verdict_path.is_file() else {}
    data = project_of(shifted)
    ratio = body.get("f0_ratio")
    note("measured_fail", code == 1 and body.get("pass") is False and isinstance(ratio, (int, float)) and abs(ratio - 1) > 0.08 and data["stages"]["speed"].get("failure") == 1, err + "\n" + json.dumps(body))
    (stub / "talking-head-emotion/scripts/energy.ok").write_text("1\n")
    code, _, err = call(stub, "--dir", str(emo), "emotion", "--rung", "1")
    src_d = dur(emo / "01-cut.mp4")
    code_s, _, err_s = call(stub, "--dir", str(emo), "speed")
    verdict_path = emo / "06-speed.verdict.json"
    body = json.loads(verdict_path.read_text()) if verdict_path.is_file() else {}
    speed_mp4 = emo / "06-speed.mp4"
    near = speed_mp4.is_file() and abs(dur(speed_mp4) - src_d) < 0.05
    note("emotion_rate", code == 0 and code_s == 0 and body.get("source") == "emotion" and body.get("rate") == 1 and near, f"{err}{err_s}{body}")
    code_x, _, err_x = call(stub, "--dir", str(emo), "speed", "--rate", "1.10")
    code_k, _, err_k = call(stub, "--dir", str(emo), "speed")
    body = json.loads(verdict_path.read_text()) if verdict_path.is_file() else {}
    note("explicit_rate", code_x == 0 and code_k == 0 and body.get("source") == "explicit" and abs(float(body.get("rate") or 0) - 1.1) < 1e-9 and project_of(emo).get("rate_source") == "explicit", err_x + err_k)
    code_b, _, err_b = call(stub, "--dir", str(emo), "speed", "--rate", "1.3")
    note("rate_range", code_b == 2 and "0.90" in err_b and "1.15" in err_b, err_b)
    box = root / "Take two, notes"; box.mkdir(); one, two = box / "take one.mp4", box / "take two.mp4"; shutil.copy(src, one); shutil.copy(src, two)
    proj = root / "rung-stale"; call(stub, "init", str(one), "--dir", str(proj))
    data = project_of(proj); data["words"] = str(words); save_project(proj, data)
    call(stub, "--dir", str(proj), "enable", "emotion", "--emotion", "warm"); call(stub, "--dir", str(proj), "run", "--until", "look"); call(stub, "--dir", str(proj), "emotion", "--rung", "1")
    data = project_of(proj); data["source"] = str(two.resolve()); save_project(proj, data)
    code_l, _, err_l = call(stub, "--dir", str(proj), "run", "--until", "look")
    code_r, _, err_r = call(stub, "--dir", str(proj), "emotion", "--rung", "2")
    recorded = project_of(proj)["stages"]["emotion"].get("output")
    code_u, out_u, _ = call(stub, "--dir", str(proj), "status"); status = json.loads(out_u.strip().splitlines()[-1])
    code_p, _, err_p = call(stub, "--dir", str(proj), "speed", "--rate", "1.1"); speed_in = project_of(proj)["stages"]["speed"].get("input") or ""
    note("stale_rung", code_l == 0 and code_r == 0 and recorded is None and (proj / "05-emotion.mp4").is_file() and status.get("stale") == [] and code_u == 0 and code_p == 0 and speed_in.endswith("02-pace.mp4") and "05-emotion.mp4" not in speed_in and ", " in data["source"], f"{err_l}{err_r}{err_p}{recorded}{speed_in}")
    return checks, root
def main():
    if not shutil.which("ffmpeg") or not shutil.which("ffprobe"): skip("no ffmpeg")
    checks, logic_root = logic_checks()
    if not all(checks.values()):
        print(json.dumps({"pass": False, "checks": checks}))
        print(f"kept {logic_root}", file=sys.stderr); return 1
    shutil.rmtree(logic_root, ignore_errors=True)
    if not shutil.which("say"):
        write_not_run("no say")
        print(json.dumps({"pass": True, "checks": checks, "speech": "not run"}))
        print(f"{sum(1 for v in checks.values() if v)} checks passed"); return 0
    skills = Path(os.environ.get("TALKING_HEAD_SKILLS", ""))
    tidy, pace = skills / "talking-head-edit/scripts/tidy.sh", skills / "talking-head-edit/scripts/pace.py"
    if not tidy.is_file() or not pace.is_file():
        print("talking-head e2e needs TALKING_HEAD_SKILLS with tidy.sh and pace.py", file=sys.stderr); return 1
    root = Path(tempfile.mkdtemp(prefix="talking-head-e2e-"))
    src = root / "My Takes" / "Name, Role.mov"; src.parent.mkdir(); cut0, cut1 = build_clip(src)
    project, before = root / "My Project", sha(src)
    (project).mkdir(); (project / "beats.json").write_text(json.dumps({"cut": [[cut0, cut1]]}) + "\n")
    code, out, err = call(skills, "init", str(src), "--dir", str(root / "bare"), skills_on=False)
    code, out, err = call(skills, "--dir", str(root / "bare"), "cut", skills_on=False)
    checks["no_skills"] = code == 2 and "TALKING_HEAD_SKILLS" in err
    code, out, err = call(skills, "init", str(src), "--dir", str(project))
    checks["init"] = code == 0
    code, out, err = call(skills, "--dir", str(project), "speed")
    checks["wrong_order"] = code == 2 and "look is enabled but has no output" in err
    code, out, err = call(skills, "--dir", str(project), "cut")
    data = json.loads((project / "project.json").read_text())
    checks["cut"] = code == 0 and (project / "01-cut.mp4").is_file()
    checks["words"] = bool(data.get("words")) and Path(data["words"]).is_file() and "segments" in Path(data["words"]).read_text()
    checks["source_untouched"] = sha(src) == before
    code, out, err = call(skills, "--dir", str(project), "pace", "--beats", str(project / "beats.json"))
    pace_mp4, report = project / "02-pace.mp4", project / "02-pace.report.json"
    if not pace_mp4.is_file():
        print(err, file=sys.stderr); print(f"kept {root}", file=sys.stderr); return 1
    src_words, out_words = words_of(src), words_of(pace_mp4)
    keep = json.loads(report.read_text()).get("keep") if report.is_file() else None
    checks["pace"] = code == 0 and bool(keep)
    checks["apple_once"] = src_words.count("apple") == 2 and out_words.count("apple") == 1
    checks["kept_lines"] = "opening" in out_words and "closing" in out_words
    jump = skills / "talking-head-jumpcut/scripts/jumpcut.py"
    call(skills, "--dir", str(project), "disable", "look")
    code, out, err = call(skills, "--dir", str(project), "jumpcut")
    checks["jumpcut"] = (code == 0 and (project / "04-jumpcut.mp4").is_file()) if jump.is_file() else (code == 2 and str(jump) in err)
    checks["jumpcut_report"] = "FileNotFoundError" not in err and "02-pace.report.json" not in err
    code, out, err = call(skills, "--dir", str(project), "speed", "--rate", "1.1")
    speed, verdict = project / "06-speed.mp4", json.loads((project / "06-speed.verdict.json").read_text())
    ratio = f0(speed) / f0(src)
    checks["speed"] = code == 0 and "atempo=1.1" in verdict["filter"] and "fps=30" not in verdict["filter"] and "pitch" not in verdict
    checks["frame_rate"] = rate(src).startswith("25") and rate(speed) == rate(pace_mp4)
    checks["pitch_kept"] = abs(ratio - 1) <= 0.08 and "f0_ratio" in verdict
    control = root / "control-pitch.mov"
    ff("-i", str(src), "-filter_complex", "[0:a]asetrate=48000*0.8,aresample=48000,atempo=1.25[a]", "-map", "0:v", "-map", "[a]", "-shortest", "-c:v", "libx264", "-crf", "18", "-c:a", "aac", str(control))
    checks["control_moves_pitch"] = abs(f0(control) / f0(src) - 1) > 0.08
    fake = []
    for path in project.glob("*.json"):
        if path.name in ("project.json", "beats.json", "beats.used.json"): continue
        body = json.loads(path.read_text())
        if isinstance(body, dict) and body.get("pass") is True and not any(key in body for key in MEASURED): fake.append(path.name)
    checks["no_fake_pass"] = fake == []
    regen = skills / "talking-head-emotion/scripts/regen.py"
    code, out, err = call(skills, "--dir", str(project), "emotion", "--emotion", "warm", "--rung", "3")
    checks["missing_script"] = code == 2 and "regen.py" in err and str(regen) in err
    guard_dir, guard_src = root / "guard", root / "guard" / "01-cut.mp4"
    guard_dir.mkdir(); shutil.copy(src, guard_src); guard_hash = sha(guard_src)
    call(skills, "init", str(guard_src), "--dir", str(guard_dir))
    code, out, err = call(skills, "--dir", str(guard_dir), "cut")
    checks["no_overwrite"] = code == 2 and "source" in err and sha(guard_src) == guard_hash
    data = json.loads((project / "project.json").read_text())
    speed_dur, speed_in = dur(speed), Path(data["stages"]["speed"]["input"])
    shutil.copy(src, speed_in)
    code, out, err = call(skills, "--dir", str(project), "status")
    status = json.loads(out.strip().splitlines()[-1])
    checks["stale"] = code == 1 and "speed" in status.get("stale", [])
    code, out, err = call(skills, "--dir", str(project), "speed", "--rate", "1.1")
    checks["reads_new"] = code == 0 and dur(speed) > speed_dur + 0.4
    data = json.loads((project / "project.json").read_text())
    for name in ("pace", "look", "jumpcut", "emotion"): data["stages"][name]["enabled"] = False
    (project / "project.json").write_text(json.dumps(data, indent=2) + "\n")
    code, out, err = call(skills, "--dir", str(project), "speed", "--rate", "1.1")
    data = json.loads((project / "project.json").read_text())
    checks["disabled_pace"] = code == 0 and data["stages"]["speed"]["input"].endswith("01-cut.mp4")
    names = " ".join(part.name for part in project.iterdir())
    checks["paths"] = "Name, Role.mov" in data["source"] and "My Project" in data["stages"]["speed"]["output"] and "Name, Role.mov" not in names
    face = skills / "talking-head-edit/scripts/fixtures/face-front.jpg"
    emo_root = root / "emotion-run"
    emo_root.mkdir()
    emo_src, emo_proj = emo_root / "face.mov", emo_root / "project"
    emotion_clip(emo_src, face)
    code_init, _, err_init = call(skills, "init", str(emo_src), "--dir", str(emo_proj))
    code_on, _, err_on = call(skills, "--dir", str(emo_proj), "enable", "emotion", "--emotion", "warm")
    code_run, _, err_run = call(skills, "--dir", str(emo_proj), "run", "--until", "emotion")
    pace_json, verdict_path = emo_proj / "05-emotion.pace.json", emo_proj / "05-emotion-r1.json"
    body = json.loads(verdict_path.read_text()) if verdict_path.is_file() else {}
    disk = json.loads(pace_json.read_text()) if pace_json.is_file() else {}
    checks["emotion_run"] = code_init == 0 and code_on == 0 and code_run == 0 and (emo_proj / "05-emotion.mp4").is_file() and pace_json.is_file() and body.get("recommended_rate") is not None and body.get("recommended_rate") == disk.get("recommended_rate") and str(body.get("pace", "")).endswith("05-emotion.pace.json")
    if not checks["emotion_run"]: print("\n".join((err_init, err_on, err_run))[-2000:], file=sys.stderr)
    code_sp, _, err_sp = call(skills, "--dir", str(emo_proj), "speed")
    sp_path, sp_mp4, emo_mp4 = emo_proj / "06-speed.verdict.json", emo_proj / "06-speed.mp4", emo_proj / "05-emotion.mp4"
    sp = json.loads(sp_path.read_text()) if sp_path.is_file() else {}
    same_len = sp_mp4.is_file() and emo_mp4.is_file() and abs(dur(sp_mp4) / dur(emo_mp4) - 1) < 0.05
    checks["emotion_speed"] = code_sp == 0 and sp.get("source") == "emotion" and sp.get("rate") == 1 and same_len
    if not checks["emotion_speed"]: print(err_sp[-1500:], sp, file=sys.stderr)
    code_lines, _, err_lines = call(skills, "--dir", str(emo_proj), "emotion", "--emotion", "warm", "--rung", "2")
    lines_path = emo_proj / "05-emotion-r2.json"
    lines_body = json.loads(lines_path.read_text()) if lines_path.is_file() else {}
    transcript = lines_body.get("transcript") or ""
    checks["emotion_lines"] = code_lines == 0 and transcript.endswith("02-pace.transcript.txt") and Path(transcript).is_file()
    if not checks["emotion_lines"]: print(err_lines[-2000:], file=sys.stderr)
    verdict_out = {"pass": all(checks.values()), "checks": checks, "apples": [src_words.count("apple"), out_words.count("apple")], "f0_ratio": round(ratio, 3), "cut": [cut0, cut1], "frame_rate": rate(speed)}
    print(json.dumps(verdict_out))
    passed = sum(1 for value in checks.values() if value)
    print(f"{passed} checks passed" if passed == len(checks) else f"{passed} of {len(checks)} checks passed")
    if verdict_out["pass"]: shutil.rmtree(root, ignore_errors=True); return 0
    print(f"kept {root}", file=sys.stderr); return 1
if __name__ == "__main__":
    sys.exit(main())
