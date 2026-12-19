#!/usr/bin/env python3
"""Shrink the meeting library's audio (docs/STORAGE_RESEARCH.md, sections 6-7).

Per folder: encode next to the original, verify, then swap by rename. The
original moves to "Compaction backup/<date>/<folder>/<file>" and an entry is
appended to that day's manifest.json. Nothing is ever hard-deleted.

Kinds of work:
  audio      audio.m4a above 64 kbps  -> mono HE-AAC v1 32 kbps 48 kHz (afconvert)
  webm       audio.webm               -> ffmpeg decode to WAV, afconvert to audio.m4a,
                                         transcript.json audio_file updated
  duplicate  imported system.m4a      -> moved to the backup, engine.tracks.system
                                         set to "audio.m4a"
  video      audio.mp4 (H.264)        -> HEVC hvc1 <=1080p 5 fps + HE-AAC 32 (ffmpeg/VideoToolbox)

Usage:
  compact_library.py --dry-run
  compact_library.py --only "<folder>" "<folder>" --jobs 3
  compact_library.py --jobs 6                      (audio, webm, duplicate)
  compact_library.py --kinds video                 (do these last)
  compact_library.py --audit
  compact_library.py --undo "<manifest.json>" [--only <folder> ...]

Run under `nice -n 10`. Stdlib Python plus afconvert/afinfo; ffmpeg/ffprobe
only for WebM decoding and video.
"""
import argparse
import array
import datetime as dt
import hashlib
import json
import math
import os
import re
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import traceback
import wave
from concurrent.futures import ThreadPoolExecutor, as_completed

HOME = os.path.expanduser("~")
LIBRARY = os.path.expanduser(os.environ.get("VOICEINK_MEETINGS_LIBRARY", os.path.join(HOME, "Documents/VoiceInk Meetings")))
APP_SUPPORT = os.path.join(HOME, "Library/Application Support/VoiceInk Meetings")
BACKUP_ROOT = os.path.join(APP_SUPPORT, "Compaction backup")
RECORDING_LOCK = os.path.join(APP_SUPPORT, "recording.lock")
APP_COMPACTION_LOCK = os.path.join(APP_SUPPORT, "compaction.lock")  # the app's Compactor honours it
MIGRATION_LOCK = os.path.join(BACKUP_ROOT, "MIGRATION_IN_PROGRESS")
TODAY = dt.date.today().isoformat()
DAY = os.path.join(BACKUP_ROOT, TODAY)
MANIFEST = os.path.join(DAY, "manifest.json")
WORK = os.path.join(DAY, ".work")          # hidden: the app's manifest scan skips it
LEFTOVERS = os.path.join(DAY, ".leftovers")

MAX_KBPS = 64           # audio at or below this is left alone
MIN_AGE_S = 3600        # skip folders with anything changed more recently
DURATION_TOL_S = 0.1
CORR_MIN = 0.9
ENV_WINDOW_S = 10.0
ENV_FRAME_S = 0.05
ENV_RATE = 16000
COMPACT_NAME = "audio.compact.m4a"
VIDEO_COMPACT_NAME = "audio.compact.mp4"

AFCONVERT_ENCODE = ["-f", "m4af", "-d", "aach", "-b", "32000", "-c", "1"]

swap_lock = threading.Lock()
log_lock = threading.Lock()
LOG_PATH = None


# ---------------------------------------------------------------- utilities

def now_iso():
    return dt.datetime.now().astimezone().isoformat(timespec="seconds")


def log(msg):
    line = "%s %s" % (dt.datetime.now().strftime("%H:%M:%S"), msg)
    with log_lock:
        print(line, flush=True)
        if LOG_PATH:
            with open(LOG_PATH, "a") as f:
                f.write(line + "\n")


class VerifyError(Exception):
    pass


def run(cmd, timeout=None):
    p = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
                       timeout=timeout, stdin=subprocess.DEVNULL)
    if p.returncode != 0:
        raise VerifyError("%s failed (%d): %s" % (os.path.basename(cmd[0]), p.returncode,
                                                  (p.stderr or p.stdout).strip()[-400:]))
    return p.stdout + p.stderr


def afinfo(path):
    out = run(["afinfo", path])
    info = {"raw": out}
    m = re.search(r"estimated duration:\s*([\d.]+)", out)
    info["duration"] = float(m.group(1)) if m else None
    m = re.search(r"bit rate:\s*(\d+)", out)
    info["bitrate"] = int(m.group(1)) if m else None
    info["formats"] = re.findall(r"\[\s*\d+\] format:\s*(.+)", out)
    m = re.search(r"Data format:\s*(.+)", out)
    info["data_format"] = m.group(1).strip() if m else ""
    return info


def ffprobe(path):
    out = run(["ffprobe", "-v", "error", "-show_entries",
               "format=duration:stream=index,codec_type,codec_name,codec_tag_string,profile,width,height,"
               "avg_frame_rate,r_frame_rate,duration,channels,sample_rate",
               "-of", "json", path])
    return json.loads(out[out.index("{"):])


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(4 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def load_json(folder):
    try:
        with open(os.path.join(folder, "transcript.json")) as f:
            return json.load(f)
    except Exception:
        return None


def newest_change(folder):
    t = os.stat(folder).st_mtime
    for name in os.listdir(folder):
        try:
            t = max(t, os.lstat(os.path.join(folder, name)).st_mtime)
        except FileNotFoundError:
            pass
    return t


def pid_alive(pid):
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True


def read_pid(path):
    try:
        return int(open(path).read().strip())
    except Exception:
        return None


def wait_for_recording_lock():
    """recording.lock exists -> a live recording may be under way: pause until it's gone."""
    announced = False
    while os.path.exists(RECORDING_LOCK):
        if not announced:
            log("PAUSED: %s exists (pid %s). Waiting for it to go away." % (RECORDING_LOCK, read_pid(RECORDING_LOCK)))
            announced = True
        time.sleep(15)
    if announced:
        log("RESUMED: recording.lock is gone.")


def atomic_write_text(path, text):
    d = os.path.dirname(path)
    fd, tmp = tempfile.mkstemp(prefix=".tmp-", dir=d)
    try:
        os.chmod(tmp, (os.stat(path).st_mode & 0o7777) if os.path.exists(path) else 0o644)
        with os.fdopen(fd, "w") as f:
            f.write(text)
            f.flush()
            os.fsync(f.fileno())
        os.replace(tmp, path)
    except BaseException:
        if os.path.exists(tmp):
            os.unlink(tmp)   # our own temp file, never user data
        raise


def stash(path, why):
    """Move one of our own leftovers out of the way (never delete)."""
    os.makedirs(LEFTOVERS, exist_ok=True)
    dest = os.path.join(LEFTOVERS, "%s %s %s" % (dt.datetime.now().strftime("%H%M%S"),
                                                 os.path.basename(os.path.dirname(path)), os.path.basename(path)))
    os.rename(path, dest)
    log("  stashed %s (%s) -> %s" % (path, why, dest))


# ------------------------------------------------------------- verification

def decode_wav(src, dest, rate=ENV_RATE):
    """Full decode to 16-bit mono WAV with afconvert (fails on any decode error)."""
    run(["afconvert", "-f", "WAVE", "-d", "LEI16@%d" % rate, "-c", "1", src, dest])
    with wave.open(dest) as w:
        return w.getnframes() / float(w.getframerate())


def envelope(wav_path, start_s, length_s):
    with wave.open(wav_path) as w:
        rate = w.getframerate()
        assert w.getsampwidth() == 2 and w.getnchannels() == 1
        n = w.getnframes()
        a = max(0, int(start_s * rate))
        b = min(n, a + int(length_s * rate))
        w.setpos(a)
        samples = array.array("h")
        samples.frombytes(w.readframes(b - a))
    if sys.byteorder != "little":
        samples.byteswap()
    step = max(1, int(ENV_FRAME_S * rate))
    env = []
    for i in range(0, len(samples) - step + 1, step):
        seg = samples[i:i + step]
        env.append(math.sqrt(sum(x * x for x in seg) / len(seg)) / 32768.0)
    return env


def pearson(x, y):
    n = min(len(x), len(y))
    x, y = x[:n], y[:n]
    if n < 3:
        return None
    mx, my = sum(x) / n, sum(y) / n
    sxy = sum((a - mx) * (b - my) for a, b in zip(x, y))
    sxx = sum((a - mx) ** 2 for a in x)
    syy = sum((b - my) ** 2 for b in y)
    if sxx <= 0 or syy <= 0:
        return None
    return sxy / math.sqrt(sxx * syy)


def envelope_check(ref_wav, cand_wav, duration):
    """10-second RMS envelopes at 10/50/90% must correlate above 0.9."""
    corrs = []
    for p in (0.10, 0.50, 0.90):
        length = min(ENV_WINDOW_S, duration)
        start = min(max(0.0, p * duration - length / 2), max(0.0, duration - length))
        e1 = envelope(ref_wav, start, length)
        e2 = envelope(cand_wav, start, length)
        r = pearson(e1, e2)
        if r is None:
            # Constant envelope (digital silence): both must be silent.
            if max(e1 or [0]) < 1e-4 and max(e2 or [0]) < 1e-3:
                corrs.append(1.0)
                continue
            raise VerifyError("envelope at %d%% is flat on one side only" % int(p * 100))
        if r <= CORR_MIN:
            raise VerifyError("envelope at %d%% correlates %.3f (need > %.1f)" % (int(p * 100), r, CORR_MIN))
        corrs.append(round(r, 4))
    return corrs


def verify_audio(ref_path, ref_duration, cand_path, work, ref_is_wav=False):
    """The four checks of the spec. Returns (new_duration, correlations)."""
    info = afinfo(cand_path)
    fmt_ok = any(re.search(r"\b1 ch,\s+48000 Hz, aach\b", f) for f in info["formats"])
    if not fmt_ok:
        raise VerifyError("unexpected format: %s / %s" % (info["data_format"], info["formats"]))
    if info["duration"] is None or abs(info["duration"] - ref_duration) > DURATION_TOL_S:
        raise VerifyError("duration %.3f vs original %.3f" % (info["duration"] or -1, ref_duration))
    cand_wav = os.path.join(work, "cand.wav")
    dec = decode_wav(cand_path, cand_wav)
    if abs(dec - info["duration"]) > 0.25:
        raise VerifyError("full decode gave %.3f s, header says %.3f s" % (dec, info["duration"]))
    ref_wav = os.path.join(work, "ref.wav")
    decode_wav(ref_path, ref_wav)
    corrs = envelope_check(ref_wav, cand_wav, min(ref_duration, dec))
    return info["duration"], corrs


# ---------------------------------------------------------------- manifest

def read_manifest(path=MANIFEST):
    if not os.path.exists(path):
        return []
    with open(path) as f:
        data = json.load(f)       # raises on a damaged manifest: we never overwrite one we can't read
    if not isinstance(data, list):
        raise RuntimeError("%s is not a JSON array; refusing to touch it" % path)
    return data


def append_manifest(entry):
    entries = read_manifest()
    entries.append(entry)
    atomic_write_text(MANIFEST, json.dumps(entries, indent=2, sort_keys=True, ensure_ascii=False) + "\n")


def make_entry(kind, folder, data, file, backup_path, old_bytes, new_bytes, old_sha, old_dur, new_dur,
               new_file=None, new_sha=None, corrs=None, old_audio_file=None, new_audio_file=None):
    at = now_iso()
    return {
        # The schema the migration brief asked for:
        "folder": folder, "file": file, "backup_path": backup_path,
        "old_bytes": old_bytes, "new_bytes": new_bytes, "old_sha256": old_sha,
        "old_duration": old_dur, "new_duration": new_dur, "migrated_at": at,
        # Plus the keys the app's Compactor.Entry decodes (snake_case), so its
        # Audit / Undo / "Empty backup" read these entries too:
        "kind": kind, "meeting_id": (data or {}).get("id") or "", "new_file": new_file,
        "new_sha256": new_sha, "old_duration_s": old_dur, "new_duration_s": new_dur,
        "correlations": corrs, "old_audio_file": old_audio_file, "new_audio_file": new_audio_file,
        "at": at,
    }


def backup_dir_for(folder, filename):
    name = os.path.basename(folder)
    d = os.path.join(DAY, name)
    n = 2
    while os.path.exists(os.path.join(d, filename)):
        d = os.path.join(DAY, "%s (%d)" % (name, n))
        n += 1
    os.makedirs(d, exist_ok=True)
    return d


def backup_json_copy(folder):
    """Copy (not move) transcript.json into the backup before we edit it."""
    src = os.path.join(folder, "transcript.json")
    d = os.path.join(DAY, os.path.basename(folder))
    os.makedirs(d, exist_ok=True)
    dest = os.path.join(d, "transcript.json")
    n = 2
    while os.path.exists(dest):
        dest = os.path.join(d, "transcript (%d).json" % n)
        n += 1
    shutil.copy2(src, dest)
    return dest


def edit_json_value(folder, pattern, replacement, check):
    """Minimal textual edit of transcript.json (keeps the writer's formatting),
    then proves the parsed result differs only as intended. Atomic write."""
    path = os.path.join(folder, "transcript.json")
    text = open(path, encoding="utf-8").read()
    before = json.loads(text)
    new_text, n = re.subn(pattern, replacement, text)
    if n != 1:
        raise VerifyError("transcript.json: expected exactly one match for %s, found %d" % (pattern, n))
    after = json.loads(new_text)
    check(before, after)
    atomic_write_text(path, new_text)


def set_audio_file(folder, old, new):
    def check(b, a):
        b2 = dict(b)
        b2["audio_file"] = new
        if a != b2 or b.get("audio_file") != old:
            raise VerifyError("transcript.json edit changed more than audio_file")
    edit_json_value(folder, r'("audio_file"\s*:\s*)"%s"' % re.escape(old), r'\1"%s"' % new, check)


def set_system_track(folder, old, new):
    def check(b, a):
        b2 = json.loads(json.dumps(b))
        b2["engine"]["tracks"]["system"] = new
        if a != b2 or b["engine"]["tracks"].get("system") != old:
            raise VerifyError("transcript.json edit changed more than engine.tracks.system")
    edit_json_value(folder, r'("system"\s*:\s*)"%s"' % re.escape(old), r'\1"%s"' % new, check)


# ----------------------------------------------------------------- planning

def plan(only=None, kinds=("audio", "webm", "duplicate"), min_age=MIN_AGE_S):
    tasks, skipped, noaudio = [], [], []
    names = sorted(os.listdir(LIBRARY))
    if only:
        want = set(only)
        missing = want - set(names)
        if missing:
            raise SystemExit("not in the library: %s" % ", ".join(sorted(missing)))
        names = [n for n in names if n in want]
    now = time.time()
    for name in names:
        folder = os.path.join(LIBRARY, name)
        if not os.path.isdir(folder):
            continue
        data = load_json(folder)
        if data is None:
            skipped.append((name, "no readable transcript.json"))
            continue
        if os.path.exists(os.path.join(folder, "recording.lock")):
            skipped.append((name, "recording.lock in folder"))
            continue
        if data.get("status") != "done":
            skipped.append((name, "status is %r" % data.get("status")))
            continue
        if now - newest_change(folder) < min_age:
            skipped.append((name, "changed in the last hour"))
            continue
        if os.path.exists(os.path.join(folder, COMPACT_NAME)) or os.path.exists(os.path.join(folder, VIDEO_COMPACT_NAME)):
            skipped.append((name, "has a leftover audio.compact.* (look first)"))
            continue
        jobs = []
        af = data.get("audio_file") or ""
        tracks = ((data.get("engine") or {}).get("tracks") or {})
        if ("duplicate" in kinds and data.get("app") == "VoiceInk Meetings"
                and isinstance(tracks.get("imported_from"), str) and tracks.get("system") == "system.m4a"
                and os.path.isfile(os.path.join(folder, "system.m4a"))
                and os.path.isfile(os.path.join(folder, "audio.m4a"))):
            jobs.append(("duplicate", "system.m4a"))
        if not af:
            if not jobs:
                noaudio.append((name, "no audio_file (transcript only)"))
        elif not os.path.isfile(os.path.join(folder, af)):
            noaudio.append((name, "%s named but missing (before migration)" % af))
        elif af == "audio.m4a":
            if "audio" in kinds:
                info = afinfo(os.path.join(folder, af))
                kbps = (info["bitrate"] or 0) / 1000.0
                if kbps <= MAX_KBPS:
                    skipped.append((name, "already %.0f kbps" % kbps))
                else:
                    jobs.append(("audio", af))
        elif af == "audio.webm":
            if "webm" in kinds:
                if os.path.exists(os.path.join(folder, "audio.m4a")):
                    skipped.append((name, "audio.webm but audio.m4a already exists"))
                else:
                    jobs.append(("webm", af))
        elif af == "audio.mp4":
            if "video" in kinds:
                jobs.append(("video", af))
        else:
            skipped.append((name, "unexpected audio_file %r" % af))
        if jobs:
            tasks.append((folder, data, jobs))
    return tasks, skipped, noaudio


def duration_of(path):
    if path.endswith(".webm"):
        try:
            return float(ffprobe(path)["format"].get("duration") or 0)
        except Exception:
            return 0.0
    return afinfo(path)["duration"] or 0.0


def dry_run(tasks, skipped, noaudio):
    per = {}
    for folder, data, jobs in tasks:
        for kind, f in jobs:
            p = os.path.join(folder, f)
            size = os.path.getsize(p)
            dur = duration_of(p) or float(data.get("duration_s") or 0)
            proj = {"audio": 15.0e6, "webm": 15.0e6, "video": 96e6, "duplicate": 0}[kind] * dur / 3600
            c = per.setdefault(kind, [0, 0, 0.0, 0.0])
            c[0] += 1; c[1] += size; c[2] += proj; c[3] += dur
    tb = tp = 0
    print("\n%-10s %6s %8s %10s %10s" % ("kind", "files", "hours", "now GB", "after GB"))
    for k, (n, b, p, d) in sorted(per.items()):
        print("%-10s %6d %8.1f %10.2f %10.2f" % (k, n, d / 3600, b / 1e9, p / 1e9))
        tb += b; tp += p
    print("%-10s %6s %8s %10.2f %10.2f  (saves %.2f GB)" % ("total", "", "", tb / 1e9, tp / 1e9, (tb - tp) / 1e9))
    reasons = {}
    for _, r in skipped:
        key = re.sub(r"\d+ kbps", "N kbps", r)
        reasons[key] = reasons.get(key, 0) + 1
    print("\nskipped folders: %d" % len(skipped))
    for r, n in sorted(reasons.items(), key=lambda x: -x[1]):
        print("  %4d  %s" % (n, r))
    for name, r in skipped:
        if "kbps" not in r:
            print("        %s: %s" % (name, r))
    na = {}
    for _, r in noaudio:
        na[r] = na.get(r, 0) + 1
    print("\nfolders without audio to convert: %d" % len(noaudio))
    for r, n in sorted(na.items(), key=lambda x: -x[1]):
        print("  %4d  %s" % (n, r))


# ------------------------------------------------------------------- swaps

def swap_in(folder, data, kind, file, new_name, cand, old_dur, new_dur, corrs, old_sha, old_stat,
            json_edit=None):
    """Original -> backup, candidate -> new_name, optional JSON edit, manifest. All-or-nothing."""
    original = os.path.join(folder, file)
    target = os.path.join(folder, new_name)
    with swap_lock:
        wait_for_recording_lock()
        st = os.stat(original)
        if (st.st_size, st.st_mtime, st.st_ino) != old_stat:
            raise VerifyError("%s changed while it was being compacted" % file)
        if new_name != file and os.path.exists(target):
            raise VerifyError("%s already exists" % new_name)
        new_bytes = os.path.getsize(cand)
        new_sha = sha256(cand)
        json_backup = backup_json_copy(folder) if json_edit else None
        bdir = backup_dir_for(folder, file)
        backup = os.path.join(bdir, file)
        os.rename(original, backup)                     # same volume: a rename
        try:
            os.rename(cand, target)
        except BaseException:
            os.rename(backup, original)
            raise
        try:
            if json_edit:
                json_edit()
            entry = make_entry(kind, folder, data, file, backup, st.st_size, new_bytes, old_sha, old_dur,
                               new_dur, new_file=new_name, new_sha=new_sha, corrs=corrs,
                               old_audio_file=file if new_name != file else None,
                               new_audio_file=new_name if new_name != file else None)
            append_manifest(entry)
        except BaseException:
            # Put everything back exactly as it was.
            os.rename(target, cand)
            os.rename(backup, original)
            if json_edit and json_backup:
                shutil.copy2(json_backup, os.path.join(folder, "transcript.json"))
            raise
    return entry


def do_audio(folder, data, work):
    original = os.path.join(folder, "audio.m4a")
    cand = os.path.join(folder, COMPACT_NAME)
    st = os.stat(original)
    old_stat = (st.st_size, st.st_mtime, st.st_ino)
    info = afinfo(original)
    old_dur = info["duration"]
    old_sha = sha256(original)
    try:
        if "no channel layout" in info["raw"] and not re.match(r"1 ch\b", info["data_format"]):
            # Stereo without a channel layout (the app's recorded mixes): afconvert refuses to
            # downmix it ('cclo'), so decode with ffmpeg and verify against that decode.
            pcm = os.path.join(work, "decoded.wav")
            run(["ffmpeg", "-nostdin", "-v", "error", "-i", original, "-map", "0:a:0", "-ac", "1",
                 "-ar", "48000", "-c:a", "pcm_s16le", pcm])
            with wave.open(pcm) as w:
                pcm_dur = w.getnframes() / float(w.getframerate())
            if abs(pcm_dur - old_dur) > DURATION_TOL_S:
                raise VerifyError("ffmpeg decode %.3f s vs afinfo %.3f s" % (pcm_dur, old_dur))
            run(["afconvert"] + AFCONVERT_ENCODE + [pcm, cand])
            new_dur, corrs = verify_audio(pcm, old_dur, cand, work)
        else:
            run(["afconvert"] + AFCONVERT_ENCODE + [original, cand])
            new_dur, corrs = verify_audio(original, old_dur, cand, work)
        return swap_in(folder, data, "audio", "audio.m4a", "audio.m4a", cand, old_dur, new_dur, corrs,
                       old_sha, old_stat)
    finally:
        if os.path.exists(cand):
            stash(cand, "not swapped")


def do_webm(folder, data, work):
    original = os.path.join(folder, "audio.webm")
    cand = os.path.join(folder, COMPACT_NAME)
    st = os.stat(original)
    old_stat = (st.st_size, st.st_mtime, st.st_ino)
    old_sha = sha256(original)
    pcm = os.path.join(work, "decoded.wav")
    try:
        # aresample=async=1 fills timestamp gaps (frames MediaRecorder dropped) with silence,
        # so the audio keeps the timeline the transcript's timestamps were made against.
        run(["ffmpeg", "-nostdin", "-v", "error", "-xerror", "-i", original, "-af", "aresample=async=1",
             "-ac", "1", "-ar", "48000", "-c:a", "pcm_s16le", pcm])
        with wave.open(pcm) as w:
            ref_dur = w.getnframes() / float(w.getframerate())
        if ref_dur < 0.5:
            raise VerifyError("WebM decoded to %.2f s" % ref_dur)
        td = float(data.get("duration_s") or 0)
        if td and abs(ref_dur - td) > 1.0:
            raise VerifyError("WebM decoded to %.2f s but the transcript says %.2f s" % (ref_dur, td))
        run(["afconvert"] + AFCONVERT_ENCODE + [pcm, cand])
        new_dur, corrs = verify_audio(pcm, ref_dur, cand, work)
        return swap_in(folder, data, "webm", "audio.webm", "audio.m4a", cand, ref_dur, new_dur, corrs,
                       old_sha, old_stat,
                       json_edit=lambda: set_audio_file(folder, "audio.webm", "audio.m4a"))
    finally:
        if os.path.exists(cand):
            stash(cand, "not swapped")


def do_duplicate(folder, data, work):
    dup = os.path.join(folder, "system.m4a")
    mix = os.path.join(folder, "audio.m4a")
    d_dup = afinfo(dup)["duration"]
    d_mix = afinfo(mix)["duration"]
    if abs(d_dup - d_mix) > DURATION_TOL_S:
        raise VerifyError("system.m4a %.3f s vs audio.m4a %.3f s" % (d_dup, d_mix))
    a, b = os.path.join(work, "dup.wav"), os.path.join(work, "mix.wav")
    decode_wav(dup, a)
    decode_wav(mix, b)
    corrs = envelope_check(a, b, min(d_dup, d_mix))
    st = os.stat(dup)
    old_sha = sha256(dup)
    with swap_lock:
        wait_for_recording_lock()
        if (os.stat(dup).st_size, os.stat(dup).st_ino) != (st.st_size, st.st_ino):
            raise VerifyError("system.m4a changed")
        json_backup = backup_json_copy(folder)
        bdir = backup_dir_for(folder, "system.m4a")
        backup = os.path.join(bdir, "system.m4a")
        os.rename(dup, backup)
        try:
            set_system_track(folder, "system.m4a", "audio.m4a")
            entry = make_entry("duplicate", folder, data, "system.m4a", backup, st.st_size, 0, old_sha, d_dup,
                               None, corrs=corrs)
            append_manifest(entry)
        except BaseException:
            os.rename(backup, dup)
            shutil.copy2(json_backup, os.path.join(folder, "transcript.json"))
            raise
    return entry


def do_video(folder, data, work):
    original = os.path.join(folder, "audio.mp4")
    cand = os.path.join(folder, VIDEO_COMPACT_NAME)
    st = os.stat(original)
    old_stat = (st.st_size, st.st_mtime, st.st_ino)
    old_sha = sha256(original)
    old_probe = ffprobe(original)
    old_v = [s for s in old_probe["streams"] if s["codec_type"] == "video"][0]
    he = os.path.join(work, "audio.m4a")
    pcm = os.path.join(work, "decoded.wav")
    try:
        # afconvert can't read these files' stereo AAC (no channel layout): decode with ffmpeg first.
        run(["ffmpeg", "-nostdin", "-v", "error", "-i", original, "-map", "0:a:0", "-ac", "1", "-ar", "48000",
             "-c:a", "pcm_s16le", pcm])
        with wave.open(pcm) as w:
            old_a_dur = w.getnframes() / float(w.getframerate())
        run(["afconvert"] + AFCONVERT_ENCODE + [pcm, he])
        run(["ffmpeg", "-nostdin", "-v", "error", "-i", original, "-i", he,
             "-map", "0:v:0", "-map", "1:a:0",
             "-vf", "fps=5,scale=w='min(1920,iw)':h='min(1080,ih)':force_original_aspect_ratio=decrease:force_divisible_by=2",
             "-c:v", "hevc_videotoolbox", "-q:v", "50", "-tag:v", "hvc1",
             "-c:a", "copy", "-movflags", "+faststart", cand])
        # Video checks.
        p = ffprobe(cand)
        v = [s for s in p["streams"] if s["codec_type"] == "video"]
        if not v or v[0].get("codec_name") != "hevc" or v[0].get("codec_tag_string") != "hvc1":
            raise VerifyError("compact video isn't HEVC hvc1: %s" % v)
        if int(v[0]["height"]) > 1080 or int(v[0]["width"]) > 1920:
            raise VerifyError("compact video is %sx%s" % (v[0]["width"], v[0]["height"]))
        if abs(float(v[0].get("duration") or 0) - float(old_v.get("duration") or 0)) > 1.0:
            raise VerifyError("video duration %s vs %s" % (v[0].get("duration"), old_v.get("duration")))
        errs = subprocess.run(["ffmpeg", "-nostdin", "-v", "error", "-i", cand, "-f", "null", "-"],
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        if errs.returncode != 0 or errs.stderr.strip():
            raise VerifyError("full decode of the compact video reported: %s" % errs.stderr.strip()[-300:])
        # Audio checks, same as for audio files.
        new_dur, corrs = verify_audio(pcm, old_a_dur, cand, work)
        return swap_in(folder, data, "video", "audio.mp4", "audio.mp4", cand, old_a_dur, new_dur, corrs,
                       old_sha, old_stat)
    finally:
        if os.path.exists(cand):
            stash(cand, "not swapped")


HANDLERS = {"duplicate": do_duplicate, "audio": do_audio, "webm": do_webm, "video": do_video}


def process_folder(folder, data, jobs):
    results = []
    name = os.path.basename(folder)
    for kind, f in jobs:
        wait_for_recording_lock()
        work = tempfile.mkdtemp(prefix="job-", dir=WORK)
        t0 = time.time()
        try:
            e = HANDLERS[kind](folder, data, work)
            log("OK   %-9s %s  %.1f MB -> %.1f MB  corr %s  (%.0f s)" % (
                kind, name, e["old_bytes"] / 1e6, e["new_bytes"] / 1e6, e.get("correlations"), time.time() - t0))
            results.append((kind, name, "ok", e))
        except Exception as ex:
            log("FAIL %-9s %s: %s" % (kind, name, ex))
            if not isinstance(ex, VerifyError):
                log(traceback.format_exc())
            results.append((kind, name, "fail", str(ex)))
            break   # leave the rest of this folder alone
        finally:
            shutil.rmtree(work, ignore_errors=True)   # our own temp WAVs only
    return results


# -------------------------------------------------------------------- locks

def other_compactions():
    out = subprocess.run(["ps", "-axwwo", "pid=,ppid=,command="], stdout=subprocess.PIPE, text=True).stdout
    rows = {}
    for line in out.splitlines():
        parts = line.split(None, 2)
        if len(parts) == 3:
            rows[int(parts[0])] = (int(parts[1]), parts[2])
    mine, p = set(), os.getpid()
    while p and p not in mine:          # this process and the shells that started it
        mine.add(p)
        p = rows.get(p, (0, ""))[0]
    found = []
    for pid, (_, cmd) in rows.items():
        line = "%d %s" % (pid, cmd)
        if pid in mine:
            continue
        if ("--compact-library" in cmd or "compact_library" in cmd) and os.path.basename(cmd.split()[0]) not in ("grep", "pgrep"):
            found.append(line)
    return found


def acquire_locks():
    os.makedirs(DAY, exist_ok=True)
    others = other_compactions()
    if others:
        raise SystemExit("another compaction is running:\n  " + "\n  ".join(others))
    for path in (MIGRATION_LOCK, APP_COMPACTION_LOCK):
        pid = read_pid(path)
        if pid and pid != os.getpid() and pid_alive(pid):
            raise SystemExit("%s is held by live pid %d" % (path, pid))
    for path in (MIGRATION_LOCK, APP_COMPACTION_LOCK):
        atomic_write_text(path, "%d\n" % os.getpid())


def release_locks():
    for path in (MIGRATION_LOCK, APP_COMPACTION_LOCK):
        if read_pid(path) == os.getpid():
            os.unlink(path)   # our own lock file


# --------------------------------------------------------------------- undo

def undo(manifest_path, only=None):
    entries = read_manifest(manifest_path)
    day = os.path.dirname(manifest_path)
    restored, failed = 0, []
    for i in reversed(range(len(entries))):
        e = entries[i]
        if e.get("undone_at"):
            continue
        folder = e["folder"]
        if only and os.path.basename(folder) not in only:
            continue
        if not os.path.isfile(os.path.join(folder, "transcript.json")):
            mid = e.get("meeting_id")
            hits = [os.path.join(LIBRARY, n) for n in os.listdir(LIBRARY)
                    if mid and (load_json(os.path.join(LIBRARY, n)) or {}).get("id") == mid]
            if not hits:
                failed.append("%s: folder not found" % folder)
                continue
            folder = hits[0]
        backup = e["backup_path"]
        if not os.path.isfile(backup) or sha256(backup) != e["old_sha256"]:
            failed.append("%s: backup missing or changed" % backup)
            continue
        original = os.path.join(folder, e["file"])
        try:
            wait_for_recording_lock()
            nf = e.get("new_file")
            if nf and os.path.exists(os.path.join(folder, nf)):
                keep = os.path.join(day, "Undone", os.path.basename(folder))
                os.makedirs(keep, exist_ok=True)
                dest = os.path.join(keep, nf)
                n = 2
                while os.path.exists(dest):
                    dest = os.path.join(keep, "%d-%s" % (n, nf))
                    n += 1
                os.rename(os.path.join(folder, nf), dest)
            if os.path.exists(original):
                raise RuntimeError("%s is in the way" % e["file"])
            os.rename(backup, original)
            if e.get("old_audio_file"):
                set_audio_file(folder, e["new_audio_file"], e["old_audio_file"])
            if e.get("kind") == "duplicate":
                set_system_track(folder, "audio.m4a", "system.m4a")
            entries[i]["undone_at"] = now_iso()
            restored += 1
            log("UNDONE %s / %s" % (os.path.basename(folder), e["file"]))
        except Exception as ex:
            failed.append("%s: %s" % (os.path.basename(folder), ex))
        atomic_write_text(manifest_path, json.dumps(entries, indent=2, sort_keys=True, ensure_ascii=False) + "\n")
    log("undo: %d restored, %d failed" % (restored, len(failed)))
    for f in failed:
        log("  " + f)


# -------------------------------------------------------------------- audit

def audit():
    problems, ok = [], 0
    for day in sorted(os.listdir(BACKUP_ROOT)):
        m = os.path.join(BACKUP_ROOT, day, "manifest.json")
        if not os.path.isfile(m):
            continue
        for e in read_manifest(m):
            if e.get("undone_at"):
                continue
            b = e["backup_path"]
            if not os.path.isfile(b):
                problems.append("missing backup: %s" % b)
            elif sha256(b) != e["old_sha256"]:
                problems.append("checksum differs: %s" % b)
            else:
                ok += 1
    print("backups: %d verified by SHA-256, %d problems" % (ok, len(problems)))
    for p in problems:
        print("  " + p)
    playable, bad, mism = 0, [], []
    for name in sorted(os.listdir(LIBRARY)):
        folder = os.path.join(LIBRARY, name)
        data = load_json(folder) if os.path.isdir(folder) else None
        if not data or not data.get("audio_file"):
            continue
        p = os.path.join(folder, data["audio_file"])
        if not os.path.isfile(p):
            continue
        try:
            d = duration_of(p)
            if not d:
                raise VerifyError("no duration")
            playable += 1
            td = float(data.get("duration_s") or 0)
            if td and abs(d - td) > 1.0:
                mism.append((name, data["audio_file"], d, td))
        except Exception as ex:
            bad.append("%s: %s" % (name, ex))
    print("audio files that open: %d, failed to open: %d" % (playable, len(bad)))
    for b in bad:
        print("  " + b)
    print("duration differs from transcript duration_s by > 1 s: %d" % len(mism))
    for n, f, d, td in mism:
        print("  %s/%s: file %.2f s, transcript %.2f s" % (n, f, d, td))
    return problems, bad, mism


# ------------------------------------------------------- Meeting Scribe index

SCRIBE_INDEX = os.path.join(HOME, "Library/Application Support/MeetingScribe/data/index.db")


def fix_scribe_index():
    """Meeting Scribe's index.db keeps audio_file per recording. Its /api/reindex
    wipes and re-embeds everything (OpenAI), so instead: back the DB up, then
    point only the converted WebM rows at audio.m4a."""
    import sqlite3
    try:
        import urllib.request
        urllib.request.urlopen("http://127.0.0.1:5723/api/state", timeout=2)
        raise SystemExit("Meeting Scribe is running: use its POST /api/reindex instead")
    except SystemExit:
        raise
    except Exception:
        pass
    changes = []
    for e in read_manifest():
        if e.get("kind") == "webm" and not e.get("undone_at"):
            data = load_json(e["folder"]) or {}
            if data.get("audio_file") == e["new_audio_file"] and os.path.isfile(os.path.join(e["folder"], e["new_audio_file"])):
                changes.append((e["new_audio_file"], e["folder"], e["old_audio_file"]))
    dest = os.path.join(DAY, "MeetingScribe index.db (before audio_file update)")
    src = sqlite3.connect(SCRIBE_INDEX)
    if not os.path.exists(dest):
        bak = sqlite3.connect(dest)
        src.backup(bak)
        bak.close()
    with src:
        n = 0
        for new, folder, old in changes:
            n += src.execute("UPDATE recordings SET audio_file=? WHERE folder=? AND audio_file=?", (new, folder, old)).rowcount
    left = src.execute("SELECT count(*) FROM recordings WHERE audio_file='audio.webm' AND status='done'").fetchone()[0]
    src.close()
    log("Meeting Scribe index: %d rows now audio.m4a (of %d converted WebM folders); %d done rows still say audio.webm; backup %s"
        % (n, len(changes), left, dest))


# --------------------------------------------------------------------- main

def main():
    global LOG_PATH
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--dry-run", action="store_true")
    ap.add_argument("--only", nargs="+", metavar="FOLDER", help="folder names inside the library")
    ap.add_argument("--jobs", type=int, default=1)
    ap.add_argument("--kinds", default="audio,webm,duplicate",
                    help="comma list of audio,webm,duplicate,video (default: all but video)")
    ap.add_argument("--undo", metavar="MANIFEST")
    ap.add_argument("--audit", action="store_true")
    ap.add_argument("--fix-scribe-index", action="store_true",
                    help="point Meeting Scribe's index.db at the converted WebM folders' audio.m4a")
    ap.add_argument("--min-age", type=float, default=MIN_AGE_S, help=argparse.SUPPRESS)
    args = ap.parse_args()
    kinds = tuple(k.strip() for k in args.kinds.split(",") if k.strip())

    if args.audit:
        audit()
        return
    if args.fix_scribe_index:
        LOG_PATH = os.path.join(DAY, "compact_library.log")
        fix_scribe_index()
        return
    if args.dry_run:
        tasks, skipped, noaudio = plan(args.only, kinds, args.min_age)
        dry_run(tasks, skipped, noaudio)
        return

    acquire_locks()
    LOG_PATH = os.path.join(DAY, "compact_library.log")
    try:
        if args.undo:
            undo(args.undo, set(args.only) if args.only else None)
            return
        os.makedirs(WORK, exist_ok=True)
        read_manifest()   # refuse to start if today's manifest can't be read
        wait_for_recording_lock()
        tasks, skipped, noaudio = plan(args.only, kinds, args.min_age)
        log("start: pid %d, %d folders to do, %d skipped, jobs %d, kinds %s" % (
            os.getpid(), len(tasks), len(skipped), args.jobs, ",".join(kinds)))
        for name, why in skipped:
            log("SKIP %s: %s" % (name, why))
        results = []
        with ThreadPoolExecutor(max_workers=max(1, args.jobs)) as pool:
            futs = [pool.submit(process_folder, *t) for t in tasks]
            for f in as_completed(futs):
                results.extend(f.result())
        ok = [r for r in results if r[2] == "ok"]
        bad = [r for r in results if r[2] == "fail"]
        saved = sum(r[3]["old_bytes"] - r[3]["new_bytes"] for r in ok)
        log("done: %d ok, %d failed, %d skipped, saved %.2f GB" % (len(ok), len(bad), len(skipped), saved / 1e9))
        for r in bad:
            log("  FAILED %s %s: %s" % (r[0], r[1], r[3]))
        if bad:
            sys.exit(1)
    finally:
        try:
            os.rmdir(WORK)
        except OSError:
            pass
        release_locks()


if __name__ == "__main__":
    main()
