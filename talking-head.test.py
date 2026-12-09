#!/usr/bin/env python3
"""E2E for talking-head. Failure modes first:

1. No skills path. No TALKING_HEAD_SKILLS and no --skills: exit 2.
2. Wrong order. speed before cut exits 2 and says wrong order.
3. Retake once. beats.json "cut" drops the second apple. The output has one.
   The source still has two, so a counter that always says one cannot pass.
4. Pace report. jumpcut gets 02-pace.report.json. Missing jumpcut.py exits 2 and names the path.
5. No fake pass. pass true only beside a measured field. Missing report is not checked.
6. Frame rate. A 25 fps source stays 25 fps. The filter is not fps=30.
7. Pitch. Measured F0 stays within 8%. Control asetrate must move F0 more than 8%.
8. Words. cut writes words.json. Disabled pace: speed reads 01-cut.mp4.
9. Stale, overwrite, and a comma in the path.
Needs ffmpeg, say, and TALKING_HEAD_SKILLS with tidy.sh and pace.py.
No ffmpeg or no say: print SKIP and exit 0.
"""
import hashlib, importlib.machinery, importlib.util, json, os, re, shutil, subprocess, sys, tempfile
from pathlib import Path
TOOL = Path(__file__).resolve().with_name("talking-head")
_loader = importlib.machinery.SourceFileLoader("thcli", str(TOOL))
_spec = importlib.util.spec_from_loader("thcli", _loader)
CLI = importlib.util.module_from_spec(_spec); _spec.loader.exec_module(CLI)
MEASURED = ("keep", "checks", "f0_ratio", "f0_before", "loudness_lufs", "samples", "flags", "planned_s")
def skip(reason):
    print(f"SKIP talking-head e2e: {reason}")
    print(json.dumps({"pass": True, "skip": reason})); sys.exit(0)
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
def call(skills, *args, skills_on=True):
    env = os.environ.copy(); env["WHISPER_MODEL"] = "base.en"
    cmd = [sys.executable, str(TOOL)]
    if skills_on:
        env["TALKING_HEAD_SKILLS"] = str(skills); cmd.extend(["--skills", str(skills)])
    else:
        env.pop("TALKING_HEAD_SKILLS", None)
    got = subprocess.run([*cmd, *args], env=env, capture_output=True, text=True)
    return got.returncode, got.stdout, got.stderr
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
def main():
    if not shutil.which("ffmpeg") or not shutil.which("ffprobe"): skip("no ffmpeg")
    if not shutil.which("say"): skip("no say")
    skills = Path(os.environ.get("TALKING_HEAD_SKILLS", ""))
    tidy, pace = skills / "talking-head-edit/scripts/tidy.sh", skills / "talking-head-edit/scripts/pace.py"
    if not tidy.is_file() or not pace.is_file():
        print("talking-head e2e needs TALKING_HEAD_SKILLS with tidy.sh and pace.py", file=sys.stderr); return 1
    root = Path(tempfile.mkdtemp(prefix="talking-head-e2e-"))
    src = root / "My Takes" / "Name, Role.mov"; src.parent.mkdir(); cut0, cut1 = build_clip(src)
    project, before = root / "My Project", sha(src)
    (project).mkdir(); (project / "beats.json").write_text(json.dumps({"cut": [[cut0, cut1]]}) + "\n")
    checks = {}
    code, out, err = call(skills, "init", str(src), "--dir", str(root / "bare"), skills_on=False)
    code, out, err = call(skills, "--dir", str(root / "bare"), "cut", skills_on=False)
    checks["no_skills"] = code == 2 and "TALKING_HEAD_SKILLS" in err
    code, out, err = call(skills, "init", str(src), "--dir", str(project))
    checks["init"] = code == 0
    code, out, err = call(skills, "--dir", str(project), "speed")
    checks["wrong_order"] = code == 2 and "wrong order" in err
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
    code, out, err = call(skills, "--dir", str(project), "emotion", "--emotion", "warm")
    checks["missing_script"] = code == 2 and "energy.py" in err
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
    verdict_out = {"pass": all(checks.values()), "checks": checks, "apples": [src_words.count("apple"), out_words.count("apple")], "f0_ratio": round(ratio, 3), "cut": [cut0, cut1], "frame_rate": rate(speed)}
    print(json.dumps(verdict_out))
    if verdict_out["pass"]: shutil.rmtree(root, ignore_errors=True); return 0
    print(f"kept {root}", file=sys.stderr); return 1
if __name__ == "__main__":
    sys.exit(main())
