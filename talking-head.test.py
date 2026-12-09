#!/usr/bin/env python3
"""E2E for talking-head. Failure modes first:

1. Wrong order. speed before cut exits 2 and the message says wrong order.
2. Stale output. Replacing the cut file after speed makes status say stale.
   The next speed reads the new file, so the duration grows.
3. Overwrite. When the cut path is the source, exit 2 and the bytes stay.
4. Spaces and commas. "Name, Role.mov" passes init, cut, speed, and status.
5. Missing script. jumpcut and run --until pace name the missing path.
6. Pitch. atempo keeps F0 within 8%. A control asetrate shift must move F0
   by more than 8%, or this test exits 1.
7. project.json. After cut and speed, both outputs are recorded.
Needs ffmpeg and say. Prints SKIP and exits 0 when either is missing.
"""
import hashlib, json, os, shutil, struct, subprocess, sys, tempfile
from pathlib import Path

TOOL = Path(__file__).resolve().with_name("talking-head")
WHISPER = "/opt/models/ggml-small.en.bin"
TIDY = """#!/bin/bash
set -euo pipefail
in=$1; out=$2
python3 -c 'import os,sys; sys.exit(0 if os.path.realpath(sys.argv[1])!=os.path.realpath(sys.argv[2]) else 2)' "$in" "$out" || { echo "refusing to overwrite the source" >&2; exit 2; }
mkdir -p "$(dirname "$out")"
ffmpeg -hide_banner -loglevel error -y -i "$in" -filter_complex "[0:a]silenceremove=start_periods=1:start_duration=0.05:start_threshold=-40dB:stop_periods=-1:stop_duration=0.6:stop_threshold=-40dB,loudnorm=I=-16:TP=-1.5:LRA=11[a]" -map 0:v -map "[a]" -shortest -c:v libx264 -crf 18 -pix_fmt yuv420p -c:a aac "$out"
python3 -c 'import json,os,sys; json.dump({"stage":"cut","pass":True,"whisper_cpp_model":os.environ.get("WHISPER_CPP_MODEL")}, open(sys.argv[1],"w"))' "${out%.*}.report.json"
"""

def skip(reason):
    print(f"SKIP talking-head e2e: {reason}")
    print(json.dumps({"pass": True, "skip": reason}))
    sys.exit(0)

def ff(*args):
    got = subprocess.run(["ffmpeg", "-y", "-hide_banner", "-loglevel", "error", *args], capture_output=True, text=True)
    if got.returncode != 0:
        sys.stderr.write(got.stderr)
        raise SystemExit("ffmpeg failed")

def dur(path):
    got = subprocess.run(["ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", str(path)], capture_output=True, text=True, check=True)
    return float(got.stdout.strip())

def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()

def f0(path):
    raw = subprocess.check_output(["ffmpeg", "-v", "error", "-i", str(path), "-ac", "1", "-ar", "8000", "-f", "f32le", "-"])
    count = len(raw) // 4
    samples = struct.unpack("<" + str(count) + "f", raw[: count * 4])
    found = []
    for start in range(0, count - 800, 400):
        window = samples[start : start + 800]
        if sum(value * value for value in window) / 800 < 0.0004:
            continue
        mean = sum(window) / 800
        window = [value - mean for value in window]
        lag = max(range(20, 140), key=lambda item: sum(window[index] * window[index + item] for index in range(0, 800 - item, 2)))
        found.append(8000 / lag)
    if len(found) < 5:
        raise SystemExit(f"not enough voiced frames in {path}")
    found.sort()
    return found[len(found) // 2]

def call(skills, *args):
    env = os.environ.copy()
    env["TALKING_HEAD_SKILLS"] = str(skills)
    env["WHISPER_CPP_MODEL"] = WHISPER
    got = subprocess.run([sys.executable, str(TOOL), *args], env=env, capture_output=True, text=True)
    return got.returncode, got.stdout, got.stderr

def build_clip(dest):
    work = dest.parent / "_build"
    work.mkdir()
    subprocess.check_call(["say", "-o", str(work / "a.aiff"), "This is the first sentence about the work."])
    subprocess.check_call(["say", "-o", str(work / "b.aiff"), "This is the second sentence about the work."])
    ff("-i", str(work / "a.aiff"), "-i", str(work / "b.aiff"), "-filter_complex",
       "[0:a]aresample=48000[a];[1:a]aresample=48000[b];aevalsrc=0:d=1.6:s=48000[g];[a][g][b]concat=n=3:v=0:a=1[c];"
       "anoisesrc=color=white:amplitude=0.02:sample_rate=48000:d=30,volume=-46dB[n];"
       "[c][n]amix=inputs=2:duration=first:dropout_transition=0:normalize=0[out]",
       "-map", "[out]", str(work / "voice.wav"))
    seconds = dur(work / "voice.wav")
    ff("-f", "lavfi", "-i", f"color=c=black:s=640x360:r=30:d={seconds:.3f}", "-i", str(work / "voice.wav"),
       "-shortest", "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac", str(dest))

def main():
    if not shutil.which("ffmpeg") or not shutil.which("ffprobe"):
        skip("no ffmpeg")
    if not shutil.which("say"):
        skip("no say")
    root = Path(tempfile.mkdtemp(prefix="talking-head-e2e-"))
    skills = root / "skills"
    tidy = skills / "talking-head-edit" / "scripts" / "tidy.sh"
    tidy.parent.mkdir(parents=True)
    tidy.write_text(TIDY)
    tidy.chmod(0o755)
    src = root / "My Takes" / "Name, Role.mov"
    src.parent.mkdir()
    build_clip(src)
    before, source_f0, project = sha(src), f0(src), root / "My Project"
    checks = {}
    code, out, err = call(skills, "init", str(src), "--dir", str(project))
    checks["init"] = code == 0 and (project / "project.json").is_file()
    code, out, err = call(skills, "--dir", str(project), "speed")
    checks["wrong_order"] = code == 2 and "wrong order" in err
    code, out, err = call(skills, "--dir", str(project), "cut")
    report = json.loads((project / "01-cut.report.json").read_text())
    cut_dur = dur(project / "01-cut.mp4")
    data = json.loads((project / "project.json").read_text())
    checks["cut"] = code == 0 and cut_dur < dur(src) - 0.4 and report.get("whisper_cpp_model") == WHISPER
    checks["source_untouched"] = sha(src) == before
    checks["json_after_cut"] = Path(data["stages"]["cut"]["output"]).resolve() == (project / "01-cut.mp4").resolve()
    code, out, err = call(skills, "--dir", str(project), "speed", "--rate", "1.1")
    speed_path = project / "04-speed.mp4"
    verdict = json.loads((project / "04-speed.verdict.json").read_text())
    speed_dur, ratio = dur(speed_path), f0(speed_path) / source_f0
    checks["speed"] = code == 0 and "atempo=1.1" in verdict["filter"] and "asetrate" not in verdict["filter"]
    checks["pitch_kept"] = abs(ratio - 1) <= 0.08
    checks["shorter"] = speed_dur < cut_dur - 0.05
    control = root / "control-pitch.mov"
    ff("-i", str(src), "-filter_complex", "[0:a]asetrate=48000*0.8,aresample=48000,atempo=1.25[a]",
       "-map", "0:v", "-map", "[a]", "-shortest", "-c:v", "libx264", "-crf", "18", "-c:a", "aac", str(control))
    control_ratio = f0(control) / source_f0
    checks["control_moves_pitch"] = abs(control_ratio - 1) > 0.08
    code, out, err = call(skills, "--dir", str(project), "jumpcut")
    missing = str(skills / "talking-head-jumpcut" / "scripts" / "jumpcut.py")
    checks["missing_jumpcut"] = code == 2 and missing in err
    code, out, err = call(skills, "--dir", str(project), "run", "--until", "pace")
    checks["missing_pace"] = code == 2 and "pace.py" in err
    guard_dir, guard_src = root / "guard", root / "guard" / "01-cut.mp4"
    guard_dir.mkdir()
    shutil.copy(src, guard_src)
    guard_hash = sha(guard_src)
    call(skills, "init", str(guard_src), "--dir", str(guard_dir))
    code, out, err = call(skills, "--dir", str(guard_dir), "cut")
    checks["no_overwrite"] = code == 2 and "source" in err and sha(guard_src) == guard_hash
    shutil.copy(src, project / "01-cut.mp4")
    code, out, err = call(skills, "--dir", str(project), "status")
    status = json.loads(out.strip().splitlines()[-1])
    checks["stale"] = code == 1 and status.get("stale") == ["speed"]
    code, out, err = call(skills, "--dir", str(project), "speed", "--rate", "1.1")
    checks["reads_new_cut"] = code == 0 and dur(speed_path) > speed_dur + 0.6
    data = json.loads((project / "project.json").read_text())
    names = " ".join(part.name for part in project.iterdir())
    checks["json_after_speed"] = Path(data["stages"]["speed"]["output"]).is_file() and Path(data["stages"]["cut"]["output"]).is_file()
    checks["paths"] = "Name, Role.mov" in data["source"] and "My Takes" in data["source"] and "My Project" in data["stages"]["speed"]["output"] and "Name, Role.mov" not in names
    verdict_out = {"pass": all(checks.values()), "checks": checks, "f0_ratio": round(ratio, 3), "control_f0_ratio": round(control_ratio, 3), "cut_s": round(cut_dur, 3), "speed_s": round(speed_dur, 3), "source_s": round(dur(src), 3)}
    print(json.dumps(verdict_out))
    if verdict_out["pass"]:
        shutil.rmtree(root, ignore_errors=True)
        return 0
    print(f"kept {root}", file=sys.stderr)
    return 1

if __name__ == "__main__":
    sys.exit(main())
